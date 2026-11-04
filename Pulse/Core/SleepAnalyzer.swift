import Foundation

enum SleepState: String, Codable {
    case awake
    case asleep
    case unknown
}

struct SleepSegment: Codable, Equatable, Identifiable {
    var start: Date
    var end: Date
    var state: SleepState
    var id: Date { start }
    var minutes: Double { end.timeIntervalSince(start) / 60 }
}

struct SleepSummary: Codable, Equatable {
    var inBedStart: Date
    var inBedEnd: Date
    var sleepOnset: Date?
    var finalWake: Date?
    var asleepMinutes: Double
    var awakeAfterOnsetMinutes: Double
    var unknownMinutes: Double
    var awakenings: Int
    var latencyMinutes: Double?
    var efficiency: Double?
    var averageSleepingHR: Double?
    /// Lowest 5-minute rolling average during sleep.
    var lowestHR: Double?
    /// Median of 5-minute RMSSD windows during sleep, ms.
    var rmssd: Double?
    /// Median of 5-minute SDNN windows during sleep, ms (Apple Health stores HRV as SDNN).
    var sdnn: Double?
    /// Fraction of in-bed minutes that had heart-rate data.
    var coverage: Double
    var segments: [SleepSegment]
    var hrPerMinute: [TimePoint]
    var hrvWindows: [TimePoint]

    // Optional, so meta.json files written before band analysis still decode.
    /// "band" (per-second band history) or "live" (heart-rate stream); nil in older summaries.
    var source: String? = nil
    /// Lowest 30-minute rolling average during sleep (≥ 90% coverage; Avram 2019 via OpenStrap).
    var lowestHR30: Double? = nil
    /// Mean of the 5-minute RMSSD windows, ms (the NOOP/OpenStrap headline; `rmssd` is the median).
    var rmssdMean: Double? = nil
    /// Lag-1 autocorrelation of successive R-R differences. Near −0.5 means beat-timing noise dominates RMSSD.
    var rrJitterACF1: Double? = nil
    /// Breaths per minute from R-R (respiratory sinus arrhythmia), 8–25.
    var respiratoryRate: Double? = nil
    /// Mean skin temperature from onset + 30 min, °C. Uncalibrated: compare nights only.
    var skinTempC: Double? = nil
    /// Experimental SpO2 median, %.
    var spo2: Double? = nil
    /// Per minute: fraction of 5 s bins outside a sustained inactivity bout (0 still … 1 moving).
    var movementPerMinute: [TimePoint]? = nil

    var inBedMinutes: Double { inBedEnd.timeIntervalSince(inBedStart) / 60 }
}

/// Sleep/wake in 1-minute epochs, from either the live heart-rate stream or per-second band history.
///
/// This is a heuristic, not a validated model.
///
/// **Live (heart rate only)**, `analyze(samples:unit:start:end:)`:
/// 1. Each epoch's HR is the mean of the samples in it (needs `minimumSamplesPerEpoch`).
/// 2. A 5-minute rolling median smooths it.
/// 3. A sleeping-HR baseline is the 20th percentile in a centred 91-minute window,
///    so it follows the normal overnight drift and survives awake bouts up to about an hour.
/// 4. An epoch is awake when smoothed HR exceeds the baseline by `max(7 bpm, 12%)`.
/// 5. Sleep onset is the first run of 10 asleep epochs; final wake ends the last such run.
///    Awake blips shorter than 2 minutes are merged into sleep, and data gaps up to
///    5 minutes between asleep epochs are filled.
///
/// Without motion data, wrist HR-only methods miss a lot of quiet wakefulness
/// (Walch et al. 2019 found HR alone caught only about a quarter to a third of wake epochs),
/// so treat awake time as a lower bound and don't infer sleep stages from this.
///
/// **Band history**, `analyze(band:start:end:)` (docs/WHOOP5_DATA_AND_SLEEP.md §4.4–4.5):
/// the same HR rule with the baseline taken from immobile epochs only, plus wrist-angle movement
/// (`Actigraphy`) with cardiac support, then Webster rescoring instead of blip merging. Minutes
/// without any heart-rate reading are unknown: a band lying off the wrist is perfectly still.
enum SleepAnalyzer {
    static let epoch: TimeInterval = 60
    static let minimumSamplesPerEpoch = 10
    static let baselineHalfWindow = 45
    static let onsetRun = 10
    static let minimumAwakeRun = 2
    static let maximumFilledGap = 5
    /// Fewer immobile epochs than this in the baseline window falls back to all epochs.
    static let minimumBaselineEpochs = 15

