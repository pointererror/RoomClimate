import Foundation

// 在主线程使用。每次读数先落盘，合并的请求到期后由小组件读取最新快照。
final class WidgetRefresh {
    private let reload: () -> Void
    private let now: () -> TimeInterval
    private var nextAllowed: TimeInterval = 0
    private var pending: Timer?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         reload: @escaping () -> Void) {
        self.now = now
        self.reload = reload
    }

    func request() {
        let remaining = nextAllowed - now()
        if remaining <= 0 {
            pending?.invalidate()
            pending = nil
            reload()
            nextAllowed = now() + 60
        } else if pending == nil {
            // 后续广播不能把截止时间向后推。即便没有下一条广播也要刷新。
            pending = Timer.scheduledTimer(withTimeInterval:remaining,repeats:false) { [weak self] _ in
                self?.pending = nil
                self?.request()
            }
        }
    }

    deinit { pending?.invalidate() }
}
