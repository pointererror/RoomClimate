import Foundation

enum Pairing {
    static func load() -> Data? {
        #if NATIVE
        guard let file = Bundle.main.url(forResource:"Device",withExtension:"bin") else { return nil }
        #else
        let file = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Native/Device.bin")
        #endif
        guard let bytes = try? Data(contentsOf:file),bytes.count == 22 else { return nil }
        return bytes
    }
}

struct Beacon {
    let address: [UInt8]
    let key: [UInt8]
    private var recent = [Data]()

    init(pair: Data) {
        address = Array(pair.prefix(6))
        key = Array(pair.suffix(16))
    }

    mutating func read(_ frame: Data) -> [String] {
        guard frame.count >= 15, frame[0] & 0x48 == 0x48, frame[1] >> 4 == 5,
              frame[2] == 0xb9, frame[3] == 0x9a, !recent.contains(frame) else { return [] }
        var start = 5
        if frame[0] & 0x10 != 0 {
            guard Array(frame[5..<11]) == address else { return [] }
            start += 6
        }
        if frame[0] & 0x20 != 0 { start += 1 }
        let end = frame.count - 7
        guard end >= start + 3 else { return [] }
        let nonce = address + Array(frame[2...4]) + Array(frame[end..<(end + 3)])
        var plain = [UInt8](repeating: 0, count: end - start)
        guard open_beacon(key, nonce, Array(frame[start..<end]), Int32(end - start),
                          Array(frame.suffix(4)), &plain) == 1 else { return [] }
        recent.append(frame)
        if recent.count > 64 { recent.removeFirst() }
        return Self.objects(plain)
    }

    static func objects(_ bytes: [UInt8]) -> [String] {
        var messages = [String]()
        var i = 0
        while i < bytes.count {
            guard bytes.count - i >= 3 else { return [] }
            let id = Int(bytes[i]) + Int(bytes[i+1]) * 256
            let size = Int(bytes[i+2])
            i += 3
            guard size <= bytes.count - i else { return [] }
            let v = bytes[i..<(i+size)]
            switch (id, size) {
            case (0x5c01, 4):
                let bits = v.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let temp = Float(bitPattern: bits)
                if (-30...100).contains(temp) { messages.append("temp \((temp * 10).rounded() / 10)") }
            case (0x5c02, 1) where bytes[i] <= 100: messages.append("humidity \(bytes[i])")
            case (0x601d, 2):
                let ppm = Int(bytes[i]) + 256 * Int(bytes[i+1])
                if (400...5000).contains(ppm) { messages.append("co2 \(ppm)") }
            case (0x4803, 1) where bytes[i] <= 100: messages.append("battery \(bytes[i])")
            default: break
            }
            i += size
        }
        return messages
    }
}