    static func analyze(samples: [HRSample], unit: RRUnit, start: Date, end: Date) -> SleepSummary {
        let count = epochCount(start: start, end: end)
        let epochHR = epochMeans(samples: samples, start: start, count: count)
        let smoothed = rollingMedian(epochHR, halfWindow: 2, minimumValues: 3)
        let baseline = rollingPercentile(epochHR, halfWindow: baselineHalfWindow, p: 0.2)

        var states: [SleepState] = (0..<count).map { i in
            guard let hr = smoothed[i], let base = baseline[i] else { return .unknown }
            return isHRUp(hr, baseline: base) ? .awake : .asleep
        }
        let sleep = bracketSleep(&states)
        if let sleep { mergeShortAwake(&states, range: sleep) }

        var summary = summarize(states: states, epochHR: epochHR, sleep: sleep, start: start, end: end)
        summary.source = "live"
        if let sleep {
            func time(_ index: Int) -> Date { start.addingTimeInterval(Double(index) * epoch) }
            let windows = HRV.windows(samples.beats(unit: unit), from: time(sleep.lowerBound), to: time(sleep.upperBound + 1))
            let sleepWindows = windows.filter { window in
                let i = Int(window.start.timeIntervalSince(start) / epoch)
                return states.indices.contains(i) && states[i] == .asleep
            }
            summary.rmssd = Stats.median(sleepWindows.map(\.rmssd))
            summary.sdnn = Stats.median(sleepWindows.compactMap(\.sdnn))
            summary.hrvWindows = sleepWindows.map { TimePoint(t: $0.start, v: $0.rmssd) }
        }
        return summary
    }

    /// Sleep from per-second band history (R18): `band` should cover [start, end).
    static func analyze(band: [BandSample], start: Date, end: Date) -> SleepSummary {
        let count = epochCount(start: start, end: end)
        let epochHR = epochMeans(band.lazy.compactMap { s in s.hr.map { (s.t, Double($0)) } }, start: start, count: count)
        let motion = Actigraphy.minutes(band, start: start, count: count)
        var states = bandStates(epochHR: epochHR, motion: motion)
        // A minute without a single heart-rate reading means the band was off the wrist (lying still
        // on the nightstand looks like deep sleep) or saw no pulse, so it is unknown, not asleep.
        let worn = wornEpochs(band, start: start, count: count)
        for e in states.indices where !worn[e] { states[e] = .unknown }
        websterRescore(&states)
        let sleep = bracketSleep(&states)

        var summary = summarize(states: states, epochHR: epochHR, sleep: sleep, start: start, end: end)
        summary.source = "band"
        summary.movementPerMinute = motion.enumerated().compactMap { e, m in
            m.motionKnown ? m.movingFraction.map { TimePoint(t: start.addingTimeInterval(Double(e) * epoch), v: $0) } : nil
        }
        if let sleep {
            let v = NightlyVitals.compute(band: band, start: start, states: states, motion: motion, sleep: sleep)
            summary.rmssd = v.rmssd
            summary.rmssdMean = v.rmssdMean
            summary.sdnn = v.sdnn
            summary.hrvWindows = v.hrvWindows
            summary.rrJitterACF1 = v.rrJitterACF1
            summary.respiratoryRate = v.respiratoryRate
            summary.skinTempC = v.skinTempC
            summary.spo2 = v.spo2
        }
        return summary
    }

