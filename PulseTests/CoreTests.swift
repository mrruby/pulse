import XCTest
@testable import Pulse

final class HeartRateParserTests: XCTestCase {
    func testUInt8WithContactAndRR() throws {
        // flags 0x16: UInt8 HR, contact detected, RR present. 62 bpm, RR 812 and 798.
        let data = Data([0x16, 62, 0x2C, 0x03, 0x1E, 0x03])
        let m = try XCTUnwrap(HeartRateParser.parse(data))
        XCTAssertEqual(m.bpm, 62)
        XCTAssertEqual(m.contact, .detected)
        XCTAssertNil(m.energyExpended)
        XCTAssertEqual(m.rrRaw, [812, 798])
    }

    func testUInt16WithEnergyAndNoContact() throws {
        // flags 0x0D: UInt16 HR, contact supported but not detected, energy present.
        let data = Data([0x0D, 0x2C, 0x01, 0x10, 0x00])
        let m = try XCTUnwrap(HeartRateParser.parse(data))
        XCTAssertEqual(m.bpm, 300)
        XCTAssertEqual(m.contact, .notDetected)
        XCTAssertEqual(m.energyExpended, 16)
        XCTAssertEqual(m.rrRaw, [])
    }

    func testContactNotSupportedAndTruncated() {
        XCTAssertEqual(HeartRateParser.parse(Data([0x00, 70]))?.contact, .notSupported)
        XCTAssertNil(HeartRateParser.parse(Data()))
        XCTAssertNil(HeartRateParser.parse(Data([0x01, 0x40])))
        // A dangling odd byte after RR values is ignored rather than misread.
        XCTAssertEqual(HeartRateParser.parse(Data([0x10, 60, 0xE8, 0x03, 0x01]))?.rrRaw, [1000])
    }

    func testDemoEncoderRoundTrips() {
        let data = DemoHeartRateSource.encode(bpm: 155, rr: [387, 401])
        XCTAssertEqual(HeartRateParser.parse(data), HeartRateMeasurement(bpm: 155, contact: .detected, energyExpended: nil, rrRaw: [387, 401]))
    }
}

final class RRUnitCalibratorTests: XCTestCase {
    private func feed(unitScale: Double, seconds: Int, bpm: Double = 60) -> RRUnitCalibrator {
        var calibrator = RRUnitCalibrator()
        var generator = BeatGenerator(seed: 3)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for s in 0..<seconds {
            let rr = generator.second(bpm: bpm, variability: 0.04).map { UInt16((Double($0) * unitScale).rounded()) }
            calibrator.add(timestamp: start.addingTimeInterval(Double(s)), rrRaw: rr, contact: .detected)
        }
        return calibrator
    }

    func testDetectsMilliseconds() {
        let c = feed(unitScale: 1, seconds: 600)
        XCTAssertEqual(c.detectedUnit, .milliseconds)
        XCTAssertEqual(c.ratio ?? 0, 1.0, accuracy: 0.006)
    }

    func testDetects1024Unit() {
        let c = feed(unitScale: 1.024, seconds: 600)
        XCTAssertEqual(c.detectedUnit, .bluetooth1024)
        XCTAssertEqual(c.ratio ?? 0, 1.024, accuracy: 0.006)
    }

    func testSlowHeartRateWithEmptyPacketsStillWorks() {
        // At 48 bpm some 1-second packets legitimately carry no beat.
        let c = feed(unitScale: 1, seconds: 600, bpm: 48)
        XCTAssertEqual(c.detectedUnit, .milliseconds)
    }

    func testNeedsEnoughData() {
        XCTAssertNil(feed(unitScale: 1, seconds: 120).detectedUnit)
    }

    func testConversion() {
        XCTAssertEqual(RRUnit.milliseconds.toMilliseconds(1000), 1000)
        XCTAssertEqual(RRUnit.bluetooth1024.toMilliseconds(1024), 1000)
    }
}

