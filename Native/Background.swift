import AppKit
import ServiceManagement
import SwiftUI
import WidgetKit

// 使用同一可执行文件保留蓝牙授权、配对资源和 WidgetKit 的应用身份。
// launchd 只运行监听循环，不启动 SwiftUI、Dock 或菜单栏。
@main
enum EntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--collect") {
            let room = Room(worker: true)
            withExtendedLifetime(room) { RunLoop.main.run() }
        } else {
            ClimateApp.main()
        }
    }
}

struct CollectorState: Codable {
    var pid: Int32?
    var syncing: Bool
    var message: String
}

// 所有读写在当前用户的私有目录中完成，后台单向发布状态，窗口按需读取。
final class Channel {
    static let agent = SMAppService.agent(plistName:(Bundle.main.bundleIdentifier ?? "local.room.climate") + ".collector.plist")
    private let lockURL = folder.appendingPathComponent("collector.lock")
    private let stateURL = folder.appendingPathComponent("collector.json")
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var lastState: Data?
    var ownsLock: Bool { fd >= 0 }

    func startObserving(_ handler: @escaping () -> Void) throws {
        let handle = open(folder.path,O_EVTONLY)
        guard handle >= 0 else { throw CocoaError(.fileReadUnknown) }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor:handle,eventMask:.write,queue:.main)
        watcher.setEventHandler(handler:handler)
        watcher.setCancelHandler { close(handle) }
        source = watcher
        watcher.resume()
    }
    func acquire() -> Bool {
        if ownsLock { return true }
        let handle = open(lockURL.path,O_CREAT | O_RDWR | O_CLOEXEC,0o600)
        guard handle >= 0 else { return false }
        guard flock(handle,LOCK_EX | LOCK_NB) == 0 else { close(handle); return false }
        fd = handle
        lastState = nil
        return true
    }
    func release() {
        if ownsLock { close(fd); fd = -1 }
    }
    func occupied() -> Bool {
        if ownsLock { return true }
        let handle = open(lockURL.path,O_RDONLY)
        guard handle >= 0 else { return false }
        defer { close(handle) }
        return flock(handle,LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
    func publish(syncing:Bool,message:String) throws {
        let state = CollectorState(pid:getpid(),syncing:syncing,message:message)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(state)
        guard bytes != lastState else { return }
        try bytes.write(to:stateURL,options:.atomic)
        lastState = bytes
    }
    func state() -> CollectorState? {
        guard let bytes = try? Data(contentsOf:stateURL),
              let state = try? JSONDecoder().decode(CollectorState.self,from:bytes) else { return nil }
        return state
    }
    func hasLiveReport() -> Bool {
        guard let pid = state()?.pid, pid > 0 else { return false }
        return kill(pid, 0) == 0
    }
    deinit { source?.cancel(); release() }
}

extension Room {
    func begin() {
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            if !worker {
                try channel.startObserving { [weak self] in
                    if self?.serviceStatus == .enabled { self?.follow() }
                }
            }
        } catch { message = "无法访问本机采集目录"; return }
        if worker {
            guard claim() else { exit(1) }
        } else {
            refreshService()
            Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in self?.refreshService() }
        }
    }
    func follow() {
        guard channel.occupied(),let state = channel.state() else {
            ready = false
            data.status = "等待后台服务"
            return
        }
        ready = true
        syncing = state.syncing
        message = state.message
        reloadSnapshot()
    }
    func report() {
        guard worker,channel.ownsLock else { return }
        do { try channel.publish(syncing:syncing,message:archiveWarning.isEmpty ? message : archiveWarning) }
        catch { message = "后台状态保存失败" }
    }
    func refreshService() {
        let status = Channel.agent.status
        if serviceStatus != status { serviceStatus = status }
        if status == .enabled {
            if !ready || !channel.occupied() { follow() }
            return
        }
        // 系统异步结束服务。等采集进程释放文件锁后才写入停止状态，保留最后一次读数。
        let label = status == .requiresApproval ? "等待系统批准" : "已停止"
        guard ready || data.status != label else { return }
        ready = false
        syncing = false
        message = ""
        guard channel.acquire() else { data.status = "正在停止"; return }
        defer { channel.release() }
        guard reloadSnapshot() else { return }
        data.status = label
        save()
    }

    func setBackground(_ enabled:Bool) {
        guard !worker else { return }
        serviceError = ""
        do {
            if enabled { try Channel.agent.register() }
            else if Channel.agent.status != .notRegistered { try Channel.agent.unregister() }
        } catch {
            let e = error as NSError
            serviceError = "后台设置失败（\(e.domain) \(e.code)）"
        }
        refreshService()
    }

}

struct CollectionSwitch: View {
    @ObservedObject var room:Room
    @ObservedObject private var updates = Updates.shared
    var body: some View {
        if room.serviceStatus == .requiresApproval {
            Button("允许后台采集") { SMAppService.openSystemSettingsLoginItems() }
        }
        Toggle("采集",isOn:Binding(
            get: { updates.recovering || room.serviceStatus == .enabled || room.serviceStatus == .requiresApproval },
            set: { enabled in
                updates.cancelRecovery()
                room.setBackground(enabled)
            }
        )).toggleStyle(.switch)
          .help("开启后持续采集，短按温湿度计按钮即可同步历史。关闭后停止采集，保留历史。")
    }
}
