import Foundation

enum SessionKind: String, Codable {
    case run
    case sleep
}

struct SessionMeta: Codable, Identifiable, Equatable {
    var id: String
    var kind: SessionKind
    var start: Date
    var end: Date?
    var deviceName: String?
    var rrUnit: RRUnit
    var pauses: [DateInterval] = []
    var pausedAt: Date?
    var disconnects: Int = 0
    var isDemo: Bool = false
    var savedToHealth: Bool = false
    var runSummary: RunSummary?
    var sleepSummary: SleepSummary?
    // Strava upload state. Optional, so meta.json files written before Strava support still decode.
    /// A `StravaSyncState` raw value, kept as a plain string so an unknown value never makes a session unreadable.
    var stravaStatus: String?
    var stravaUploadID: Int?
    var stravaActivityID: Int?
    var stravaError: String?
}

/// Append-only CSV writer that survives the app being killed mid-session.
/// Lines are buffered and flushed every few seconds.
final class CSVAppender {
    private let handle: FileHandle?
    private var buffer: [String] = []
    private var lastFlush = Date()

    init(url: URL, header: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: Data((header + "\n").utf8))
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    func append(_ line: String) {
        buffer.append(line)
        if buffer.count >= 20 || Date().timeIntervalSince(lastFlush) > 10 {
            flush()
        }
    }

    func flush() {
        guard !buffer.isEmpty, let handle else { return }
        let data = Data((buffer.joined(separator: "\n") + "\n").utf8)
        try? handle.write(contentsOf: data)
        buffer.removeAll(keepingCapacity: true)
        lastFlush = Date()
    }

    func close() {
        flush()
        try? handle?.close()
    }

    deinit { close() }
}

/// Sessions live in Documents/Sessions/<id>/ so they are visible in the Files app:
/// meta.json, hr.csv (every notification, raw RR), locations.csv (every GPS fix), events.csv.
final class SessionStore {
    static let hrHeader = "t,bpm,contact,rr_raw"
    static let locationHeader = "t,lat,lon,alt,h_acc,v_acc,speed"
    static let eventHeader = "t,event"

    let root: URL
    /// ISO 8601 with milliseconds, so sub-second timing survives a save and reload.
    private static func isoFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return f
    }

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        let formatter = SessionStore.isoFormatter(fractional: true)
        e.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let fractional = SessionStore.isoFormatter(fractional: true)
        let whole = SessionStore.isoFormatter(fractional: false)
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = fractional.date(from: text) ?? whole.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad date \(text)")
        }
        return d
    }()

    init(root: URL? = nil) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? documents.appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    func hrURL(_ id: String) -> URL { folder(id).appendingPathComponent("hr.csv") }
    func locationURL(_ id: String) -> URL { folder(id).appendingPathComponent("locations.csv") }
    func eventURL(_ id: String) -> URL { folder(id).appendingPathComponent("events.csv") }
    private func metaURL(_ id: String) -> URL { folder(id).appendingPathComponent("meta.json") }
    private var activeURL: URL { root.appendingPathComponent("active.json") }

    func create(kind: SessionKind, start: Date, deviceName: String?, rrUnit: RRUnit, isDemo: Bool) -> SessionMeta {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let id = "\(formatter.string(from: start))-\(kind.rawValue)\(isDemo ? "-demo" : "")"
        try? FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let meta = SessionMeta(id: id, kind: kind, start: start, deviceName: deviceName, rrUnit: rrUnit, isDemo: isDemo)
        save(meta)
        return meta
    }

    func save(_ meta: SessionMeta) {
        guard let data = try? encoder.encode(meta) else { return }
        try? data.write(to: metaURL(meta.id), options: .atomic)
    }

    func load(_ id: String) -> SessionMeta? {
        guard let data = try? Data(contentsOf: metaURL(id)) else { return nil }
        return try? decoder.decode(SessionMeta.self, from: data)
    }

    func loadAll() -> [SessionMeta] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return ids.compactMap(load).sorted { $0.start > $1.start }
    }

    func delete(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
        if activeSessionID == id { activeSessionID = nil }
    }

    /// The session being recorded, so it can resume if iOS relaunches the app overnight.
    var activeSessionID: String? {
        get {
            guard let data = try? Data(contentsOf: activeURL) else { return nil }
            return try? decoder.decode(String.self, from: data)
        }
        set {
            if let newValue, let data = try? encoder.encode(newValue) {
                try? data.write(to: activeURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: activeURL)
            }
        }
    }

    // MARK: - Writers

    func hrWriter(_ id: String) -> CSVAppender { CSVAppender(url: hrURL(id), header: Self.hrHeader) }
    func locationWriter(_ id: String) -> CSVAppender { CSVAppender(url: locationURL(id), header: Self.locationHeader) }
    func eventWriter(_ id: String) -> CSVAppender { CSVAppender(url: eventURL(id), header: Self.eventHeader) }

    static func line(_ s: HRSample) -> String {
        let contact: String
        switch s.contact {
        case .detected: contact = "d"
        case .notDetected: contact = "n"
        case .notSupported: contact = "s"
        }
        let rr = s.rrRaw.map(String.init).joined(separator: " ")
        return String(format: "%.3f", s.t.timeIntervalSince1970) + ",\(s.bpm),\(contact),\(rr)"
    }

    static func line(_ l: LocationSample) -> String {
        String(format: "%.3f,%.7f,%.7f,%.1f,%.1f,%.1f,%.2f", l.t.timeIntervalSince1970, l.lat, l.lon, l.alt, l.hAcc, l.vAcc, l.speed)
    }

    static func eventLine(_ text: String, at t: Date = Date()) -> String {
        String(format: "%.3f", t.timeIntervalSince1970) + "," + text.replacingOccurrences(of: ",", with: ";")
    }

    func writeAll(_ samples: [HRSample], id: String) {
        let body = ([Self.hrHeader] + samples.map(Self.line)).joined(separator: "\n") + "\n"
        try? body.write(to: hrURL(id), atomically: true, encoding: .utf8)
    }

    // MARK: - Readers

    func readHR(_ id: String) -> [HRSample] {
        rows(hrURL(id)).compactMap { f in
            guard f.count >= 3, let t = Double(f[0]), let bpm = Int(f[1]) else { return nil }
            let contact: SensorContact = f[2] == "d" ? .detected : (f[2] == "n" ? .notDetected : .notSupported)
            let rr = f.count > 3 ? f[3].split(separator: " ").compactMap { UInt16($0) } : []
            return HRSample(t: Date(timeIntervalSince1970: t), bpm: bpm, contact: contact, rrRaw: rr)
        }
    }

    func readLocations(_ id: String) -> [LocationSample] {
        rows(locationURL(id)).compactMap { f in
            guard f.count >= 7, let t = Double(f[0]), let lat = Double(f[1]), let lon = Double(f[2]),
                  let alt = Double(f[3]), let h = Double(f[4]), let v = Double(f[5]), let speed = Double(f[6]) else { return nil }
            return LocationSample(t: Date(timeIntervalSince1970: t), lat: lat, lon: lon, alt: alt, hAcc: h, vAcc: v, speed: speed)
        }
    }

    private func rows(_ url: URL) -> [[String]] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }
}