final class HRVTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 0)

    func testRMSSDKnownValues() throws {
        // Alternating 800/850: every successive difference is 50 ms, so RMSSD = 50.
        let beats = (0..<100).map { RRBeat(t: t0.addingTimeInterval(Double($0) * 0.8), ms: $0 % 2 == 0 ? 800 : 850) }
        XCTAssertEqual(try XCTUnwrap(HRV.rmssd(beats[...])), 50, accuracy: 0.001)
    }

    func testArtefactsAreRejected() throws {
        var ms = (0..<100).map { $0 % 2 == 0 ? 800.0 : 850.0 }
        ms[50] = 1600 // a missed beat
        ms[70] = 200 // implausible
        let beats = ms.enumerated().map { RRBeat(t: t0.addingTimeInterval(Double($0.offset) * 0.8), ms: $0.element) }
        XCTAssertEqual(try XCTUnwrap(HRV.rmssd(beats[...])), 50, accuracy: 0.001)
    }

    func testGapsBreakSuccession() {
        let beats = [RRBeat(t: t0, ms: 800), RRBeat(t: t0.addingTimeInterval(10), ms: 900)]
        XCTAssertTrue(HRV.successiveDifferences(beats[...]).isEmpty)
    }

    func testWindows() {
        let beats = (0..<1000).map { RRBeat(t: t0.addingTimeInterval(Double($0) * 0.8), ms: $0 % 2 == 0 ? 800 : 850) }
        let windows = HRV.windows(beats, from: t0, to: t0.addingTimeInterval(800))
        // Two full 5-minute windows plus a 200 s tail that still has enough beats.
        XCTAssertEqual(windows.count, 3)
        XCTAssertTrue(windows.allSatisfy { abs($0.rmssd - 50) < 0.001 })
    }
}

final class SleepAnalyzerTests: XCTestCase {
    func testSyntheticNight() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let duration: TimeInterval = 7 * 3600 + 55 * 60
        let samples = DemoData.night(start: start, duration: duration, seed: 1)
        let summary = SleepAnalyzer.analyze(samples: samples, unit: .milliseconds, start: start, end: start.addingTimeInterval(duration))

        let onset = try XCTUnwrap(summary.sleepOnset)
        let wake = try XCTUnwrap(summary.finalWake)
        XCTAssertEqual(onset.timeIntervalSince(start) / 60, 18, accuracy: 4, "onset")
        XCTAssertEqual(wake.timeIntervalSince(start) / 60, 460, accuracy: 4, "final wake")

        // The 12-minute awakening at 3h10 must be found.
        let awakeBouts = summary.segments.filter { $0.state == .awake && $0.start > onset && $0.end < wake }
        XCTAssertTrue(awakeBouts.contains { abs($0.start.timeIntervalSince(start) / 60 - 190) < 4 && $0.minutes >= 8 }, "\(awakeBouts)")
        XCTAssertLessThanOrEqual(summary.awakenings, 3)

        // The 6-minute dropout shows as unknown, not sleep.
        XCTAssertEqual(summary.unknownMinutes, 6, accuracy: 2)
        XCTAssertEqual(summary.asleepMinutes, 424, accuracy: 15)
        XCTAssertGreaterThan(summary.coverage, 0.97)

