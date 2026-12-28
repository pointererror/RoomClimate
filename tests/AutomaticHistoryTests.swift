import Foundation
import CoreBluetooth

@main
struct AutomaticHistoryTests {
    static func main() throws {
        let address = Data([1,2,3,4,5,6])
        let frame = Data([16,0,0xb9,0x9a,0]) + address
        func matches(_ bytes: Data, _ can: Bool = true) -> Bool {
            HistorySync.matches([CBAdvertisementDataIsConnectable: NSNumber(value: can),
                                 CBAdvertisementDataServiceDataKey: [CBUUID(string:"FE95"):bytes]], address: address)
        }
        precondition(MiBeaconScan.service == CBUUID(string:"FE95"))
        let otherService = CBUUID(string:"180F")
        let fields = [CBAdvertisementDataServiceDataKey: [otherService:frame]]
        precondition(MiBeaconScan.frame(in: fields) == nil)
        precondition(MiBeaconScan.frame(in: [:]) == nil)
        let both = [CBAdvertisementDataServiceDataKey: [otherService:Data(), MiBeaconScan.service:frame]]
        precondition(MiBeaconScan.frame(in: both) == frame)
        precondition(matches(frame))
        precondition(!matches(frame, false))
        precondition(!matches(frame.dropLast()))
        for i in [0,2,3,5,10] {
            var other = frame
            other[i] ^= 16
            precondition(!matches(other))
        }

        var gate = AutomaticHistory()
        func signal(_ t: Double, busy: Bool = false) -> Bool {
            gate.observe(at: t, busy: busy, delay: 2)
        }
        precondition(!signal(0) && !signal(1) && signal(2))
        precondition(!signal(3, busy:true) && !signal(4))
        gate.finish("done", at:10)
        for t in 11...100 { precondition(!signal(Double(t))) }
        precondition(!signal(175) && signal(177))
        gate.finish("error cancel", at:178)
        precondition(!signal(179) && !signal(185))

        gate = AutomaticHistory()
        for (i, error) in ["connect","timeout","disconnect"].enumerated() {
            let t = Double(i * 20)
            precondition(!signal(t) && signal(t + 2))
            gate.finish("error " + error, at:t + 10)
        }
        precondition(!signal(51) && !signal(55))
        precondition(!signal(131) && signal(133))
        gate.finish("error format", at:134)
        precondition(!signal(135) && !signal(138))

        gate = AutomaticHistory()
        precondition(!signal(0) && !signal(4,busy:true))
        gate.finish("done", at:5)
        precondition(!signal(6) && !signal(10))
        gate = AutomaticHistory()
        precondition(!signal(0) && signal(2))
        gate.finish("error timeout", at:14)
        precondition(!signal(15) && signal(17))

        // 一轮广播持续约一分钟，下一次按键在第 90 秒到达。
        gate = AutomaticHistory()
        precondition(!signal(0) && signal(2))
        precondition(!gate.finish("done", at:9))
        for t in 10...59 { precondition(!signal(Double(t))) }
        precondition(!signal(90) && signal(92))
        gate.finish("done", at:100)
        precondition(!signal(130) && !signal(134))
        precondition(!signal(159) && signal(161))

        // 第三次失败后不能在连续广播中反复连接，静默后重新允许最多三次。
        gate = AutomaticHistory()
        for i in 0..<3 {
            let t = Double(i*15)
            precondition(!signal(t) && signal(t+2))
            precondition(gate.finish("error connect", at:t+10) == (i < 2))
        }
        precondition(!signal(52) && signal(54))
        precondition(!gate.finish("error save", at:60))
        for t in 61...99 { precondition(!signal(Double(t))) }
        precondition(!signal(109) && signal(111))
        gate = AutomaticHistory()
        precondition(!signal(0) && signal(2))
        precondition(gate.finish("error full", at:3) && gate.needsFullRead)
        precondition(!signal(4) && signal(6) && gate.needsFullRead)
        precondition(!gate.finish("done", at:7))
        precondition(!signal(90) && !gate.needsFullRead)
        precondition(signal(92))
        precondition(gate.finish("error full", at:93))
        precondition(!signal(200) && signal(202) && gate.needsFullRead)
        try checkCursor()
        try checkDamagedHistory()
        print("Automatic history, verified gaps, reset fallback, validation and file recovery OK")
    }

