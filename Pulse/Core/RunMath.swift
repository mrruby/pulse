import Foundation

enum BiologicalSex: String, Codable, CaseIterable, Identifiable {
    case female
    case male
    var id: String { rawValue }
    var label: String {
        switch self {
        case .female: return "Kobieta"
        case .male: return "Mężczyzna"
        }
    }
}

enum Physiology {
    /// Tanaka et al. 2001: 208 − 0.7 × age. Validated across sexes; a measured max is better.
    static func estimatedMaxHR(age: Int) -> Int {
        Int((208 - 0.7 * Double(age)).rounded())
    }

    /// Banister TRIMP: minutes × HRR × weighting, with the sex-specific weighting
    /// 0.86·e^(1.67·HRR) for women and 0.64·e^(1.92·HRR) for men.
    static func trimp(hr: [HRSample], restingHR: Double, maxHR: Double, sex: BiologicalSex, excluding pauses: [DateInterval] = []) -> Double {
        guard maxHR > restingHR, hr.count >= 2 else { return 0 }
        let (a, b) = sex == .female ? (0.86, 1.67) : (0.64, 1.92)
        var total = 0.0
        for (prev, next) in zip(hr, hr.dropFirst()) {
            let dt = next.t.timeIntervalSince(prev.t)
            guard dt > 0, dt <= 5, prev.contact.isUsable else { continue }
            guard !pauses.contains(where: { $0.contains(prev.t) }) else { continue }
            let reserve = min(1, max(0, (Double(prev.bpm) - restingHR) / (maxHR - restingHR)))
            total += (dt / 60) * reserve * a * exp(b * reserve)
        }
        return total
    }
}

/// Five zones as % of max HR (50–60, 60–70, 70–80, 80–90, 90+). Zone 0 is below 50%.
struct HRZones: Equatable {
    var maxHR: Int

    static let lowerBounds: [Double] = [0, 0.5, 0.6, 0.7, 0.8, 0.9]
    static let names = ["Spoczynek", "Z1 Lekka", "Z2 Tlenowa", "Z3 Tempo", "Z4 Progowa", "Z5 Maks"]

    func zone(for bpm: Int) -> Int {
        let fraction = Double(bpm) / Double(max(maxHR, 1))
        return (Self.lowerBounds.lastIndex { fraction >= $0 }) ?? 0
    }

    func range(of zone: Int) -> ClosedRange<Int> {
        let low = Int((Self.lowerBounds[zone] * Double(maxHR)).rounded())
        let high = zone + 1 < Self.lowerBounds.count ? Int((Self.lowerBounds[zone + 1] * Double(maxHR)).rounded()) - 1 : maxHR
        return low...max(low, high)
    }

    /// Seconds spent in each zone (index 0...5).
    func secondsInZones(_ hr: [HRSample], excluding pauses: [DateInterval] = []) -> [Double] {
        var seconds = [Double](repeating: 0, count: Self.lowerBounds.count)
        for (prev, next) in zip(hr, hr.dropFirst()) {
            let dt = next.t.timeIntervalSince(prev.t)
            guard dt > 0, dt <= 5, prev.contact.isUsable else { continue }
            guard !pauses.contains(where: { $0.contains(prev.t) }) else { continue }
            seconds[zone(for: prev.bpm)] += dt
        }
        return seconds
    }
}

enum Geo {
    static func distance(_ a: LocationSample, _ b: LocationSample) -> Double {
        let r = 6_371_000.0
        let lat1 = a.lat * .pi / 180, lat2 = b.lat * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.lon - a.lon) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }
}

/// Turns raw GPS fixes into distance, suppressing jitter and glitches.
///
/// Rules: drop fixes with unknown or worse than 25 m horizontal accuracy; drop jumps faster
/// than 12 m/s; ignore fixes whose Doppler speed says she's standing still (< 0.6 m/s);
/// and only advance once the runner has moved at least half the accuracy radius (3–10 m).
/// Together these stop GPS jitter at traffic lights from adding distance. Shared by the
/// live display and the saved summary so both agree.
struct DistanceAccumulator {
    static let maxAccuracy = 25.0
    static let maxSpeed = 12.0
    static let stationarySpeed = 0.6

    private(set) var total: Double = 0
    private(set) var accepted: [LocationSample] = []
    /// (time, cumulative metres) after each accepted step, for splits and pace.
    private(set) var cumulative: [(t: Date, meters: Double)] = []
    private var anchor: LocationSample?

