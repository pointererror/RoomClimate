import AppKit
import ServiceManagement
import Sparkle

@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    private let resumeKey = "resumeCollectionAfterUpdate"
    private lazy var controller = SPUStandardUpdaterController(startingUpdater:false,updaterDelegate:self,userDriverDelegate:nil)
    func start() {
        restore()
        controller.startUpdater()
    }
    func check() { controller.checkForUpdates(nil) }
    // 升级前解除旧版 launchd 注册，以便新版本能按自己的签名重新注册。
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        guard Channel.agent.status == .enabled else { return }
        UserDefaults.standard.set(true,forKey:resumeKey)
        do { try Channel.agent.unregister() }
        catch { NSLog("后台服务将在重启后检查注册状态") }
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        restore()
    }
    private func restore() {
        guard UserDefaults.standard.bool(forKey:resumeKey) else { return }
        do {
            if Channel.agent.status == .notRegistered { try Channel.agent.register() }
            if Channel.agent.status == .enabled || Channel.agent.status == .requiresApproval {
                UserDefaults.standard.removeObject(forKey:resumeKey)
            }
        } catch {
            UserDefaults.standard.removeObject(forKey:resumeKey)
            let warning = NSAlert()
            warning.messageText = "需要重新开启采集"
            warning.informativeText = "请在主窗口重新打开采集开关，按系统提示允许蓝牙访问。"
            warning.runModal()
        }
    }
}
