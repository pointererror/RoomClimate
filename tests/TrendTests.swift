import Foundation

@main
struct TrendTests {
    static func main() throws {
        let start = Date(timeIntervalSince1970:1700000000)
        func time(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes)*60) }
        let hour = RangeSample(date:start,low:10,high:20)
        // 两边各跨半小时的范围都应出现，恰好结束或开始于边界的范围不应出现。
        let crossing = [-60,-30,1410,1440].map { RangeSample(date:time($0),low:10,high:20) }
        let dayTrend = Trend(points:[],bands:crossing,start:start,end:time(1440))
        var snapshot = Snapshot()
        snapshot.ranges = ["temp":crossing]
        snapshot.verifiedHistoryGaps = [2:1700007200, 3:1700014400]
        let reopened = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
        precondition(reopened.verifiedHistoryGaps == snapshot.verifiedHistoryGaps)
        let light = reopened.widgetSnapshot(at:time(1440))
        precondition(light.verifiedHistoryGaps == nil)
        let visible = light.ranges!["temp"]!
        precondition(visible.map(\.date) == [time(-30), time(1410)] && visible.map(\.date) == dayTrend.bands.map(\.date))
        precondition(visible[0].visibleInterval(from:start,to:time(1440)) == DateInterval(start:start,end:time(30)))
        precondition(visible[1].visibleInterval(from:start,to:time(1440)) == DateInterval(start:time(1410),end:time(1440)))
        let missing = Trend(points:[],bands:[],start:start,end:time(60))
        precondition(missing.samples.isEmpty && missing.average == nil && missing.segments.isEmpty)
        let only = Trend(points:[],bands:[hour],start:start,end:time(60))
        precondition(only.segments.count == 1 && only.segments[0].count == 3)
        precondition(only.sample(at:0)?.range?.low == 10 && only.sample(at:1)?.range?.high == 20)
        precondition(only.estimated && only.average == 15)
        let points = [Point(date:time(1),value:12),Point(date:time(2),value:14),Point(date:time(1440),value:30)]
        let mixed = Trend(points:points,bands:[hour],start:start,end:time(1440))
        precondition(mixed.low == 10 && mixed.high == 30 && mixed.samples.count == 7)
        precondition(mixed.sample(at:0)?.value == 13 && mixed.sample(at:0)?.range == nil)
        precondition(mixed.sample(at:0.5) == nil && mixed.segments.count == 2)
        precondition(mixed.sample(at:1)?.value == 30 && mixed.average == 118.0/7)
        let partial = Trend(points:[],bands:[hour],start:time(59),end:time(59+168*60))
        precondition(partial.samples.count == 1 && partial.segments[0].last?.date == time(60))
        let complete = Trend(points:points,bands:[],start:start,end:time(360))
        precondition(!complete.estimated && complete.average == 13 && complete.low == 12 && complete.high == 14)
        let midnight = Calendar.current.startOfDay(for:start)
        func hourAt(_ h: Int) -> Date { midnight.addingTimeInterval(Double(h)*3600) }
        let a = RangeSample(date:hourAt(14),low:13,high:24)
        let b = RangeSample(date:hourAt(15),low:14,high:25)
        let c = RangeSample(date:hourAt(23),low:12,high:19)
        let day = Trend(points:[],bands:[a,b,c],start:midnight,end:hourAt(24),wholeDay:true)
        for i in 0..<6 {
            precondition(day.timeLabel(at:Double(14*60+10*i+1)/1440) == "14:00 – 15:00")
        }
        precondition(day.timeLabel(at:1) == "23:00 – 24:00" && day.timeLabel(at:0) == nil)
        let split = Trend(points:[],bands:[a,b],start:hourAt(14).addingTimeInterval(30),end:hourAt(15).addingTimeInterval(30))
        precondition(split.sample(at:0.99)?.range?.low == 13)
        precondition(split.sample(at:0.995)?.range?.low == 14)
        precondition(partial.timeLabel(at:0.001) == nil)
        let sample = Trend(points:[Point(date:hourAt(14),value:1),Point(date:hourAt(14).addingTimeInterval(90),value:3),
                                   Point(date:hourAt(15),value:4)],bands:[],start:midnight,end:hourAt(24),wholeDay:true)
        precondition(sample.timeLabel(at:14.01/24) == "14:00 – 14:10 · 平均")
        precondition(sample.timeLabel(at:15.01/24) == "15:00")
        print("Trend grouping, gaps, range fallback, bounds and hover OK")
    }
}
