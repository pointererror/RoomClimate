import Foundation
import CoreBluetooth

@main
struct AutomaticHistoryTests {
    static func main() {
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
        print("Automatic history checks passed")
    }
}
