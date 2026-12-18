import Foundation

@main
struct HistoryCalendarTests {
    static func main() {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        func day(_ year: Int, _ month: Int, _ d: Int) -> Date {
            calendar.date(from:DateComponents(year:year,month:month,day:d))!
        }
        let now = day(2024,3,1).addingTimeInterval(3600)
        var period = HistoryPeriod(hours:6,calendar:calendar)
        let latest = period.bounds(now:now)
        precondition(latest.end == now && latest.duration == 21600)
        let leap = day(2024,2,29)
        precondition(period.navigationTitle(now:now) == "今天 · 3月1日")
        precondition(period.adjacent(-1,now:now) == leap && period.adjacent(1,now:now) == nil)
        period.day = day(2023,12,31)
        precondition(period.navigationTitle(now:now) == "2023年12月31日 周日")
        period.day = leap
        precondition(period.navigationTitle(now:now) == "2月29日 周四")
        let feb = period.monthDays(leap)
        precondition(feb.count == 35 && feb[3] == day(2024,2,1) && feb[31] == leap)
        precondition(period.monthDays(day(2024,9,1)).count == 42)
        precondition(period.monthDays(day(2021,2,1)).count == 28)
        let window = period.bounds(now:now)
        precondition(window.start == leap && window.end == day(2024,3,1))
        let series = [Point(date:leap,value:1),Point(date:window.end,value:2)]
        let trend = Trend(points:series,bands:[],start:window.start,end:window.end,wholeDay:true)
        precondition(trend.points.count == 1 && trend.points[0].value == 1)
        period.day = period.adjacent(1,now:now)
        precondition(period.day == window.end && period.adjacent(1,now:now) == nil)
        precondition(period.adjacent(-1,now:now) == leap)
        period.day = nil
        precondition(period.bounds(now:now) == latest)
        let hour = RangeSample(date:leap.addingTimeInterval(-3600),low:1,high:2)
        let across = RangeSample(date:leap.addingTimeInterval(-900),low:1,high:2)
        let prior = day(2024,2,28)
        precondition(period.recordedDays(series:[:],archive:["co2":[hour]]) == [prior])
        precondition(period.recordedDays(series:["temp":series],archive:["humidity":[across]]) == [prior,leap,window.end])
        calendar.timeZone = TimeZone(identifier:"America/Los_Angeles")!
        period.calendar = calendar
        period.day = day(2024,3,10)
        precondition(period.bounds(now:now).duration == 23*3600)
        period.day = day(2024,11,3)
        precondition(period.bounds(now:now).duration == 25*3600)
        print("Month layout, day navigation, midnight exclusion, data markers and DST OK")
    }
}
