import Foundation

func emit(_ value: String) { print(value) }

@main
struct BeaconTests {
    static func main() {
        // Public synthetic test data, no connection to the login keychain.
        let pair = Data(0..<22)
        var sensor = Beacon(pair: pair)
        let frame = Data(base64Encoded: CommandLine.arguments[1])!
        var damaged = frame
        damaged[damaged.count - 1] ^= 1
        precondition(sensor.read(damaged).isEmpty)
        for end in 0..<frame.count { precondition(sensor.read(frame.prefix(end)).isEmpty) }
        var wrong = Beacon(pair: Data(repeating: 0, count: 22))
        precondition(wrong.read(frame).isEmpty)
        precondition(sensor.read(frame) == ["temp 24.1", "humidity 14", "co2 830", "battery 90"])
        precondition(sensor.read(frame).isEmpty)
        precondition(Beacon.objects([0x1d,0x60,2,255,255]).isEmpty)
        precondition(Beacon.objects([0x02,0x5c,1,101]).isEmpty)
        precondition(Beacon.objects([0x01,0x5c,4,0,0,0xc0,0x7f]).isEmpty)
        print("Authenticated frame, duplicate, bad tag, truncated frame, wrong device and bounds OK")
    }
}
