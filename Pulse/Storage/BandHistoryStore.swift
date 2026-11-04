import Foundation

/// Durable store for per-second band history (R18), in Documents/Band/<yyyy-MM-dd>.bin.
///
/// Each record is a fixed 44-byte little-endian row, so a full day is about 3.8 MB and the
/// files can be read back quickly for any time range. The band only frees history after we
/// ACK it, so `commit()` must succeed (data fsynced) before the ACK is sent.
final class BandHistoryStore {
    static let recordSize = 44

    struct State: Codable {
        var lastRecordIndex: UInt32?
        var lastSync: Date?
        var totalRecords: Int = 0
        var newestSampleTime: Double?
    }

    let root: URL
    private(set) var state: State
    private var pending: [BandSample] = []
    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(root: URL? = nil) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? documents.appendingPathComponent("Band", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: self.root.appendingPathComponent("state.json")),
           let decoded = try? JSONDecoder().decode(State.self, from: data) {
            state = decoded
        } else {
            state = State()
        }
    }

    /// Queues a record unless it was already stored (the band replays un-ACKed history).
    func add(_ sample: BandSample) {
        if let last = state.lastRecordIndex, sample.recordIndex <= last { return }
        if let lastPending = pending.last, sample.recordIndex <= lastPending.recordIndex { return }
        pending.append(sample)
    }

    var pendingCount: Int { pending.count }

    /// Writes queued records and fsyncs them. Returns false if anything failed, in which case
    /// the caller must not ACK.
    @discardableResult
    func commit() -> Bool {
        guard !pending.isEmpty else { return true }
        var byDay: [String: Data] = [:]
        for sample in pending {
            byDay[dayFormatter.string(from: sample.date), default: Data()].append(Self.encode(sample))
        }
        for (day, data) in byDay {
            let url = root.appendingPathComponent("\(day).bin")
            if !FileManager.default.fileExists(atPath: url.path) {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return false }
            }
            do {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.synchronize()
            } catch {
                return false
            }
        }
        state.lastRecordIndex = pending.last?.recordIndex ?? state.lastRecordIndex
        state.totalRecords += pending.count
        state.newestSampleTime = max(state.newestSampleTime ?? 0, pending.map(\.t).max() ?? 0)
        pending.removeAll()
        return saveState()
    }

    func discardPending() { pending.removeAll() }

    func markSynced(at date: Date = Date()) {
        state.lastSync = date
        saveState()
    }

    /// All stored samples in [from, to), sorted by time.
    func samples(from: Date, to: Date) -> [BandSample] {
        var days: [String] = []
        var cursor = Calendar.current.startOfDay(for: from)
        while cursor < to {
            days.append(dayFormatter.string(from: cursor))
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        let lower = from.timeIntervalSince1970, upper = to.timeIntervalSince1970
        var out: [BandSample] = []
        for day in days {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("\(day).bin")) else { continue }
            let bytes = [UInt8](data)
            var offset = 0
            while offset + Self.recordSize <= bytes.count {
                if let s = Self.decode(bytes, at: offset), s.t >= lower, s.t < upper { out.append(s) }
                offset += Self.recordSize
            }
        }
        out.sort { $0.t < $1.t }
        return out
    }

    var storedDays: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0.hasSuffix(".bin") }
            .map { String($0.dropLast(4)) }
            .sorted()
    }

    @discardableResult
    private func saveState() -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        return (try? data.write(to: root.appendingPathComponent("state.json"), options: .atomic)) != nil
    }

    // MARK: - Row encoding

    static func encode(_ s: BandSample) -> Data {
        var b: [UInt8] = []
        b.reserveCapacity(recordSize)
        b.appendLE(s.recordIndex)
        b.appendLE(s.t.bitPattern)
        b.append(UInt8(clamping: s.hr ?? 0))
        let rr = Array(s.rrMs.prefix(4))
        b.append(UInt8(rr.count))
        for i in 0..<4 { b.appendLE(i < rr.count ? rr[i] : 0) }
        b.appendLE((s.dynAccelG ?? .nan).bitPattern)
        let g = s.gravity ?? SIMD3<Float>(.nan, .nan, .nan)
        b.appendLE(g.x.bitPattern)
        b.appendLE(g.y.bitPattern)
        b.appendLE(g.z.bitPattern)
        let skin = s.skinTempC.map { Int16(clamping: Int(($0 * 100).rounded())) } ?? Int16.min
        b.appendLE(UInt16(bitPattern: skin))
        // Bits 6–7 of the state byte are always 0, so bit 7 marks a row that keeps the whole byte.
        // Older rows hold only the band state (0...3).
        b.append(s.stateByte.map { 0x80 | ($0 & 0x7F) } ?? s.bandState)
        b.appendLE(s.steps)
        b.append(s.spo2 ?? 0)
        assert(b.count == recordSize)
        return Data(b)
    }

    static func decode(_ b: [UInt8], at o: Int) -> BandSample? {
        guard o + recordSize <= b.count else { return nil }
        let rrCount = min(Int(b[o + 13]), 4)
        let rr = (0..<rrCount).map { b.u16(o + 14 + 2 * $0) }
        let dyn = b.f32(o + 22)
        let g = SIMD3<Float>(b.f32(o + 26), b.f32(o + 30), b.f32(o + 34))
        let skin = b.i16(o + 38)
        let hr = Int(b[o + 12])
        let state = b[o + 40]
        let stateByte: UInt8? = state & 0x80 != 0 ? state & 0x7F : nil
        return BandSample(
            recordIndex: b.u32(o),
            t: Double(bitPattern: b.u64(o + 4)),
            hr: hr == 0 ? nil : hr,
            rrMs: rr,
            dynAccelG: dyn.isNaN ? nil : dyn,
            gravity: g.x.isNaN ? nil : g,
            skinTempC: skin == Int16.min ? nil : Double(skin) / 100,
            bandState: stateByte.map { ($0 >> 4) & 0x03 } ?? state,
            steps: b.u16(o + 41),
            spo2: b[o + 43] == 0 ? nil : b[o + 43],
            stateByte: stateByte
        )
    }
}

extension Array where Element == UInt8 {
    func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) | UInt64(u32(o + 4)) << 32 }
    mutating func appendLE(_ v: UInt64) { appendLE(UInt32(v & 0xFFFF_FFFF)); appendLE(UInt32(v >> 32)) }
}