    /// Returns the distance added by this fix.
    @discardableResult
    mutating func add(_ fix: LocationSample) -> Double {
        guard fix.hAcc > 0, fix.hAcc <= Self.maxAccuracy else { return 0 }
        guard let last = anchor else {
            anchor = fix
            accepted.append(fix)
            cumulative.append((fix.t, total))
            return 0
        }
        let dt = fix.t.timeIntervalSince(last.t)
        guard dt > 0 else { return 0 }
        // speed < 0 means the phone has no valid speed; then only the step rule applies.
        if fix.speed >= 0, fix.speed < Self.stationarySpeed { return 0 }
        let d = Geo.distance(last, fix)
        guard d / dt <= Self.maxSpeed else { return 0 }
        let minimumStep = min(10, max(3, fix.hAcc * 0.5))
        guard d >= minimumStep else { return 0 }
        anchor = fix
        total += d
        accepted.append(fix)
        cumulative.append((fix.t, total))
        return d
    }

    /// Call on pause so the gap isn't counted as distance.
    mutating func breakTrack() {
        anchor = nil
    }

    /// Pace over the last `window` seconds, in seconds per km.
    func recentPace(window: TimeInterval = 30, now: Date) -> Double? {
        guard let last = cumulative.last, now.timeIntervalSince(last.t) < 15 else { return nil }
        guard let first = cumulative.last(where: { last.t.timeIntervalSince($0.t) >= window }) ?? cumulative.first else { return nil }
        let meters = last.meters - first.meters
        let seconds = last.t.timeIntervalSince(first.t)
        guard meters > 20, seconds > 5 else { return nil }
        return seconds / meters * 1000
    }
}

struct RunSplit: Codable, Equatable, Identifiable {
    var index: Int
    var meters: Double
    var seconds: Double
    var averageHR: Double?
    var id: Int { index }
    var pace: Double { seconds / meters * 1000 }
}

struct RunSummary: Codable, Equatable {
    var meters: Double
    var elapsedSeconds: Double
    var movingSeconds: Double
    var averageHR: Double?
    var maxHR: Int?
    var maxHRUsed: Int
    var restingHRUsed: Int
    var zoneSeconds: [Double]
    var trimp: Double
    var elevationGain: Double
    var splits: [RunSplit]
    var hrSeries: [TimePoint]
    var track: [LocationSample]

    var averagePace: Double? { meters > 50 ? movingSeconds / meters * 1000 : nil }
}

enum RunAnalyzer {
    static func analyze(
        hr: [HRSample],
        locations: [LocationSample],
        pauses: [DateInterval],
        start: Date,
        end: Date,
        maxHR: Int,
        restingHR: Int,
        sex: BiologicalSex
    ) -> RunSummary {
        func isPaused(_ t: Date) -> Bool { pauses.contains { $0.contains(t) } }

        var accumulator = DistanceAccumulator()
        var wasPaused = false
        for fix in locations where fix.t >= start && fix.t <= end {
            let paused = isPaused(fix.t)
            if paused {
                if !wasPaused { accumulator.breakTrack() }
                wasPaused = true
                continue
            }
            wasPaused = false
            accumulator.add(fix)
        }

        let pausedSeconds = pauses.reduce(0.0) { total, pause in
            guard let overlap = pause.intersection(with: DateInterval(start: start, end: max(start, end))) else { return total }
            return total + overlap.duration
        }
        let elapsed = end.timeIntervalSince(start)
        let moving = max(0, elapsed - pausedSeconds)

        let activeHR = hr.filter { $0.t >= start && $0.t <= end && $0.contact.isUsable && !isPaused($0.t) }
        let zones = HRZones(maxHR: maxHR)

        return RunSummary(
            meters: accumulator.total,
            elapsedSeconds: elapsed,
            movingSeconds: moving,
            averageHR: Stats.mean(activeHR.map { Double($0.bpm) }),
            maxHR: activeHR.map(\.bpm).max(),
            maxHRUsed: maxHR,
            restingHRUsed: restingHR,
            zoneSeconds: zones.secondsInZones(hr.filter { $0.t >= start && $0.t <= end }, excluding: pauses),
            trimp: Physiology.trimp(hr: hr.filter { $0.t >= start && $0.t <= end }, restingHR: Double(restingHR), maxHR: Double(maxHR), sex: sex, excluding: pauses),
            elevationGain: elevationGain(accumulator.accepted),
            splits: splits(cumulative: accumulator.cumulative, hr: activeHR, pauses: pauses),
            hrSeries: downsample(activeHR, every: 5),
            track: accumulator.accepted
        )
    }

