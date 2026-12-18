import Foundation

@main
struct WidgetRefreshTests {
    static func main() {
        var time: TimeInterval = 100
        var latest = 1
        var seen: [Int] = []
        let refresh = WidgetRefresh(now: { time }) { seen.append(latest) }
        refresh.request()
        precondition(seen == [1])
        time += 59.95
        latest = 2
        refresh.request()
        latest = 3
        refresh.request()
        precondition(seen == [1])
        time = 160
        RunLoop.main.run(until:Date().addingTimeInterval(0.2))
        precondition(seen == [1,3])
        time = 219.95
        latest = 4
        refresh.request()
        precondition(seen == [1,3])
        time = 220
        latest = 5
        refresh.request()
        RunLoop.main.run(until:Date().addingTimeInterval(0.2))
        precondition(seen == [1,3,5])
        time = 520
        latest = 6
        refresh.request()
        precondition(seen == [1,3,5,6])
        print("Widget refresh: immediate, 60s boundary, latest value, timer cancellation and idle OK")
    }
}
