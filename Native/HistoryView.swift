import SwiftUI
private typealias ViewState<Value> = SwiftUI.State<Value>

private struct HistorySlice {
    let index: Int
    let trend: Trend

    init(room: Room,index: Int,start: Date,end: Date,wholeDay: Bool) {
        self.index = index
        let key = metrics[index].0
        let points = (room.archivedSeries[key] ?? []) + (room.data.series[key] ?? [])
        trend = Trend(points:points,bands:room.archive[key] ?? [],start:start,end:end,wholeDay:wholeDay)
    }

    func number(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format:index == 1 ? "%.1f" : "%.0f",value)
    }

    func rangeText(_ band: RangeSample) -> String {
        let separator = band.low < 0 ? " 至 " : "–"
        return (number(band.low) + separator + number(band.high))
            .replacingOccurrences(of:"-",with:"−")
    }

    func readout(_ fraction: Double) -> String {
        guard let sample = trend.sample(at:fraction) else { return "—" }
        if let b = sample.range { return rangeText(b) }
        return number(sample.value)
    }
}

private struct Plot: View {
    let slice: HistorySlice
    let ink: Color
    @Binding var cursor: CGFloat?
    private var trend: Trend { slice.trend }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - 44,1)
            let h = geo.size.height - 36
            Canvas { ctx,size in
                guard let low = trend.low,let high = trend.high else { return }
                let tick: Double = slice.index == 1 ? 0.1 : 1
                let step = max(1,ceil((high-low)/(4*tick))) * tick
                let bottom = low - floor((4*step-high+low)/(2*tick))*tick
                func x(_ date: Date) -> CGFloat { 36 + w * date.timeIntervalSince(trend.start)/trend.span }
                func y(_ v: Double) -> CGFloat { 9 + h * (1-(v-bottom)/(4*step)) }
                func position(_ sample: Point) -> CGPoint {
                    CGPoint(x:x(sample.date),y:y(sample.value))
                }
                for i in 0...4 {
                    let value = bottom + Double(i)*step
                    let label = Text(slice.number(value)).font(.system(size:10,design:.rounded)).foregroundColor(.secondary)
                    ctx.draw(label,at:CGPoint(x:29,y:y(value)),anchor:.trailing)
                    var grid = Path()
                    grid.move(to:CGPoint(x:36,y:y(value)))
                    grid.addLine(to:CGPoint(x:36+w,y:y(value)))
                    ctx.stroke(grid,with:.color(.secondary.opacity(0.2)),style:StrokeStyle(lineWidth:0.7,dash:[3,4]))
                }
                for i in 0...2 where cursor == nil {
                    let date = trend.start.addingTimeInterval(Double(i)*trend.span/2)
                    let label = trend.wholeDay && i == 2 ? "24:00" :
                        (trend.span > 86400 && !trend.wholeDay ? String(clock(date).split(separator:" ")[0]) : clock(date,day:false))
                    ctx.draw(Text(label).font(.system(size:10,design:.rounded)).foregroundColor(.secondary),at:CGPoint(x:x(date),y:size.height-7),anchor:i==0 ? .leading : i==1 ? .center : .trailing)
                }

                // 各段独立填充，曲线控制点限制在相邻值之间，避免穿过缺失时段或制造新极值。
                let selected = cursor.flatMap { trend.sample(at:$0) }
                var marker: CGPoint?
                for segment in trend.segments {
                    let dots = segment.map(position)
                    guard let first = dots.first, let last = dots.last else { continue }
                    let target = cursor.map { 36+w*$0 } ?? last.x
                    if cursor == nil { marker = last }
                    if let selected, selected.date >= segment[0].date, selected.date <= segment[segment.count-1].date {
                        marker = CGPoint(x:min(last.x,max(first.x,target)),y:y(selected.value))
                    }
                    if dots.count == 1 {
                        ctx.fill(Path(ellipseIn:CGRect(x:first.x-2,y:first.y-2,width:4,height:4)),with:.color(ink))
                        continue
                    }
                    var line = Path()
                    line.move(to:first)
                    func slope(_ i: Int) -> CGFloat {
                        let a = dots[i], b = dots[i+1]
                        return (b.y-a.y)/max(0.001,b.x-a.x)
                    }
                    func tangent(_ i: Int) -> CGFloat {
                        if i == 0 { return slope(0) }
                        if i == dots.count-1 { return slope(i-1) }
                        let a = slope(i-1), b = slope(i)
                        return a*b > 0 ? 2*a*b/(a+b) : 0
                    }
                    for i in 1..<dots.count {
                        let a = dots[i-1], b = dots[i]
                        let dx = (b.x-a.x)/3
                        let c = CGPoint(x:a.x+dx,y:a.y+dx*tangent(i-1))
                        let d = CGPoint(x:b.x-dx,y:b.y-dx*tangent(i))
                        line.addCurve(to:b,control1:c,control2:d)
                        if selected != nil, target >= a.x, target <= b.x, b.x > a.x {
                            let t = (target-a.x)/(b.x-a.x), u = 1-t
                            let v = u*u*u*a.y + 3*u*u*t*c.y + 3*u*t*t*d.y + t*t*t*b.y
                            marker = CGPoint(x:target,y:v)
                        }
                    }
                    var fill = line
                    fill.addLine(to:CGPoint(x:last.x,y:9+h))
                    fill.addLine(to:CGPoint(x:first.x,y:9+h))
                    fill.closeSubpath()
                    ctx.fill(fill,with:.linearGradient(Gradient(colors:[ink.opacity(0.24),ink.opacity(0.015)]),
                        startPoint:CGPoint(x:0,y:9),endPoint:CGPoint(x:0,y:h+9)))
                    ctx.stroke(line,with:.color(ink),style:StrokeStyle(lineWidth:2.1,lineCap:.round,lineJoin:.round))
                }
                if let cursor {
                    ctx.fill(Path(CGRect(x:36+w*cursor,y:5,width:1,height:h+8)),with:.color(ink.opacity(0.52)))
                }
                if let point = marker {
                    for (radius,color) in [(8.0,ink.opacity(0.16)),(4.8,Color(nsColor:.controlBackgroundColor)),(3.3,ink)] {
                        ctx.fill(Path(ellipseIn:CGRect(x:point.x-radius,y:point.y-radius,width:2*radius,height:2*radius)),with:.color(color))
                    }
                }
            }
            .overlay {
                if trend.samples.isEmpty { Text("此时段暂无记录").font(.callout).foregroundStyle(.secondary) }
            }
            .overlay(alignment:.bottom) {
                if let cursor, let label = trend.timeLabel(at:cursor) {
                    Text(label)
                        .font(.caption.weight(.medium)).foregroundStyle(ink)
                        .padding(.horizontal,8).padding(.vertical,3)
                        .background(ink.opacity(0.09),in:Capsule())
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(location) = phase { cursor = min(1,max(0,(location.x-36)/w)) }
                else { cursor = nil }
            }
        }
    }
}

