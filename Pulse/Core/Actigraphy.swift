import Foundation

/// Wrist-angle actigraphy from the per-second gravity vector: van Hees et al. 2015
/// (PLoS ONE 10:e0142533) sustained inactivity bouts, with the GGIR defaults.
/// See docs/WHOOP5_DATA_AND_SLEEP.md §4.2.
enum Actigraphy {
    static let binSeconds: TimeInterval = 5
    static let binsPerMinute = 12
    /// A bin needs this many seconds with gravity to have an angle.
    static let minimumSecondsPerBin = 3
    /// van Hees 2015: no change in z-angle above 5° for at least 5 minutes.
    static let maxAngleChange = 5.0
    static let minimumBoutBins = 60

    struct Minute: Equatable {
        /// At least half of the minute's 5 s bins lie inside a sustained inactivity bout.
        var immobile: Bool
        /// At least half of the minute's 5 s bins have an angle.
        var motionKnown: Bool
        /// Fraction of bins with an angle that are outside a bout (0 still … 1 moving).
        var movingFraction: Double?
        /// Mean firmware dynamic acceleration, g. Display and tuning only.
        var dyn: Double?
    }

    /// Median z-angle per 5 s bin counted from `start`; nil when a bin has too few seconds with gravity.
    static func fiveSecondMedians(_ samples: [BandSample], start: Date, bins: Int) -> [Double?] {
        var angles = [[Double]](repeating: [], count: bins)
        let t0 = start.timeIntervalSince1970
        for s in samples {
            guard let a = s.zAngle else { continue }
            let k = Int(((s.t - t0) / binSeconds).rounded(.down))
            if k >= 0, k < bins { angles[k].append(a) }
        }
        return angles.map { $0.count >= minimumSecondsPerBin ? Stats.median($0) : nil }
    }

    /// True for every bin inside a run of at least `minimumBoutBins` consecutive known bins whose
    /// neighbouring angles differ by at most `maxAngleChange`. A missing angle breaks a run.
    static func sustainedInactivity(_ angles: [Double?]) -> [Bool] {
        var immobile = [Bool](repeating: false, count: angles.count)
        var runStart: Int?
        func close(_ end: Int) {
            if let s = runStart, end - s >= minimumBoutBins { for k in s..<end { immobile[k] = true } }
            runStart = nil
        }
        for k in angles.indices {
            guard let a = angles[k] else { close(k); continue }
            if runStart != nil, let prev = angles[k - 1], abs(a - prev) <= maxAngleChange { continue }
            close(k)
            runStart = k
        }
        close(angles.count)
        return immobile
    }

    /// Per-minute motion for `count` 1-minute epochs from `start`.
    static func minutes(_ samples: [BandSample], start: Date, count: Int) -> [Minute] {
        let angles = fiveSecondMedians(samples, start: start, bins: count * binsPerMinute)
        let still = sustainedInactivity(angles)
        var dynSum = [Double](repeating: 0, count: count)
        var dynCount = [Int](repeating: 0, count: count)
        let t0 = start.timeIntervalSince1970
        for s in samples {
            guard let d = s.dynAccelG else { continue }
            let e = Int(((s.t - t0) / 60).rounded(.down))
            if e >= 0, e < count { dynSum[e] += Double(d); dynCount[e] += 1 }
        }
        return (0..<count).map { e in
            let bins = (e * binsPerMinute)..<((e + 1) * binsPerMinute)
            let known = bins.filter { angles[$0] != nil }
            let stillBins = bins.filter { still[$0] }.count
            let half = binsPerMinute / 2
            return Minute(
                immobile: stillBins >= half,
                motionKnown: known.count >= half,
                movingFraction: known.isEmpty ? nil : Double(known.count - known.filter { still[$0] }.count) / Double(known.count),
                dyn: dynCount[e] > 0 ? dynSum[e] / Double(dynCount[e]) : nil
            )
        }
    }
}
