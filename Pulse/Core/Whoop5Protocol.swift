import Foundation

// WHOOP 5.0 / MG proprietary BLE protocol ("format 1" frames on service FD4B0001).
// Framing, CRCs and the reassembler are ported from LeonardSEO/wearable5.0 (MIT, see
// THIRD_PARTY_NOTICES.md). Field offsets and command ids come from docs/WHOOP5_PROTOCOL.md
// and docs/WHOOP5_DATA_AND_SLEEP.md, which cite the community sources for every value.

enum Whoop5 {
    static let serviceUUID = "FD4B0001-CCE1-4033-93CE-002D5875F58A"
    static let commandUUID = "FD4B0002-CCE1-4033-93CE-002D5875F58A"
    /// Command responses, events, data/history, memfault (optional).
    static let notifyUUIDs = [
        "FD4B0003-CCE1-4033-93CE-002D5875F58A",
        "FD4B0004-CCE1-4033-93CE-002D5875F58A",
        "FD4B0005-CCE1-4033-93CE-002D5875F58A",
        "FD4B0007-CCE1-4033-93CE-002D5875F58A",
    ]

    static let sof: UInt8 = 0xAA
    static let format1: UInt8 = 0x01
    static let minFrame = 16
    static let maxFrame = 4096

    enum PacketType: UInt8 {
        case command = 35
        case commandResponse = 36
        case realtime = 40
        case realtimeRaw = 43
        case history = 47
        case event = 48
        case metadata = 49
        case console = 50
    }

    // MARK: - CRCs

    static func crc16Modbus(_ data: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in data {
            crc ^= UInt16(b)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
        }
        return crc
    }

    private static let crc32Table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: ArraySlice<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = crc32Table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// True if `raw` is exactly one complete, CRC-valid format-1 frame.
    static func isValid(_ raw: [UInt8]) -> Bool {
        guard raw.count >= minFrame, raw[0] == sof, raw[1] == format1 else { return false }
        let declared = Int(raw.u16(2))
        guard declared + 8 == raw.count, (declared - 4) % 4 == 0 else { return false }
        guard crc16Modbus(raw[0..<6]) == raw.u16(6) else { return false }
        return crc32(raw[8..<(raw.count - 4)]) == raw.u32(raw.count - 4)
    }

    /// Builds a COMMAND (type 35) frame. Private on purpose: the only way to make a frame is
    /// through `Command`, which is the allowlist.
    fileprivate static func frame(command: UInt8, args: [UInt8], sequence: UInt8) -> [UInt8] {
        var body: [UInt8] = [PacketType.command.rawValue, sequence, command] + args
        while body.count % 4 != 0 { body.append(0) }
        var frame: [UInt8] = [sof, format1]
        frame.appendLE(UInt16(body.count + 4))
        frame += [0x00, 0x01]
        frame.appendLE(crc16Modbus(frame[0..<6]))
        frame += body
        frame.appendLE(crc32(body[...]))
        return frame
    }

    static let broadcastConfigKey = "whoop_live_hr_in_adv_ind_pkt"

    static func configKeyBytes(_ key: String) -> [UInt8] {
        var bytes = Array(key.utf8.prefix(31))
        while bytes.count < 32 { bytes.append(0) }
        return bytes
    }
}

// MARK: - Allowlisted commands

/// Every command Pulse may send. Anything that erases, trims, reboots, forgets bonds,
/// updates firmware, touches certificates or locks the band has no case here, so it cannot
/// be framed at all (docs/WHOOP5_PROTOCOL.md §6, §10.1).
enum Whoop5Command: Equatable {
    case getHello
    case toggleRealtimeHR(Bool)
    case getClock
    case setClock(Date)
    case getDataRange
    case sendHistory
    /// HISTORICAL_DATA_RESULT: lets the band free history we have stored durably.
    case historyAck(token: [UInt8])
    case abortHistory
    case getBattery
    /// Read-only: whether the band advertises standard heart rate to other devices.
    case getBroadcastFlag

    var id: UInt8 {
        switch self {
        case .getHello: return 145
        case .toggleRealtimeHR: return 3
        case .getClock: return 11
        case .setClock: return 10
        case .getDataRange: return 34
        case .sendHistory: return 22
        case .historyAck: return 23
        case .abortHistory: return 20
        case .getBattery: return 26
        case .getBroadcastFlag: return 121
        }
    }

