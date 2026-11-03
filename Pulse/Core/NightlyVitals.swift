import Foundation

/// Nightly HRV, respiration, skin temperature and SpO2 from per-second band history.
/// See docs/WHOOP5_DATA_AND_SLEEP.md §4.8–4.10. None of this is validated against a reference.
struct NightlyVitals: Equatable {
    /// Median of qualifying 5-minute RMSSD windows, ms.
    var rmssd: Double?
    /// Mean of the same windows, ms.
    var rmssdMean: Double?
    var sdnn: Double?
    var hrvWindows: [TimePoint] = []
    /// Lag-1 autocorrelation of successive differences while asleep; −0.5 is pure white noise.
    var rrJitterACF1: Double?
    var respiratoryRate: Double?
    var skinTempC: Double?
    var spo2: Double?

    static let windowMinutes = 5
    /// A 5-minute window counts when at least this many of its minutes are asleep and immobile.
    static let quietMinutesPerWindow = 4
    static let minimumRespiratoryWindows = 30
    static let respiratoryRange: ClosedRange<Double> = 8...25 // NOOP's clamp
    static let skinRange: ClosedRange<Double> = 28...42 // NOOP's worn range
    static let skinSettleMinutes = 30
    static let minimumSkinMinutes = 120

    /// `states` and `motion` are per 1-minute epoch from `start`; `sleep` is onset...final wake.
    static func compute(band: [BandSample], start: Date, states: [SleepState], motion: [Actigraphy.Minute], sleep: ClosedRange<Int>) -> NightlyVitals {
        let epoch = SleepAnalyzer.epoch
        func time(_ e: Int) -> Date { start.addingTimeInterval(Double(e) * epoch) }
        func epochIndex(_ t: Date) -> Int { Int((t.timeIntervalSince(start) / epoch).rounded(.down)) }
        let from = time(sleep.lowerBound), to = time(sleep.upperBound + 1)
        let night = band.filter { $0.t >= from.timeIntervalSince1970 && $0.t < to.timeIntervalSince1970 }
        let runs = adjacentRuns(night)

        let quietWindow: [Bool] = stride(from: sleep.lowerBound, through: sleep.upperBound, by: windowMinutes).map { first in
            (first..<min(first + windowMinutes, sleep.upperBound + 1))
                .filter { states[$0] == .asleep && motion[$0].immobile }.count >= quietMinutesPerWindow
        }
        func isQuiet(_ t: Date) -> Bool {
            let e = epochIndex(t)
            guard sleep.contains(e) else { return false }
            return quietWindow[(e - sleep.lowerBound) / windowMinutes]
        }

        var v = NightlyVitals()
        let used = zip(hrvWindows(runs, from: from, to: to), quietWindow).compactMap { window, quiet in quiet ? window : nil }
        v.rmssd = Stats.median(used.map(\.rmssd))
        v.rmssdMean = Stats.mean(used.map(\.rmssd))
        v.sdnn = Stats.median(used.compactMap(\.sdnn))
        v.hrvWindows = used.map { TimePoint(t: $0.start, v: $0.rmssd) }

        let asleepRuns = runs.flatMap { run in split(run) { states[epochIndex($0.t)] == .asleep } }
        v.rrJitterACF1 = acf1(asleepRuns)

        var rates: [Double] = []
        for run in runs {
            for w in respiratoryRate(run.map { Int($0.ms) }) where w.beats >= 20 {
                guard let rate = w.breathsPerMin, isQuiet(run[0].t.addingTimeInterval((w.startS + w.endS) / 2)) else { continue }
                rates.append(rate)
            }
        }
        if rates.count >= minimumRespiratoryWindows, let median = Stats.median(rates) {
            v.respiratoryRate = min(respiratoryRange.upperBound, max(respiratoryRange.lowerBound, median))
        }

        let skinFrom = sleep.lowerBound + skinSettleMinutes
        if skinFrom <= sleep.upperBound {
            var sums = [Double](repeating: 0, count: sleep.upperBound + 1), counts = [Int](repeating: 0, count: sleep.upperBound + 1)
            for s in night {
                guard let c = s.skinTempC, skinRange.contains(c) else { continue }
                let e = epochIndex(s.date)
                if e >= skinFrom, e <= sleep.upperBound, states[e] == .asleep { sums[e] += c; counts[e] += 1 }
            }
            let minutes = (skinFrom...sleep.upperBound).compactMap { counts[$0] >= SleepAnalyzer.minimumSamplesPerEpoch ? sums[$0] / Double(counts[$0]) : nil }
            if minutes.count >= minimumSkinMinutes { v.skinTempC = Stats.mean(minutes) }
        }

        let spo2 = night.compactMap { $0.spo2.map(Double.init) }
        if spo2.count >= 5 { v.spo2 = Stats.median(spo2) }
        return v
    }

