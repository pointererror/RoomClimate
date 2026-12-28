import CoreBluetooth
import SwiftUI
import WidgetKit
import AppKit
import ServiceManagement

final class Room: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var data = Snapshot()
    @Published var message = ""
    @Published var syncing = false
    private var beacon: Beacon?
    private var pair = Data()
    private var manager: CBCentralManager?
    private var sync: HistorySync?
    private var automaticHistory = AutomaticHistory()
    private var pending = [Data]()
    private let widgetRefresh = WidgetRefresh {
        WidgetCenter.shared.reloadTimelines(ofKind:widgetKind)
    }
    private let historyURL = folder.appendingPathComponent("history.json")
    @Published private(set) var archive = [String:[RangeSample]]()
    private var history = [String:Data]()

    let worker: Bool
    let channel = Channel()
    @Published var serviceStatus = SMAppService.Status.notRegistered
    @Published var ready = false
    private var noticeTimer: Timer?
    @Published var serviceError = ""
    private var lastHistory: Data?
    private let readings = ReadingArchive(url: folder.appendingPathComponent("readings.sqlite"))
    @Published private(set) var archivedSeries = [String:[Point]]()
    @Published private(set) var archivedDays = Set<Date>()
    @Published private(set) var archiveWarning = ""

    /// 近期视图最多加载一周，指定日期只读取当天，实时快照中的分钟记录不重复查询。
    func loadReadings(day: Date?, now: Date = Date()) {
        guard let cutoff = data.archivedBefore else { archivedSeries = [:]; return }
        let interval = day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
        do {
            archivedSeries = try readings.series(from: interval?.start ?? now.addingTimeInterval(-604800),
                                                 to: min(cutoff, interval?.end ?? now))
            archiveWarning = ""
        } catch {
            archivedSeries = [:]
            archiveWarning = "无法读取已归档的分钟记录"
        }
    }

    func loadRecordedDays() {
        guard let cutoff = data.archivedBefore else { archivedDays = []; return }
        do { archivedDays = try readings.days(before: cutoff) }
        catch { archiveWarning = "无法读取历史日期" }
    }

    init(worker:Bool = false) {
        self.worker = worker
        super.init()
        if !worker { reloadSnapshot() }
        begin()
    }

    /// 取得写锁后重新读取快照，再从独立保存的小时记录重建摘要，防止旧快照覆盖更新的历史。
    @discardableResult
    func reloadSnapshot() -> Bool {
        var snapshot: Snapshot
        do {
            snapshot = try Snapshot.loadPrimary(from: snapshotURL, compact: widgetURL, forWriting: channel.ownsLock)
        } catch {
            message = "无法读取本机快照，已保留原文件"
            return false
        }
        do { try readings.restoreBoundary(in: &snapshot) }
        catch { archiveWarning = "无法读取已归档的分钟记录" }
        data = snapshot
        loadHistory()
        return true
    }

    private func loadHistory() {
        guard let raw = try? Data(contentsOf:historyURL), raw != lastHistory || channel.ownsLock else { return }
        guard let records = try? JSONDecoder().decode([String:Data].self,from:raw) else {
            message = "历史文件无法读取，已保留原文件"
            return
        }
        lastHistory = raw
        history = records
        refreshRanges()
    }
    func claim() -> Bool {
        guard channel.acquire(), reloadSnapshot() else { return false }
        guard let stored = Pairing.load() else {
            data.status = "缺少设备配对信息"
            save()
            report()
            return true
        }
        pair = stored
        data.status = CBCentralManager.authorization == .notDetermined ? "等待蓝牙授权" : "蓝牙准备中"
        save(notifyWidget:false)
        syncing = false
        message = ""
        beacon = Beacon(pair:pair)
        manager = CBCentralManager(delegate:self,queue:nil)
        ready = true
        report()
        return true
    }
    func save(notifyWidget: Bool = true) {
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let now = Date()
            do {
                try readings.archive(&data, now: now)
                archiveWarning = ""
            } catch {
                // 归档失败时继续保存未裁剪的快照，下一次写入重试。
                archiveWarning = "归档失败，分钟记录仍保留在本机快照中"
            }
            try JSONEncoder().encode(data).write(to:snapshotURL,options:.atomic)
            // 写入轻量文件失败时，小组件按修改时间回读主快照。
            try? JSONEncoder().encode(data.widgetSnapshot(at: now)).write(to: widgetURL, options: .atomic)
            if notifyWidget { widgetRefresh.request() }
        } catch { archiveWarning = "无法保存本机读数" }
        if worker { report() }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard manager === central,channel.ownsLock else { return }
        switch central.state {
        case .poweredOn:
            data.listeningSince = Date()
            data.status = "监听中"
            MiBeaconScan.start(central)
        case .unauthorized: data.status = "请允许蓝牙访问"
        case .poweredOff: data.status = "蓝牙已关闭"
        default: data.status = "蓝牙准备中"
        }
        save()
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData info:[String:Any],rssi:NSNumber) {
        guard manager === central,channel.ownsLock,let frame = MiBeaconScan.frame(in:info) else { return }
        // 按键广播可能没有实测值，必须在实时数据解密和去重前判断。
        if HistorySync.matches(info, address: pair.prefix(6)),
           automaticHistory.observe(at: ProcessInfo.processInfo.systemUptime, busy: syncing) {
            startSync()
        }
        guard let events = beacon?.read(frame),!events.isEmpty else { return }
        for event in events {
            let parts = event.split(separator:" ")
            if parts.count == 2,let value = Double(parts[1]) { add(String(parts[0]),value) }
        }
        save()
    }
    func add(_ key:String,_ value:Double) {
        let point = Point(date:Date(),value:value)
        data.values[key] = point
        if key == "battery" { return }
        if let last = data.series[key]?.last,
           Int(point.date.timeIntervalSince1970)/60 == Int(last.date.timeIntervalSince1970)/60 {
            data.series[key]?.removeLast()
        }
        data.series[key,default:[]].append(point)
    }
    private func startSync() {
        guard !syncing,!pair.isEmpty else { return }
        noticeTimer?.invalidate()
        pending = []
        syncing = true
        message = "正在同步…"
        let task = HistorySync()
        sync = task
        task.report = { [weak self] in self?.receive($0) }
        report()
        task.start(pair, timeout: 12, saved: automaticHistory.needsFullRead ? [:] : history,
                   verifiedGaps: data.verifiedHistoryGaps ?? [:])
    }

    /// 由采集进程清除提示，避免重新打开窗口时重复显示上次同步结果。
    private func showResult(_ text: String, seconds: TimeInterval = 5) {
        noticeTimer?.invalidate()
        message = text
        noticeTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, !self.syncing, self.message == text else { return }
            self.message = ""
            self.report()
        }
    }

    private func refreshRanges() {
        let now = Date()
        var result = [String:[RangeSample]]()
        for (key, row) in history {
            guard let reading = HistoryReading(row, now: now), Int(key) == reading.stamp else { continue }
            let date = Date(timeIntervalSince1970: Double(reading.stamp))
            func append(_ metric: String, _ range: ClosedRange<Double>?) {
                guard let range else { return }
                result[metric, default: []].append(RangeSample(date: date, low: range.lowerBound, high: range.upperBound))
            }
            append("temp", reading.temperature)
            append("humidity", reading.humidity)
            append("co2", reading.co2)
        }
        archive = result.mapValues { $0.sorted { $0.date < $1.date } }
        let start = now.addingTimeInterval(-86400)
        data.ranges = archive.mapValues { $0.filter { $0.end > start } }
    }
    private func receive(_ event:String) {
        guard channel.ownsLock else { return }
        defer { if pending.count % 10 == 0 || !event.hasPrefix("record ") { report() } }
        let parts = event.split(separator:" ")
        let bytes = parts.count > 1 ? Data(base64Encoded:String(parts[1])) : nil
        switch parts.first {
        case "connecting": message = "正在同步 · 连接温湿度计…"
        case "record":
            guard let bytes,bytes.count == 18 else { sync?.cancel(); return }
            pending.append(bytes)
            message = "正在同步 · 已读取 \(pending.count) 条"
        case "live":
            if let d = bytes,d.count == 7 {
                let t = Double(Int16(bitPattern:UInt16(d[0]) | UInt16(d[1]) << 8))/100
                let c = Int(d[5]) + 256 * Int(d[6])
                if (-30...100).contains(t) && d[2] <= 100 { add("temp",t); add("humidity",Double(d[2])) }
                if (400...5000).contains(c) { add("co2",Double(c)) }
                save()
            }
        case "battery":
            if let v = bytes?.first,v <= 100 { add("battery",Double(v)); save() }
        case "done","error":
            syncing = false
            let completedGaps = sync?.completedGaps
            sync = nil
            guard event == "done" else {
                let retry = automaticHistory.finish(event, at: ProcessInfo.processInfo.systemUptime)
                let hint = automaticHistory.needsFullRead ? "将重试完整同步" : "连接中断，再次收到广播时会自动重试"
                showResult(retry ? hint : "同步未完成，待设备退出连接模式 10 秒后再按按钮", seconds: 10)
                return
            }
            // 写入成功后才进入成功去重期，文件冲突和保存失败允许更快重试。
            var saved = false
            defer { automaticHistory.finish(saved ? "done" : "error save", at: ProcessInfo.processInfo.systemUptime) }
            var merge = HistoryMerge(records: history)
            merge.apply(pending)
            do {
                let written = try merge.persist(to: historyURL, previous: lastHistory)
                if let raw = written {
                    lastHistory = raw
                    history = merge.records
                    refreshRanges()
                }
                // 即使记录内容未变化，也要记住这次全量读取确认过的时间断层。
                if merge.rejected == 0, let completedGaps, completedGaps != (data.verifiedHistoryGaps ?? [:]) {
                    data.verifiedHistoryGaps = completedGaps.isEmpty ? nil : completedGaps
                    save(notifyWidget: written != nil)
                } else if written != nil { save() }
                saved = merge.rejected == 0
                showResult(merge.summary)
            } catch HistoryMerge.SaveError.changed {
                showResult("历史文件已变化，请稍后再按一下温湿度计按钮", seconds: 10)
                loadHistory()
            } catch { showResult("历史记录保存失败，请检查磁盘空间后再按温湿度计按钮", seconds: 10) }
        default: break
        }
    }
}

final class ClimateDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { Updates.shared.start() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 只退出界面进程，独立采集服务由「采集」开关控制。
        true
    }
}

struct ClimateApp: App {
    @NSApplicationDelegateAdaptor(ClimateDelegate.self) private var delegate
    @StateObject var room = Room()
    var body: some Scene {
        Window("室内环境",id:"main") {
            Panel(room:room)
        }.windowResizability(.contentSize)
        .commands {
            CommandGroup(after:.appInfo) {
                Button("检查更新…") { Updates.shared.check() }
            }
        }
    }
}
