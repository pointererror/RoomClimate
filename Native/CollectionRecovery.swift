import Foundation
import ServiceManagement

// 仅处理升级前已开启采集的情况。沿用旧版标记，以便从 1.5.1 升级时也能恢复。
struct CollectionRecovery {
    static let preference = "resumeCollectionAfterUpdate"
    enum Step: Equatable {
        case wait, register, unregister, running, approval, failed
    }
    private var deadline: TimeInterval
    private var earliestRegistration: TimeInterval
    private var repairs = 0
    private var registrations = 0

    init(now: TimeInterval) {
        deadline = now + 18
        earliestRegistration = now
    }

    // launchd 可能已启用服务却因旧签名无法启动。给正常启动留出宽限期，
    // 重注册前等待旧服务退出，绝不打断持有采集锁的进程。
    mutating func next(now: TimeInterval, status: SMAppService.Status, occupied: Bool, reported: Bool) -> Step {
        if status == .requiresApproval { return .approval }
        if status == .notFound { return .failed }
        if occupied {
            if status == .enabled && reported { return .running }
            return now < deadline ? .wait : .failed
        }
        if status == .notRegistered {
            guard now >= earliestRegistration else { return .wait }
            guard registrations < 3 else { return .failed }
            registrations += 1
            earliestRegistration = now + 6
            deadline = now + 18
            return .register
        }
        guard now >= deadline else { return .wait }
        guard status == .enabled, repairs < 2 else { return .failed }
        repairs += 1
        earliestRegistration = now + 6
        deadline = now + 24
        return .unregister
    }
}
