import CoreBluetooth
import Foundation

#if !NATIVE
func emit(_ line: String) {
    print(line)
    fflush(stdout)
}

#endif

private func uuid(_ suffix: String) -> CBUUID {
    CBUUID(string: "EBE0CC\(suffix)-7A0A-4B0C-8A1A-6FF2997DA3A6")
}

private extension Data {
    func word(_ offset: Int) -> Int {
        self[offset..<(offset + 4)].reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
}

/// 设备的 18 字节小时记录。旧文件按指标展示可用部分，新记录必须整条校验通过才能入库。
struct HistoryReading {
    let index: Int
    let stamp: Int
    let temperature: ClosedRange<Double>?
    let humidity: ClosedRange<Double>?
    let co2: ClosedRange<Double>?
    let isValid: Bool

    init?(_ row: Data, now: Date) {
        guard row.count == 18 else { return nil }
        index = row.word(0)
        stamp = row.word(4)
        guard stamp >= 946684800, Double(stamp) <= now.timeIntervalSince1970 + 300 else { return nil }
        func word(_ offset: Int) -> UInt16 { UInt16(row[offset]) | UInt16(row[offset + 1]) << 8 }
        let low = Double(Int16(bitPattern: word(13))) / 10
        let high = Double(Int16(bitPattern: word(8))) / 10
        temperature = low >= -30 && low <= high && high <= 100 ? low...high : nil
        humidity = row[15] <= row[10] && row[10] <= 100 ? Double(row[15])...Double(row[10]) : nil
        let minCO2 = word(16), maxCO2 = word(11)
        co2 = minCO2 >= 400 && minCO2 <= maxCO2 && maxCO2 <= 5000 ? Double(minCO2)...Double(maxCO2) : nil
        // 双零是设备明确标记的缺测，温湿度仍有效。
        isValid = temperature != nil && humidity != nil && (co2 != nil || (minCO2 == 0 && maxCO2 == 0))
    }
}

/// 使用设备仍保留的序号区间。增量时重读末条，校验设备没有重置，并补齐该小时的极值。
struct HistoryCursor {
    let last: Int
    private(set) var next: Int
    private var expectedStamp: Int?
    private(set) var incremental = false
    private var previousStamp: Int?
    private(set) var gapEndpoints = [Int:Int]()

    init?(last: Int, available: Int, saved: [String:Data], verifiedGaps: [Int:Int] = [:]) {
        guard (0...10000).contains(available), available <= last + 1 else { return nil }
        self.last = last
        let first = last - available + 1
        next = first
        guard available > 1 else { return }
        var stamps = [Int:Int]()
        var latest = -1
        var newest = -1
        let now = Date()
        for (key, row) in saved {
            guard let reading = HistoryReading(row, now: now), reading.isValid else { continue }
            let index = reading.index, stamp = reading.stamp
            guard index >= first, Int(key) == stamp else { continue }
            if stamp > newest { latest = index; newest = stamp }
            if index <= last { stamps[index] = max(stamps[index] ?? 0, stamp) }
        }
        // 重置前的旧序号可能掩盖缺行。断层两端的序号和时间戳必须与上次完整读取一致。
        guard latest > first, latest <= last else { return }
        for index in first..<latest {
            guard let a = stamps[index], let b = stamps[index + 1], b > a else { return }
            if b - a != 3600 && (verifiedGaps[index] != a || verifiedGaps[index + 1] != b) { return }
        }
        next = latest
        expectedStamp = newest
        incremental = true
    }

    enum Result { case duplicate, record, complete, gap, reset }

    mutating func accept(_ row: Data) -> Result {
        guard row.count == 18 else { return .gap }
        let index = row.word(0)
        if index < next { return .duplicate }
        guard index == next else { return .gap }
        let stamp = row.word(4)
        if let expectedStamp {
            guard stamp == expectedStamp else { return .reset }
            self.expectedStamp = expectedStamp + 3600
        } else if let previousStamp, stamp - previousStamp != 3600 {
            gapEndpoints[index - 1] = previousStamp
            gapEndpoints[index] = stamp
        }
        previousStamp = stamp
        next += 1
        return next > last ? .complete : .record
    }
}

#if NATIVE
/// 按时间戳合并，覆盖重读的同一小时，提示只计算实际变化。
struct HistoryMerge {
    enum SaveError: Error { case changed }
    var records: [String:Data]
    private(set) var added = 0
    private(set) var updated = 0
    private(set) var rejected = 0
    private(set) var restored = false

