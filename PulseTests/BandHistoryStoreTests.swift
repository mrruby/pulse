import XCTest
@testable import Pulse

final class BandHistoryStoreTests: XCTestCase {
    private func sample(_ index: UInt32, t: Double, hr: Int? = 60) -> BandSample {
        BandSample(recordIndex: index, t: t, hr: hr, rrMs: [1000, 990], dynAccelG: 0.01,
                   gravity: SIMD3<Float>(0.1, 0.2, 0.97), skinTempC: 33.25, bandState: 2, steps: 1234, spo2: 96)
    }

    func testRoundTripDedupeAndRange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = BandHistoryStore(root: root)
        let t0 = 1_793_700_000.5
        for i in 0..<10 { store.add(sample(UInt32(100 + i), t: t0 + Double(i), hr: i == 3 ? nil : 60 + i)) }
        XCTAssertTrue(store.commit())
        // Replayed records (same or lower index) are ignored.
        store.add(sample(105, t: t0 + 5))
        store.add(sample(110, t: t0 + 10))
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertTrue(store.commit())

        let reopened = BandHistoryStore(root: root)
        XCTAssertEqual(reopened.state.lastRecordIndex, 110)
        XCTAssertEqual(reopened.state.totalRecords, 11)
        let all = reopened.samples(from: Date(timeIntervalSince1970: t0), to: Date(timeIntervalSince1970: t0 + 100))
        XCTAssertEqual(all.count, 11)
        XCTAssertEqual(all[0], sample(100, t: t0, hr: 60))
        XCTAssertNil(all[3].hr)
        let some = reopened.samples(from: Date(timeIntervalSince1970: t0 + 2), to: Date(timeIntervalSince1970: t0 + 5))
        XCTAssertEqual(some.map(\.recordIndex), [102, 103, 104])
    }

    func testStateByteIsKeptAndOldRowsStillDecode() throws {
        var withByte = sample(1, t: 1_793_700_000)
        withByte.stateByte = 0x25 // SLEEP plus low bits
        let decoded = try XCTUnwrap(BandHistoryStore.decode([UInt8](BandHistoryStore.encode(withByte)), at: 0))
        XCTAssertEqual(decoded.bandState, 2)
        XCTAssertEqual(decoded.stateByte, 0x25)
        XCTAssertEqual(decoded, withByte)

        // Rows written before the whole byte was kept hold just the band state.
        var old = sample(2, t: 1_793_700_001)
        old.bandState = 3
        var row = [UInt8](BandHistoryStore.encode(old))
        XCTAssertEqual(row[40], 3)
        let legacy = try XCTUnwrap(BandHistoryStore.decode(row, at: 0))
        XCTAssertEqual(legacy.bandState, 3)
        XCTAssertNil(legacy.stateByte)
        row[40] = 0
        XCTAssertEqual(BandHistoryStore.decode(row, at: 0)?.bandState, 0)
    }
}

final class HeartRateMinutesTests: XCTestCase {
    func testAggregatesFullMinutesAndSkipsRuns() {
        let t0 = 1_793_700_000.0 // a whole minute
        var samples: [BandSample] = []
        for s in 0..<180 {
            // Minute 0: 60 s at 60 bpm. Minute 1: only 10 readings. Minute 2: 70 bpm.
            let hr: Int? = s < 60 ? 60 : (s < 120 ? (s < 70 ? 80 : nil) : 70)
            samples.append(BandSample(recordIndex: UInt32(s), t: t0 + Double(s), hr: hr, rrMs: [], dynAccelG: nil, gravity: nil, skinTempC: nil, bandState: 0, steps: 0, spo2: nil))
        }
        let all = HeartRateMinutes.aggregate(samples)
        XCTAssertEqual(all.map(\.v), [60, 70])
        XCTAssertEqual(all.map { $0.t.timeIntervalSince1970 }, [t0, t0 + 120])

        let run = DateInterval(start: Date(timeIntervalSince1970: t0 + 130), duration: 300)
        XCTAssertEqual(HeartRateMinutes.aggregate(samples, excluding: [run]).map(\.v), [60])
    }
}
