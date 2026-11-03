import Foundation

/// Time-domain HRV from RR intervals.
enum HRV {
    static let plausibleRR: ClosedRange<Double> = 300...2000
    /// Successive intervals differing by more than this fraction are treated as artefacts
    /// (missed or extra beats), not variability.
    static let maxSuccessiveChange = 0.20
    /// Beats further apart than this in arrival time are not successive (connection gap).
    static let maxBeatGap: TimeInterval = 3

    /// `current − previous` if both intervals are plausible and the change is not an artefact.
    static func cleanDifference(_ previous: Double, _ current: Double) -> Double? {
        guard plausibleRR.contains(previous), plausibleRR.contains(current) else { return nil }
        let diff = current - previous
        return abs(diff) <= maxSuccessiveChange * previous ? diff : nil
    }

    /// Successive differences that pass artefact filtering.
    static func successiveDifferences(_ beats: ArraySlice<RRBeat>) -> [Double] {
        var diffs: [Double] = []
        var previous: RRBeat?
        for beat in beats {
            defer { previous = beat }
            guard let prev = previous, beat.t.timeIntervalSince(prev.t) <= maxBeatGap,
                  let diff = cleanDifference(prev.ms, beat.ms) else { continue }
            diffs.append(diff)
        }
        return diffs
    }

    /// Root mean square of successive differences, in ms.
    static func rmssd(_ beats: ArraySlice<RRBeat>, minimumDiffs: Int = 20) -> Double? {
        let diffs = successiveDifferences(beats)
        guard diffs.count >= minimumDiffs else { return nil }
        let meanSquare = diffs.reduce(0) { $0 + $1 * $1 } / Double(diffs.count)
        return meanSquare.squareRoot()
    }

    /// Standard deviation of normal-to-normal intervals, in ms.
    static func sdnn(_ beats: ArraySlice<RRBeat>, minimumBeats: Int = 20) -> Double? {
        let plausible = beats.map(\.ms).filter { plausibleRR.contains($0) }
        guard let median = Stats.median(plausible) else { return nil }
        let normal = plausible.filter { abs($0 - median) <= 0.25 * median }
        guard normal.count >= minimumBeats else { return nil }
        return Stats.standardDeviation(normal)
    }

    struct Window: Equatable {
        var start: Date
        var rmssd: Double
        var sdnn: Double?
        var meanRR: Double
    }

    /// Non-overlapping windows (default 5 minutes) between `from` and `to`.
    /// A window counts only if it has at least `minimumDiffs` clean successive differences.
    static func windows(
        _ beats: [RRBeat],
        from: Date,
        to: Date,
        length: TimeInterval = 300,
        minimumDiffs: Int = 100
    ) -> [Window] {
        guard to > from, !beats.isEmpty else { return [] }
        var result: [Window] = []
        var index = beats.firstIndex { $0.t >= from } ?? beats.endIndex
        var windowStart = from
        while windowStart < to, index < beats.endIndex {
            let windowEnd = min(windowStart.addingTimeInterval(length), to)
            let startIndex = index
            while index < beats.endIndex, beats[index].t < windowEnd { index += 1 }
            let slice = beats[startIndex..<index]
            if let r = rmssd(slice, minimumDiffs: minimumDiffs),
               let meanRR = Stats.mean(slice.map(\.ms).filter { plausibleRR.contains($0) }) {
                result.append(Window(start: windowStart, rmssd: r, sdnn: sdnn(slice), meanRR: meanRR))
            }
            windowStart = windowEnd
        }
        return result
    }
}