    // MARK: - Band sleep/wake rule (§4.4)

    /// Awake when HR is up against a baseline from immobile epochs within ±45 min, or when the wrist
    /// moves with cardiac support (HR at or above the immobile median) or for a second minute running.
    /// The movement gate follows OpenStrap's published `bigMove && (hr >= hrMed || bigPrev)` rule.
    static func bandStates(epochHR: [Double?], motion: [Actigraphy.Minute]) -> [SleepState] {
        let smoothed = rollingMedian(epochHR, halfWindow: 2, minimumValues: 3)
        let still = epochHR.indices.map { motion[$0].immobile ? epochHR[$0] : nil }
        func baseline(_ p: Double) -> [Double?] {
            let fallback = rollingPercentile(epochHR, halfWindow: baselineHalfWindow, p: p)
            return zip(windowPercentile(still, halfWindow: baselineHalfWindow, p: p, minimumValues: minimumBaselineEpochs), fallback).map { $0 ?? $1 }
        }
        let base = baseline(0.2), median = baseline(0.5)
        let moving = motion.map { $0.motionKnown && !$0.immobile }

        return epochHR.indices.map { e in
            let movedBefore = e > 0 && moving[e - 1]
            guard let hr = epochHR[e], let smooth = smoothed[e] else {
                guard motion[e].motionKnown else { return .unknown }
                return moving[e] && movedBefore ? .awake : .asleep
            }
            let hrUp = base[e].map { isHRUp(smooth, baseline: $0) } ?? false
            let supported = movedBefore || median[e].map { hr >= $0 } ?? true
            return hrUp || (moving[e] && supported) ? .awake : .asleep
        }
    }

    /// Webster et al. 1982 (Sleep 5:389-399) rescoring as listed by Cole et al. 1992 (Sleep 15:461-469).
    /// Only turns sleep into wake, in one pass over the input's runs; `unknown` ends a run.
    /// a–c) after ≥ 4 / 10 / 15 min awake, the next 1 / 3 / 4 min of sleep are awake;
    /// d–e) ≤ 6 / ≤ 10 min of sleep between ≥ 10 / ≥ 20 min awake on both sides is awake.
    static func websterRescore(_ states: inout [SleepState]) {
        let runs = self.runs(states)
        for (r, run) in runs.enumerated() where run.state == .asleep {
            let before = r > 0 && runs[r - 1].state == .awake ? runs[r - 1].length : 0
            let after = r + 1 < runs.count && runs[r + 1].state == .awake ? runs[r + 1].length : 0
            let flip: Int
            if (run.length <= 6 && before >= 10 && after >= 10) || (run.length <= 10 && before >= 20 && after >= 20) {
                flip = run.length
            } else {
                flip = before >= 15 ? 4 : before >= 10 ? 3 : before >= 4 ? 1 : 0
            }
            for k in run.start..<(run.start + min(flip, run.length)) { states[k] = .awake }
        }
    }

    /// Per epoch: at least one band record in it has a heart rate.
    static func wornEpochs(_ band: [BandSample], start: Date, count: Int) -> [Bool] {
        var worn = [Bool](repeating: false, count: count)
        let t0 = start.timeIntervalSince1970
        for s in band where s.hr != nil {
            let e = Int(((s.t - t0) / epoch).rounded(.down))
            if e >= 0, e < count { worn[e] = true }
        }
        return worn
    }

    // MARK: - Shared steps

    static func epochCount(start: Date, end: Date) -> Int {
        max(1, Int((end.timeIntervalSince(start) / epoch).rounded(.up)))
    }

    static func isHRUp(_ hr: Double, baseline: Double) -> Bool {
        hr > baseline + max(7, 0.12 * baseline)
    }