private struct CO2RecordingInfo: View {
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("CO₂ 记录条件").font(.headline)
            HStack {
                Image(systemName:"thermometer.medium").foregroundStyle(.orange).frame(width:16)
                Text("温度")
                Spacer()
                Text("10–40 °C").fontWeight(.medium)
            }
            HStack {
                Image(systemName:"drop.fill").foregroundStyle(.blue).frame(width:16)
                Text("相对湿度")
                Spacer()
                Text("20%–80%").fontWeight(.medium)
            }
            Divider()
            Text("任一项超出范围时，设备仍可能显示实时读数，但不会保存 CO₂ 历史记录。")
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .font(.body)
        .lineLimit(nil)
        .minimumScaleFactor(1)
        .frame(width:250,alignment:.leading)
        .fixedSize(horizontal:false,vertical:true)
        .padding(16)
    }
}

private struct MetricCard: View {
    let slice: HistorySlice
    @Binding var cursor: CGFloat?
    @ViewState private var info = false
    @Environment(\.colorScheme) private var theme

    var body: some View {
        let metric = metrics[slice.index]
        let trend = slice.trend
        let ink = theme == .dark ? metric.4 : [Color(red:0.01,green:0.52,blue:0.42),Color(red:0.9,green:0.42,blue:0.09),Color(red:0.1,green:0.48,blue:0.89)][slice.index]
        let shape = RoundedRectangle(cornerRadius:18,style:.continuous)
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:5) {
                Image(systemName:metric.3).foregroundStyle(ink).frame(width:27,height:27).background(ink.opacity(0.11),in:Circle())
                Text(metric.1).font(.headline)
                if slice.index == 0 {
                    Button { info.toggle() } label: { Image(systemName:"info.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("CO₂ 记录条件")
                        .popover(isPresented:$info) { CO2RecordingInfo() }
                }
                Spacer(minLength:2)
                if let cursor {
                    Text(slice.readout(cursor)).font(.system(size:16,weight:.semibold,design:.rounded)).foregroundStyle(ink)
                }
                Text(metric.2).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.72)
            Plot(slice:slice,ink:ink,cursor:$cursor).frame(height:180)
            HStack(spacing:0) {
                stat("最低",slice.number(trend.low))
                Divider().frame(height:23)
                stat("最高",slice.number(trend.high))
                Divider().frame(height:23)
                stat("平均",trend.average.map { (trend.estimated ? "≈" : "") + String(format:"%.1f",$0) } ?? "—")
                    .help("各时间段等权平均。缺少具体读数时使用小时最低和最高值的中间值，≈ 表示含估算。")
            }.padding(.vertical,9).background(ink.opacity(0.055),in:RoundedRectangle(cornerRadius:11))
        }.padding(15)
            .background(Color(nsColor:.controlBackgroundColor),in:shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.055)))
            .shadow(color:.black.opacity(0.035),radius:5,y:2)
    }

    private func stat(_ name:String,_ value:String) -> some View {
        VStack(spacing:3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:16,weight:.semibold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth:.infinity)
    }
}