    mutating func apply(_ rows: [Data], now: Date = Date()) {
        for var row in rows {
            guard let reading = HistoryReading(row, now: now), reading.isValid else {
                rejected += 1
                continue
            }
            let key = String(reading.stamp)
            let previous = records[key]
            if previous == row { continue }
            if let previous { preserveCO2(in: &row, reading: reading, previous: previous, now: now) }
            guard previous != row else { continue }
            if previous == nil { added += 1 } else { updated += 1 }
            records[key] = row
        }
    }

    /// 设备重读时可能只返回温湿度，已测得的 CO₂ 极值只在同一序号、同一小时内沿用。
    private func preserveCO2(in row: inout Data, reading: HistoryReading, previous: Data, now: Date) {
        guard reading.co2 == nil, let old = HistoryReading(previous, now: now),
              old.index == reading.index, old.stamp == reading.stamp, old.co2 != nil else { return }
        row[11..<13] = previous[11..<13]
        row[16..<18] = previous[16..<18]
    }

    /// 个别 Base64 值损坏时，尽量找回仍能解析的旧小时和本次缺测的 CO₂。
    private mutating func recoverEntries(from raw: Data) {
        guard let entries = try? JSONSerialization.jsonObject(with: raw) as? [String:Any] else { return }
        let now = Date()
        for (key, value) in entries {
            guard let text = value as? String, let previous = Data(base64Encoded: text),
                  let old = HistoryReading(previous, now: now), old.isValid,
                  String(old.stamp) == key else { continue }
            if var row = records[key], let reading = HistoryReading(row, now: now), reading.isValid {
                preserveCO2(in: &row, reading: reading, previous: previous, now: now)
                records[key] = row
            } else {
                records[key] = previous
            }
        }
    }

    /// 恢复丢失的文件，或先备份损坏的原文再重建。有效的外部改动始终交给调用方重读。
    mutating func persist(to url: URL, previous: Data?) throws -> Data? {
        let current: Data?
        do {
            current = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            current = nil
        }
        restored = current == nil && previous != nil
        if let current, current != previous {
            do {
                _ = try JSONDecoder().decode([String:Data].self, from: current)
                throw SaveError.changed
            } catch is DecodingError {
                guard !records.isEmpty else { return nil }
                let backup = url.deletingLastPathComponent()
                    .appendingPathComponent("history-damaged-\(UUID().uuidString).json")
                try current.write(to: backup, options: .withoutOverwriting)
                recoverEntries(from: current)
                restored = true
            }
        }
        guard !records.isEmpty, added + updated > 0 || restored || current == nil else { return nil }
        let raw = try JSONEncoder().encode(records)
        try raw.write(to: url, options: .atomic)
        return raw
    }

    var summary: String {
        if rejected > 0 {
            return added + updated > 0
                ? "已保存 \(added + updated) 条，跳过 \(rejected) 条异常记录"
                : "已跳过 \(rejected) 条异常记录"
        }
        if restored { return "已恢复 \(records.count) 条记录" }
        if added > 0 && updated > 0 { return "新增 \(added) 条，更新 \(updated) 条" }
        if added > 0 { return "新增 \(added) 条记录" }
        return updated > 0 ? "更新 \(updated) 条记录" : "已是最新"
    }
}
#endif

#if !NATIVE
@main
#endif
final class HistorySync: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let service = uuid("B0"), count = uuid("B9"), cursor = uuid("BA")
    private let stream = uuid("BC"), live = uuid("C1"), battery = uuid("C4")
    private lazy var central = CBCentralManager(delegate: self, queue: nil)
    private var target: CBPeripheral?
    private var address = Data()
    private var channels = [CBUUID: CBCharacteristic]()
    private var timer: Timer?
    private var finished = false
    private var saved = [String:Data]()
    private var verifiedGaps = [Int:Int]()
    private var window: HistoryCursor?

    #if NATIVE
    var report: (String) -> Void = { _ in }
    private func emit(_ event: String) { report(event) }
    var completedGaps: [Int:Int]? {
        guard let window, !window.incremental, window.next > window.last else { return nil }
        return window.gapEndpoints
    }
    func start(_ pair: Data, timeout: TimeInterval, saved: [String:Data], verifiedGaps: [Int:Int]) {
        self.saved = saved
        self.verifiedGaps = verifiedGaps
        address = pair.prefix(6)
        arm(timeout, "timeout")
        _ = central
    }
    func cancel() { finish("cancel") }
    #else
    static func main() {
        let sync = HistorySync()
        guard let pair = Pairing.load() else { emit("error unpaired"); return }
        sync.address = pair.prefix(6)
        sync.arm(60, "timeout")
        _ = sync.central
        withExtendedLifetime(sync) { RunLoop.main.run() }
    }

