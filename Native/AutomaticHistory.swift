import Foundation

/// 各台 Mac 独立等待可连接广播。设备被占用时不轮询，也不维持连接。
struct AutomaticHistory {
    private var lastSignal: TimeInterval?
    private var eligibleAt: TimeInterval?
    private var attempts = 0
    private var inFlight = false
    private(set) var needsFullRead = false
    private enum Outcome { case success, failure }
    private var outcome: Outcome?
    private var firstSignal: TimeInterval?

    /// 设备没有按键序号。按广播间隔识别新一轮，连续广播只延长去重时间。
    /// 成功后覆盖约一分钟的按键广播窗口，失败则在短暂静默后接受重试。
    mutating func observe(at now: TimeInterval, busy: Bool,
                          delay: @autoclosure () -> TimeInterval = Double.random(in: 1...4)) -> Bool {
        if !busy, !inFlight, let lastSignal, let firstSignal {
            let gap = now - lastSignal
            switch outcome {
            case .success where now - firstSignal >= 60 && gap >= 25,
                 .failure where gap >= 10,
                 nil where gap >= 75:
                // 上次增量校验失败后若设备已退出连接窗口，下次按键仍需全量。
                let full = needsFullRead && outcome != .success
                self = AutomaticHistory()
                needsFullRead = full
            default: break
            }
        }
        if firstSignal == nil { firstSignal = now }
        lastSignal = now
        guard !busy, outcome == nil, !inFlight else { return false }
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
    /// 返回是否还会在收到后续广播时自动重试。
    @discardableResult
    mutating func finish(_ event: String, at now: TimeInterval) -> Bool {
        defer { inFlight = false }
        eligibleAt = nil
        if event == "error full" { needsFullRead = true }
        if inFlight && attempts < 3 && ["error full", "error connect", "error disconnect", "error timeout", "error stalled"].contains(event) {
            return true
        }
        lastSignal = now
        outcome = event == "done" ? .success : .failure
        return false
    }
}
