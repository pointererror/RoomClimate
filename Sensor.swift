import CoreBluetooth
import Foundation

func emit(_ event: String) {
    print(event)
    fflush(stdout)
}

func characteristic(_ suffix: String) -> CBUUID {
    CBUUID(string: "EBE0CC\(suffix)-7A0A-4B0C-8A1A-6FF2997DA3A6")
}

final class Sensor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let service = characteristic("B0"), live = characteristic("C1"), battery = characteristic("C4")
    lazy var central = CBCentralManager(delegate: self, queue: nil)
    var beacon: Beacon?
    var device: CBPeripheral?
    var selected: UUID?
    var poll: Timer?
    var timeout: Timer?
    var lastSample = Date.distantPast
    var lastSeen = Date.distantPast

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        switch manager.state {
        case .poweredOn: scan()
        case .unauthorized: clear(); emit("denied")
        case .poweredOff: clear(); emit("off")
        default: clear(); emit("starting")
        }
    }

    func clear() {
        timeout?.invalidate()
        poll?.invalidate()
        device = nil
    }

    func scan() {
        clear()
        guard central.state == .poweredOn else { return }
        emit(beacon == nil ? "scanning" : "listening")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ manager: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData info: [String: Any], rssi: NSNumber) {
        guard device == nil, rssi.intValue < 0, rssi.intValue > -70,
              selected == nil || selected == p.identifier,
              let fields = info[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let data = fields[CBUUID(string: "FE95")], data.count >= 5,
              data[2] == 0xb9, data[3] == 0x9a else { return }
        if beacon != nil {
            let values = beacon?.read(data) ?? []
            for value in values { emit(value) }
            return
        }
        if Date().timeIntervalSince(lastSeen) > 4 {
            emit("seen")
            lastSeen = Date()
        }
        guard (info[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue == true else { return }
        device = p
        manager.stopScan()
        emit("connecting")
        manager.connect(p)
        timeout = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            self?.central.cancelPeripheralConnection(p)
        }
    }

    func centralManager(_ manager: CBCentralManager, didConnect p: CBPeripheral) {
        p.delegate = self
        p.discoverServices([service])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        scan()
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        scan()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == service }) else { return }
        p.discoverCharacteristics([live, battery], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let values = s.characteristics, let reading = values.first(where: { $0.uuid == live }) else { return }
        for c in values { p.readValue(for: c) }
        if reading.properties.contains(.notify) { p.setNotifyValue(true, for: reading) }
        poll = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] t in
            guard let self, p.state == .connected else { t.invalidate(); return }
            if Date().timeIntervalSince(self.lastSample) > 75 {
                self.central.cancelPeripheralConnection(p)
                return
            }
            p.readValue(for: reading)
            if Int(t.fireDate.timeIntervalSince1970) % 600 < 30,
               let cell = values.first(where: { $0.uuid == self.battery }) { p.readValue(for: cell) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, let d = c.value, p === device else { return }
        if c.uuid == battery, let b = d.first, b <= 100 { emit("battery \(b)") }
        guard c.uuid == live, d.count == 7 else { return }
        // 3 Pro 的 7 字节小端帧。中间两字节为电压，末两字节为 CO₂。
        let temp = Int16(bitPattern: UInt16(d[0]) | UInt16(d[1]) << 8)
        let co2 = Int(d[5]) + Int(d[6]) * 256
        guard (-3000...10000).contains(temp), d[2] <= 100 else { return }
        timeout?.invalidate()
        selected = p.identifier
        lastSample = Date()
        emit("sample \(Double(temp) / 100) \(d[2]) \((400...5000).contains(co2) ? co2 : -1)")
    }
}

@main
struct Monitor {
    static func main() {
        guard let data = Pairing.load() else { emit("unpaired"); return }
        let sensor = Sensor()
        sensor.beacon = Beacon(pair:data)
        if CBCentralManager.authorization == .notDetermined { emit("permission") }
        _ = sensor.central
        withExtendedLifetime(sensor) { RunLoop.main.run() }
    }
}
