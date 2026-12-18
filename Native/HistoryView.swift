import SwiftUI
private typealias ViewState<Value> = SwiftUI.State<Value>

private struct HistorySlice {
    let index: Int
    let start: Date
    let end: Date
    let points: [Point]
    let bands: [RangeSample]
    let low: Double?
    let high: Double?
    var span: Double { end.timeIntervalSince(start) }
    var key: String { metrics[index].0 }
    var unit: String { metrics[index].2 }

    init(room: Room,index: Int,start: Date,end: Date) {
        self.index = index
        self.start = start
        self.end = end
        let key = metrics[index].0
        points = (room.data.series[key] ?? []).filter { $0.date >= start && $0.date <= end }
        // 小时极值覆盖整个小时，鼠标落在区间内时显示对应的原始记录。
        bands = (room.archive[key] ?? []).filter { $0.date < end && $0.date.addingTimeInterval(3600) > start }
        let values = points.map(\.value) + bands.flatMap { [$0.low,$0.high] }
        low = values.min()
        high = values.max()
    }

    func number(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format:index == 1 ? "%.1f" : "%.0f",value)
    }

    func readout(_ date: Date,tolerance:Double) -> (Date,String,String) {
        let nearby = points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        if let p = nearby, abs(p.date.timeIntervalSince(date)) <= tolerance {
            return (p.date,clock(p.date)+"  ·  实测",number(p.value)+" "+unit)
        }
        if let b = bands.last(where: { $0.date <= date && date.timeIntervalSince($0.date) < 3600 }) {
            return (date,clock(b.date)+"  ·  小时范围",number(b.low)+" – "+number(b.high)+" "+unit)
        }
        return (date,clock(date),"暂无记录")
    }
}

private struct Plot: View {
    let slice: HistorySlice
    let ink: Color
    @ViewState private var cursor: CGFloat?
    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - 42,1)
            let h = geo.size.height - 32
            let hit = cursor.map { slice.readout(slice.start.addingTimeInterval($0 * slice.span),tolerance:min(600,slice.span*6/w)) }
            Canvas { ctx,size in
                guard let low = slice.low,let high = slice.high else { return }
                let tick:Double = slice.index == 1 ? 0.1 : 1
                let step = max(1,ceil((high-low)/(4*tick))) * tick
                let bottom = low - floor((4*step-high+low)/(2*tick))*tick
                func x(_ date:Date) -> CGFloat { 36 + w * date.timeIntervalSince(slice.start)/slice.span }
                func y(_ v:Double) -> CGFloat { 8 + h * (1-(v-bottom)/(4*step)) }
                for i in 0...4 {
                    let value = bottom + Double(i)*step
                    let label = Text(slice.number(value)).font(.system(size:10)).foregroundColor(.secondary)
                    ctx.draw(label,at:CGPoint(x:30,y:y(value)),anchor:.trailing)
                    ctx.fill(Path(CGRect(x:36,y:y(value),width:w,height:0.6)),with:.color(.secondary.opacity(0.24)))
                }
                for i in 0...2 {
                    let date = slice.start.addingTimeInterval(Double(i)*slice.span/2)
                    let label = slice.span > 86400 ? String(clock(date).split(separator:" ")[0]) : clock(date,day:false)
                    ctx.draw(Text(label).font(.system(size:10)).foregroundColor(.secondary),at:CGPoint(x:x(date),y:size.height-7),anchor:i==0 ? .leading : i==1 ? .center : .trailing)
                }
                for b in slice.bands {
                    let left = max(36,x(b.date)), right = min(36+w,x(b.date.addingTimeInterval(3600)))
                    let rect = CGRect(x:left,y:y(b.high)-1,width:max(0,right-left),height:y(b.low)-y(b.high)+2)
                    ctx.fill(Path(rect),with:.color(ink.opacity(0.28)))
                }
                var line = Path()
                var prior = Date.distantPast
                for p in slice.points {
                    let spot = CGPoint(x:x(p.date),y:y(p.value))
                    if p.date.timeIntervalSince(prior) > 3600 { line.move(to:spot) } else { line.addLine(to:spot) }
                    prior = p.date
                    let r:CGFloat = slice.points.count > 120 ? 1 : 2.5
                    ctx.fill(Path(ellipseIn:CGRect(x:spot.x-r,y:spot.y-r,width:2*r,height:2*r)),with:.color(ink))
                }
                ctx.stroke(line,with:.color(ink),lineWidth:1.6)
                if let hit {
                    ctx.fill(Path(CGRect(x:x(hit.0),y:6,width:1,height:h+5)),with:.color(ink))
                }
            }
            .overlay {
                if slice.low == nil { Text("此时段暂无记录").foregroundStyle(.secondary) }
                else if let hit,let cursor {
                    VStack(alignment:.leading,spacing:3) {
                        Text(hit.1).font(.caption)
                        Text(hit.2).font(.headline)
                    }.foregroundStyle(.white).padding(9).background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:9))
                        .position(x:min(geo.size.width-79,max(79,36+w*cursor)),y:15)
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

