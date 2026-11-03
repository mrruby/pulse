import Foundation

enum HeartRateMinutes {
    /// Per-minute mean heart rate from the band's 1 Hz history. A minute needs at least
    /// `minimumSeconds` seconds with a reading; minutes inside `excluding` are skipped
    /// (runs write their own heart rate into their workout).
    static func aggregate(_ samples: [BandSample], excluding: [DateInterval] = [], minimumSeconds: Int = 20) -> [TimePoint] {
        var sums: [Int: (total: Int, count: Int)] = [:]
        for s in samples {
            guard let hr = s.hr else { continue }
            let minute = Int((s.t / 60).rounded(.down)) * 60
            sums[minute, default: (0, 0)].total += hr
            sums[minute, default: (0, 0)].count += 1
        }
        return sums.keys.sorted().compactMap { minute in
            guard let bucket = sums[minute], bucket.count >= minimumSeconds else { return nil }
            let start = Date(timeIntervalSince1970: Double(minute))
            let interval = DateInterval(start: start, duration: 60)
            guard !excluding.contains(where: { $0.intersects(interval) && $0.intersection(with: interval)!.duration > 0 }) else { return nil }
            return TimePoint(t: start, v: Double(bucket.total) / Double(bucket.count))
        }
    }
}