        let lowest = try XCTUnwrap(summary.lowestHR)
        XCTAssertEqual(lowest, 52, accuracy: 3)
        let rmssd = try XCTUnwrap(summary.rmssd)
        XCTAssertTrue((15...150).contains(rmssd), "rmssd \(rmssd)")
        XCTAssertNotNil(summary.sdnn)
    }

    func testNoDataGivesNoSleep() {
        let start = Date(timeIntervalSince1970: 0)
        let summary = SleepAnalyzer.analyze(samples: [], unit: .milliseconds, start: start, end: start.addingTimeInterval(3600))
        XCTAssertNil(summary.sleepOnset)
        XCTAssertEqual(summary.asleepMinutes, 0)
        XCTAssertEqual(summary.coverage, 0)
    }

    func testAwakeAllNightIsNotSleep() {
        let start = Date(timeIntervalSince1970: 0)
        var gen = BeatGenerator(seed: 9)
        // Very variable HR between 65 and 100: like sitting up reading, never settling.
        let samples = (0..<7200).map { s -> HRSample in
            let bpm = 82 + 18 * sin(Double(s) / 120)
            return HRSample(t: start.addingTimeInterval(Double(s)), bpm: Int(bpm), contact: .detected, rrRaw: gen.second(bpm: bpm, variability: 0.02))
        }
        let summary = SleepAnalyzer.analyze(samples: samples, unit: .milliseconds, start: start, end: start.addingTimeInterval(7200))
        XCTAssertLessThan(summary.asleepMinutes, 90)
    }
}

final class ReadinessTests: XCTestCase {
    func testNeedsBaseline() {
        let r = Readiness.compute(rmssd: 50, restingHR: 52, history: [(50, 52), (55, 51)])
        XCTAssertNil(r.score)
        XCTAssertEqual(r.baselineNights, 2)
    }

    func testBetterThanBaselineScoresHigh() throws {
        let history: [(rmssd: Double?, restingHR: Double?)] = [(45, 54), (50, 53), (48, 55), (52, 54)]
        let good = try XCTUnwrap(Readiness.compute(rmssd: 60, restingHR: 51, history: history).score)
        let bad = try XCTUnwrap(Readiness.compute(rmssd: 35, restingHR: 58, history: history).score)
        XCTAssertGreaterThan(good, 67)
        XCTAssertLessThan(bad, 34)
    }
}

