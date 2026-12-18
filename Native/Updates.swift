import AppKit
import Combine
import ServiceManagement
import Sparkle

@MainActor
final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = Updates()
    @Published private(set) var available = false
    @Published private(set) var recovering = false
    private var recoveryTask: Task<Void, Never>?
    private lazy var controller = SPUStandardUpdaterController(startingUpdater:false,updaterDelegate:self,userDriverDelegate:nil)

    func start() {
        // 旧版安装回调未执行时，也检查首次运行的版本中仍显示启用但没有进程的服务。
        let defaults = UserDefaults.standard
        let buildKey = "lastCollectorCheckBuild"
        if let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,
           defaults.string(forKey:buildKey) != build {
            if Channel.agent.status == .enabled && !Channel().occupied() {
                defaults.set(true,forKey:CollectionRecovery.preference)
            }
            defaults.set(build,forKey:buildKey)
        }
        restore()
        WidgetRecovery.refreshAfterUpgrade()
        controller.startUpdater()
        // 只探测可安装的更新，启动时不主动弹出升级窗口。
        controller.updater.checkForUpdateInformation()
    }

    func check() { controller.checkForUpdates(nil) }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        available = true
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        available = false
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { available = false }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        guard Channel.agent.status == .enabled else { return }
        UserDefaults.standard.set(true,forKey:CollectionRecovery.preference)
        do { try Channel.agent.unregister() }
        catch { NSLog("后台服务将在重启后检查注册状态") }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        restore()
    }

    func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recovering = false
        UserDefaults.standard.removeObject(forKey:CollectionRecovery.preference)
    }

    private func restore() {
        guard !recovering, UserDefaults.standard.bool(forKey:CollectionRecovery.preference) else { return }
        recovering = true
        recoveryTask = Task {
            let channel = Channel()
            var recovery = CollectionRecovery(now:ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled {
                let occupied = channel.occupied()
                let step = recovery.next(now:ProcessInfo.processInfo.systemUptime,
                                         status:Channel.agent.status,occupied:occupied,
                                         reported:occupied && channel.hasLiveReport())
                do {
                    switch step {
                    case .wait: break
                    case .register: try Channel.agent.register()
                    case .unregister: try await Channel.agent.unregister()
                    case .running, .approval, .failed:
                        cancelRecovery()
                        if step == .failed {
                            let warning = NSAlert()
                            warning.messageText = "后台采集未能自动恢复"
                            warning.informativeText = "请重新开启采集，并检查系统设置中的后台运行权限。"
                            warning.runModal()
                        }
                        return
                    }
                } catch {
                    NSLog("恢复后台采集时注册状态变更失败，错误码 %ld", (error as NSError).code)
                }
                // 注销完成后再等两秒。其余阶段每秒检查，服务一旦就绪就结束恢复。
                let delay = step == .unregister ? CollectionRecovery.registrationDelay : 1
                do { try await Task.sleep(for:.seconds(delay)) }
                catch { return }
            }
        }
    }
}
