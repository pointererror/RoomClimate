import SwiftUI
import WidgetKit
import Darwin

let widgetKind = "RoomClimate"
let displayOrder = [1, 2, 0]
let metrics = [
    ("co2", "二氧化碳", "ppm", "wind", Color(red:0.29,green:0.91,blue:0.75)),
    ("temp", "温度", "°C", "thermometer.medium", Color(red:1,green:0.75,blue:0.49)),
    ("humidity", "湿度", "%", "drop.fill", Color(red:0.49,green:0.83,blue:1))
]
#if UPDATE_TEST
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RoomUpdateTest")
#else
let folder = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
    .appendingPathComponent("Library/Application Support/local.room.climate")
#endif
let snapshotURL = folder.appendingPathComponent("snapshot.json")
func clock(_ date: Date, day: Bool = true) -> String {
    let parts = Calendar.current.dateComponents([.month,.day,.hour,.minute], from:date)
    let prefix = day ? "\(parts.month!)/\(parts.day!) " : ""
    return prefix + String(format:"%02d:%02d",parts.hour!,parts.minute!)
}

func updateLabel(_ date: Date) -> String {
    "更新于 " + clock(date, day: !Calendar.current.isDateInToday(date))
}

struct Point: Codable {
    var date: Date
    var value: Double
    func string(_ key: String) -> String {
        String(format: key == "temp" ? "%.1f" : "%.0f", value)
    }
}
struct Snapshot: Codable {
    var values = [String:Point]()
    var series = [String:[Point]]()
    var ranges: [String:[RangeSample]]?
    var listeningSince: Date?
    var status = "请打开室内环境"
    static func read() -> Self {
        guard let data = try? Data(contentsOf: snapshotURL),
              let saved = try? JSONDecoder().decode(Self.self, from:data) else { return Self() }
        return saved
    }
    func display(_ key:String, at now:Date) -> String {
        guard let p = values[key], key == "co2" || now.timeIntervalSince(p.date) < 3600 else { return "—" }
        return p.string(key)
    }
    var latest: Date? { metrics.compactMap { values[$0.0]?.date }.max() }
    func staleCO2(at now:Date) -> Bool {
        guard let point = values["co2"] else { return false }
        return now.timeIntervalSince(point.date) >= 3600
    }

    // 仅使用解密后的有效读数判断设备信号。蓝牙关闭、未授权和手动停采优先。
    private var lastSignal: Date? { values.values.map(\.date).max() }
    func signal(at now:Date) -> (text:String, color:Color) {
        guard status == "监听中" else { return (status,.gray) }
        guard let date = lastSignal ?? listeningSince else { return ("等待读数",.gray) }
        let age = now.timeIntervalSince(date)
        if age >= 1800 { return ("暂未收到信号",.gray) }
        if age >= 600 { return ("数据延迟",.orange) }
        return lastSignal == nil ? ("等待读数",.gray) : ("正常",.green)
    }