final class RunMathTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// A straight run north at `speed` m/s, one fix per second.
    private func track(seconds: Int, speed: Double, accuracy: Double = 5) -> [LocationSample] {
        let metersPerDegree = 111_195.0
        return (0..<seconds).map { s in
            LocationSample(t: t0.addingTimeInterval(Double(s)), lat: 52.0 + Double(s) * speed / metersPerDegree, lon: 21.0, alt: 100, hAcc: accuracy, vAcc: 5, speed: speed)
        }
    }

    func testDistanceAndSplits() {
        let fixes = track(seconds: 1200, speed: 3.0) // ~3.6 km at 5:33/km
        var acc = DistanceAccumulator()
        fixes.forEach { acc.add($0) }
        XCTAssertEqual(acc.total, 3597, accuracy: 20)

        let splits = RunAnalyzer.splits(cumulative: acc.cumulative, hr: [], pauses: [])
        XCTAssertEqual(splits.count, 4)
        XCTAssertEqual(splits[0].seconds, 333.3, accuracy: 3)
        XCTAssertEqual(splits[3].meters, 597, accuracy: 20)
    }

    func testStandingStillAddsLittleDistance() {
        var rng = SeededRandom(seed: 5)
        var acc = DistanceAccumulator()
        for s in 0..<600 {
            // ±3 m jitter around one point with 8 m accuracy.
            let jitter = 3.0 / 111_195.0
            acc.add(LocationSample(t: t0.addingTimeInterval(Double(s)), lat: 52 + jitter * rng.gaussian(), lon: 21 + jitter * rng.gaussian(), alt: 100, hAcc: 8, vAcc: 5, speed: 0))
        }
        XCTAssertLessThan(acc.total, 60)
    }

    func testRejectsPoorAccuracyAndTeleports() {
        var acc = DistanceAccumulator()
        acc.add(LocationSample(t: t0, lat: 52, lon: 21, alt: 0, hAcc: 5, vAcc: 5, speed: 0))
        acc.add(LocationSample(t: t0.addingTimeInterval(1), lat: 52.01, lon: 21, alt: 0, hAcc: 5, vAcc: 5, speed: 0)) // 1.1 km in 1 s
        acc.add(LocationSample(t: t0.addingTimeInterval(2), lat: 52.0001, lon: 21, alt: 0, hAcc: 80, vAcc: 5, speed: 0)) // bad accuracy
        XCTAssertEqual(acc.total, 0)
    }

    func testPausesExcludedFromDistanceAndTime() {
        let fixes = track(seconds: 600, speed: 3.0)
        let pause = DateInterval(start: t0.addingTimeInterval(200), end: t0.addingTimeInterval(300))
        let summary = RunAnalyzer.analyze(hr: [], locations: fixes, pauses: [pause], start: t0, end: t0.addingTimeInterval(600), maxHR: 185, restingHR: 55, sex: .female)
        XCTAssertEqual(summary.movingSeconds, 500, accuracy: 0.5)
        // 100 s of the straight line is skipped while paused.
        XCTAssertEqual(summary.meters, 1500, accuracy: 25)
    }

    func testZonesAndTRIMP() {
        let zones = HRZones(maxHR: 190)
        XCTAssertEqual(zones.zone(for: 80), 0)
        XCTAssertEqual(zones.zone(for: 100), 1)
        XCTAssertEqual(zones.zone(for: 150), 3)
        XCTAssertEqual(zones.zone(for: 175), 5)

        let hr = (0...1800).map { HRSample(t: t0.addingTimeInterval(Double($0)), bpm: 150, contact: .detected, rrRaw: []) }
        let seconds = zones.secondsInZones(hr)
        XCTAssertEqual(seconds[3], 1800, accuracy: 0.1)

        // 30 min at HRR 0.7 → 30 × 0.7 × 0.86 × e^(1.67 × 0.7) ≈ 58.4 for women.
        let trimp = Physiology.trimp(hr: hr, restingHR: 50, maxHR: 50 + 100 / 0.7, sex: .female)
        XCTAssertEqual(trimp, 30 * 0.7 * 0.86 * exp(1.67 * 0.7), accuracy: 0.5)
        XCTAssertEqual(Physiology.estimatedMaxHR(age: 34), 184)
    }

    func testGPXContainsHeartRate() {
        let fixes = track(seconds: 5, speed: 3)
        let hr = (0..<5).map { HRSample(t: t0.addingTimeInterval(Double($0)), bpm: 140 + $0, contact: .detected, rrRaw: []) }
        let gpx = GPXExporter.gpx(name: "Test & run", track: fixes, hr: hr)
        XCTAssertTrue(gpx.contains("<gpxtpx:hr>142</gpxtpx:hr>"))
        XCTAssertTrue(gpx.contains("Test &amp; run"))
        XCTAssertEqual(gpx.components(separatedBy: "<trkpt").count - 1, 5)
    }
}

final class SessionStoreTests: XCTestCase {
    func testRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SessionStore(root: root)
        let start = Date(timeIntervalSince1970: 1_700_000_000.25)
        var meta = store.create(kind: .sleep, start: start, deviceName: "WHOOP", rrUnit: .milliseconds, isDemo: false)
        let writer = store.hrWriter(meta.id)
        let samples = [
            HRSample(t: start, bpm: 60, contact: .detected, rrRaw: [1000]),
            HRSample(t: start.addingTimeInterval(1), bpm: 61, contact: .notDetected, rrRaw: []),
            HRSample(t: start.addingTimeInterval(2), bpm: 62, contact: .notSupported, rrRaw: [960, 980]),
        ]
        samples.forEach { writer.append(SessionStore.line($0)) }
        writer.close()
        let read = store.readHR(meta.id)
        XCTAssertEqual(read.map(\.bpm), [60, 61, 62])
        XCTAssertEqual(read.map(\.contact), [.detected, .notDetected, .notSupported])
        XCTAssertEqual(read[2].rrRaw, [960, 980])
        XCTAssertEqual(read[0].t.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.002)

