import Foundation

/// 各台 Mac 独立等待可连接广播。设备被占用时不轮询，也不维持连接。
struct AutomaticHistory {
    private var lastSignal: TimeInterval?
    private var eligibleAt: TimeInterval?
    private var attempts = 0
    private var inFlight = false
    private var blocked = false

    /// 只接收已配对设备的可连接广播。连续静默 75 秒才视为新一轮。
    mutating func observe(at now: TimeInterval, busy: Bool,
                          delay: @autoclosure () -> TimeInterval = Double.random(in: 1...4)) -> Bool {
        if !busy, let lastSignal, now - lastSignal >= 75 {
            self = AutomaticHistory()
        }
        lastSignal = now
        guard !busy, !blocked, !inFlight else { return false }
        guard let eligibleAt else {
            self.eligibleAt = now + delay()
            return false
        }
        guard now >= eligibleAt else { return false }
        inFlight = true
        attempts += 1
        self.eligibleAt = nil
        return true
    }

    /// 只有自动连接遇到暂时性失败才允许重试，每次仍需等到新的可连接广播。
    mutating func finish(_ event: String, at now: TimeInterval) {
        defer { inFlight = false }
        eligibleAt = nil
        if inFlight && attempts < 3 && ["error connect", "error disconnect", "error timeout", "error stalled"].contains(event) {
            return
        }
        lastSignal = now
        blocked = true
    }
}
