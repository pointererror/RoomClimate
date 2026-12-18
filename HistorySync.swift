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
    private var last = -1
    private var next = -1

    #if NATIVE
    var report: (String) -> Void = { _ in }
    private func emit(_ event: String) { report(event) }
    func start(_ pair: Data, timeout: TimeInterval) {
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
        if let error { emit("error " + error) } else { emit("done") }
        #if !NATIVE
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(error == nil ? 0 : 1) }
        #endif
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard !finished else { return }
        switch manager.state {
        case .poweredOn:
            emit("waiting")
            manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .unauthorized: finish("denied")
        case .unsupported, .poweredOff: finish("off")
        default: break
        }
    }

    /// 监听与连接阶段共用相同的型号、地址及可连接标记检查。
    static func matches(_ info: [String: Any], address: Data) -> Bool {
        guard (info[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue == true,
              let fields = info[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let frame = fields[CBUUID(string: "FE95")], frame.count >= 11 else { return false }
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
            last = d.word(0)
            let available = d.word(4)
            guard available <= 10000, available <= last + 1 else { finish("format"); return }
            next = last - available + 1
            emit("range \(next) \(last)")
            if available == 0 { finish(); return }
            // BA 是历史读取游标，仅请求从指定序号开始发送记录。
            var offset = UInt32(next).littleEndian
            p.writeValue(Data(bytes: &offset, count: 4), for: start, type: .withResponse)
        } else if c.uuid == stream {
            guard d.count >= 8 else { finish("format"); return }
            let index = d.word(0)
            if index < next { return }
            guard index == next else { finish("gap"); return }
            emit("record " + d.base64EncodedString())
            guard !finished else { return }
            next += 1
            if next > last { finish() } else { arm(8, "stalled") }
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