    var name: String {
        switch self {
        case .getHello: return "GET_HELLO"
        case .toggleRealtimeHR(let on): return "TOGGLE_REALTIME_HR(\(on ? 1 : 0))"
        case .getClock: return "GET_CLOCK"
        case .setClock: return "SET_CLOCK"
        case .getDataRange: return "GET_DATA_RANGE"
        case .sendHistory: return "SEND_HISTORICAL_DATA"
        case .historyAck: return "HISTORY_ACK"
        case .abortHistory: return "ABORT_HISTORY"
        case .getBattery: return "GET_BATTERY_LEVEL"
        case .getBroadcastFlag: return "GET_DEVICE_CONFIG(broadcast)"
        }
    }

    static let allowedIDs: Set<UInt8> = [145, 3, 11, 10, 34, 22, 23, 20, 26, 121]

    /// Returns nil for a malformed request (e.g. a token that isn't 8 bytes).
    func frame(sequence: UInt8) -> [UInt8]? {
        let args: [UInt8]
        switch self {
        case .getHello: args = [0x01]
        case .toggleRealtimeHR(let on): args = [on ? 0x01 : 0x00]
        case .getClock, .getDataRange, .getBattery: args = []
        case .setClock(let date):
            let seconds = UInt32(max(0, date.timeIntervalSince1970))
            let ms = Int((date.timeIntervalSince1970 * 1000).rounded()) % 1000
            let ticks = UInt16(ms * 32768 / 1000)
            var a: [UInt8] = []
            a.appendLE(seconds)
            a.appendLE(ticks)
            a += [0, 0]
            args = a
        case .sendHistory, .abortHistory: args = [0x00]
        case .historyAck(let token):
            guard token.count == 8 else { return nil }
            args = [0x01] + token
        case .getBroadcastFlag:
            args = [0x01] + Whoop5.configKeyBytes(Whoop5.broadcastConfigKey)
        }
        precondition(Self.allowedIDs.contains(id))
        return Whoop5.frame(command: id, args: args, sequence: sequence)
    }

    /// The fixed CLIENT_HELLO (GET_HELLO rev 1, sequence 1). Writing it with response is what
    /// makes iOS run the pairing ("bonding") with the band.
    static var clientHello: [UInt8] { Whoop5Command.getHello.frame(sequence: 1)! }
}

// MARK: - Reassembly

/// Joins BLE notification fragments into complete, CRC-valid frames. Only the first fragment of
/// a long record starts with AA 01; a corrupt candidate costs one byte of resync.
struct Whoop5Reassembler {
    private var buffer: [UInt8] = []

    mutating func reset() { buffer.removeAll() }

    mutating func feed(_ chunk: [UInt8]) -> [[UInt8]] {
        buffer += chunk
        var out: [[UInt8]] = []
        while true {
            guard let start = firstStart() else {
                buffer = buffer.last == Whoop5.sof ? [Whoop5.sof] : []
                return out
            }
            if start > 0 { buffer.removeFirst(start) }
            guard buffer.count >= 4 else { return out }
            let total = Int(buffer.u16(2)) + 8
            if total < Whoop5.minFrame || total > Whoop5.maxFrame {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= total else { return out }
            let candidate = Array(buffer[0..<total])
            if Whoop5.isValid(candidate) {
                out.append(candidate)
                buffer.removeFirst(total)
            } else {
                buffer.removeFirst()
            }
        }
    }

    private func firstStart() -> Int? {
        guard buffer.count >= 2 else { return nil }
        for i in 0..<(buffer.count - 1) where buffer[i] == Whoop5.sof && buffer[i + 1] == Whoop5.format1 {
            return i
        }
        return nil
    }
}

// MARK: - Decoded packets

enum Whoop5Packet: Equatable {
    struct Response: Equatable {
        var command: UInt8
        var originSequence: UInt8
        /// 0 failure, 1 success, 2 pending, 3 unsupported.
        var result: UInt8
        var body: [UInt8]
    }

    enum Metadata: Equatable {
        case historyStart
        case historyEnd(token: [UInt8], expectedCount: UInt32)
        case historyComplete
        case other(UInt8)
    }

