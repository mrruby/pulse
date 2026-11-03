import Foundation

/// The main sleep period of each night from the band's own state, for creating one sleep session
/// per night from band history (docs/WHOOP5_DATA_AND_SLEEP.md §4.3). The band state only picks the
/// window; sleep and wake inside it come from `SleepAnalyzer.analyze(band:start:end:)`.
enum BandNights {
    /// OpenStrap: the band's SLEEP state lags real onset by about 10 minutes, so widen generously.
    static let leadIn: TimeInterval = 20 * 60
    static let leadOut: TimeInterval = 10 * 60

    /// Longest band-state sleep period per noon-to-noon night, widened by `leadIn` and `leadOut`.
    static func detect(_ samples: [BandSample], calendar: Calendar = .current) -> [DateInterval] {
        var longest: [Date: DateInterval] = [:]
        for p in periods(samples) {
            let night = calendar.startOfDay(for: p.start.addingTimeInterval(-12 * 3600))
            if let best = longest[night], best.duration >= p.duration { continue }
            longest[night] = p
        }
        return longest.values.sorted { $0.start < $1.start }.map {
            DateInterval(start: $0.start.addingTimeInterval(-leadIn), end: $0.end.addingTimeInterval(leadOut))
        }
    }

    /// Ported from LeonardSEO/wearable5.0 `Whoop5Experimental.sleepPeriods` (MIT, see THIRD_PARTY_NOTICES.md):
    /// a second is asleep when the band state is SLEEP, smoothed by a majority vote over a centred
    /// `smoothS` window; smoothed-asleep seconds at most `maxGapS` apart form one period, and periods
    /// shorter than `minDurationS` are dropped. Each interval ends one second after its last asleep second.
    static func periods(_ samples: [BandSample], smoothS: Int = 300, maxGapS: Int = 600, minDurationS: Int = 1200) -> [DateInterval] {
        var rows = samples.map { (t: Int($0.t.rounded(.down)), asleep: $0.bandState == 2) }
        rows.sort { $0.t < $1.t }
        var unique: [(t: Int, asleep: Bool)] = []
        unique.reserveCapacity(rows.count)
        for r in rows where unique.last?.t != r.t { unique.append(r) }
        rows = unique

        let n = rows.count, half = smoothS / 2
        var prefix = [Int](repeating: 0, count: n + 1)
        for (i, r) in rows.enumerated() { prefix[i + 1] = prefix[i] + (r.asleep ? 1 : 0) }
        var spans: [(start: Int, end: Int)] = []
        var lo = 0, hi = 0
        for r in rows {
            while rows[lo].t < r.t - half { lo += 1 }
            while hi < n && rows[hi].t <= r.t + half { hi += 1 }
            guard 2 * (prefix[hi] - prefix[lo]) > hi - lo else { continue }
            if let last = spans.last, r.t - last.end <= maxGapS {
                spans[spans.count - 1].end = r.t
            } else {
                spans.append((r.t, r.t))
            }
        }
        return spans.filter { $0.end - $0.start + 1 >= minDurationS }.map {
            DateInterval(start: Date(timeIntervalSince1970: Double($0.start)), end: Date(timeIntervalSince1970: Double($0.end + 1)))
        }
    }
}
