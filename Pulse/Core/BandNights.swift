import Foundation

/// The main sleep of each night from the band's own state, for creating one sleep session per
/// night from band history (docs/WHOOP5_DATA_AND_SLEEP.md §4.3). The band state only picks the
/// window; sleep and wake inside it come from `SleepAnalyzer.analyze(band:start:end:)`.
enum BandNights {
    /// OpenStrap: the band's SLEEP state lags real onset by about 10 minutes, so widen generously.
    static let leadIn: TimeInterval = 20 * 60
    static let leadOut: TimeInterval = 10 * 60
    /// Band sleep periods at most this far apart belong to the same night, so going back to sleep
    /// after getting up extends the night instead of being dropped.
    static let maxWakeGap: TimeInterval = 90 * 60

    /// When a night counts as finished (see `isFinished`).
    static let upWindow: TimeInterval = 15 * 60
    /// In the `upWindow` after the last sleep period, at most this much may be the band's STILL or SLEEP state.
    static let maxLyingInUpWindow: TimeInterval = 5 * 60
    /// Finished regardless of state once the band has recorded this long past the widened window.
    static let fallbackSettle: TimeInterval = 30 * 60

    struct Night: Equatable {
        /// Start of the calendar day of the evening: the night's noon-to-noon identity.
        var key: Date
        /// Band-state sleep periods of this night, oldest first (not widened).
        var periods: [DateInterval]

        /// The window given to the analysis: `leadIn` before the first period to `leadOut` after the last.
        var window: DateInterval {
            DateInterval(start: periods[0].start.addingTimeInterval(-leadIn), end: periods[periods.count - 1].end.addingTimeInterval(leadOut))
        }

        /// One second after the band's last SLEEP second of the night.
        var lastSleepEnd: Date { periods[periods.count - 1].end }
    }

    /// The noon-to-noon night a moment belongs to.
    static func key(for date: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: date.addingTimeInterval(-12 * 3600))
    }

    /// One night per noon-to-noon window: band sleep periods less than `maxWakeGap` apart are grouped,
    /// a group belongs to the night of its longest period, and each night keeps its group with the
    /// most sleep. Pass samples reaching about 12 hours past a window on both sides, so a night is
    /// not cut at noon.
    static func nights(_ samples: [BandSample], calendar: Calendar = .current) -> [Night] {
        var groups: [[DateInterval]] = []
        for p in periods(samples) {
            if let last = groups.last?.last, p.start.timeIntervalSince(last.end) <= maxWakeGap {
                groups[groups.count - 1].append(p)
            } else {
                groups.append([p])
            }
        }
        var best: [Date: Night] = [:]
        for group in groups {
            let longest = group.max { $0.duration < $1.duration }!
            let night = Night(key: key(for: longest.start, calendar: calendar), periods: group)
            if let current = best[night.key], sleep(current) >= sleep(night) { continue }
            best[night.key] = night
        }
        return best.values.sorted { $0.key < $1.key }
    }

    /// The widened window of each night (see `nights`).
    static func detect(_ samples: [BandSample], calendar: Calendar = .current) -> [DateInterval] {
        nights(samples, calendar: calendar).map(\.window)
    }

    /// True once the night can't change any more unless she goes back to sleep: the band has
    /// recorded `upWindow` (15 min) past its last SLEEP and spent no more than `maxLyingInUpWindow`
    /// of it lying still (STILL or SLEEP), i.e. she got up. Seconds without a record count as up
    /// (the band was off the wrist). As a fallback a night is finished once the band has recorded
    /// `fallbackSettle` past the widened window, whatever the state.
    ///
    /// 15 minutes also keeps detection stable: a period only grows if SLEEP returns within
    /// `periods`' 10-minute gap plus half its 5-minute vote, which is 12.5 minutes.
    static func isFinished(_ night: Night, samples: [BandSample], newest: Double) -> Bool {
        if newest >= night.window.end.timeIntervalSince1970 + fallbackSettle { return true }
        let from = night.lastSleepEnd.timeIntervalSince1970, to = from + upWindow
        guard newest >= to else { return false }
        var lying = Set<Int>()
        for s in samples where s.t >= from && s.t < to && (s.bandState == 1 || s.bandState == 2) {
            lying.insert(Int(s.t.rounded(.down)))
        }
        return Double(lying.count) <= maxLyingInUpWindow
    }

    private static func sleep(_ night: Night) -> TimeInterval {
        night.periods.reduce(0) { $0 + $1.duration }
    }

    // MARK: - Importing

    /// A band night already saved as a sleep session.
    struct Stored: Equatable {
        var id: String
        var start: Date
        var end: Date
    }

    enum Action: Equatable {
        case create(DateInterval)
        /// Grow a stored night to this window (she went back to sleep).
        case update(id: String, DateInterval)

        var window: DateInterval {
            switch self {
            case .create(let w), .update(_, let w): return w
            }
        }
    }

    /// What a finished night needs: nothing, a new session, or a bigger window for the session it
    /// already has. A stored night belongs to `night` if it overlaps it or has the same key. It is
    /// never shrunk and never gets a twin; a key in `importedKeys` without a stored session was
    /// deleted on purpose and stays deleted.
    static func action(for night: Night, stored: [Stored], importedKeys: Set<Date>, calendar: Calendar = .current) -> Action? {
        guard let target = storedNight(for: night, in: stored, calendar: calendar) else {
            return importedKeys.contains(night.key) ? nil : .create(night.window)
        }
        let window = night.window
        let grown = DateInterval(start: min(target.start, window.start), end: max(target.end, window.end))
        guard grown.start < target.start.addingTimeInterval(-60) || grown.end > target.end.addingTimeInterval(60) else { return nil }
        return .update(id: target.id, grown)
    }

    /// The stored session of this night: the one overlapping it most, else one with the same key.
    static func storedNight(for night: Night, in stored: [Stored], calendar: Calendar = .current) -> Stored? {
        let window = night.window
        func overlap(_ s: Stored) -> TimeInterval { min(s.end, window.end).timeIntervalSince(max(s.start, window.start)) }
        let mine = stored.filter { overlap($0) > 0 || key(for: $0.start.addingTimeInterval(leadIn), calendar: calendar) == night.key }
        return mine.max { overlap($0) < overlap($1) }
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