    static func row(_ index: Int, shift: Int = 0) -> Data {
        var result = Data()
        for word in [index, 1700000000 + index * 3600 + shift] {
            var little = UInt32(word).littleEndian
            withUnsafeBytes(of:&little) { result.append(contentsOf:$0) }
        }
        return result + Data(repeating: 0, count: 10)
    }

    static func checkCursor() throws {
        var merge = HistoryMerge(records: [:])
        merge.apply((0...4).map { row($0) })
        let saved = merge.records
        precondition(merge.added == 5 && saved.count == 5)
        precondition(HistoryCursor(last: 2, available: 4, saved: saved) == nil)
        precondition(HistoryCursor(last: 10, available: 0, saved: saved)!.next == 11)
        precondition(HistoryCursor(last: 3, available: 4, saved: saved)!.next == 0)
        precondition(HistoryCursor(last: 8, available: 3, saved: saved)!.next == 6)
        precondition(HistoryCursor(last: 6, available: 7, saved: [:])!.next == 0)
        var gap = saved
        gap.removeValue(forKey: String(1700000000 + 3600))
        precondition(HistoryCursor(last: 6, available: 7, saved: gap)!.next == 0)
        var window = HistoryCursor(last: 6, available: 5, saved: saved)!
        precondition(window.incremental && window.next == 4)
        precondition(window.accept(row(4, shift: 86400)) == .reset)
        precondition(window.accept(row(4)) == .record)
        precondition(window.accept(row(4)) == .duplicate)
        precondition(window.accept(row(6)) == .gap)
        precondition(window.accept(row(5)) == .record)
        precondition(window.accept(row(6)) == .complete)
        var shifted = HistoryCursor(last: 6, available: 5, saved: saved)!
        precondition(shifted.accept(row(4)) == .record)
        precondition(shifted.accept(row(5, shift: 3600)) == .reset)

        // 同一断层只有设备全量返回后才能信任，之后重读末条即可。端点变化或序号缺失仍要补齐。
        let jump = (0...9).map { row($0, shift: $0 < 3 ? 0 : 3600) }
        var stored = HistoryMerge(records: [:])
        stored.apply(jump)
        var full = HistoryCursor(last: 9, available: 10, saved: stored.records)!
        precondition(full.next == 0)
        for (index, frame) in jump.enumerated() {
            precondition(full.accept(frame) == (index == 9 ? .complete : .record))
        }
        precondition(full.gapEndpoints == [2:1700007200, 3:1700014400])
        var verified = HistoryCursor(last: 9, available: 10, saved: stored.records, verifiedGaps: full.gapEndpoints)!
        precondition(verified.next == 9 && verified.accept(jump[9]) == .complete)
        var wrong = full.gapEndpoints
        wrong[3] = 1700014401
        precondition(HistoryCursor(last: 9, available: 10, saved: stored.records, verifiedGaps: wrong)!.next == 0)
        var missing = stored.records
        missing.removeValue(forKey: "1700003600")
        precondition(HistoryCursor(last: 9, available: 10, saved: missing, verifiedGaps: full.gapEndpoints)!.next == 0)

        // 重置前有序号 0、1、2，重置后只存到了 2、3。旧记录不能填补新一轮中缺失的两小时。
        let device = (0...3).map { row($0, shift: 6 * 3600) }
        var mixed = HistoryMerge(records: [:])
        mixed.apply([row(0), row(1), row(2), device[2], device[3]])
        var reset = HistoryCursor(last: 3, available: 4, saved: mixed.records)!
        precondition(!reset.incremental && reset.next == 0)
        var recovered = HistoryMerge(records: mixed.records)
        for (index, frame) in device.enumerated() {
            precondition(reset.accept(frame) == (index == 3 ? .complete : .record))
            recovered.apply([frame])
        }
        precondition(recovered.added == 2 && recovered.records.count == 7)
        let resumed = HistoryCursor(last: 3, available: 4, saved: recovered.records)!
        precondition(resumed.incremental && resumed.next == 3)
        var same = HistoryCursor(last: 4, available: 5, saved: saved)!
        precondition(same.next == 4 && same.accept(row(4)) == .complete)
        merge = HistoryMerge(records:saved)
        merge.apply([row(4)])
        precondition(merge.summary == "已是最新")
        try checkPersistence(merge)
        var changed = row(4)
        changed[10] = 23
        merge.apply([changed])
        precondition(merge.updated == 1 && merge.records.count == 5)
        merge.apply([row(5),row(6)])
        precondition(merge.added == 2 && merge.records.count == 7)

        // 一条异常记录不能覆盖同小时的有效值，也不能挡住其他小时正常入库。
        var good = row(4)
        good[8..<18] = Data([250,0,55,188,2,200,0,51,32,2])
        let key = String(1700000000 + 4 * 3600)
        var protected = HistoryMerge(records: [key:good])
        var badTemp = good, badHumidity = good, badCO2 = good
        badTemp[8] = 180
        badHumidity[10] = 101
        badCO2[12] = 0
        protected.apply([badTemp, badHumidity, badCO2, Data([1]), row(5)])
        precondition(protected.rejected == 4 && protected.added == 1 && protected.updated == 0)
        precondition(protected.records[key] == good && protected.summary.contains("跳过"))
        var missingCO2 = good
        missingCO2[11..<13] = Data([0,0])
        missingCO2[16..<18] = Data([0,0])
        missingCO2[10] = 56
        var keepCO2 = HistoryMerge(records: [key:good])
        keepCO2.apply([missingCO2])
        good[10] = 56
        precondition(keepCO2.records[key] == good && keepCO2.rejected == 0)
        let beforeStamp = Date(timeIntervalSince1970: 1700000000 + 4 * 3600 - 301)
        var future = HistoryMerge(records: [:])
        future.apply([good], now: beforeStamp)
        precondition(future.rejected == 1 && future.records.isEmpty)
    }