private struct MetricCard: View {
    let slice: HistorySlice
    @ViewState private var info = false
    @Environment(\.colorScheme) private var theme
    var body: some View {
        let metric = metrics[slice.index]
        let ink = theme == .dark ? metric.4 : [Color(red:0.01,green:0.48,blue:0.4),Color(red:0.78,green:0.36,blue:0.05),Color(red:0.11,green:0.46,blue:0.76)][slice.index]
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:6) {
                Image(systemName:metric.3).foregroundStyle(ink)
                Text(metric.1).font(.headline)
                if slice.index == 0 {
                    Button { info.toggle() } label: { Image(systemName:"info.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .popover(isPresented:$info) {
                            Text("温度超出 10–40°C 或相对湿度超出 20%–80% 时，设备上的 CO₂ 标识会闪烁。此时仍可能有实测读数，但设备不保存该时段的 CO₂ 记录。").frame(width:240).fixedSize(horizontal:false,vertical:true).padding()
                        }
                }
                Spacer()
                Text(metric.2).font(.caption).foregroundStyle(.secondary)
            }
            Plot(slice:slice,ink:ink).frame(height:154)
            Divider()
            HStack {
                let avg = slice.points.isEmpty ? "—" : String(format:"%.1f",slice.points.map(\.value).reduce(0,+)/Double(slice.points.count))
                stat("最低",slice.number(slice.low))
                Divider().frame(height:25)
                stat("最高",slice.number(slice.high))
                Divider().frame(height:25)
                stat("实测平均",avg)
            }
        }.padding(16).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:17))
    }
    private func stat(_ name:String,_ value:String) -> some View {
        VStack(spacing:3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:16,weight:.semibold,design:.rounded))
        }.frame(maxWidth:.infinity)
    }
}

