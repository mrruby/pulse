import XCTest
@testable import Pulse

/// Per-second band history from a per-minute script, shaped like decoded R18 records.
private enum BandNight {
    struct Minute {
        var hr: Double?
        var moving = false
        var asleep = false
        var skin = 34.0
    }

    static func samples(start: Date, minutes: Int, seed: UInt64 = 1, breathsPerMin: Double = 14, script: (Int) -> Minute) -> [BandSample] {
        var rng = SeededRandom(seed: seed)
        var out: [BandSample] = []
        out.reserveCapacity(minutes * 60)
        var posture = 20.0, wasMoving = false
        var beatClock = 0.0
        var pending: Double?
        for s in 0..<(minutes * 60) {
            let m = script(s / 60)
            if wasMoving && !m.moving { posture = Double.random(in: -50...50, using: &rng) }
            wasMoving = m.moving
            let angle = m.moving ? Double.random(in: -60...60, using: &rng) : posture + 0.3 * rng.gaussian()
            var rr: [UInt16] = []
            if let hr = m.hr {
                // Respiratory sinus arrhythmia (40 ms) plus 10 ms beat noise.
                while true {
                    let interval = pending ?? 60000 / hr + 40 * sin(2 * .pi * breathsPerMin / 60 * beatClock) + 10 * rng.gaussian()
                    guard beatClock + interval / 1000 < Double(s + 1) else { pending = interval; break }
                    beatClock += interval / 1000
                    rr.append(UInt16(interval.rounded()))
                    pending = nil
                }
            } else {
                beatClock = Double(s + 1)
                pending = nil
            }
            // Like R18: moving seconds carry no R-R, and a few still seconds drop theirs.
            let reportRR = !m.moving && Double.random(in: 0..<1, using: &rng) > 0.003
            let radians = angle * .pi / 180
            out.append(BandSample(
                recordIndex: UInt32(s),
                t: start.timeIntervalSince1970 + Double(s) + 0.25,
                hr: m.hr.map { Int(($0 + rng.gaussian()).rounded()) },
                rrMs: reportRR ? rr : [],
                dynAccelG: m.moving ? 0.2 : 0.01,
                gravity: SIMD3<Float>(Float(cos(radians)), 0, Float(sin(radians))),
                skinTempC: s % 60 == 0 ? 22.0 : m.skin + 0.05 * rng.gaussian(),
                bandState: m.asleep ? 2 : 0,
                steps: 0,
                spo2: m.asleep && s % 1200 < 30 ? UInt8(95 + s % 3) : nil
            ))
        }
        return out
    }

    /// One sample per second with only gravity at the given angle (degrees).
    static func angles(start: Date, _ degrees: [Double]) -> [BandSample] {
        degrees.enumerated().map { s, a in
            let r = a * .pi / 180
            return BandSample(recordIndex: UInt32(s), t: start.timeIntervalSince1970 + Double(s) + 0.5, hr: nil, rrMs: [], dynAccelG: nil,
                              gravity: SIMD3<Float>(Float(cos(r)), 0, Float(sin(r))), skinTempC: nil, bandState: 0, steps: 0, spo2: nil)
        }
    }

    static func rr(_ t: Double, _ rrMs: [UInt16], state: UInt8 = 0) -> BandSample {
        BandSample(recordIndex: UInt32(t), t: t, hr: 60, rrMs: rrMs, dynAccelG: nil, gravity: nil, skinTempC: nil, bandState: state, steps: 0, spo2: nil)
    }

    /// One record per second with only the band state, from (state, minutes) runs. 0 wake, 1 still, 2 sleep, 3 up.
    static func states(start: Date, _ runs: [(state: UInt8, minutes: Int)]) -> [BandSample] {
        var out: [BandSample] = []
        var t = start.timeIntervalSince1970
        for run in runs {
            for _ in 0..<(run.minutes * 60) {
                out.append(rr(t, [], state: run.state))
                t += 1
            }
        }
        return out
    }
}

