import XCTest
@testable import Pulse

/// Vectors are real captures or source-pinned frames from docs/WHOOP5_PROTOCOL.md §4.4/§5
/// and docs/WHOOP5_DATA_AND_SLEEP.md §1.5.
final class Whoop5ProtocolTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] { [UInt8](hex: hex)! }

    func testCRCCheckValues() {
        let check = Array("123456789".utf8)
        XCTAssertEqual(Whoop5.crc16Modbus(check[...]), 0x4B37)
        XCTAssertEqual(Whoop5.crc32(check[...]), 0xCBF4_3926)
    }

    func testCommandFramesMatchVectors() {
        XCTAssertEqual(Whoop5Command.clientHello, bytes("aa 01 08 00 00 01 e6 71 23 01 91 01 36 3e 5c 8d"))
        XCTAssertEqual(Whoop5Command.getHello.frame(sequence: 2), bytes("aa 01 08 00 00 01 e6 71 23 02 91 01 6f 80 1a 8f"))
        XCTAssertEqual(Whoop5Command.toggleRealtimeHR(true).frame(sequence: 6), bytes("aa 01 08 00 00 01 e6 71 23 06 03 01 2b c0 64 cb"))
        XCTAssertEqual(Whoop5Command.toggleRealtimeHR(false).frame(sequence: 14), bytes("aa 01 08 00 00 01 e6 71 23 0e 03 00 05 a1 70 b2"))
        XCTAssertEqual(Whoop5Command.getClock.frame(sequence: 8), bytes("aa 01 08 00 00 01 e6 71 23 08 0b 00 bf 57 24 7e"))
        XCTAssertEqual(Whoop5Command.setClock(Date(timeIntervalSince1970: 1_793_707_200)).frame(sequence: 7),
                       bytes("aa 01 10 00 00 01 e0 d1 23 07 0a c0 cc e9 6a 00 00 00 00 00 e5 d4 fa 80"))
        XCTAssertEqual(Whoop5Command.getDataRange.frame(sequence: 9), bytes("aa 01 08 00 00 01 e6 71 23 09 22 00 63 a2 a0 3b"))
        XCTAssertEqual(Whoop5Command.sendHistory.frame(sequence: 10), bytes("aa 01 08 00 00 01 e6 71 23 0a 16 00 cd ef cc 82"))
        XCTAssertEqual(Whoop5Command.abortHistory.frame(sequence: 12), bytes("aa 01 08 00 00 01 e6 71 23 0c 14 00 fd f1 77 b4"))
        XCTAssertEqual(Whoop5Command.getBattery.frame(sequence: 13), bytes("aa 01 08 00 00 01 e6 71 23 0d 1a 00 44 b6 36 2b"))
        // V4: the real ACK for the V3 HISTORY_END token.
        XCTAssertEqual(Whoop5Command.historyAck(token: bytes("41 b6 01 00 10 00 00 00")).frame(sequence: 0),
                       bytes("aa 01 10 00 00 01 e0 d1 23 00 17 01 41 b6 01 00 10 00 00 00 66 7d a4 fb"))
        XCTAssertEqual(Whoop5Command.getBroadcastFlag.frame(sequence: 3),
                       bytes("aa 01 28 00 00 01 ed b1 23 03 79 01 77 68 6f 6f 70 5f 6c 69 76 65 5f 68 72 5f 69 6e 5f 61 64 76 5f 69 6e 64 5f 70 6b 74 00 00 00 00 bb 60 e5 5e"))
        XCTAssertNil(Whoop5Command.historyAck(token: [1, 2, 3]).frame(sequence: 0))
    }

    func testAllowlistExcludesDangerousCommands() {
        // Forget bonds, trims, read pointer, reboot/power, firmware/DFU, calibration resets,
        // certificates, lock, persistent config writes.
        let dangerous: Set<UInt8> = [15, 25, 33, 29, 32, 36, 37, 38, 45, 83, 85, 99, 100, 101, 142, 143, 144,
                                     155, 156, 157, 158, 159, 119, 120, 14, 140, 148, 149, 153, 154, 61]
        XCTAssertTrue(Whoop5Command.allowedIDs.isDisjoint(with: dangerous))
        XCTAssertEqual(Whoop5Command.allowedIDs, [145, 3, 11, 10, 34, 22, 23, 20, 26, 121])
    }

    func testDecodeBatteryResponse() {
        let frame = bytes("aa 01 10 00 01 00 20 81 24 93 1a 02 01 2f 00 00 00 00 00 00 f1 c1 32 cb")
        XCTAssertTrue(Whoop5.isValid(frame))
        guard case .response(let r) = Whoop5Packet.decode(frame) else { return XCTFail() }
        XCTAssertEqual(r.command, 26)
        XCTAssertEqual(r.originSequence, 2)
        XCTAssertEqual(r.result, 1)
        XCTAssertEqual(r.body.u32(0), 47)
    }

    func testDecodeHistoryEnd() {
        let frame = bytes("aa 01 1c 00 01 00 23 d1 31 6a 02 84 a3 26 6a 0a 37 3d 00 00 00 41 b6 01 00 10 00 00 00 00 00 00 44 d2 1e 3d")
        XCTAssertTrue(Whoop5.isValid(frame))
        XCTAssertEqual(Whoop5Packet.decode(frame), .metadata(.historyEnd(token: bytes("41 b6 01 00 10 00 00 00"), expectedCount: 61)))
    }

    func testDecodeRealtime() {
        let frame = bytes("aa011800010022e128029ea0266aae4762025b024b020000000001005ed515dc")
        XCTAssertEqual(Whoop5Packet.decode(frame), .realtime(unix: 1_780_916_382, hr: 98, rrMs: [603, 587]))
    }

    func testDataRangeBacklog() {
        let frame = bytes("""
        aa 01 4c 00 01 00 32 d1 24 98 22 07 01 01 80 b9 01 00 5a b7 01 00 48 b9 01 00 5a b7 01 00
        10 00 00 00 00 00 02 00 da 1b 00 00 0e e3 1d 00 b0 e1 ff 69 d7 43 00 00 a3 ab 26 6a 3d 4a
        00 00 a3 ab 26 6a 3d 4a 00 00 7c c7 26 6a 5c 4f 00 00 00 00 62 39 77 f5
        """)
        XCTAssertTrue(Whoop5.isValid(frame))
        guard case .response(let r) = Whoop5Packet.decode(frame), let range = Whoop5DataRange(body: r.body) else { return XCTFail() }
        XCTAssertEqual(range.capacity, 131_072)
        XCTAssertEqual(range.backlogPages, 494)
    }

    func testReassemblerAcrossFragmentsAndJunk() {
        let frame = bytes("aa011800010022e128029ea0266aae4762025b024b020000000001005ed515dc")
        var r = Whoop5Reassembler()
        XCTAssertTrue(r.feed([0x00, 0x13] + Array(frame[0..<5])).isEmpty)
        XCTAssertTrue(r.feed(Array(frame[5..<20])).isEmpty)
        XCTAssertEqual(r.feed(Array(frame[20...]) + Array(frame[0..<3])), [frame])
        XCTAssertEqual(r.feed(Array(frame[3...])), [frame])

        var corrupted = frame
        corrupted[20] ^= 0xFF
        var r2 = Whoop5Reassembler()
        XCTAssertTrue(r2.feed(corrupted).isEmpty)
    }

    // MARK: R18

    func testR18VectorAWorn() throws {
        let frame = bytes("aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817")
        XCTAssertTrue(Whoop5.isValid(frame))
        let s = try XCTUnwrap(BandSample(frame: frame))
        XCTAssertEqual(s.recordIndex, 25_443_699)
        XCTAssertEqual(Int(s.t), 1_780_916_150)
        XCTAssertEqual(s.hr, 102)
        XCTAssertEqual(s.rrMs, [602, 613])
        XCTAssertEqual(try XCTUnwrap(s.skinTempC), 30.57, accuracy: 0.001)
        XCTAssertEqual(s.bandState, 0)
        XCTAssertEqual(s.steps, 50)
        XCTAssertEqual(Double(try XCTUnwrap(s.dynAccelG)), 0.00916, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(s.zAngle), 29.51, accuracy: 0.01)
        XCTAssertNil(s.spo2)
    }

    func testR18VectorCOffWrist() throws {
        let frame = bytes("aa01740001003fb12f12803a3d84018889266a3d0a00000000000000000000000000000000000000000064c33b52b47d3fe1ba1dbda470ecbd000064000000000000000000e500e200c708000c010c020c0000000000000000000000000000000000000000000000010000008080000000000000000000009ffafe6c")
        let s = try XCTUnwrap(BandSample(frame: frame))
        XCTAssertNil(s.hr)
        XCTAssertEqual(try XCTUnwrap(s.skinTempC), 22.47, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.zAngle), -6.64, accuracy: 0.01)
    }

    func testR18VectorDOneRR() throws {
        let frame = bytes("aa01740001003fb12f128034d67c000ece296a0a77003f01fc0300000000000000203a0302e30000ff00f8093c1f8534bcc3a5473f4819243f85a6000000000000000000001b012601e80b5003010c020c00000000000000000000000000000000000000000000050100ced7241c0000006ead8cc00000008775b70c")
        let s = try XCTUnwrap(BandSample(frame: frame))
        XCTAssertEqual(s.hr, 63)
        XCTAssertEqual(s.rrMs, [1020])
        XCTAssertEqual(s.steps, 42629)
        XCTAssertEqual(try XCTUnwrap(s.zAngle), 39.42, accuracy: 0.01)
    }

    func testR18SyntheticSleepAndSpO2() throws {
        let sleep = bytes("aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d0000000000002000000000000000000000000000000000000000000000000000000000000000000000000000007c2b9425")
        let s = try XCTUnwrap(BandSample(frame: sleep))
        XCTAssertEqual(s.hr, 58)
        XCTAssertEqual(s.rrMs, [1024, 980])
        XCTAssertEqual(s.bandState, 2)
        XCTAssertEqual(try XCTUnwrap(s.skinTempC), 34.12, accuracy: 0.001)
        XCTAssertNil(s.spo2)

        let spo2 = bytes("aa01740001003fb12f128007000000803bb16a0000003a020004d403000000000000000000000000000ad7a33c00000000000000000000803fd204000000000000000000004b014901540d00000000000020610000000000000000000000000000000000000000000000000000000000000000000000000072f150a3")
        XCTAssertEqual(BandSample(frame: spo2)?.spo2, 97)
    }

    func testHelloParsing() {
        var body = [UInt8](repeating: 0, count: 107)
        body[0] = 1
        body.replaceSubrange(1..<5, with: [0xF3, 0x01, 0, 0]) // 499 → 49.9 %
        body.replaceSubrange(6..<10, with: [0xC0, 0xCC, 0xE9, 0x6A]) // 1793707200
        body[91] = 50; body[92] = 42; body[93] = 1
        body[101] = 0; body[102] = 1
        let hello = Whoop5Hello(body: body)
        XCTAssertEqual(hello?.batteryPercent, 49.9)
        XCTAssertEqual(hello?.clock?.timeIntervalSince1970, 1_793_707_200)
        XCTAssertEqual(hello?.firmware, "50.42.1.0")
        XCTAssertEqual(hello?.wristOn, true)
    }

    func testOpeningTheAppStartsARoundUnlessOneJustRan() {
        let now = Date(timeIntervalSince1970: 1_793_707_200)
        func should(_ phase: Whoop5Session.Phase = .ready, running: Bool = false, ago: TimeInterval?) -> Bool {
            Whoop5Session.shouldSyncOnForeground(phase: phase, running: running, lastRoundEnd: ago.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertTrue(should(ago: nil), "no round yet")
        XCTAssertTrue(should(ago: 61))
        XCTAssertTrue(should(ago: 14 * 60))
        XCTAssertFalse(should(ago: 30), "a round just finished and imported")
        XCTAssertFalse(should(running: true, ago: 600))
        XCTAssertFalse(should(.handshaking, ago: 600), "the handshake starts its own round")
        XCTAssertFalse(should(.needsPairing, ago: nil))
        XCTAssertEqual(Whoop5Session.foregroundSyncGap, 60)
        // A round of a few records (the band keeping up while the app is open) must not chain another.
        XCTAssertGreaterThan(Whoop5Session.continueAfterRecords, 11)
        XCTAssertLessThan(Whoop5Session.continueAfterRecords, 890)
    }
}
