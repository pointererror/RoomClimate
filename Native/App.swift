import CoreBluetooth
import SwiftUI
import WidgetKit
import AppKit
import ServiceManagement

final class Room: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var data = Snapshot.read()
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

    init(worker:Bool = false) {
        self.worker = worker
        super.init()
        loadHistory()
        begin()
    }
    func loadHistory() {
        guard let raw = try? Data(contentsOf:historyURL),raw != lastHistory else { return }
        guard let records = try? JSONDecoder().decode([String:Data].self,from:raw) else {
            message = "历史文件无法读取，已保留原文件"
            return
        }
        lastHistory = raw
        history = records
        refreshRanges()
    }
    func claim() -> Bool {
        guard channel.acquire() else { return false }
        data = Snapshot.read()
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
        loadHistory()
        beacon = Beacon(pair:pair)
        manager = CBCentralManager(delegate:self,queue:nil)
        ready = true
        report()
        return true
    }
    func save(notifyWidget: Bool = true) {
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(data).write(to:snapshotURL,options:.atomic)
            if notifyWidget { widgetRefresh.request() }
        } catch { message = "无法保存本机读数" }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard manager === central,channel.ownsLock else { return }
        switch central.state {
        case .poweredOn:
            data.listeningSince = Date()
            data.status = "监听中"
            central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        case .unauthorized: data.status = "请允许蓝牙访问"
        case .poweredOff: data.status = "蓝牙已关闭"
        default: data.status = "蓝牙准备中"
        }
        save()
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData info:[String:Any],rssi:NSNumber) {
        guard manager === central,channel.ownsLock,let fields = info[CBAdvertisementDataServiceDataKey] as? [CBUUID:Data],
              let frame = fields[CBUUID(string:"FE95")] else { return }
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
        var series = data.series[key,default:[]].filter { $0.date.timeIntervalSinceNow > -604800 }
        if let last = series.last,Int(point.date.timeIntervalSince1970)/60 == Int(last.date.timeIntervalSince1970)/60 { series.removeLast() }
        series.append(point)
        data.series[key] = series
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
        task.start(pair, timeout: 12)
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

    // 设备历史帧按高值、低值排列。CO₂ 为双零时保留温湿度，跳过缺失的 CO₂。
    private func hourlyRanges(_ rows:[String:Data]) -> [String:[RangeSample]] {
        var result = [String:[RangeSample]]()
        for (stamp,d) in rows {
            guard let seconds = Double(stamp),d.count == 18 else { continue }
            let date = Date(timeIntervalSince1970:seconds)
            guard seconds >= 946684800 && date.timeIntervalSinceNow <= 300 else { continue }
            func word(_ index:Int) -> UInt16 { UInt16(d[index]) | UInt16(d[index+1]) << 8 }
            let t = Double(Int16(bitPattern:word(13)))/10, top = Double(Int16(bitPattern:word(8)))/10
            if t >= -30 && t <= top && top <= 100 {
                result["temp",default:[]].append(RangeSample(date:date,low:t,high:top))
            }
            if d[15] <= d[10] && d[10] <= 100 {
                result["humidity",default:[]].append(RangeSample(date:date,low:Double(d[15]),high:Double(d[10])))
            }
            if word(16) >= 400 && word(16) <= word(11) && word(11) <= 5000 {
                result["co2",default:[]].append(RangeSample(date:date,low:Double(word(16)),high:Double(word(11))))
            }
        }
        return result
    }
    private func refreshRanges() {
        archive = hourlyRanges(history).mapValues { $0.sorted { $0.date < $1.date } }
        data.ranges = archive.mapValues { $0.filter { $0.date.timeIntervalSinceNow > -86400 } }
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
            sync = nil
            guard event == "done" else {
                let retry = automaticHistory.finish(event, at: ProcessInfo.processInfo.systemUptime)
                showResult(retry ? "连接中断，再次收到广播时会自动重试" : "同步未完成，待设备退出连接模式 10 秒后再按按钮", seconds: 10)
                return
            }
            // 写入成功后才进入成功去重期，文件冲突和保存失败允许更快重试。
            var saved = false
            defer { automaticHistory.finish(saved ? "done" : "error save", at: ProcessInfo.processInfo.systemUptime) }
            var records = history
            for row in pending {
                let ts = row[4..<8].reversed().reduce(0) { ($0 << 8) | Int($1) }
                records[String(ts)] = row
            }
            do {
                if FileManager.default.fileExists(atPath:historyURL.path),try Data(contentsOf:historyURL) != lastHistory {
                    showResult("历史文件已变化，请稍后再按一下温湿度计按钮", seconds: 10)
                    loadHistory()
                    return
                }
                let raw = try JSONEncoder().encode(records)
                try raw.write(to:historyURL,options:.atomic)
                saved = true
                lastHistory = raw
                showResult("已同步 \(pending.count) 条记录")
                history = records
                refreshRanges()
                save()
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