struct Panel: View {
    @ObservedObject var room:Room
    @ObservedObject private var updates = Updates.shared
    @ViewState private var hours = 24
    @ViewState private var offset = 0
    @ViewState private var details = false
    var body: some View {
        TimelineView(.periodic(from:.now,by:60)) { context in
            let signal: (text:String, color:Color) = updates.recovering
                ? ("正在恢复后台采集…", .orange)
                : room.data.signal(at:context.date)
            let span = Double(hours)*3600
            let end = context.date.addingTimeInterval(-Double(offset)*span)
            let start = end.addingTimeInterval(-span)
            let slices = (0..<3).map { HistorySlice(room:room,index:$0,start:start,end:end) }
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
                    CollectionSwitch(room:room)
                    Button(room.syncing ? "取消同步" : "同步记录") {
                        room.dispatch(room.syncing ? .cancel : .sync)
                    }.buttonStyle(.borderedProminent).disabled(!room.ready || room.busy || (!room.syncing && room.data.status != "监听中"))
                }
                HStack(spacing:0) {
                    ForEach(displayOrder,id:\.self) { i in
                        let m = metrics[i]
                        let point = room.data.values[m.0]
                        let stale = i == 0 && room.data.staleCO2(at:context.date)
                        VStack(alignment:.leading,spacing:5) {
                            Label(m.1,systemImage:m.3).foregroundStyle(m.4)
                            HStack(alignment:.lastTextBaseline) {
                                Text(room.data.display(m.0,at:context.date)).font(.system(size:i == 0 ? 28 : 37,weight:.medium,design:.rounded))
                                Text(m.2).foregroundStyle(.white.opacity(0.75))
                            }.foregroundStyle(stale ? Color(white:0.76) : .white)
                            Text(point.map { stale ? "上次读数 " + clock($0.date,day:!Calendar.current.isDateInToday($0.date)) : updateLabel($0.date) } ?? "等待读数").font(.caption).foregroundStyle(.white.opacity(0.72))
                        }.padding(.leading,24).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.padding(.vertical,17).foregroundStyle(.white).background(backdrop,in:RoundedRectangle(cornerRadius:18))
                HStack {
                    Text("历史趋势").font(.headline)
                    Button { offset += 1 } label: { Image(systemName:"chevron.left") }.help("上一时段")
                    Text(clock(start)+" – "+clock(end)).font(.caption).foregroundStyle(.secondary)
                    Button { offset -= 1 } label: { Image(systemName:"chevron.right") }.disabled(offset == 0).help("下一时段")
                    if offset > 0 { Button("最新") { offset = 0 } }
                    Spacer()
                    Picker("",selection:$hours) {
                        ForEach([1,6,24,168],id:\.self) { n in Text(n==168 ? "7 天" : "\(n) 小时").tag(n) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:248).onChange(of:hours) { offset = 0 }
                    Button(details ? "图表" : "明细") { details.toggle() }
                }
                if details {
                    Records(slices:slices).frame(height:282)
                } else {
                    HStack(spacing:12) {
                        ForEach(displayOrder,id:\.self) { i in MetricCard(slice:slices[i]) }
                    }
                }
                HStack {
                    if !room.serviceError.isEmpty { Text(room.serviceError).foregroundStyle(.orange) }
                    else if !room.message.isEmpty { Text(room.message) }
                    else if details { Text("设备按小时记录最低值和最高值。空白表示该项没有读数。") }
                    else {
                        Image(systemName:"point.topleft.down.to.point.bottomright.curvepath.fill")
                        Text("实测值").padding(.trailing,10)
                        Image(systemName:"rectangle.fill").opacity(0.5)
                        Text("设备每小时范围")
                        Spacer()
                        Text("移到图上查看数值，或点「明细」逐条查看")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(22).monospacedDigit()
        }.frame(minWidth:860,idealWidth:940,maxWidth:1400)
        .onChange(of:updates.recovering) {
            if !updates.recovering { room.refreshService() }
        }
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
            for b in s.bands {
                ranges[b.date,default:Row(date:b.date,measured:false)].values[s.index] = s.number(b.low)+" – "+s.number(b.high)
            }
            for p in s.points {
                let minute = Date(timeIntervalSince1970:floor(p.date.timeIntervalSince1970/60)*60)
                samples[minute,default:Row(date:minute,measured:true)].values[s.index] = s.number(p.value)
            }
        }
        return (Array(samples.values)+Array(ranges.values)).sorted { $0.date == $1.date ? $0.measured && !$1.measured : $0.date > $1.date }
    }
    var body: some View {
        Table(rows) {
            TableColumn("时间") { row in Text(clock(row.date)) }
            TableColumn("来源") { row in Text(row.measured ? "实测" : "小时最低 – 最高").foregroundStyle(.secondary) }
            TableColumn("温度 · °C") { row in Text(row.values[1]) }
            TableColumn("相对湿度 · %") { row in Text(row.values[2]) }
            TableColumn("二氧化碳 · ppm") { row in Text(row.values[0]) }
        }.clipShape(RoundedRectangle(cornerRadius:12))
    }
}
