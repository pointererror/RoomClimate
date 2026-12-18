import Darwin
import Foundation
import WidgetKit

// Sparkle 替换应用后，旧扩展可能继续运行，原路径此时已经指向新版。
struct WidgetRecovery {
    private static let relativePath = "Contents/PlugIns/ClimateWidget.appex/Contents/MacOS/ClimateWidget"
    private let installation: URL
    private let app: URL

    init(app: URL, installation: URL) {
        self.app = app.resolvingSymlinksInPath()
        self.installation = installation.resolvingSymlinksInPath()
    }

    @MainActor
    static func refreshAfterUpgrade() {
        let key = "lastWidgetRefreshBuild"
        guard let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,
              UserDefaults.standard.string(forKey:key) != build else { return }
        guard let identifier = Bundle.main.bundleIdentifier,
              let caches = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first,
              FileManager.default.fileExists(atPath:Bundle.main.bundleURL.appendingPathComponent(relativePath).path)
        else { return }
        let recovery = WidgetRecovery(app:Bundle.main.bundleURL,
            installation:caches.appendingPathComponent(identifier + "/org.sparkle-project.Sparkle/Installation"))
        WidgetCenter.shared.reloadTimelines(ofKind:widgetKind)
        _ = Task {
            // 优先让 WidgetKit 自己切换进程。只在旧副本仍驻留时额外请求刷新。
            try await Task.sleep(for:.seconds(3))
            let stopped = await Task.detached(priority:.utility) { recovery.stopObsoleteWidgets() }.value
            guard stopped > 0 else {
                UserDefaults.standard.set(build,forKey:key)
                return
            }
            NSLog("升级后已请求退出 %ld 个旧版小组件进程",stopped)
            try await Task.sleep(for:.seconds(1))
            WidgetCenter.shared.reloadTimelines(ofKind:widgetKind)
            try await Task.sleep(for:.seconds(10))
            WidgetCenter.shared.reloadTimelines(ofKind:widgetKind)
            UserDefaults.standard.set(build,forKey:key)
        }
    }

    private struct Instance: Equatable {
        let seconds: UInt64
        let microseconds: UInt64
        let inode: UInt64
        let device: UInt32
    }

    // 仅匹配当前用户、本应用 Sparkle 安装目录下的旧组件。检查实际映射，
    // 因为更新器清理缓存后，proc_pidpath 和磁盘上的旧 Info.plist 可能都不可用。
    private func obsoleteInstance(_ pid: pid_t, current: stat) -> Instance? {
        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, pid != getpid(),
              proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&process,size) == size,
              process.pbi_uid == getuid(), process.pbi_pid == UInt32(pid),
              withUnsafeBytes(of:&process.pbi_comm, { String(decoding:$0.prefix(while:{ $0 != 0 }),as:UTF8.self) }) == "ClimateWidget"
        else { return nil }

        var region = proc_regionwithpathinfo()
        let regionSize = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        guard proc_pidinfo(pid,PROC_PIDREGIONPATHINFO,0,&region,regionSize) == regionSize,
              region.prp_prinfo.pri_protection & UInt32(PROT_EXEC) != 0 else { return nil }
        let image = region.prp_vip.vip_vi.vi_stat
        guard image.vst_ino != 0, image.vst_dev != UInt32(bitPattern:current.st_dev) || image.vst_ino != current.st_ino
        else { return nil }
        let path = withUnsafeBytes(of:&region.prp_vip.vip_path) {
            String(decoding:$0.prefix(while:{ $0 != 0 }),as:UTF8.self)
        }
        guard path.hasPrefix(installation.path + "/"),
              path.hasSuffix("/" + app.lastPathComponent + "/" + Self.relativePath)
        else { return nil }
        return Instance(seconds:process.pbi_start_tvsec,microseconds:process.pbi_start_tvusec,
                        inode:image.vst_ino,device:image.vst_dev)
    }

    func stopObsoleteWidgets() -> Int {
        var current = stat()
        guard stat(app.appendingPathComponent(Self.relativePath).path,&current) == 0 else { return 0 }
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY),getuid(),nil,0)
        guard bytes > 0 else { return 0 }
        let stride = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating:0,count:Int(bytes)/stride + 32)
        let count = Int(proc_listpids(UInt32(PROC_UID_ONLY),getuid(),&pids,Int32(pids.count * stride))) / stride
        guard count > 0 else { return 0 }
        var stopped = 0
        for pid in pids.prefix(count) {
            // 发信号前再次核对启动时间和映射文件，避免 PID 被复用。禁止按进程名批量退出。
            guard let original = obsoleteInstance(pid,current:current),
                  obsoleteInstance(pid,current:current) == original else { continue }
            if kill(pid,SIGTERM) == 0 { stopped += 1 }
        }
        return stopped
    }
}
