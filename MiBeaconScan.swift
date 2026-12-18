import CoreBluetooth
import Foundation

/// 实时采集和历史同步只订阅米家广播，避免处理附近无关设备的发现回调。
enum MiBeaconScan {
    static let service = CBUUID(string: "FE95")

    static func start(_ central: CBCentralManager) {
        // 同一设备会重复广播不同的读数和可连接状态，按键同步也依赖后续广播。
        central.scanForPeripherals(withServices: [service],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    static func frame(in info: [String: Any]) -> Data? {
        let fields = info[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        return fields?[service]
    }
}