final class BandSleepTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    private func bytes(_ hex: String) -> [UInt8] { [UInt8](hex: hex)! }

    // 1–3. Decoding gaps not covered by Whoop5ProtocolTests (docs §1.5).

    func testR18VectorBAndRejectedFrames() throws {
        let b = bytes("aa01740001003fb12f1280753d8401b89f266a664600650153020000000000000000f8018d656365ff80702f3c7b7039bf71f5fd3e142a003f3200aa000000000000000000f7000901f30b0007010c020c0000000000000000000000000000000000000000000000010066701f1e0000005e77a8c00000001194fc6a")
        XCTAssertTrue(Whoop5.isValid(b))
        let s = try XCTUnwrap(BandSample(frame: b))
        XCTAssertEqual(s.recordIndex, 25_443_701)
        XCTAssertEqual(Int(s.t), 1_780_916_152)
        XCTAssertEqual(s.hr, 101)
        XCTAssertEqual(s.rrMs, [595])
        XCTAssertEqual(Double(try XCTUnwrap(s.dynAccelG)), 0.010708, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(s.zAngle), 29.69, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.skinTempC), 30.59, accuracy: 0.001)
        XCTAssertEqual(s.bandState, 0)

        var flipped = b
        flipped[22] ^= 0x01
        XCTAssertFalse(Whoop5.isValid(flipped), "CRC32 must reject a flipped payload byte")

        let code = bytes("aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d00000000000020a00000000000000000000000000000000000000000000000000000000000000000000000000048434038")
        XCTAssertTrue(Whoop5.isValid(code))
        XCTAssertNil(try XCTUnwrap(BandSample(frame: code)).spo2, "160 is a status code, not a percentage")

        let cold = bytes("aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b01490100000000000000002000000000000000000000000000000000000000000000000000000000000000000000000000006c2e82ed")
        XCTAssertTrue(Whoop5.isValid(cold))
        let c = try XCTUnwrap(BandSample(frame: cold))
        XCTAssertNil(c.skinTempC)
        XCTAssertEqual(c.bandState, 2)
        XCTAssertEqual(c.stateByte, 0x20, "the whole byte 81 is kept")
    }

    // 4. Sustained inactivity (van Hees 2015).

    func testSustainedInactivity() {
        XCTAssertTrue(Actigraphy.sustainedInactivity([Double?](repeating: 10, count: 120)).allSatisfy { $0 })

        // 5 min still at 10°, a minute of arm movement ending at 30°, 5 min still at 30°.
        let moveMinute = (0..<60).map { ($0 / 5) % 2 == 0 ? 30.0 : 10.0 }
        let step = [Double](repeating: 10, count: 300) + moveMinute + [Double](repeating: 30, count: 300)
        let bins = Actigraphy.fiveSecondMedians(BandNight.angles(start: t0, step), start: t0, bins: 132)
        let still = Actigraphy.sustainedInactivity(bins)
        let bouts = still.indices.filter { still[$0] && ($0 == 0 || !still[$0 - 1]) }
        XCTAssertEqual(bouts, [0, 72])
        let minutes = Actigraphy.minutes(BandNight.angles(start: t0, step), start: t0, count: 11)
        XCTAssertEqual(minutes.map(\.immobile), [true, true, true, true, true, false, true, true, true, true, true])
        XCTAssertTrue(minutes.allSatisfy(\.motionKnown))
        XCTAssertEqual(minutes[5].movingFraction, 1)

        // 4 minutes of stillness between movements is too short for a bout.
        let jitter = (0..<120).map { ($0 / 5) % 2 == 0 ? 40.0 : -10.0 }
        let short = Actigraphy.minutes(BandNight.angles(start: t0, jitter + [Double](repeating: 5, count: 240) + jitter), start: t0, count: 8)
        XCTAssertTrue(short.allSatisfy { !$0.immobile && $0.motionKnown })

        // No gravity: motion unknown.
        XCTAssertFalse(Actigraphy.minutes([], start: t0, count: 2).contains { $0.motionKnown || $0.immobile })
    }

    // 5. Wake rule (§4.4).

    func testBandWakeRule() {
        let still = Actigraphy.Minute(immobile: true, motionKnown: true, movingFraction: 0, dyn: 0.01)
        let moving = Actigraphy.Minute(immobile: false, motionKnown: true, movingFraction: 1, dyn: 0.2)
        let unknown = Actigraphy.Minute(immobile: false, motionKnown: false, movingFraction: nil, dyn: nil)
        var hr = [Double?](repeating: 55, count: 90)
        var motion = [Actigraphy.Minute](repeating: still, count: 90)
        for e in 20..<26 { hr[e] = 65 } // immobile, HR at baseline + 10
        motion[40] = moving; hr[40] = 53 // one moving minute, HR below the median: posture shift
        motion[50] = moving; motion[51] = moving; hr[50] = 53; hr[51] = 53
        motion[60] = moving; hr[60] = 57 // moving with HR above the median
        hr[70] = nil; hr[71] = nil; motion[70] = moving; motion[71] = moving
        hr[80] = nil; motion[80] = unknown

        let states = SleepAnalyzer.bandStates(epochHR: hr, motion: motion)
        XCTAssertEqual(states[10], .asleep)
        XCTAssertTrue(states[21...24].allSatisfy { $0 == .awake }, "\(states[18...27])")
        XCTAssertEqual(states[40], .asleep)
        XCTAssertEqual(states[50], .asleep)
        XCTAssertEqual(states[51], .awake)
        XCTAssertEqual(states[60], .awake)
        XCTAssertEqual(states[70], .asleep)
        XCTAssertEqual(states[71], .awake)
        XCTAssertEqual(states[80], .unknown)
    }

    // 6. Webster rescoring.

    func testWebsterRules() {
        func run(_ spec: [(SleepState, Int)]) -> [SleepState] { spec.flatMap { Array(repeating: $0.0, count: $0.1) } }
        func rescored(_ spec: [(SleepState, Int)]) -> [SleepState] {
            var s = run(spec)
            SleepAnalyzer.websterRescore(&s)
            return s
        }
        let w = SleepState.awake, s = SleepState.asleep, u = SleepState.unknown
        XCTAssertEqual(rescored([(w, 4), (s, 3), (w, 5)]), run([(w, 5), (s, 2), (w, 5)]), "a")
        XCTAssertEqual(rescored([(w, 10), (s, 5), (w, 1)]), run([(w, 13), (s, 2), (w, 1)]), "b")
        XCTAssertEqual(rescored([(w, 15), (s, 6)]), run([(w, 19), (s, 2)]), "c")
        XCTAssertEqual(rescored([(w, 10), (s, 6), (w, 10)]), run([(w, 26)]), "d")
        XCTAssertEqual(rescored([(w, 20), (s, 10), (w, 20)]), run([(w, 50)]), "e")
        XCTAssertEqual(rescored([(w, 10), (s, 10), (w, 10)]), run([(w, 13), (s, 7), (w, 10)]), "too long for d")
        XCTAssertEqual(rescored([(w, 3), (s, 3)]), run([(w, 3), (s, 3)]), "short wake")
        XCTAssertEqual(rescored([(w, 4), (u, 1), (s, 3)]), run([(w, 4), (u, 1), (s, 3)]), "unknown ends a run")
        XCTAssertEqual(rescored([(w, 4), (s, 1), (w, 3), (s, 2)]), run([(w, 8), (s, 2)]), "one pass, no cascade")
    }

    // 7. R-R adjacency.

    func testRRAdjacency() {
        XCTAssertEqual(NightlyVitals.adjacentRuns([BandNight.rr(100, [800, 820]), BandNight.rr(102, [900])]).map(\.count), [2, 1])
        XCTAssertEqual(NightlyVitals.adjacentRuns([BandNight.rr(100, [800]), BandNight.rr(102, [1500])]).map(\.count), [2])
        XCTAssertEqual(NightlyVitals.adjacentRuns([BandNight.rr(100, [800]), BandNight.rr(101, []), BandNight.rr(101.9, [900])]).map(\.count), [2])
        XCTAssertTrue(NightlyVitals.adjacentRuns([BandNight.rr(100, [])]).isEmpty)
    }

    // 8. Jitter diagnostic.

    func testACF1() throws {
        var rng = SeededRandom(seed: 8)
        let noise = (0..<10_000).map { RRBeat(t: t0.addingTimeInterval(Double($0)), ms: 1000 + 20 * rng.gaussian()) }
        XCTAssertEqual(try XCTUnwrap(NightlyVitals.acf1([noise])), -0.5, accuracy: 0.03)
        let slow = (0..<2000).map { RRBeat(t: t0.addingTimeInterval(Double($0)), ms: 1000 + 50 * sin(2 * .pi * Double($0) / 100)) }
        XCTAssertGreaterThan(try XCTUnwrap(NightlyVitals.acf1([slow])), 0.95)
        XCTAssertNil(NightlyVitals.acf1([Array(noise.prefix(20))]))
    }

    // 9. Respiratory rate (LeonardSEO port).

    func testRespiratoryRate() throws {
        // LeonardSEO's own parity test.
        var rr = (0..<45).flatMap { _ in [950, 1000, 1050, 1000] }
        rr[20] = 250; rr[60] = 1500
        let w = NightlyVitals.respiratoryRate(rr)
        XCTAssertEqual(w.map { [$0.startS, $0.endS, Double($0.beats)] }, [[0, 60, 59], [60, 120, 60]])
        XCTAssertEqual(try XCTUnwrap(w[0].breathsPerMin), 15.3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(w[1].breathsPerMin), 15.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(w[0].peakFraction), 0.16599567526638082, accuracy: 1e-6)
        XCTAssertTrue(NightlyVitals.respiratoryRate([Int](repeating: 1000, count: 50)).isEmpty)

        // Synthetic RSA at 14 breaths/min, HR 52, 60 ms swing, 15 ms noise (LS experimental_metrics.txt).
        var rng = SeededRandom(seed: 14)
        var t = 0.0, syn: [Int] = []
        while t < 600 {
            let x = 1150 + 60 * sin(2 * .pi * 14 / 60 * t) + 15 * rng.gaussian()
            syn.append(Int(x))
            t += x / 1000
        }
        let rates = NightlyVitals.respiratoryRate(syn).compactMap(\.breathsPerMin)
        XCTAssertGreaterThanOrEqual(rates.count, 8)
        XCTAssertEqual(try XCTUnwrap(Stats.median(rates)), 14.1, accuracy: 0.3)
    }

    // 10. Readiness.

    func testReadinessKeepsDirectionWithRenormalisedWeights() throws {
        let history: [(rmssd: Double?, restingHR: Double?)] = [(45, 54), (50, 53), (48, 55), (52, 54)]
        let ln = history.map { log($0.rmssd!) }, rhr = history.map { $0.restingHR! }
        func oldScore(_ rmssd: Double, _ restingHR: Double) -> Double {
            let zHRV = (log(rmssd) - Stats.mean(ln)!) / max(Stats.standardDeviation(ln)!, 0.10)
            let zRHR = (Stats.mean(rhr)! - restingHR) / max(Stats.standardDeviation(rhr)!, 2.0)
            return min(100, max(1, 60 + 15 * (0.65 * zHRV + 0.35 * zRHR)))
        }
        for (rmssd, restingHR) in [(60.0, 51.0), (35, 58), (55, 56), (40, 50), (70, 49)] {
            let score = Double(try XCTUnwrap(Readiness.compute(rmssd: rmssd, restingHR: restingHR, history: history).score))
            let old = oldScore(rmssd, restingHR)
            XCTAssertEqual(score > 60, old > 60, "\(rmssd) \(restingHR)")
            XCTAssertEqual(score, old, accuracy: 4)
        }
    }

    func testReadinessRespirationAndTemperature() throws {
        let nights = (0..<14).map { (i: Int) -> Readiness.Night in
            let a = Double(i % 3), b = Double(i % 2)
            return Readiness.Night(rmssd: 50 + a, restingHR: 54 + b, respiratoryRate: 14 + 0.2 * a, skinTempC: 34 + 0.1 * b)
        }
        let plain = Readiness.compute(Readiness.Night(rmssd: 51, restingHR: 54.5), history: nights)
        let normal = Readiness.compute(Readiness.Night(rmssd: 51, restingHR: 54.5, respiratoryRate: 14.2, skinTempC: 34.05), history: nights)
        let feverish = Readiness.compute(Readiness.Night(rmssd: 51, restingHR: 54.5, respiratoryRate: 17, skinTempC: 35.2), history: nights)
        XCTAssertNil(plain.respiratoryRateVsBaseline)
        XCTAssertNil(plain.skinTempDeviation)
        XCTAssertEqual(try XCTUnwrap(normal.score), try XCTUnwrap(plain.score), accuracy: 1)
        XCTAssertLessThan(try XCTUnwrap(feverish.score), try XCTUnwrap(normal.score) - 5)
        XCTAssertEqual(try XCTUnwrap(feverish.skinTempDeviation), 1.15, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(feverish.respiratoryRateVsBaseline), 2.8, accuracy: 0.1)

        let worst = Readiness.compute(Readiness.Night(rmssd: 5, restingHR: 90, respiratoryRate: 30, skinTempC: 40), history: nights)
        let best = Readiness.compute(Readiness.Night(rmssd: 400, restingHR: 30, respiratoryRate: 14.2, skinTempC: 34.05), history: nights)
        XCTAssertEqual(worst.score, 1)
        XCTAssertEqual(best.score, 100)
        // Under 7 nights of respiration history the term is left out.
        XCTAssertNil(Readiness.compute(Readiness.Night(rmssd: 51, restingHR: 54.5, respiratoryRate: 17), history: Array(nights.prefix(5))).respiratoryRateVsBaseline)
    }

    func testIllnessFlag() {
        let day: TimeInterval = 86400
        func night(_ i: Int, rhr: Double = 54, temp: Double = 34) -> Readiness.Night {
            Readiness.Night(date: t0.addingTimeInterval(Double(i) * day), rmssd: 50, restingHR: rhr, respiratoryRate: 14, skinTempC: temp)
        }
        let baseline = (0..<20).map { night($0) }
        XCTAssertEqual(IllnessFlag.evaluate(baseline + [night(20), night(21)])?.isRaised, false)
        let sick = IllnessFlag.evaluate(baseline + [night(20, rhr: 60, temp: 34.8), night(21, rhr: 61, temp: 34.9)])
        XCTAssertEqual(sick?.signals, [.restingHR, .skinTemp])
        XCTAssertEqual(sick?.isRaised, true)
        XCTAssertEqual(IllnessFlag.evaluate(baseline + [night(20), night(21, rhr: 61, temp: 34.9)])?.isRaised, false, "one night is not enough")
        XCTAssertNil(IllnessFlag.evaluate(Array(baseline.prefix(3))), "no baseline yet")
    }

    // Whole-night behaviour.

    /// 8 h: 20 min awake reading, sleep with two posture shifts, 30 min of quiet wake (fidgeting, HR
    /// barely up), sleep, a 12-minute awakening with an HR rise, sleep, 20 min awake.
    private func scriptedNight(_ m: Int) -> BandNight.Minute {
        switch m {
        case ..<20: return .init(hr: 70, moving: true)
        case 200..<230: return .init(hr: 57, moving: true)
        case 330..<342: return .init(hr: 76, moving: true)
        case 460...: return .init(hr: 72, moving: true)
        default:
            let hr = m < 200 ? 56 - 3 * Double(m - 20) / 180 : m < 330 ? 52 : 52 + 3 * Double(m - 342) / 118
            if m == 90 || m == 150 { return .init(hr: hr - 2, moving: true, asleep: true) }
            return .init(hr: hr, asleep: true, skin: m < 50 ? 31 : 34)
        }
    }

    private func state(_ summary: SleepSummary, minute: Int) -> SleepState? {
        let t = summary.inBedStart.addingTimeInterval(Double(minute) * 60 + 30)
        return summary.segments.first { $0.start <= t && t < $0.end }?.state
    }

    func testBandNightFindsQuietWakeThatHROnlyMisses() throws {
        let end = t0.addingTimeInterval(480 * 60)
        let band = BandNight.samples(start: t0, minutes: 480, script: scriptedNight)
        let live = band.map { HRSample(t: $0.date, bpm: $0.hr ?? 0, contact: .detected, rrRaw: $0.rrMs) }
        let b = SleepAnalyzer.analyze(band: band, start: t0, end: end)
        let h = SleepAnalyzer.analyze(samples: live, unit: .milliseconds, start: t0, end: end)

        let quiet = 200..<230
        XCTAssertEqual(quiet.filter { state(b, minute: $0) == .awake }.count, 30, "band path finds quiet wake")
        XCTAssertGreaterThanOrEqual(quiet.filter { state(h, minute: $0) == .asleep }.count, 28, "HR-only path misses it")
        XCTAssertTrue((330..<342).allSatisfy { state(b, minute: $0) == .awake && state(h, minute: $0) == .awake })
        XCTAssertEqual(state(b, minute: 90), .asleep, "posture shift")
        XCTAssertEqual(state(b, minute: 150), .asleep, "posture shift")
        XCTAssertTrue((230..<234).allSatisfy { state(b, minute: $0) == .awake }, "Webster rule c after 30 min awake")

        XCTAssertEqual(try XCTUnwrap(b.sleepOnset).timeIntervalSince(t0) / 60, 24, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(b.finalWake).timeIntervalSince(t0) / 60, 460, accuracy: 2)
        XCTAssertEqual(b.awakenings, 2)
        XCTAssertGreaterThanOrEqual(b.awakeAfterOnsetMinutes, h.awakeAfterOnsetMinutes + 25)
        XCTAssertEqual(b.source, "band")
        XCTAssertEqual(h.source, "live")

        XCTAssertEqual(try XCTUnwrap(b.lowestHR), 52, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(b.lowestHR30), 52, accuracy: 0.6)
        let rmssd = try XCTUnwrap(b.rmssd)
        XCTAssertTrue((15...150).contains(rmssd), "rmssd \(rmssd)")
        XCTAssertNotNil(b.rmssdMean)
        XCTAssertNotNil(b.sdnn)
        XCTAssertFalse(b.hrvWindows.isEmpty)
        XCTAssertNotNil(b.rrJitterACF1)
        XCTAssertEqual(try XCTUnwrap(b.respiratoryRate), 14, accuracy: 0.7)
        XCTAssertEqual(try XCTUnwrap(b.skinTempC), 34, accuracy: 0.05, "settling minutes and off-range values excluded")
        XCTAssertEqual(b.spo2, 96)
        XCTAssertEqual(b.movementPerMinute?.count, 480)
        XCTAssertGreaterThan(b.coverage, 0.99)
    }

    func testNoBandDataGivesNoSleep() {
        let s = SleepAnalyzer.analyze(band: [], start: t0, end: t0.addingTimeInterval(3600))
        XCTAssertNil(s.sleepOnset)
        XCTAssertEqual(s.asleepMinutes, 0)
        XCTAssertEqual(s.unknownMinutes, 60)
        XCTAssertNil(s.respiratoryRate)
        XCTAssertTrue(BandNights.detect([]).isEmpty)
    }

    // Night detection.

    func testBandStateSleepPeriodsMatchLeonardSEO() {
        // LeonardSEO's ParityTests night: 4000 s with a 60 s awakening, then a 1100 s period that is too short.
        let samples = (0..<4000).map { t -> BandSample in
            let asleep = (300..<2000).contains(t) && !(1000..<1060).contains(t) || (2900..<4000).contains(t)
            return BandNight.rr(Double(10000 + t), [], state: asleep ? 2 : UInt8(t % 2))
        }
        XCTAssertEqual(BandNights.periods(samples), [DateInterval(start: Date(timeIntervalSince1970: 10300), end: Date(timeIntervalSince1970: 12000))])
    }

    func testOneWidenedPeriodPerNight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 18))!
        func at(_ hours: Double) -> Double { day1.timeIntervalSince1970 + hours * 3600 }
        let sleeping: [Range<Double>] = [at(4)..<at(12), at(20)..<at(20 + 2.0 / 3), at(29)..<at(37)] // 22–06, nap 14:00–14:40, 23–07
        let samples = stride(from: at(0), to: at(39), by: 1).map { t in
            BandNight.rr(t, [], state: sleeping.contains { $0.contains(t) } ? 2 : 0)
        }
        let nights = BandNights.detect(samples, calendar: calendar)
        XCTAssertEqual(nights.map(\.start.timeIntervalSince1970), [at(4) - 1200, at(29) - 1200])
        XCTAssertEqual(nights.map(\.end.timeIntervalSince1970), [at(12) + 600, at(37) + 600])
    }

    // Finishing and importing nights.

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 22:00 UTC on 5 October 2026.
    private var evening: Date { utc.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 22))! }

    private func minutes(_ m: Double) -> Date { evening.addingTimeInterval(m * 60) }

    private func nights(_ samples: [BandSample], until newest: Date) -> (nights: [BandNights.Night], samples: [BandSample]) {
        let seen = samples.filter { $0.t <= newest.timeIntervalSince1970 }
        return (BandNights.nights(seen, calendar: utc), seen)
    }

    private func assertClose(_ a: Date?, _ b: Date, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("nil \(message)", file: file, line: line) }
        XCTAssertEqual(a.timeIntervalSince1970, b.timeIntervalSince1970, accuracy: 5, message, file: file, line: line)
    }

    /// Asleep 22:40–05:40, up 20 min, awake in bed, asleep again 06:50–08:10, then up.
    private func wentBackToSleep() -> [BandSample] {
        BandNight.states(start: evening, [(0, 30), (1, 10), (2, 420), (3, 20), (0, 40), (1, 10), (2, 80), (3, 30)])
    }

    func testPeriodsUnder90MinutesApartAreOneNight() throws {
        let night = try XCTUnwrap(BandNights.nights(wentBackToSleep(), calendar: utc).first)
        XCTAssertEqual(BandNights.nights(wentBackToSleep(), calendar: utc).count, 1)
        XCTAssertEqual(night.key, utc.startOfDay(for: evening))
        XCTAssertEqual(night.periods.count, 2)
        assertClose(night.window.start, minutes(40 - 20))
        assertClose(night.window.end, minutes(610 + 10))
        assertClose(night.lastSleepEnd, minutes(610))

        // 100 minutes apart: two groups, and the night keeps the one with more sleep.
        let apart = BandNight.states(start: evening, [(0, 30), (2, 180), (0, 100), (2, 240), (3, 30)])
        let split = try XCTUnwrap(BandNights.nights(apart, calendar: utc).first)
        XCTAssertEqual(BandNights.nights(apart, calendar: utc).count, 1)
        XCTAssertEqual(split.periods.count, 1)
        assertClose(split.periods[0].start, minutes(310))
        // 80 minutes apart: one night with both periods.
        let close = BandNight.states(start: evening, [(0, 30), (2, 180), (0, 80), (2, 240), (3, 30)])
        XCTAssertEqual(BandNights.nights(close, calendar: utc).first?.periods.count, 2)
    }

    func testNightFinishesFifteenMinutesAfterSheGetsUp() throws {
        let samples = BandNight.states(start: evening, [(0, 30), (1, 10), (2, 420), (3, 15), (0, 120)])
        let end = minutes(460)
        func finished(at newest: Date) throws -> Bool {
            let (found, seen) = nights(samples, until: newest)
            let night = try XCTUnwrap(found.first)
            return BandNights.isFinished(night, samples: seen, newest: newest.timeIntervalSince1970)
        }
        XCTAssertFalse(try finished(at: end.addingTimeInterval(14 * 60)))
        XCTAssertTrue(try finished(at: end.addingTimeInterval(15 * 60 + 2)))
        // The night found then is the night found hours later.
        let early = try XCTUnwrap(nights(samples, until: end.addingTimeInterval(15 * 60 + 2)).nights.first)
        XCTAssertEqual(early, BandNights.nights(samples, calendar: utc).first)
    }

    func testLyingAwakeInBedWaitsForTheFallback() throws {
        // Awake but lying still (band STILL) after the last sleep: not up yet.
        let samples = BandNight.states(start: evening, [(0, 30), (2, 420), (1, 60), (0, 30)])
        let end = minutes(450)
        func finished(at newest: Date) throws -> Bool {
            let (found, seen) = nights(samples, until: newest)
            return BandNights.isFinished(try XCTUnwrap(found.first), samples: seen, newest: newest.timeIntervalSince1970)
        }
        XCTAssertFalse(try finished(at: end.addingTimeInterval(20 * 60)))
        XCTAssertFalse(try finished(at: end.addingTimeInterval(39 * 60)))
        XCTAssertTrue(try finished(at: end.addingTimeInterval(40 * 60 + 2)), "30 min past the widened window")
    }

    func testBandOffAfterWakingCountsAsUp() throws {
        // Records stop at the end of sleep (band taken off) and resume 20 minutes later.
        let sleep = BandNight.states(start: evening, [(0, 30), (2, 420)])
        let back = BandNight.states(start: minutes(470), [(0, 10)])
        let samples = sleep + back
        let end = minutes(450)
        let (found, seen) = nights(samples, until: minutes(480))
        let night = try XCTUnwrap(found.first)
        assertClose(night.lastSleepEnd, end)
        XCTAssertFalse(BandNights.isFinished(night, samples: Array(seen.prefix(sleep.count)), newest: end.timeIntervalSince1970))
        XCTAssertTrue(BandNights.isFinished(night, samples: seen, newest: minutes(480).timeIntervalSince1970))
    }

    func testImportCreatesOnceThenGrowsWhenSheSleepsAgain() throws {
        let samples = wentBackToSleep()
        var stored: [BandNights.Stored] = []
        var keys = Set<Date>()

        // 05:56: she has been up 16 minutes. The first part of the night is created.
        let (first, seen) = nights(samples, until: minutes(476))
        let night1 = try XCTUnwrap(first.first)
        XCTAssertTrue(BandNights.isFinished(night1, samples: seen, newest: minutes(476).timeIntervalSince1970))
        let created = try XCTUnwrap(BandNights.action(for: night1, stored: stored, importedKeys: keys, calendar: utc))
        guard case .create(let w1) = created else { return XCTFail("\(created)") }
        assertClose(w1.start, minutes(20))
        assertClose(w1.end, minutes(470))
        stored.append(.init(id: "night", start: w1.start, end: w1.end))
        keys.insert(night1.key)
        XCTAssertNil(BandNights.action(for: night1, stored: stored, importedKeys: keys, calendar: utc), "never twice")

        // While she is asleep again the night isn't finished, so nothing changes.
        let (during, seenDuring) = nights(samples, until: minutes(560))
        XCTAssertFalse(BandNights.isFinished(try XCTUnwrap(during.first), samples: seenDuring, newest: minutes(560).timeIntervalSince1970))

        // 08:26: up again. The same session grows to cover the second sleep.
        let (later, seenLater) = nights(samples, until: minutes(626))
        let night2 = try XCTUnwrap(later.first)
        XCTAssertEqual(night2.key, night1.key)
        XCTAssertTrue(BandNights.isFinished(night2, samples: seenLater, newest: minutes(626).timeIntervalSince1970))
        let grown = try XCTUnwrap(BandNights.action(for: night2, stored: stored, importedKeys: keys, calendar: utc))
        guard case .update(let id, let w2) = grown else { return XCTFail("\(grown)") }
        XCTAssertEqual(id, "night")
        assertClose(w2.start, minutes(20))
        assertClose(w2.end, minutes(620))
        stored[0] = .init(id: id, start: w2.start, end: w2.end)
        XCTAssertNil(BandNights.action(for: night2, stored: stored, importedKeys: keys, calendar: utc))

        // A stored night is never shrunk, and one she deleted is not created again.
        XCTAssertNil(BandNights.action(for: night1, stored: stored, importedKeys: keys, calendar: utc))
        XCTAssertNil(BandNights.action(for: night2, stored: [], importedKeys: keys, calendar: utc))
    }

    func testStoredNightWithSameKeyGrowsToCoverBoth() throws {
        // An older version saved only the early part (more than 90 minutes before the main sleep).
        let samples = BandNight.states(start: evening, [(2, 60), (0, 120), (2, 420), (3, 30)])
        let night = try XCTUnwrap(BandNights.nights(samples, calendar: utc).first)
        XCTAssertEqual(night.periods.count, 1)
        let early = BandNights.Stored(id: "early", start: minutes(-20), end: minutes(70))
        let action = try XCTUnwrap(BandNights.action(for: night, stored: [early], importedKeys: [], calendar: utc))
        guard case .update(let id, let w) = action else { return XCTFail("\(action)") }
        XCTAssertEqual(id, "early")
        assertClose(w.start, minutes(-20))
        assertClose(w.end, minutes(600 + 10))
    }

    func testMinutesWithoutHeartRateAreUnknownNotAsleep() throws {
        let end = t0.addingTimeInterval(480 * 60)
        let worn = BandNight.samples(start: t0, minutes: 480, script: scriptedNight)
        // The same night with the band lying on the nightstand 04:00–04:40 into it: still, no pulse, room temperature.
        let off = BandNight.samples(start: t0, minutes: 480) { m in
            (240..<280).contains(m) ? .init(hr: nil, moving: false, asleep: false, skin: 22) : self.scriptedNight(m)
        }
        let a = SleepAnalyzer.analyze(band: worn, start: t0, end: end)
        let b = SleepAnalyzer.analyze(band: off, start: t0, end: end)
        XCTAssertTrue((241..<279).allSatisfy { state(b, minute: $0) == .unknown }, "\(b.segments.filter { $0.state != .asleep })")
        XCTAssertGreaterThanOrEqual(b.unknownMinutes, 40)
        XCTAssertLessThanOrEqual(b.asleepMinutes, a.asleepMinutes - 38)
        XCTAssertEqual(SleepAnalyzer.wornEpochs(off, start: t0, count: 480).filter { !$0 }.count, 40)
    }

    // Storage compatibility.

    func testOldSleepSummaryStillDecodes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("old-night", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = """
        {"deviceName":"WHOOP","disconnects":0,"end":"2026-10-02T06:00:00.000Z","id":"old-night","isDemo":false,"kind":"sleep","pauses":[],"rrUnit":"milliseconds","savedToHealth":true,
         "sleepSummary":{"asleepMinutes":424,"averageSleepingHR":55.2,"awakeAfterOnsetMinutes":12,"awakenings":1,"coverage":0.98,"efficiency":0.9,
          "finalWake":"2026-10-02T05:40:00.000Z","hrPerMinute":[{"t":"2026-10-01T22:00:00.000Z","v":61}],"hrvWindows":[{"t":"2026-10-01T23:00:00.000Z","v":42}],
          "inBedEnd":"2026-10-02T06:00:00.000Z","inBedStart":"2026-10-01T22:00:00.000Z","latencyMinutes":18,"lowestHR":52,"rmssd":41,"sdnn":55,
          "segments":[{"end":"2026-10-01T22:18:00.000Z","start":"2026-10-01T22:00:00.000Z","state":"awake"}],"sleepOnset":"2026-10-01T22:18:00.000Z","unknownMinutes":6},
         "start":"2026-10-01T22:00:00.000Z"}
        """
        try Data(old.utf8).write(to: folder.appendingPathComponent("meta.json"))
        let store = SessionStore(root: root)
        let summary = try XCTUnwrap(store.loadAll().first?.sleepSummary)
        XCTAssertEqual(summary.rmssd, 41)
        XCTAssertEqual(summary.segments.count, 1)
        XCTAssertNil(summary.source)
        XCTAssertNil(summary.respiratoryRate)
        XCTAssertNil(summary.skinTempC)
        XCTAssertNil(summary.movementPerMinute)

        var meta = try XCTUnwrap(store.loadAll().first)
        meta.sleepSummary?.respiratoryRate = 14.2
        meta.sleepSummary?.source = "band"
        store.save(meta)
        XCTAssertEqual(store.loadAll().first?.sleepSummary?.respiratoryRate, 14.2)
        XCTAssertEqual(store.loadAll().first?.sleepSummary?.source, "band")
        try? FileManager.default.removeItem(at: root)
    }
}