private struct TrendCards: View {
    let slices: [HistorySlice]
    @ViewState private var cursor: CGFloat?
    var body: some View {
        HStack(spacing:14) {
            ForEach(displayOrder,id:\.self) { i in MetricCard(slice:slices[i],cursor:$cursor) }
        }
    }
}

struct Panel: View {
    @ObservedObject var room:Room
    @Environment(\.colorScheme) private var theme
    @ObservedObject private var updates = Updates.shared
    @ViewState private var period = HistoryPeriod()
    @ViewState private var calendarOpen = false
    @ViewState private var dateHovered = false
    @ViewState private var details = false
    var body: some View {
        TimelineView(.periodic(from:.now,by:60)) { context in
            let signal: (text:String, color:Color) = updates.recovering
                ? ("正在恢复后台采集…", .orange)
                : room.data.signal(at:context.date)
            let bounds = period.bounds(now:context.date)
            let slices = (0..<3).map {
                HistorySlice(room:room,index:$0,start:bounds.start,end:bounds.end,wholeDay:period.day != nil)
            }
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Label("室内环境",systemImage:"leaf.fill").font(.title2.bold())
                    Circle().fill(signal.color).frame(width:7,height:7)
                    Text(signal.text).font(.caption).foregroundStyle(.secondary)
                    if !room.data.battery.isEmpty { Text("电量 "+room.data.battery).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if updates.available {
                        Button { updates.check() } label: {
                            Image(systemName:"arrow.down.circle")
                                .frame(width:39,height:24)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("有新版本，点击查看").accessibilityLabel("查看更新")
                    }
                    if !room.serviceError.isEmpty {
                        Text(room.serviceError).font(.caption).foregroundStyle(.orange)
                    } else if !room.archiveWarning.isEmpty {
                        Text(room.archiveWarning).font(.caption).foregroundStyle(.orange)
                    } else if !room.message.isEmpty {
                        HStack(spacing:5) {
                            if room.syncing { ProgressView().controlSize(.small) }
                            Text(room.message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    CollectionSwitch(room:room)
                }
                HStack(spacing:0) {
                    ForEach(displayOrder,id:\.self) { i in
                        let m = metrics[i]
                        let point = room.data.values[m.0]
                        let stale = room.data.isStale(m.0, at:context.date)
                        VStack(alignment:.leading,spacing:5) {
                            Label(m.1,systemImage:m.3).foregroundStyle(m.4)
                            HStack(alignment:.lastTextBaseline) {
                                Text(room.data.display(m.0)).font(.system(size:i == 0 ? 28 : 37,weight:.medium,design:.rounded))
                                Text(m.2).foregroundStyle(.white.opacity(0.75))
                            }.foregroundStyle(stale ? Color(white:0.76) : .white)
                            Text(point.map { stale ? "上次读数 " + clock($0.date,day:!Calendar.current.isDateInToday($0.date)) : updateLabel($0.date) } ?? "等待读数").font(.caption).foregroundStyle(.white.opacity(0.72))
                        }.padding(.leading,24).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.padding(.vertical,17).foregroundStyle(.white).background(backdrop,in:RoundedRectangle(cornerRadius:18))
                historyControls(now:context.date)
                if details {
                    Records(slices:slices).frame(height:316)
                } else {
                    TrendCards(slices:slices)
                }
            }.padding(22).monospacedDigit()
        }.frame(minWidth:860,idealWidth:940,maxWidth:1400)
        .onChange(of:room.data.archivedBefore, initial:true) {
            room.loadReadings(day:period.day)
            if calendarOpen { room.loadRecordedDays() }
        }
        .onChange(of:period.day) { room.loadReadings(day:period.day) }
        .onChange(of:updates.recovering) {
            if !updates.recovering { room.refreshService() }
        }
    }
    private func historyControls(now: Date) -> some View {
        HStack(spacing:10) {
            Text("历史趋势").font(.headline)
            HStack(spacing:2) {
                dayArrow(-1,now:now)
                Button { room.loadRecordedDays(); calendarOpen.toggle() } label: {
                    Text(period.navigationTitle(now:now))
                        .font(.callout.weight(.medium))
                        .padding(.horizontal,8).frame(height:24)
                        .background(Color.primary.opacity(dateHovered || calendarOpen ? 0.07 : 0),
                                    in:RoundedRectangle(cornerRadius:6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("选择日期").accessibilityHint("打开日历")
                .onHover { dateHovered = $0 }
                .popover(isPresented:$calendarOpen,arrowEdge:.bottom) {
                    HistoryCalendar(period:period,now:now,
                        recorded:period.recordedDays(series:room.data.series,archive:room.archive).union(room.archivedDays)) { day in
                        period.day = day
                        calendarOpen = false
                    }
                }
                dayArrow(1,now:now)
            }
            if period.day != nil {
                Button("最新") { period.day = nil }
                    .buttonStyle(.bordered)
                    .tint(Color(red:0.04,green:0.64,blue:0.53))
                    .foregroundStyle(theme == .dark ? Color.mint : Color(red:0.01,green:0.37,blue:0.31))
                    .help("返回最新时段")
            }
            Spacer()
            if period.day == nil {
                Picker("时间范围",selection:$period.hours) {
                    ForEach([1,6,24,168],id:\.self) { n in Text(n==168 ? "7 天" : "\(n) 小时").tag(n) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:248)
            }
            Button(details ? "图表" : "明细") { details.toggle() }
        }
    }

    private func dayArrow(_ step: Int, now: Date) -> some View {
        let next = period.adjacent(step,now:now)
        let title = step < 0 ? "前一天" : "后一天"
        return Button { if let next { period.day = next } } label: {
            Image(systemName:step < 0 ? "chevron.left" : "chevron.right")
                .frame(width:24,height:24).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(next == nil).help(title).accessibilityLabel(title)
    }

}

private struct Records: View {
    let slices: [HistorySlice]
    private struct Row: Identifiable {
        let date: Date
        let measured: Bool
        var id: String { String(date.timeIntervalSince1970) + (measured ? "p" : "b") }
        var values = ["—","—","—"]
    }
    private var rows: [Row] {
        var samples = [Date:Row](), ranges = [Date:Row]()
        for s in slices {
            for b in s.trend.bands {
                ranges[b.date,default:Row(date:b.date,measured:false)].values[s.index] = s.rangeText(b)
            }
            for p in s.trend.points {
                let minute = Date(timeIntervalSince1970:floor(p.date.timeIntervalSince1970/60)*60)
                samples[minute,default:Row(date:minute,measured:true)].values[s.index] = s.number(p.value)
            }
        }
        return (Array(samples.values)+Array(ranges.values)).sorted { $0.date == $1.date ? $0.measured && !$1.measured : $0.date > $1.date }
    }
    var body: some View {
        Table(rows) {
            TableColumn("时间") { row in
                Text(row.measured ? clock(row.date) : clock(row.date)+" – "+clock(row.date.addingTimeInterval(3600),day:false))
            }.width(min:145,ideal:170)
            TableColumn("温度 · °C") { row in Text(row.values[1]) }
            TableColumn("相对湿度 · %") { row in Text(row.values[2]) }
            TableColumn("二氧化碳 · ppm") { row in Text(row.values[0]) }
        }.clipShape(RoundedRectangle(cornerRadius:12))
    }
}