    // 即使没有后续广播也预先安排状态切换和读数过期时间。
    func timelineDates(from now:Date) -> [Date] {
        var dates = Set<Date>()
        if status == "监听中", let date = lastSignal ?? listeningSince {
            dates.insert(date.addingTimeInterval(600))
            dates.insert(date.addingTimeInterval(1800))
        }
        for m in metrics {
            if let p = values[m.0] { dates.insert(p.date.addingTimeInterval(3600)) }
        }
        if let midnight = Calendar.current.dateInterval(of:.day,for:now)?.end { dates.insert(midnight) }
        return [now] + dates.filter { $0 > now }.sorted()
    }
    var battery: String { values["battery"].map { $0.string("battery") + "%" } ?? "" }
}
struct RangeSample: Codable {
    var date: Date
    var low: Double
    var high: Double
}
struct Trace: View {
    let ranges: [RangeSample]
    let points: [Point]
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            let end = Date(), start = end.addingTimeInterval(-86400)
            let list = points.filter { $0.date >= start && $0.date <= end }
            let bands = ranges.filter { $0.date >= start && $0.date <= end }
            let ys = list.map(\.value) + bands.flatMap { [$0.low,$0.high] }
            guard let low = ys.min(), let high = ys.max() else { return }
            func y(_ v:Double) -> CGFloat {
                2 + (size.height-4) * (high == low ? 0.5 : (high-v)/(high-low))
            }
            for band in bands {
                let x = size.width * band.date.timeIntervalSince(start) / 86400
                let rect = CGRect(x:x,y:y(band.high),width:min(size.width-x,size.width/24),height:max(1,y(band.low)-y(band.high)))
                ctx.fill(Path(rect),with:.color(color.opacity(0.45)))
            }
            var path = Path()
            var last = Date.distantPast
            for p in list {
                let x = size.width * p.date.timeIntervalSince(start) / 86400
                let spot = CGPoint(x:x, y:y(p.value))
                if p.date.timeIntervalSince(last) > 5400 { path.move(to:spot) }
                else { path.addLine(to:spot) }
                ctx.fill(Path(ellipseIn:CGRect(x:spot.x-1,y:spot.y-1,width:2,height:2)), with:.color(color))
                last = p.date
            }
            ctx.stroke(path, with:.color(color), style:StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
        }
    }
}
let backdrop = LinearGradient(colors:[Color(red:0.06,green:0.19,blue:0.20),Color(red:0.09,green:0.34,blue:0.31)],startPoint:.topLeading,endPoint:.bottomTrailing)
struct ClimateView: View {
    let data: Snapshot
    let small: Bool
    var now = Date()
    var body: some View {
        let signal = data.signal(at:now)
        let stale = data.staleCO2(at:now)
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:4) {
                Image(systemName:"leaf.fill").foregroundStyle(metrics[0].4)
                Text("室内环境").bold()
                Spacer()
                if !data.battery.isEmpty {
                    Text("电量")
                    Text(data.battery)
                }
            }.font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength:1)
            HStack(spacing:small ? 6 : 16) {
                ForEach(1..<3) { i in
                    let m = metrics[i]
                    VStack(alignment:.leading,spacing:small ? 2 : 3) {
                        HStack(spacing:3) {
                            Image(systemName:m.3)
                            Text(m.1)
                        }.font(.caption2).foregroundStyle(m.4)
                        HStack(alignment:.lastTextBaseline,spacing:2) {
                            Text(data.display(m.0,at:now)).font(.system(size:small ? 24 : 29,weight:.semibold,design:.rounded))
                            Text(m.2).font(.caption.bold()).foregroundStyle(m.4)
                        }
                        if !small {
                            Trace(ranges:data.ranges?[m.0] ?? [],points:data.series[m.0] ?? [],color:m.4).frame(height:16)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            Spacer(minLength:1)
            HStack(spacing:4) {
                if !(small && stale) {
                    Image(systemName:"wind").foregroundStyle(metrics[0].4)
                }
                Text("CO₂")
                Text(data.display("co2",at:now)).bold()
                Text("ppm")
                if stale,let point = data.values["co2"] {
                    Text("· " + clock(point.date,day:!Calendar.current.isDate(point.date,inSameDayAs:now)))
                        .font(.system(size:small ? 9 : 11)).layoutPriority(1)
                }
                Spacer(minLength:0)
                if !small {
                    Trace(ranges:data.ranges?["co2"] ?? [],points:data.series["co2"] ?? [],color:metrics[0].4)
                        .frame(width:100,height:12)
                }
            }.font(.caption).foregroundStyle(stale ? Color(white:0.76) : .white)
            Spacer(minLength:1)
            HStack(spacing:4) {
                if let date = data.latest {
                    let today = Calendar.current.isDate(date,inSameDayAs:now)
                    Text((small && (!today || signal.text != "正常") ? "" : "更新于 ") + clock(date,day:!today))
                        .layoutPriority(1)
                }
                Spacer(minLength:1)
                if !small { Text("过去 24 小时"); Spacer() }
                Circle().fill(signal.color).frame(width:6,height:6)
                Text(signal.text)
            }.font(.caption2).foregroundStyle(.white.opacity(0.76))
        }.lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
    }
}