    /// Whole-kilometre splits plus the final partial one, timed in moving time.
    static func splits(cumulative: [(t: Date, meters: Double)], hr: [HRSample], pauses: [DateInterval]) -> [RunSplit] {
        guard let first = cumulative.first, let last = cumulative.last, last.meters > 0 else { return [] }

        func movingTime(from a: Date, to b: Date) -> Double {
            guard b > a else { return 0 }
            let window = DateInterval(start: a, end: b)
            let paused = pauses.reduce(0.0) { $0 + ($1.intersection(with: window)?.duration ?? 0) }
            return window.duration - paused
        }

        var result: [RunSplit] = []
        var splitStart = first.t
        var splitStartMeters = 0.0
        var nextMark = 1000.0
        for (prev, next) in zip(cumulative, cumulative.dropFirst()) {
            while next.meters >= nextMark {
                let fraction = (nextMark - prev.meters) / max(next.meters - prev.meters, 0.001)
                let crossing = prev.t.addingTimeInterval(next.t.timeIntervalSince(prev.t) * fraction)
                result.append(split(index: result.count + 1, meters: nextMark - splitStartMeters, from: splitStart, to: crossing, hr: hr, movingTime: movingTime))
                splitStart = crossing
                splitStartMeters = nextMark
                nextMark += 1000
            }
        }
        let remaining = last.meters - splitStartMeters
        if remaining >= 50 {
            result.append(split(index: result.count + 1, meters: remaining, from: splitStart, to: last.t, hr: hr, movingTime: movingTime))
        }
        return result
    }

    private static func split(index: Int, meters: Double, from: Date, to: Date, hr: [HRSample], movingTime: (Date, Date) -> Double) -> RunSplit {
        let bpm = hr.filter { $0.t >= from && $0.t < to }.map { Double($0.bpm) }
        return RunSplit(index: index, meters: meters, seconds: movingTime(from, to), averageHR: Stats.mean(bpm))
    }

    /// Climb with 3 m hysteresis to ignore GPS altitude noise.
    static func elevationGain(_ track: [LocationSample]) -> Double {
        var gain = 0.0
        var reference: Double?
        for fix in track where fix.vAcc > 0 && fix.vAcc <= 20 {
            guard let ref = reference else { reference = fix.alt; continue }
            if fix.alt - ref >= 3 {
                gain += fix.alt - ref
                reference = fix.alt
            } else if ref - fix.alt >= 3 {
                reference = fix.alt
            }
        }
        return gain
    }

    static func downsample(_ hr: [HRSample], every seconds: TimeInterval) -> [TimePoint] {
        guard let first = hr.first else { return [] }
        var buckets: [Int: [Double]] = [:]
        for sample in hr {
            buckets[Int(sample.t.timeIntervalSince(first.t) / seconds), default: []].append(Double(sample.bpm))
        }
        return buckets.keys.sorted().compactMap { key in
            Stats.mean(buckets[key]!).map { TimePoint(t: first.t.addingTimeInterval(Double(key) * seconds), v: $0) }
        }
    }
}

/// Text for numbers shown to her. The app is Polish, so decimals use a comma whatever the phone's
/// region is (the same choice as `PL` in the UI).
enum Format {
    static let locale = Locale(identifier: "pl_PL")

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// "5 godz. 9 min", or "48 min" under an hour.
    static func hoursMinutes(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60) godz. \(m % 60) min" : "\(m) min"
    }

    static func pace(_ secondsPerKm: Double?) -> String {
        guard let p = secondsPerKm, p.isFinite, p > 0, p < 3600 else { return "–:––" }
        let s = Int(p.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Kilometres with two decimals: "5,24".
    static func km(_ meters: Double, locale: Locale = Format.locale) -> String {
        (meters / 1000).formatted(.number.precision(.fractionLength(2)).locale(locale))
    }

    enum PluralForm { case one, few, many }

    /// Which Polish plural a count takes: 1 noc, 2–4 noce (also 22–24…), otherwise nocy (5, 12–14, 25…).
    static func pluralForm(_ n: Int) -> PluralForm {
        if n == 1 { return .one }
        return (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? .few : .many
    }

    /// A count with its noun: "1 noc", "3 noce", "12 nocy".
    static func plural(_ n: Int, one: String, few: String, many: String) -> String {
        switch pluralForm(n) {
        case .one: return "\(n) \(one)"
        case .few: return "\(n) \(few)"
        case .many: return "\(n) \(many)"
        }
    }
}