    // MARK: - R-R adjacency (§4.8)

    /// Beats split into runs in which each beat directly follows the previous one. Beats in one record
    /// are adjacent; across records they are adjacent only if no unreported beat could fit between them,
    /// i.e. the records' whole seconds differ by at most ceil(rr / 1000).
    static func adjacentRuns(_ samples: [BandSample]) -> [[RRBeat]] {
        var runs: [[RRBeat]] = []
        var current: [RRBeat] = []
        var lastSecond: Double?
        for s in samples where !s.rrMs.isEmpty {
            let second = s.t.rounded(.down)
            for (j, rr) in s.rrMs.enumerated() {
                let ms = Double(rr)
                var adjacent = j > 0
                if j == 0, let last = lastSecond {
                    let gap = second - last
                    adjacent = gap >= 0 && gap <= (ms / 1000).rounded(.up)
                }
                if !adjacent, !current.isEmpty { runs.append(current); current = [] }
                current.append(RRBeat(t: s.date, ms: ms))
            }
            lastSecond = second
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// Splits a run wherever `keep` is false, dropping those beats.
    static func split(_ run: [RRBeat], keep: (RRBeat) -> Bool) -> [[RRBeat]] {
        run.split(whereSeparator: { !keep($0) }).map(Array.init)
    }

    /// Windows of `length` from `from`, one entry per window (nil without `minimumDiffs` clean differences).
    /// Differences are only taken inside a run.
    static func hrvWindows(_ runs: [[RRBeat]], from: Date, to: Date, length: TimeInterval = 300, minimumDiffs: Int = 100) -> [HRV.Window?] {
        let count = max(0, Int((to.timeIntervalSince(from) / length).rounded(.up)))
        var diffs = [[Double]](repeating: [], count: count)
        var beats = [[RRBeat]](repeating: [], count: count)
        func index(_ t: Date) -> Int? {
            let i = Int((t.timeIntervalSince(from) / length).rounded(.down))
            return i >= 0 && i < count ? i : nil
        }
        for run in runs {
            for i in run.indices {
                guard let w = index(run[i].t) else { continue }
                beats[w].append(run[i])
                if i > 0, index(run[i - 1].t) == w, let d = HRV.cleanDifference(run[i - 1].ms, run[i].ms) { diffs[w].append(d) }
            }
        }
        return (0..<count).map { w in
            guard diffs[w].count >= minimumDiffs,
                  let meanRR = Stats.mean(beats[w].map(\.ms).filter { HRV.plausibleRR.contains($0) }) else { return nil }
            let rmssd = (diffs[w].reduce(0) { $0 + $1 * $1 } / Double(diffs[w].count)).squareRoot()
            return HRV.Window(start: from.addingTimeInterval(Double(w) * length), rmssd: rmssd, sdnn: HRV.sdnn(beats[w][...]), meanRR: meanRR)
        }
    }

    /// Lag-1 autocorrelation of clean successive differences, pairing only differences of
    /// consecutive beat pairs. OpenStrap reports −0.43 to −0.52 on every WHOOP 5/MG night (docs §3.3).
    static func acf1(_ runs: [[RRBeat]], minimumDiffs: Int = 30) -> Double? {
        var segments: [[Double]] = []
        for run in runs {
            var segment: [Double] = []
            for i in run.indices.dropFirst() {
                if let d = HRV.cleanDifference(run[i - 1].ms, run[i].ms) {
                    segment.append(d)
                } else if !segment.isEmpty {
                    segments.append(segment)
                    segment = []
                }
            }
            if !segment.isEmpty { segments.append(segment) }
        }
        let all = segments.flatMap { $0 }
        guard all.count >= minimumDiffs, let m = Stats.mean(all) else { return nil }
        let variance = all.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(all.count)
        var covariance = 0.0, pairs = 0
        for s in segments where s.count >= 2 {
            for k in 1..<s.count { covariance += (s[k - 1] - m) * (s[k] - m); pairs += 1 }
        }
        guard pairs > 0, variance > 0 else { return nil }
        return covariance / Double(pairs) / variance
    }

    // MARK: - Respiratory rate (§4.9)

    struct RespiratoryWindow: Equatable {
        var startS: Double, endS: Double, beats: Int
        var breathsPerMin: Double?, peakFraction: Double?
    }

    /// Breaths per minute from respiratory sinus arrhythmia in one contiguous R-R run (ms).
    /// Ported from LeonardSEO/wearable5.0 `Whoop5Experimental.respiratoryRate` (MIT, see
    /// THIRD_PARTY_NOTICES.md): per `windowS` of beat time, resample at `fs`, detrend, Hann window,
    /// direct DFT from `loHz` to min(`hiHz`, half the beat rate) with power weighted by f².
    static func respiratoryRate(_ rrMs: [Int], windowS: Double = 60, fs: Double = 4, loHz: Double = 0.1,
                                hiHz: Double = 0.5, stepHz: Double = 0.005) -> [RespiratoryWindow] {
        var rr: [Int] = [], previous: Int?
        for x in rrMs where (300...2000).contains(x) {
            if previous == nil || abs(x - previous!) < 200 { rr.append(x) }
            previous = x
        }
        var times: [Double] = [], acc = 0.0
        for x in rr { acc += Double(x) / 1000; times.append(acc) }
        var out: [RespiratoryWindow] = [], start = 0.0, i = 0
        while let lastT = times.last, start + windowS <= lastT {
            let end = start + windowS
            while i < times.count && times[i] < start { i += 1 }
            var j = i
            while j < times.count && times[j] < end { j += 1 }
            let st = Array(times[i..<j]), sv = rr[i..<j].map(Double.init)
            var rate: Double?, fraction: Double?
            if Double(st.count) >= max(4, windowS / 3) {
                let n = Int(windowS * fs)
                var ys: [Double] = [], k = 0
                for m in 0..<n {
                    var q = start + Double(m) / fs
                    while k < st.count - 2 && st[k + 1] < q { k += 1 }
                    let t0 = st[k], t1 = st[k + 1], v0 = sv[k], v1 = sv[k + 1]
                    q = min(max(q, t0), t1)
                    ys.append(t1 > t0 ? v0 + (v1 - v0) * (q - t0) / (t1 - t0) : v0)
                }
                let mean = ys.reduce(0, +) / Double(n), xm = Double(n - 1) / 2
                var num = 0.0, den = 0.0
                for m in 0..<n {
                    num += (Double(m) - xm) * (ys[m] - mean)
                    den += (Double(m) - xm) * (Double(m) - xm)
                }
                let slope = num / den
                for m in 0..<n {
                    let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(m) / Double(n - 1))
                    ys[m] = (ys[m] - mean - slope * (Double(m) - xm)) * hann
                }
                let top = min(hiHz, 0.5 * Double(st.count) / windowS)
                var bestF: Double?, bestP = -1.0, total = 0.0, s = 0
                while loHz + Double(s) * stepHz <= top + 1e-9 {
                    let f = loHz + Double(s) * stepHz, w = 2 * Double.pi * f / fs
                    var re = 0.0, im = 0.0
                    for (m, y) in ys.enumerated() {
                        re += y * cos(w * Double(m))
                        im += y * sin(w * Double(m))
                    }
                    let p = (re * re + im * im) * f * f
                    total += p
                    if p > bestP { bestF = f; bestP = p }
                    s += 1
                }
                if let f = bestF, total > 0 { rate = f * 60; fraction = bestP / total }
            }
            out.append(RespiratoryWindow(startS: start, endS: end, beats: st.count, breathsPerMin: rate, peakFraction: fraction))
            start = end
        }
        return out
    }
}
