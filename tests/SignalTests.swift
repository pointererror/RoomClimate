import Foundation

@main
struct SignalTests {
    static func main() {
        var s = Snapshot()
        let start = Date()
        func after(_ seconds:TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        s.status = "监听中"
        s.listeningSince = start
        precondition(s.signal(at:start).text == "等待读数")
        precondition(s.display("co2") == "—" && !s.isStale("co2", at:start))
        s.values["battery"] = Point(date:after(1),value:99)
        precondition(s.signal(at:after(1)).text == "等待读数" && s.latest == nil)
        precondition(s.timelineDates(from:start).contains(after(600)))
        s.values["co2"] = Point(date:start,value:913)
        s.values["temp"] = Point(date:start,value:25.6)
        for (age,label) in [(599,"正常"),(600,"数据延迟"),(1799,"数据延迟"),(1800,"暂未收到信号")] {
            precondition(s.signal(at:after(Double(age))).text == label)
        }
        s.values["battery"] = Point(date:after(1801),value:95)
        precondition(s.signal(at:after(1801)).text == "暂未收到信号" && s.latest == start)
        precondition(s.battery == "95%")
        let dates = s.timelineDates(from:start)
        precondition([600,1800,3600].allSatisfy { dates.contains(after($0)) })
        precondition(!s.isStale("temp", at:after(1799)))
        precondition(s.isStale("temp", at:after(1800)) && s.isStale("co2", at:after(1800)))
        s.values["humidity"] = Point(date:after(3500),value:14)
        precondition(!s.isStale("co2", at:after(3599)) && s.isStale("co2", at:after(3600)))
        precondition(s.display("co2") == "913")
        precondition(s.display("temp") == "25.6" && s.isStale("temp", at:after(3600)))
        s.values["humidity"] = Point(date:after(3700),value:14)
        precondition(s.signal(at:after(3701)).text == "正常" && s.isStale("co2", at:after(3701)))
        precondition(s.display("humidity") == "14" && !s.isStale("humidity", at:after(3701)))
        precondition(s.timelineDates(from:after(3701)).contains(after(5500)))
        for status in ["蓝牙已关闭","已停止","请允许蓝牙访问"] {
            s.status = status
            precondition(s.signal(at:after(7200)).text == status)
            precondition(s.isStale("humidity", at:after(3701)) && s.display("humidity") == "14")
        }
        print("Signal thresholds, recovery, status priority, timeline and CO2 retention OK")
    }
}
