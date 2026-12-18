import Foundation

/// 按时间分组。同一组有具体读数时，小时范围只参与极值统计。
struct Trend {
    struct Sample {
        let date: Date
        let value: Double
        let range: RangeSample?
        let slot: Int
        let pointCount: Int
    }

    let points: [Point]
    let bands: [RangeSample]
    let samples: [Sample]
    let low: Double?
    let high: Double?
    let average: Double?
    let estimated: Bool
    let start: Date
    let end: Date
    let wholeDay: Bool
    let interval: TimeInterval
    var span: TimeInterval { end.timeIntervalSince(start) }

    init(points: [Point], bands: [RangeSample], start: Date, end: Date, wholeDay: Bool = false) {
        self.wholeDay = wholeDay
        self.start = start
        self.end = end
        let span = end.timeIntervalSince(start)
        let interval: TimeInterval = span <= 3600 ? 60 : span <= 21600 ? 180 : (wholeDay || span <= 86400) ? 600 : 3600
        self.interval = interval
        let points = points.filter { $0.date >= start && (wholeDay ? $0.date < end : $0.date <= end) }
        let bands = bands.filter { $0.date < end && $0.date.addingTimeInterval(3600) > start }
        self.points = points
        self.bands = bands
        low = (points.map(\.value) + bands.map(\.low)).min()
        high = (points.map(\.value) + bands.map(\.high)).max()
        let count = max(1,Int(ceil(span / interval)))
        let groups = Dictionary(grouping: points) { min(count-1,Int($0.date.timeIntervalSince(start)/interval)) }
        var values = [Sample]()
        var bandIndex = 0
        for slot in 0..<count {
            let date = start.addingTimeInterval((Double(slot)+0.5)*interval)
            if let group = groups[slot] {
                let value = group.reduce(0) { $0 + $1.value } / Double(group.count)
                values.append(Sample(date:group.count == 1 ? group[0].date : date,value:value,range:nil,slot:slot,pointCount:group.count))
                continue
            }
            // 设备只保留小时极值，中点用于绘图，悬停仍显示原始范围。
            let left = start.addingTimeInterval(Double(slot)*interval)
            let right = min(end,left.addingTimeInterval(interval))
            while bandIndex < bands.count && left.timeIntervalSince(bands[bandIndex].date) >= 3600 { bandIndex += 1 }
            // 时间格与整点不一定对齐，选择覆盖时长更大的范围，保留首尾不足一格的记录。
            func overlap(_ band: RangeSample) -> TimeInterval {
                min(right,band.date.addingTimeInterval(3600)).timeIntervalSince(max(left,band.date))
            }
            if let band = bands[bandIndex...].prefix(while: { $0.date < right }).max(by: { overlap($0) < overlap($1) }) {
                let center = max(left,band.date).addingTimeInterval(overlap(band)/2)
                values.append(Sample(date:center,value:(band.low+band.high)/2,range:band,slot:slot,pointCount:0))
            }
        }
        samples = values
        average = values.isEmpty ? nil : values.reduce(0) { $0 + $1.value } / Double(values.count)
        estimated = values.contains { $0.range != nil }
    }

    /// 同一小时范围只画一个中心点。断档两侧独立绘制，单个范围保留其覆盖宽度。
    var segments: [[Point]] {
        var result = [[Point]]()
        var index = 0
        while index < samples.count {
            var segment = [Point]()
            repeat {
                let first = samples[index]
                if first.range != nil {
                    while index + 1 < samples.count, samples[index+1].range?.date == first.range?.date {
                        index += 1
                    }
                }
                let last = samples[index]
                let center = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date)/2)
                if segment.isEmpty, let range = first.range {
                    let left = max(range.date,start.addingTimeInterval(Double(first.slot)*interval))
                    if left < center { segment.append(Point(date:left,value:first.value)) }
                }
                segment.append(Point(date:center,value:first.value))
                index += 1
                if index == samples.count || samples[index].slot > last.slot+1 {
                    if let range = last.range {
                        let right = min(range.date.addingTimeInterval(3600),start.addingTimeInterval(Double(last.slot+1)*interval))
                        if right > center { segment.append(Point(date:right,value:last.value)) }
                    }
                    break
                }
            } while true
            result.append(segment)
        }
        return result
    }

    func slot(at fraction: Double) -> Int {
        max(0,min(Int(ceil(span/interval))-1,Int(fraction * span / interval)))
    }

    func sample(at fraction: Double) -> Sample? {
        let index = slot(at:fraction)
        guard let sample = samples.first(where:{ $0.slot == index }) else { return nil }
        guard sample.range != nil else { return sample }
        // 绘图按整格取覆盖最多的小时，悬停须按指针所在的真实小时查找。
        let date = start.addingTimeInterval(min(max(0,fraction*span),max(0,span-0.001)))
        guard let band = bands.last(where:{ $0.date <= date && date.timeIntervalSince($0.date) < 3600 }) else { return nil }
        return Sample(date:date,value:(band.low+band.high)/2,range:band,slot:index,pointCount:0)
    }

    /// 单条显示采样时间，多条标明平均时段，设备小时范围保留原始起止时间。
    func timeLabel(at fraction: Double) -> String? {
        guard let sample = sample(at:fraction) else { return nil }
        if sample.pointCount == 1 { return clock(sample.date,day:!wholeDay) }
        let left = sample.range?.date ?? start.addingTimeInterval(Double(sample.slot)*interval)
        let right = sample.range?.date.addingTimeInterval(3600) ?? min(end,left.addingTimeInterval(interval))
        let endText = wholeDay && right == end ? "24:00" : clock(right,day:false)
        let showDay = !wholeDay || !Calendar.current.isDate(left,inSameDayAs:start)
        let suffix = sample.pointCount > 1 ? " · 平均" : ""
        return clock(left,day:showDay) + " – " + endText + suffix
    }
}
