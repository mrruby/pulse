import Foundation

/// Sensor contact as reported in the Heart Rate Measurement flags (bits 1–2).
enum SensorContact: String, Codable {
    case notSupported
    case notDetected
    case detected

    var isUsable: Bool { self != .notDetected }
}

/// One decoded notification of the standard Heart Rate Measurement characteristic (0x2A37).
struct HeartRateMeasurement: Equatable {
    var bpm: Int
    var contact: SensorContact
    var energyExpended: Int?
    /// RR intervals exactly as sent on the wire. Units depend on the device, see `RRUnit`.
    var rrRaw: [UInt16]
}

/// Decoder for the Bluetooth SIG Heart Rate Measurement characteristic.
///
/// Byte 0 holds the flags:
/// - bit 0: heart rate is UInt16 (1) or UInt8 (0)
/// - bits 1–2: sensor contact (0/1 not supported, 2 supported but not detected, 3 detected)
/// - bit 3: energy expended (UInt16, kJ) present
/// - bit 4: one or more RR intervals (UInt16 each) present
enum HeartRateParser {
    static func parse(_ data: Data) -> HeartRateMeasurement? {
        let bytes = [UInt8](data)
        guard let flags = bytes.first else { return nil }
        var index = 1

        func readUInt16() -> UInt16? {
            guard index + 1 < bytes.count else { return nil }
            let value = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            index += 2
            return value
        }

        let bpm: Int
        if flags & 0x01 != 0 {
            guard let value = readUInt16() else { return nil }
            bpm = Int(value)
        } else {
            guard index < bytes.count else { return nil }
            bpm = Int(bytes[index])
            index += 1
        }

        let contact: SensorContact
        switch (flags >> 1) & 0x03 {
        case 0b10: contact = .notDetected
        case 0b11: contact = .detected
        default: contact = .notSupported
        }

        var energy: Int?
        if flags & 0x08 != 0 {
            guard let value = readUInt16() else { return nil }
            energy = Int(value)
        }

        var rr: [UInt16] = []
        if flags & 0x10 != 0 {
            while let value = readUInt16() {
                rr.append(value)
            }
        }

        return HeartRateMeasurement(bpm: bpm, contact: contact, energyExpended: energy, rrRaw: rr)
    }
}