    #endif

    private func arm(_ seconds: Double, _ reason: String) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.finish(reason)
        }
    }

    private func finish(_ error: String? = nil) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        if central.state == .poweredOn { central.stopScan() }
        if let p = target { central.cancelPeripheralConnection(p) }
        if let error {
            // 后续广播触发下一次连接，沿用原有重试次数上限，不在占用连接时反复改游标。
            let retryFull = window?.incremental == true && ["reset", "gap", "cursor", "stalled", "disconnect"].contains(error)
            emit(retryFull ? "error full" : "error " + error)
        } else { emit("done") }
        #if !NATIVE
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(error == nil ? 0 : 1) }
        #endif
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard !finished else { return }
        switch manager.state {
        case .poweredOn:
            emit("waiting")
            MiBeaconScan.start(manager)
        case .unauthorized: finish("denied")
        case .unsupported, .poweredOff: finish("off")
        default: break
        }
    }

    /// 监听与连接阶段共用相同的型号、地址及可连接标记检查。
    static func matches(_ info: [String: Any], address: Data) -> Bool {
        guard (info[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue == true,
              let frame = MiBeaconScan.frame(in:info), frame.count >= 11 else { return false }
        return frame[2] == 0xb9 && frame[3] == 0x9a && frame[0] & 16 != 0 && frame[5..<11] == address
    }

    func centralManager(_ manager: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData info: [String: Any], rssi: NSNumber) {
        guard !finished, target == nil, Self.matches(info, address: address) else { return }
        target = p
        manager.stopScan()
        emit("connecting")
        arm(15, "connect")
        manager.connect(p)
    }

    func centralManager(_ manager: CBCentralManager, didConnect p: CBPeripheral) {
        guard !finished else { manager.cancelPeripheralConnection(p); return }
        p.delegate = self
        p.discoverServices([service])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        finish("connect")
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        finish("disconnect")
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished else { return }
        guard let s = p.services?.first(where: { $0.uuid == service }) else { finish("unsupported"); return }
        p.discoverCharacteristics([count, cursor, stream, live, battery], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard !finished else { return }
        for c in s.characteristics ?? [] { channels[c.uuid] = c }
        guard let index = channels[count], channels[cursor]?.properties.contains(.write) == true,
              channels[stream]?.properties.contains(.notify) == true else { finish("unsupported"); return }
        for id in [live, battery] {
            if let c = channels[id], c.properties.contains(.read) { p.readValue(for: c) }
        }
        p.readValue(for: index)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard !finished else { return }
        guard let d = c.value, error == nil else {
            if c.uuid == count || c.uuid == stream { finish("read") }
            return
        }
        if c.uuid == live || c.uuid == battery {
            emit((c.uuid == live ? "live " : "battery ") + d.base64EncodedString())
        } else if c.uuid == count {
            guard d.count == 8, let start = channels[cursor] else { finish("format"); return }
            guard let window = HistoryCursor(last: d.word(0), available: d.word(4), saved: saved,
                                              verifiedGaps: verifiedGaps) else {
                finish("format")
                return
            }
            self.window = window
            emit("range \(window.next) \(window.last)")
            if window.next > window.last { finish(); return }
            var offset = UInt32(window.next).littleEndian
            p.writeValue(Data(bytes: &offset, count: 4), for: start, type: .withResponse)
        } else if c.uuid == stream {
            guard d.count >= 8, let result = window?.accept(d) else { finish("format"); return }
            switch result {
            case .duplicate: return
            case .gap: finish("gap")
            case .reset: finish("reset")
            case .record, .complete:
                emit("record " + d.base64EncodedString())
                guard !finished else { return }
                if result == .complete { finish() } else { arm(8, "stalled") }
            }
        }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard !finished else { return }
        guard error == nil, let history = channels[stream] else { finish("cursor"); return }
        p.setNotifyValue(true, for: history)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard !finished else { return }
        guard error == nil, c.isNotifying else { finish("notify"); return }
        arm(8, "stalled")
    }
}
