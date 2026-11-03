import Foundation

/// One heart-rate notification as recorded.
struct HRSample: Codable, Equatable {
    var t: Date
    var bpm: Int
    var contact: SensorContact
    /// RR intervals as sent on the wire; convert with the session's `RRUnit`.
    var rrRaw: [UInt16]
}

/// One beat-to-beat interval in milliseconds, stamped with the time its packet arrived.
struct RRBeat: Equatable {
    var t: Date
    var ms: Double
}

/// One GPS fix as recorded (unfiltered).
struct LocationSample: Codable, Equatable {
    var t: Date
    var lat: Double
    var lon: Double
    var alt: Double
    var hAcc: Double
    var vAcc: Double
    var speed: Double
}

/// A (time, value) point used for charts.
struct TimePoint: Codable, Equatable, Identifiable {
    var t: Date
    var v: Double
    var id: Date { t }
}

extension Array where Element == HRSample {
    func beats(unit: RRUnit) -> [RRBeat] {
        var out: [RRBeat] = []
        out.reserveCapacity(count)
        for sample in self where sample.contact.isUsable {
            for raw in sample.rrRaw {
                out.append(RRBeat(t: sample.t, ms: unit.toMilliseconds(raw)))
            }
        }
        return out
    }
}

enum Stats {
    static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double? {
        percentile(values, 0.5)
    }

    /// Linear-interpolated percentile, `p` in 0...1.
    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        if sorted.count == 1 { return sorted[0] }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Swift.min(lower + 1, sorted.count - 1)
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }

    static func standardDeviation(_ values: [Double]) -> Double? {
        guard values.count >= 2, let m = mean(values) else { return nil }
        let variance = values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count - 1)
        return variance.squareRoot()
    }
}
