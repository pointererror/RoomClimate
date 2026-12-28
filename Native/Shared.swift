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
let widgetURL = folder.appendingPathComponent("widget.json")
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
    var archivedBefore: Date?
    /// 仅保存设备全量读取已确认的断层两端，键为序号，值为对应的秒级时间戳。
    var verifiedHistoryGaps: [Int:Int]?
    var listeningSince: Date?
    var status = "请打开室内环境"
    static func read(from url: URL = snapshotURL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    /// 首次升级尚未生成轻量快照、写入失败或旧版本重新接管时，回读较新的主快照。
    static func readWidget(compact: URL = widgetURL, full: URL = snapshotURL) -> Self {
        let compactTime = try? compact.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let fullTime = try? full.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let compactFirst = (compactTime ?? .distantPast) >= (fullTime ?? .distantPast)
        for url in compactFirst ? [compact, full] : [full, compact] {
            if let snapshot = try? read(from: url) {
                return url == compact ? snapshot : snapshot.widgetSnapshot(at: Date())
            }
        }
        return Self()
    }

    /// 每 15 分钟按原始顺序保留高低点，末尾再保留最新读数，避免曲线停在之前的峰值。
    func widgetSnapshot(at now: Date) -> Self {
        let start = now.addingTimeInterval(-86400)
        var result = self
        result.archivedBefore = nil
        result.verifiedHistoryGaps = nil
        result.ranges = ranges?.mapValues { $0.filter { $0.visibleInterval(from: start, to: now) != nil } }
        result.series = series.mapValues { points in
            var trace = [Point]()
            var low: Point?, high: Point?, last: Point?
            func appendExtremes() {
                guard let low, let high else { return }
                if low.date == high.date { trace.append(low) }
                else { trace += low.date < high.date ? [low, high] : [high, low] }
            }
            var slot = -1
            for p in points where p.date >= start && p.date <= now {
                last = p
                let next = min(95, Int(p.date.timeIntervalSince(start) / 900))
                if slot != next {
                    appendExtremes()
                    slot = next
                    low = p
                    high = p
                } else {
                    if p.value < (low?.value ?? p.value) { low = p }
                    if p.value >= (high?.value ?? p.value) { high = p }
                }
            }
            appendExtremes()
            if let last, trace.last?.date != last.date { trace.append(last) }
            return trace
        }
        return result
    }

    func display(_ key: String) -> String { values[key]?.string(key) ?? "—" }
    var latest: Date? { metrics.compactMap { values[$0.0]?.date }.max() }

    func isStale(_ key: String, at now: Date) -> Bool {
        guard let point = values[key] else { return false }
        if status != "监听中" { return true }
        if let latest, now.timeIntervalSince(latest) >= 1800 { return true }
        return now.timeIntervalSince(point.date) >= (key == "co2" ? 3600 : 1800)
    }

    // 仅使用解密后的有效读数判断设备信号。蓝牙关闭、未授权和手动停采优先。
    // 电量广播独立更新，不延长环境读数的有效期。
    func signal(at now:Date) -> (text:String, color:Color) {
        guard status == "监听中" else { return (status,.gray) }
        guard let date = latest ?? listeningSince else { return ("等待读数",.gray) }
        let age = now.timeIntervalSince(date)
        if age >= 1800 { return ("暂未收到信号",.gray) }
        if age >= 600 { return ("数据延迟",.orange) }
        return latest == nil ? ("等待读数",.gray) : ("正常",.green)
    }

    // 即使没有后续广播也预先安排状态切换和读数过期时间。
    func timelineDates(from now:Date) -> [Date] {
        var dates = Set<Date>()
        if status == "监听中", let date = latest ?? listeningSince {
            dates.insert(date.addingTimeInterval(600))
            dates.insert(date.addingTimeInterval(1800))
        }
        for m in metrics {
            if let p = values[m.0] { dates.insert(p.date.addingTimeInterval(m.0 == "co2" ? 3600 : 1800)) }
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
    var end: Date { date.addingTimeInterval(3600) }

    /// 小时范围只要与窗口有重叠就显示，正好贴边时不占用图表宽度。
    func visibleInterval(from start: Date, to limit: Date) -> DateInterval? {
        let left = max(date, start), right = min(end, limit)
        return left < right ? DateInterval(start: left, end: right) : nil
    }
}
struct Trace: View {
    let ranges: [RangeSample]
    let points: [Point]
    let color: Color
    let end: Date
    var body: some View {
        Canvas { ctx, size in
            let start = end.addingTimeInterval(-86400)
            let list = points.filter { $0.date >= start && $0.date <= end }
            let bands = ranges.compactMap { band in
                band.visibleInterval(from: start, to: end).map { (sample: band, interval: $0) }
            }
            let ys = list.map(\.value) + bands.flatMap { [$0.sample.low, $0.sample.high] }
            guard let low = ys.min(), let high = ys.max() else { return }
            func y(_ v:Double) -> CGFloat {
                2 + (size.height-4) * (high == low ? 0.5 : (high-v)/(high-low))
            }
            for (band, interval) in bands {
                let x = size.width * interval.start.timeIntervalSince(start) / 86400
                let rect = CGRect(x:x,y:y(band.high),width:size.width * interval.duration / 86400,height:max(1,y(band.low)-y(band.high)))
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
        let stale = data.isStale("co2", at:now)
        let showTimes = data.isStale("temp", at:now) || data.isStale("humidity", at:now)
        let allStale = data.latest != nil && metrics.allSatisfy { data.values[$0.0] == nil || data.isStale($0.0, at:now) }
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
            HStack(alignment:.top,spacing:small ? 6 : 16) {
                ForEach(1..<3) { i in
                    let m = metrics[i]
                    let old = data.isStale(m.0, at: now)
                    VStack(alignment:.leading,spacing:small ? 2 : 3) {
                        HStack(spacing:3) {
                            Image(systemName:m.3)
                            Text(m.1)
                        }.font(.caption2).foregroundStyle(m.4)
                        HStack(alignment:.lastTextBaseline,spacing:2) {
                            Text(data.display(m.0)).font(.system(size:small ? 24 : 29,weight:.semibold,design:.rounded))
                            Text(m.2).font(.caption.bold()).foregroundStyle(m.4)
                        }
                        .foregroundStyle(old ? Color(white:0.76) : .white)
                        if showTimes {
                            Text(data.values[m.0].map { clock($0.date,day:!Calendar.current.isDate($0.date,inSameDayAs:now)) } ?? "—")
                                .font(.system(size:small ? 9 : 10)).foregroundStyle(.white.opacity(0.76))
                        }
                        if !small {
                            Trace(ranges:data.ranges?[m.0] ?? [],points:data.series[m.0] ?? [],color:m.4,end:now).frame(height:16)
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
                Text(data.display("co2")).bold()
                Text("ppm")
                if stale,let point = data.values["co2"] {
                    Text("· " + clock(point.date,day:!Calendar.current.isDate(point.date,inSameDayAs:now)))
                        .font(.system(size:small ? 9 : 11)).layoutPriority(1)
                }
                Spacer(minLength:0)
                if !small {
                    Trace(ranges:data.ranges?["co2"] ?? [],points:data.series["co2"] ?? [],color:metrics[0].4,end:now)
                        .frame(width:100,height:12)
                }
            }.font(.caption).foregroundStyle(stale ? Color(white:0.76) : .white)
            Spacer(minLength:1)
            HStack(spacing:4) {
                if showTimes && allStale {
                    Text("上次读数")
                } else if let date = data.latest {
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
