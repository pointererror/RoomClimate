import Foundation
import ServiceManagement

// 仅处理升级前已开启采集的情况。沿用旧版标记，以便从 1.5.1 升级时也能恢复。
struct CollectionRecovery {
    static let preference = "resumeCollectionAfterUpdate"
    private static let startupTimeout: TimeInterval = 5
    private static let secondRetryTimeout: TimeInterval = 15
    static let registrationDelay: TimeInterval = 2

    enum Step: Equatable {
        case wait, register, unregister, running, approval, failed
    }
    private var deadline: TimeInterval
    private var earliestRegistration: TimeInterval
    private var repairs = 0
    private var registrations = 0

    // 首次重注册后多给系统一些时间刷新签名约束，最后一次启动仍按正常超时检查。
    private var startWindow: TimeInterval {
        repairs == 1 ? Self.secondRetryTimeout : Self.startupTimeout
    }

    init(now: TimeInterval) {
        deadline = now + Self.startupTimeout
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
            earliestRegistration = now + Self.registrationDelay
            deadline = now + startWindow
            return .register
        }
        guard now >= deadline else { return .wait }
        guard status == .enabled, repairs < 2 else { return .failed }
        repairs += 1
        earliestRegistration = now + Self.registrationDelay
        deadline = earliestRegistration + startWindow
        return .unregister
    }
}