    static func epochMeans(samples: [HRSample], start: Date, count: Int) -> [Double?] {
        let usable = samples.lazy
            .filter { $0.contact.isUsable && $0.bpm > 25 && $0.bpm < 230 }
            .map { ($0.t.timeIntervalSince1970, Double($0.bpm)) }
        return epochMeans(usable, start: start, count: count)
    }

    /// Mean of (unix time, bpm) readings per epoch; nil below `minimumSamplesPerEpoch`.
    static func epochMeans<S: Sequence>(_ readings: S, start: Date, count: Int) -> [Double?] where S.Element == (Double, Double) {
        var sums = [Double](repeating: 0, count: count)
        var counts = [Int](repeating: 0, count: count)
        let t0 = start.timeIntervalSince1970
        for (t, bpm) in readings {
            let i = Int((t - t0) / epoch)
            guard i >= 0, i < count else { continue }
            sums[i] += bpm
            counts[i] += 1
        }
        return (0..<count).map { counts[$0] >= minimumSamplesPerEpoch ? sums[$0] / Double(counts[$0]) : nil }
    }

    /// Onset is the first run of `onsetRun` asleep epochs and final wake the end of the last one.
    /// Sleep outside them becomes awake and short data gaps inside are filled. nil if there is no such run.
    static func bracketSleep(_ states: inout [SleepState]) -> ClosedRange<Int>? {
        guard let onset = firstRun(of: .asleep, length: onsetRun, in: states),
              let final = lastRun(of: .asleep, length: onsetRun, in: states), final >= onset else {
            for i in states.indices where states[i] == .asleep { states[i] = .awake }
            return nil
        }
        for i in 0..<onset where states[i] == .asleep { states[i] = .awake }
        for i in (final + 1)..<states.count where states[i] == .asleep { states[i] = .awake }
        fillShortGaps(&states, range: onset...final)
        return onset...final
    }

    static func summarize(states: [SleepState], epochHR: [Double?], sleep: ClosedRange<Int>?, start: Date, end: Date) -> SleepSummary {
        func time(_ index: Int) -> Date { start.addingTimeInterval(Double(index) * epoch) }
        let allRuns = runs(states)
        let segments = allRuns.map { SleepSegment(start: time($0.start), end: min(time($0.start + $0.length), end), state: $0.state) }

        let asleepIdx = states.indices.filter { states[$0] == .asleep }
        let unknownCount = states.filter { $0 == .unknown }.count
        var awakeAfterOnset = 0
        var awakenings = 0
        if let sleep {
            awakeAfterOnset = sleep.filter { states[$0] == .awake }.count
            // Onset and final wake are asleep, so every awake run here lies wholly inside.
            awakenings = allRuns.filter { $0.state == .awake && sleep.contains($0.start) && $0.length >= minimumAwakeRun }.count
        }
        let asleepSet = Set(asleepIdx)
        let known = states.count - unknownCount
        return SleepSummary(
            inBedStart: start,
            inBedEnd: end,
            sleepOnset: sleep.map { time($0.lowerBound) },
            finalWake: sleep.map { min(time($0.upperBound + 1), end) },
            asleepMinutes: Double(asleepIdx.count),
            awakeAfterOnsetMinutes: Double(awakeAfterOnset),
            unknownMinutes: Double(unknownCount),
            awakenings: awakenings,
            latencyMinutes: sleep.map { Double($0.lowerBound) },
            efficiency: known > 0 ? Double(asleepIdx.count) / Double(known) : nil,
            averageSleepingHR: Stats.mean(asleepIdx.compactMap { epochHR[$0] }),
            lowestHR: lowestRollingMean(epochHR, indices: asleepSet, length: 5),
            rmssd: nil,
            sdnn: nil,
            coverage: Double(epochHR.compactMap { $0 }.count) / Double(states.count),
            segments: segments,
            hrPerMinute: epochHR.enumerated().compactMap { i, hr in hr.map { TimePoint(t: time(i), v: $0) } },
            hrvWindows: [],
            lowestHR30: lowestRollingMean(epochHR, indices: asleepSet, length: 30, minimumCoverage: 0.9)
        )
    }