        store.activeSessionID = meta.id
        XCTAssertEqual(store.activeSessionID, meta.id)
        meta.end = start.addingTimeInterval(3)
        store.save(meta)
        let loaded = try XCTUnwrap(store.loadAll().first)
        XCTAssertEqual(try XCTUnwrap(loaded.end).timeIntervalSince1970, try XCTUnwrap(meta.end).timeIntervalSince1970, accuracy: 0.002)
        XCTAssertEqual(loaded.start.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.002)
        store.delete(meta.id)
        XCTAssertNil(store.activeSessionID)
        XCTAssertTrue(store.loadAll().isEmpty)
    }
}

final class PolishTextTests: XCTestCase {
    func testPluralForms() {
        XCTAssertEqual(Format.plural(1, one: "noc", few: "noce", many: "nocy"), "1 noc")
        XCTAssertEqual([2, 3, 4, 22, 34, 102].map { Format.plural($0, one: "noc", few: "noce", many: "nocy") },
                       ["2 noce", "3 noce", "4 noce", "22 noce", "34 noce", "102 noce"])
        XCTAssertEqual([0, 5, 11, 12, 14, 21, 25, 112].map { Format.plural($0, one: "noc", few: "noce", many: "nocy") },
                       ["0 nocy", "5 nocy", "11 nocy", "12 nocy", "14 nocy", "21 nocy", "25 nocy", "112 nocy"])
    }

    func testNumbersArePolish() {
        XCTAssertEqual(Format.km(5240), "5,24", "Polish decimal comma whatever the phone's region")
        XCTAssertEqual(Format.km(5240, locale: Locale(identifier: "en_US")), "5.24")
        XCTAssertEqual(Format.hoursMinutes(309), "5 godz. 9 min")
        XCTAssertEqual(Format.hoursMinutes(45), "45 min")
    }

    func testImportBanner() {
        let now = Date(timeIntervalSince1970: 1_793_790_000)
        func night(ending end: Date, asleep: Double) -> SessionMeta {
            var meta = SessionMeta(id: UUID().uuidString, kind: .sleep, start: end.addingTimeInterval(-7 * 3600), end: end, deviceName: nil, rrUnit: .milliseconds)
            meta.sleepSummary = SleepAnalyzer.analyze(band: [], start: end.addingTimeInterval(-3600), end: end)
            meta.sleepSummary?.asleepMinutes = asleep
            return meta
        }
        let recent = night(ending: now.addingTimeInterval(-1800), asleep: 309)
        XCTAssertEqual(AppModel.importMessage(created: [recent], updated: [], now: now), "Barbara dopisała ostatnią noc. Spałaś 5 godz. 9 min.")
        let old = night(ending: now.addingTimeInterval(-3 * 86400), asleep: 420)
        XCTAssertEqual(AppModel.importMessage(created: [old], updated: [], now: now), "Barbara dopisała noc z opaski. Spałaś 7 godz. 0 min.")
        XCTAssertEqual(AppModel.importMessage(created: [old, old, recent], updated: [], now: now), "Z opaski doszły 3 noce.")
        XCTAssertEqual(AppModel.importMessage(created: Array(repeating: old, count: 5), updated: [], now: now), "Z opaski doszło 5 nocy.")
        XCTAssertEqual(AppModel.importMessage(created: [], updated: [night(ending: now, asleep: 374)], now: now),
                       "Zasnęłaś jeszcze raz, więc noc się wydłużyła: 6 godz. 14 min snu.")
        XCTAssertNil(AppModel.importMessage(created: [], updated: [], now: now))
    }

    func testIllnessSignalsReadInPolish() {
        XCTAssertEqual(IllnessFlag.Signal.allCases.map(\.label), ["wyższe tętno spoczynkowe", "niższe HRV", "cieplejsza skóra", "szybszy oddech"])
    }
}
