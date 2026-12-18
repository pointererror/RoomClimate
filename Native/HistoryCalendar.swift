import SwiftUI
private typealias CalendarState<Value> = SwiftUI.State<Value>

/// 快捷范围随当前时间滚动。指定日期使用本地自然日，跨夏令时也按日历翻页。
struct HistoryPeriod {
    var hours = 24
    var day: Date?
    var calendar = Calendar.current

    func bounds(now: Date) -> DateInterval {
        if let day, let interval = calendar.dateInterval(of:.day,for:day) { return interval }
        return DateInterval(start:now.addingTimeInterval(-Double(hours)*3600),end:now)
    }

    func adjacent(_ step: Int, now: Date) -> Date? {
        let anchor = calendar.startOfDay(for:day ?? now)
        guard let next = calendar.date(byAdding:.day,value:step,to:anchor), next <= now else { return nil }
        return next
    }

    /// 只在打开日历时汇总日期。跨午夜的小时记录标记两天，恰好结束于午夜则只标记前一天。
    func recordedDays(series: [String:[Point]], archive: [String:[RangeSample]]) -> Set<Date> {
        var dates = Set<Date>()
        for points in series.values {
            for point in points { dates.insert(calendar.startOfDay(for:point.date)) }
        }
        for bands in archive.values {
            for band in bands {
                dates.insert(calendar.startOfDay(for:band.date))
                dates.insert(calendar.startOfDay(for:band.date.addingTimeInterval(3599)))
            }
        }
        return dates
    }

    func monthDays(_ month: Date) -> [Date?] {
        guard let start = calendar.dateInterval(of:.month,for:month)?.start,
              let count = calendar.range(of:.day,in:.month,for:month)?.count else { return [] }
        let leading = (calendar.component(.weekday,from:start)+5)%7
        let cells = ((leading+count+6)/7)*7
        return (0..<cells).map { index in
            let offset = index-leading
            return (0..<count).contains(offset) ? calendar.date(byAdding:.day,value:offset,to:start) : nil
        }
    }

    func navigationTitle(now: Date) -> String {
        guard let day else { return "今天 · " + monthDay(now) }
        return label(day, includeYear: !calendar.isDate(day,equalTo:now,toGranularity:.year))
    }

    private func monthDay(_ date: Date) -> String {
        "\(calendar.component(.month,from:date))月\(calendar.component(.day,from:date))日"
    }

    func label(_ date: Date, includeYear: Bool = true) -> String {
        let weekday = ["日","一","二","三","四","五","六"][calendar.component(.weekday,from:date)-1]
        let year = includeYear ? "\(calendar.component(.year,from:date))年" : ""
        return year + monthDay(date) + " 周" + weekday
    }
}

struct HistoryCalendar: View {
    let period: HistoryPeriod
    let now: Date
    let recorded: Set<Date>
    let select: (Date) -> Void
    @CalendarState private var month: Date
    @CalendarState private var hovered: Date?
    @Environment(\.colorScheme) private var scheme
    private var calendar: Calendar { period.calendar }
    private var accent: Color { scheme == .dark ? .mint : Color(red:0.01,green:0.48,blue:0.41) }

    init(period: HistoryPeriod, now: Date, recorded: Set<Date>, select: @escaping (Date) -> Void) {
        self.period = period
        self.now = now
        self.recorded = recorded
        self.select = select
        _month = CalendarState(initialValue:period.calendar.dateInterval(of:.month,for:period.day ?? now)?.start ?? now)
    }

    var body: some View {
        let dates = period.monthDays(month)
        VStack(spacing:10) {
            HStack {
                monthButton(-1)
                Spacer()
                Text("\(String(calendar.component(.year,from:month)))年\(calendar.component(.month,from:month))月").font(.headline)
                Spacer()
                monthButton(1)
            }
            Grid(horizontalSpacing:4,verticalSpacing:3) {
                GridRow {
                    ForEach(["一","二","三","四","五","六","日"],id:\.self) { title in
                        Text(title).font(.caption).foregroundStyle(.secondary).frame(height:19)
                    }
                }
                ForEach(0..<(dates.count/7),id:\.self) { row in
                    GridRow {
                        ForEach(0..<7,id:\.self) { column in
                            if let date = dates[row*7+column] {
                                dayButton(date)
                            } else {
                                Color.clear.frame(width:32,height:34)
                            }
                        }
                    }
                }
            }
            Divider()
            HStack(spacing:6) {
                Circle().fill(accent).frame(width:5,height:5)
                Text("有数据").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("今天") { select(calendar.startOfDay(for:now)) }
                    .buttonStyle(.plain).foregroundStyle(accent).fontWeight(.medium)
            }
        }
        .frame(width:248).padding(16).monospacedDigit()
    }

    private func monthButton(_ step: Int) -> some View {
        let next = calendar.date(byAdding:.month,value:step,to:month)
        let title = step < 0 ? "上个月" : "下个月"
        return Button { if let next { month = next } } label: {
            Image(systemName:step < 0 ? "chevron.left" : "chevron.right")
                .frame(width:28,height:24).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(next == nil || (next ?? now) > now)
            .help(title).accessibilityLabel(title)
    }

    private func dayButton(_ date: Date) -> some View {
        let selected = period.day.map { calendar.isDate($0,inSameDayAs:date) } ?? false
        let today = calendar.isDate(date,inSameDayAs:now)
        let marked = recorded.contains(date) && date <= now
        return Button { select(date) } label: {
            VStack(spacing:2) {
                Text(String(calendar.component(.day,from:date)))
                    .fontWeight(selected || today ? .semibold : .regular)
                    .foregroundStyle(selected ? (scheme == .dark ? Color.black : .white) : Color.primary)
                    .frame(width:27,height:27)
                    .background(selected ? accent : hovered == date ? accent.opacity(0.13) : .clear,in:Circle())
                    .overlay { if today && !selected { Circle().strokeBorder(accent,lineWidth:1.2) } }
                Circle().fill(marked ? accent : .clear).frame(width:4,height:4)
            }.frame(width:32,height:34).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(date > now).opacity(date > now ? 0.72 : 1)
        .onHover { inside in hovered = inside && date <= now ? date : nil }
        .accessibilityLabel(period.label(date) + (marked ? "，有数据" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