    // MARK: - Helpers

    static func runs(_ states: [SleepState]) -> [(state: SleepState, start: Int, length: Int)] {
        var out: [(state: SleepState, start: Int, length: Int)] = []
        for (i, s) in states.enumerated() {
            if let last = out.last, last.state == s {
                out[out.count - 1].length += 1
            } else {
                out.append((s, i, 1))
            }
        }
        return out
    }

    static func rollingMedian(_ values: [Double?], halfWindow: Int, minimumValues: Int) -> [Double?] {
        values.indices.map { i in
            guard values[i] != nil else { return nil }
            let window = values[max(0, i - halfWindow)...min(values.count - 1, i + halfWindow)].compactMap { $0 }
            return window.count >= minimumValues ? Stats.median(window) : nil
        }
    }

    /// Percentile in a centred window; nil where the window has fewer than `minimumValues` values.
    static func windowPercentile(_ values: [Double?], halfWindow: Int, p: Double, minimumValues: Int) -> [Double?] {
        values.indices.map { i in
            let window = values[max(0, i - halfWindow)...min(values.count - 1, i + halfWindow)].compactMap { $0 }
            return window.count >= minimumValues ? Stats.percentile(window, p) : nil
        }
    }

    /// Centred-window percentile, falling back to the whole night's when a window has under 15 values.
    static func rollingPercentile(_ values: [Double?], halfWindow: Int, p: Double) -> [Double?] {
        let global = Stats.percentile(values.compactMap { $0 }, p)
        return windowPercentile(values, halfWindow: halfWindow, p: p, minimumValues: 15).map { $0 ?? global }
    }

    static func firstRun(of state: SleepState, length: Int, in states: [SleepState]) -> Int? {
        var run = 0
        for (i, s) in states.enumerated() {
            run = s == state ? run + 1 : 0
            if run == length { return i - length + 1 }
        }
        return nil
    }

    static func lastRun(of state: SleepState, length: Int, in states: [SleepState]) -> Int? {
        var run = 0
        for i in states.indices.reversed() {
            run = states[i] == state ? run + 1 : 0
            if run == length { return i + length - 1 }
        }
        return nil
    }

    static func fillShortGaps(_ states: inout [SleepState], range: ClosedRange<Int>) {
        var i = range.lowerBound
        while i <= range.upperBound {
            guard states[i] == .unknown else { i += 1; continue }
            var j = i
            while j <= range.upperBound, states[j] == .unknown { j += 1 }
            let before = i > 0 ? states[i - 1] : nil
            let after = j < states.count ? states[j] : nil
            if j - i <= maximumFilledGap, before == .asleep, after == .asleep {
                for k in i..<j { states[k] = .asleep }
            }
            i = j
        }
    }

    static func mergeShortAwake(_ states: inout [SleepState], range: ClosedRange<Int>) {
        var i = range.lowerBound
        while i <= range.upperBound {
            guard states[i] == .awake else { i += 1; continue }
            var j = i
            while j <= range.upperBound, states[j] == .awake { j += 1 }
            if j - i < minimumAwakeRun {
                for k in i..<j { states[k] = .asleep }
            }
            i = j
        }
    }

    /// Lowest mean over `length` consecutive epochs in which at least `minimumCoverage` of the epochs
    /// are in `indices` and have a value.
    static func lowestRollingMean(_ values: [Double?], indices: Set<Int>, length: Int, minimumCoverage: Double = 1) -> Double? {
        guard values.count >= length else { return nil }
        let needed = Int((Double(length) * minimumCoverage).rounded(.up))
        var lowest: Double?
        for i in 0...(values.count - length) {
            let window = (i..<(i + length)).compactMap { indices.contains($0) ? values[$0] : nil }
            guard window.count >= needed, let m = Stats.mean(window) else { continue }
            lowest = min(lowest ?? m, m)
        }
        return lowest
    }
}