    case response(Response)
    case realtime(unix: UInt32, hr: Int, rrMs: [UInt16])
    case history(layout: UInt8, frame: [UInt8])
    case event(id: UInt8)
    case metadata(Metadata)
    case console(String)
    case other(type: UInt8)

    /// `frame` must already be CRC-valid (the reassembler guarantees it).
    static func decode(_ frame: [UInt8]) -> Whoop5Packet {
        let type = frame[8]
        switch type {
        case Whoop5.PacketType.commandResponse.rawValue where frame.count >= 17:
            let bodyEnd = frame.count - 4
            return .response(Response(command: frame[10], originSequence: frame[11], result: frame[12], body: Array(frame[13..<bodyEnd])))
        case Whoop5.PacketType.realtime.rawValue where frame.count >= 22:
            let count = min(Int(frame[17]), 4)
            var rr: [UInt16] = []
            for i in 0..<count where 18 + 2 * i + 1 < frame.count - 4 {
                let v = frame.u16(18 + 2 * i)
                if v > 0 { rr.append(v) }
            }
            return .realtime(unix: frame.u32(10), hr: Int(frame[16]), rrMs: rr)
        case Whoop5.PacketType.history.rawValue:
            return .history(layout: frame[9], frame: frame)
        case Whoop5.PacketType.event.rawValue:
            return .event(id: frame[10])
        case Whoop5.PacketType.metadata.rawValue where frame.count >= 16:
            switch frame[10] {
            case 1: return .metadata(.historyStart)
            case 2 where frame.count >= 33:
                return .metadata(.historyEnd(token: Array(frame[21..<29]), expectedCount: frame.u32(17)))
            case 3: return .metadata(.historyComplete)
            default: return .metadata(.other(frame[10]))
            }
        case Whoop5.PacketType.console.rawValue:
            let text = String(decoding: frame[10..<(frame.count - 4)].filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
            return .console(text)
        default:
            return .other(type: type)
        }
    }
}

/// Fields of the GET_HELLO reply body (starts at frame offset 13).
struct Whoop5Hello: Equatable {
    var batteryPercent: Double
    var clock: Date?
    var firmware: String
    var broadcastByte: UInt8
    var wristOn: Bool

    init?(body: [UInt8]) {
        guard body.count >= 103 else { return nil }
        batteryPercent = Double(body.u32(1)) / 10
        let seconds = body.u32(6)
        // Values near 1970 mean the band's clock was never set.
        clock = seconds > 1_600_000_000 ? Date(timeIntervalSince1970: Double(seconds) + Double(body.u32(10)) / 32768) : nil
        firmware = "\(body[91]).\(body[92]).\(body[93]).\(body.u32(94))"
        broadcastByte = body[101]
        wristOn = body[102] == 1
    }
}

/// GET_DATA_RANGE body: how much un-downloaded history the band holds, in 4 KB pages.
struct Whoop5DataRange: Equatable {
    var writePage: UInt32
    var trimPage: UInt32
    var capacity: UInt32

    init?(body: [UInt8]) {
        guard body.count >= 25 else { return nil }
        writePage = body.u32(9)
        trimPage = body.u32(13)
        capacity = body.u32(21)
    }

    var backlogPages: UInt32 {
        writePage >= trimPage ? writePage - trimPage : capacity &- trimPage &+ writePage
    }
}

// MARK: - R18: the 1 Hz record the band stores all day and night

/// One second of band data, decoded from an R18 history record (124-byte frame).
/// Offsets are from byte 0 of the frame; see docs/WHOOP5_DATA_AND_SLEEP.md §1.2.
struct BandSample: Equatable {
    /// Monotonic lifetime counter; used to skip replayed records.
    var recordIndex: UInt32
    /// Unix seconds including the sub-second part.
    var t: Double
    /// nil when the band had no reading (0) or outside 25...230.
    var hr: Int?
    /// Beat-to-beat intervals in milliseconds (zeros dropped). Gapped: most awake seconds have none.
    var rrMs: [UInt16]
    /// Firmware "dynamic acceleration" in g. Display and tuning only; the statistic is unverified.
    var dynAccelG: Float?
    /// Gravity vector in g (x, y, z); the input for wrist-angle actigraphy.
    var gravity: SIMD3<Float>?
    /// Skin temperature in °C. Scale verified, absolute calibration not: use relative changes only.
    var skinTempC: Double?
    /// 0 wake, 1 still, 2 sleep, 3 up. Lags real sleep onset by about 10 minutes.
    var bandState: UInt8
    /// The whole state byte (frame 81): `bandState` is bits 4–5. Bits 0–3 are unverified (NOOP reads
    /// on-wrist/validity and wake quality, OpenStrap says they are not wear), so they are only kept for
    /// later checks. nil in rows stored before this was kept.
    var stateByte: UInt8? = nil
    /// Cumulative step counter (wraps at 65536).
    var steps: UInt16
    /// Experimental SpO2 percentage, only inside short windows during sleep.
    var spo2: UInt8?

