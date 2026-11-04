import Foundation

/// Unit of the RR intervals a sensor sends.
///
/// The Bluetooth spec says 1/1024 s, but community analysis of WHOOP 5.0/MG shows the band
/// sends plain milliseconds. Reading ms as 1/1024 s makes every interval about 2.4% short.
enum RRUnit: String, Codable, CaseIterable, Identifiable {
    case milliseconds
    case bluetooth1024

    var id: String { rawValue }

    var label: String {
        switch self {
        case .milliseconds: return "Milisekundy"
        case .bluetooth1024: return "1/1024 s (standard Bluetooth)"
        }
    }

    func toMilliseconds(_ raw: UInt16) -> Double {
        switch self {
        case .milliseconds: return Double(raw)
        case .bluetooth1024: return Double(raw) * 1000.0 / 1024.0
        }
    }
}

/// User preference: force a unit or let the calibrator decide.
enum RRUnitSetting: String, Codable, CaseIterable, Identifiable {
    case auto
    case milliseconds
    case bluetooth1024

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Automatycznie"
        case .milliseconds: return RRUnit.milliseconds.label
        case .bluetooth1024: return RRUnit.bluetooth1024.label
        }
    }
}

/// Works out the RR unit by comparing the sum of raw RR values with elapsed clock time.
///
/// While the sensor is worn and still, every beat is reported once, so over a long stretch
/// `sum(raw) / elapsed_ms` is about 1.000 for milliseconds and about 1.024 for 1/1024 s.
/// Stretches are broken by gaps, lost contact or runs of empty packets (dropped beats),
/// because those would bias the ratio.
struct RRUnitCalibrator {
    static let minimumStretch: TimeInterval = 60
    static let decisionElapsed: TimeInterval = 300
    static let maxPacketGap: TimeInterval = 2.5
    static let maxEmptyPackets = 3

    private(set) var committedRaw: Double = 0
    private(set) var committedElapsed: TimeInterval = 0

    private var pendingRaw: Double = 0
    private var pendingElapsed: TimeInterval = 0
    private var emptyStreak = 0
    private var lastTimestamp: Date?

    mutating func add(timestamp: Date, rrRaw: [UInt16], contact: SensorContact) {
        guard contact.isUsable else {
            resetPending(keepTimestamp: false)
            return
        }
        guard let last = lastTimestamp else {
            // The first packet's beats started before we were listening.
            lastTimestamp = timestamp
            return
        }
        let dt = timestamp.timeIntervalSince(last)
        lastTimestamp = timestamp
        guard dt > 0, dt <= Self.maxPacketGap else {
            commitPendingIfLongEnough()
            resetPending(keepTimestamp: true)
            return
        }

        pendingElapsed += dt
        pendingRaw += rrRaw.reduce(0) { $0 + Double($1) }

        if rrRaw.isEmpty {
            emptyStreak += 1
            if emptyStreak >= Self.maxEmptyPackets {
                // Beats were dropped; this stretch is unreliable.
                resetPending(keepTimestamp: true)
            }
        } else {
            emptyStreak = 0
        }

        if pendingElapsed >= Self.minimumStretch * 2 {
            commitPendingIfLongEnough()
            resetPending(keepTimestamp: true)
        }
    }

    /// Ratio including the stretch in progress, for display.
    var ratio: Double? {
        let elapsed = committedElapsed + (pendingElapsed >= Self.minimumStretch ? pendingElapsed : 0)
        let raw = committedRaw + (pendingElapsed >= Self.minimumStretch ? pendingRaw : 0)
        guard elapsed >= Self.minimumStretch else { return nil }
        return raw / (elapsed * 1000)
    }

    /// Clean seconds seen so far, including a stretch still too short to count.
    var collectedSeconds: TimeInterval { committedElapsed + pendingElapsed }

    var usableSeconds: TimeInterval {
        committedElapsed + (pendingElapsed >= Self.minimumStretch ? pendingElapsed : 0)
    }

    /// A confident answer once enough clean data has been seen, otherwise nil.
    var detectedUnit: RRUnit? {
        guard usableSeconds >= Self.decisionElapsed, let ratio else { return nil }
        // Outside this band the data is too noisy to tell (missed beats, motion).
        guard (0.97...1.06).contains(ratio) else { return nil }
        return ratio < 1.012 ? .milliseconds : .bluetooth1024
    }

    private mutating func commitPendingIfLongEnough() {
        guard pendingElapsed >= Self.minimumStretch else { return }
        committedRaw += pendingRaw
        committedElapsed += pendingElapsed
    }

    private mutating func resetPending(keepTimestamp: Bool) {
        pendingRaw = 0
        pendingElapsed = 0
        emptyStreak = 0
        if !keepTimestamp { lastTimestamp = nil }
    }
}
