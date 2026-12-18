import Foundation

@main
struct TrendTests {
    static func main() {
        let start = Date(timeIntervalSince1970:1700000000)
        func time(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes)*60) }
        let hour = RangeSample(date:start,low:10,high:20)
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
        print("Trend grouping, gaps, range fallback, bounds and hover OK")
    }
}