    static func checkDamagedHistory() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let bad = Data("{broken".utf8)
        try bad.write(to: url)
        var empty = HistoryMerge(records: [:])
        empty.apply([Data([1])])
        let skipped = try empty.persist(to: url, previous: nil)
        let unchanged = try Data(contentsOf: url)
        precondition(skipped == nil && unchanged == bad)

        let first = row(0)
        var repair = HistoryMerge(records: [:])
        repair.apply([first])
        let written = try repair.persist(to: url, previous: nil)
        let recovered = try JSONDecoder().decode([String:Data].self, from: Data(contentsOf: url))
        precondition(repair.restored && recovered == ["1700000000":first])
        var repeatSync = HistoryMerge(records: recovered)
        repeatSync.apply([first])
        let repeated = try repeatSync.persist(to: url, previous: written)
        precondition(repeated == nil && repeatSync.summary == "已是最新")
        let backups = try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("history-damaged-") }
        precondition(backups.count == 1)
        let original = try Data(contentsOf: backups[0])
        precondition(original == bad)

        let newer = row(1)
        var co2 = newer
        co2[11..<13] = Data([188,2])
        co2[16..<18] = Data([32,2])
        let partial = try JSONEncoder().encode(["1700000000":first.base64EncodedString(),
                                                "1700003600":co2.base64EncodedString(), "1700007200":"?"])
        try partial.write(to: url)
        var salvage = HistoryMerge(records: [:])
        salvage.apply([newer, row(2)])
        _ = try salvage.persist(to: url, previous: nil)
        let both = try JSONDecoder().decode([String:Data].self, from: Data(contentsOf: url))
        precondition(both == ["1700000000":first, "1700003600":co2, "1700007200":row(2)])
    }

    static func checkPersistence(_ unchanged: HistoryMerge) throws {
        var unchanged = unchanged
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let original = try JSONEncoder().encode(unchanged.records)
        try original.write(to: url)
        let noChange = try unchanged.persist(to: url, previous: original)
        precondition(noChange == nil)
        try files.moveItem(at: url, to: dir.appendingPathComponent("moved.json"))
        let restored = try unchanged.persist(to: url, previous: original)
        let disk = try Data(contentsOf: url)
        let records = try JSONDecoder().decode([String:Data].self, from: disk)
        precondition(restored == disk && records == unchanged.records)
        let external = Data("{}".utf8)
        try external.write(to: url)
        do {
            _ = try unchanged.persist(to: url, previous: restored)
            preconditionFailure("Changed history must not be overwritten")
        } catch HistoryMerge.SaveError.changed {}
        let untouched = try Data(contentsOf: url)
        precondition(untouched == external)
    }
}