    static let frameLength = 124
    static let layout: UInt8 = 18

    /// Decodes a CRC-valid frame; returns nil if it isn't an R18 record.
    init?(frame f: [UInt8]) {
        guard f.count == Self.frameLength, f[8] == Whoop5.PacketType.history.rawValue, f[9] == Self.layout else { return nil }
        recordIndex = f.u32(11)
        t = Double(f.u32(15)) + Double(f.u16(19)) / 32768
        let rawHR = Int(f[22])
        hr = (25...230).contains(rawHR) ? rawHR : nil
        let count = min(Int(f[23]), 4)
        rrMs = (0..<count).map { f.u16(24 + 2 * $0) }.filter { $0 > 0 }

        let dyn = f.f32(41)
        dynAccelG = dyn.isFinite && dyn >= 0 && dyn <= 16 ? dyn : nil
        let g = SIMD3<Float>(f.f32(45), f.f32(49), f.f32(53))
        let gValid = g.x.isFinite && g.y.isFinite && g.z.isFinite
            && abs(g.x) <= 16 && abs(g.y) <= 16 && abs(g.z) <= 16
            && !(g.x == 0 && g.y == 0 && g.z == 0)
        gravity = gValid ? g : nil

        let rawSkin = f.i16(73)
        let skin = Double(rawSkin) / 100
        skinTempC = rawSkin != -5000 && (5...45).contains(skin) ? skin : nil

        bandState = (f[81] >> 4) & 0x03
        stateByte = f[81]
        steps = f.u16(57)
        spo2 = (70...100).contains(f[82]) ? f[82] : nil
    }

    init(recordIndex: UInt32, t: Double, hr: Int?, rrMs: [UInt16], dynAccelG: Float?, gravity: SIMD3<Float>?, skinTempC: Double?, bandState: UInt8, steps: UInt16, spo2: UInt8?, stateByte: UInt8? = nil) {
        self.recordIndex = recordIndex
        self.t = t
        self.hr = hr
        self.rrMs = rrMs
        self.dynAccelG = dynAccelG
        self.gravity = gravity
        self.skinTempC = skinTempC
        self.bandState = bandState
        self.steps = steps
        self.spo2 = spo2
        self.stateByte = stateByte
    }

    var date: Date { Date(timeIntervalSince1970: t) }

    /// van Hees z-angle in degrees, from the gravity vector.
    var zAngle: Double? {
        guard let g = gravity else { return nil }
        let x = Double(g.x), y = Double(g.y), z = Double(g.z)
        return atan2(z, (x * x + y * y).squareRoot()) * 180 / .pi
    }
}

// MARK: - Byte helpers

extension Array where Element == UInt8 {
    func u16(_ o: Int) -> UInt16 { UInt16(self[o]) | UInt16(self[o + 1]) << 8 }
    func i16(_ o: Int) -> Int16 { Int16(bitPattern: u16(o)) }
    func u32(_ o: Int) -> UInt32 {
        UInt32(self[o]) | UInt32(self[o + 1]) << 8 | UInt32(self[o + 2]) << 16 | UInt32(self[o + 3]) << 24
    }
    func f32(_ o: Int) -> Float { Float(bitPattern: u32(o)) }
    mutating func appendLE(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func appendLE(_ v: UInt32) { for s in stride(from: 0, to: 32, by: 8) { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
}

extension Array where Element == UInt8 {
    init?(hex: String) {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self = bytes
    }

    var hex: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
