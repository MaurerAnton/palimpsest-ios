// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Ports CodecTest.kt and tests Tlv, Frame, Op, RevokeOp, AttachmentRef, Repeat, ChaffPolicy, VaultState.
final class CodecAndFrameTests: XCTestCase {

    // MARK: - Tlv (spec §6.3)

    func testTlvRejectsOverlongAndTruncated() {
        XCTAssertNil(Tlv.parse([1, 0x80, 0x00]))
        XCTAssertNil(Tlv.parse([1, 5, 1, 2]))
        let fields = Tlv.parse([1, 2, 7, 7])
        XCTAssertEqual(fields?.count, 1)
        XCTAssertEqual(fields?[0].tag, 1)
        XCTAssertEqual(fields?[0].value, [7, 7])
    }

    func testTlvRoundTripLongValue() {
        var w = Tlv.Writer()
        let longVal = [UInt8](repeating: 3, count: 300)
        w.put(9, longVal)
        let parsed = Tlv.parse(w.bytes())
        XCTAssertEqual(parsed?.count, 1)
        XCTAssertEqual(parsed?[0].tag, 9)
        XCTAssertEqual(parsed?[0].value, longVal)
    }

    func testTlvRejectsFourPlusLengthBytes() {
        // 4 length bytes with continuation bit set on 4th must fail
        XCTAssertNil(Tlv.parse([1, 0x80, 0x80, 0x80, 0x80, 0x01]))
    }

    // MARK: - Frame (spec §5)

    func testFrameSplitAndDecodeMultiPart() {
        let id = RandomBytes.id()
        let data = (0..<(Format.FRAME_CAP * 2 + 17)).map { UInt8($0 & 0xFF) }
        let frames = Frame.split(kind: .op, objectId: id, data: data)
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames[0].partCount, 3)
        XCTAssertEqual(frames[0].data.count, Format.FRAME_CAP)
        XCTAssertEqual(frames[1].data.count, Format.FRAME_CAP)
        XCTAssertEqual(frames[2].data.count, 17)

        var assembler = FrameAssembler()
        for (i, f) in frames.enumerated() {
            let encoded = f.encode()
            XCTAssertEqual(encoded.count, Format.PT_LEN)
            let decoded = Frame.decode(encoded)
            XCTAssertEqual(decoded, f)
            assembler.add(decoded!, blockIndex: UInt32(i))
        }
        let complete = assembler.complete()
        XCTAssertEqual(complete.count, 1)
        XCTAssertEqual(complete[0].objectId, id)
        XCTAssertEqual(complete[0].data, data)
        XCTAssertEqual(complete[0].blocks, [0, 1, 2])
    }

    func testFrameDecodeRejectsInvalidRules() {
        // Unknown kind (0x03 reserved)
        var pt = [UInt8](repeating: 0, count: Format.PT_LEN)
        pt[0] = 0x03
        XCTAssertNil(Frame.decode(pt))

        // Non-zero padding byte
        let frame = Frame(kind: .op, objectId: RandomBytes.id(), partIndex: 0, partCount: 1, data: [1, 2, 3])
        var enc = frame.encode()
        enc[Format.PT_LEN - 1] = 1
        XCTAssertNil(Frame.decode(enc))

        // part_count == 0
        var zeroCount = frame.encode()
        zeroCount[21] = 0; zeroCount[22] = 0; zeroCount[23] = 0; zeroCount[24] = 0
        XCTAssertNil(Frame.decode(zeroCount))

        // part_index >= part_count
        var badIndex = frame.encode()
        badIndex[17] = 1; badIndex[18] = 0; badIndex[19] = 0; badIndex[20] = 0
        XCTAssertNil(Frame.decode(badIndex))

        // KEYWRAP must have part_count == 1
        var kw2 = Frame(kind: .keywrap, objectId: RandomBytes.id(), partIndex: 0, partCount: 2, data: [UInt8](repeating: 1, count: Format.FRAME_CAP)).encode()
        kw2[21] = 2
        XCTAssertNil(Frame.decode(kw2))

        // Short non-last part rejected
        var shortFirst = frame.encode()
        shortFirst[21] = 2; shortFirst[25] = 1; shortFirst[26] = 0
        XCTAssertNil(Frame.decode(shortFirst))

        // Wrong plaintext size
        XCTAssertNil(Frame.decode([0x02]))
    }

    func testFrameAssemblerDropsIncompleteAndCorrupt() {
        let id = RandomBytes.id()
        var assembler = FrameAssembler()
        // Only part 0 of 2
        assembler.add(Frame(kind: .op, objectId: id, partIndex: 0, partCount: 2, data: [UInt8](repeating: 5, count: Format.FRAME_CAP)), blockIndex: 0)
        XCTAssertTrue(assembler.complete().isEmpty)

        // Conflicting duplicate part marks corrupt
        let id2 = RandomBytes.id()
        var a2 = FrameAssembler()
        a2.add(Frame(kind: .op, objectId: id2, partIndex: 0, partCount: 1, data: [1, 2]), blockIndex: 0)
        a2.add(Frame(kind: .op, objectId: id2, partIndex: 0, partCount: 1, data: [3, 4]), blockIndex: 1)
        XCTAssertTrue(a2.complete().isEmpty)
    }

    // MARK: - Op & RevokeOp (spec §6.2)

    func testOpRoundTripPreservesUnknownFields() {
        let opId = RandomBytes.id()
        let put = PutOp(
            opId: opId,
            hlc: 42,
            sessionId: RandomBytes.id(),
            entryId: RandomBytes.id(),
            supersedes: [seqBytes(16, seed: 2), seqBytes(16, seed: 1)],
            entryType: Format.ENTRY_DIARY,
            createdMs: 1000,
            diaryDate: 19_000,
            title: "Title \u{2713}",
            body: "Body text",
            tags: ["a", "b"],
            unknown: [TlvField(tag: 0x30, value: [9])]
        )
        let op = Op.put(put)
        let encoded = op.encode()
        let decoded = Op.decode(opId: opId, data: encoded)
        XCTAssertEqual(decoded, op)
        if case .put(let back) = decoded {
            XCTAssertEqual(back.unknown.first?.tag, 0x30)
            // Supersedes must be canonical ascending order
            XCTAssertTrue(idLess(back.supersedes[0], back.supersedes[1]))
        } else {
            XCTFail("Expected put op")
        }
    }

    func testOpRejectsSelfSupersedeAndBadInput() {
        let opId = RandomBytes.id()
        let del = DeleteOp(opId: opId, hlc: 1, sessionId: RandomBytes.id(), entryId: RandomBytes.id(), supersedes: [opId])
        XCTAssertNil(Op.decode(opId: opId, data: Op.delete(del).encode()))

        // Random inputs never crash
        for n in 0..<200 {
            let bytes = RandomBytes.bytes(n % 120)
            _ = Op.decode(opId: RandomBytes.id(), data: bytes)
            _ = RevokeOp.decode(opId: RandomBytes.id(), data: bytes)
            _ = Frame.decode(bytes)
            _ = Tlv.parse(bytes)
        }
    }

    func testRevokeOpRoundTripAndSeparation() {
        let opId = RandomBytes.id()
        let rev = RevokeOp(opId: opId, hlc: 7, sessionId: RandomBytes.id(), keywrapId: RandomBytes.id())
        let encoded = rev.encode()
        XCTAssertEqual(RevokeOp.decode(opId: opId, data: encoded), rev)
        XCTAssertNil(Op.decode(opId: opId, data: encoded))

        let del = Op.delete(DeleteOp(opId: RandomBytes.id(), hlc: 1, sessionId: RandomBytes.id(), entryId: RandomBytes.id(), supersedes: []))
        XCTAssertNil(RevokeOp.decode(opId: del.opId, data: del.encode()))
    }

    // MARK: - AttachmentRef (spec §6.4)

    func testAttachmentRefRoundTripAndHeightWithoutWidth() {
        let ref = AttachmentRef(
            seed: [UInt8](repeating: 7, count: 16),
            parts: 3,
            size: 10_000,
            mime: "image/jpeg",
            thumb: (seed: [UInt8](repeating: 9, count: 16), parts: 1),
            durationMs: 0,
            width: 1920,
            height: 1080,
            name: ""
        )
        XCTAssertEqual(AttachmentRef.decode(ref.encode()), ref)

        let named = AttachmentRef(
            seed: ref.seed,
            parts: 3,
            size: 10_000,
            mime: "application/pdf",
            thumb: nil,
            durationMs: 0,
            width: 1920,
            height: 1080,
            name: "report.pdf"
        )
        XCTAssertEqual(AttachmentRef.decode(named.encode()), named)

        // Height without width survives rewrite
        let hOnly = AttachmentRef(seed: [UInt8](repeating: 8, count: 16), parts: 1, size: 5, mime: "image/jpeg", thumb: nil, durationMs: 0, width: 0, height: 2, name: "")
        XCTAssertEqual(AttachmentRef.decode(hOnly.encode()), hOnly)

        XCTAssertNil(AttachmentRef.decode([1, 2, 3]))
    }

    // MARK: - Repeat & CalendarMath (spec §6.3)

    func testCalendarRoundTrips() {
        let c0 = CalendarMath.civil(0)
        XCTAssertEqual(c0.year, 1970)
        XCTAssertEqual(c0.month, 1)
        XCTAssertEqual(c0.day, 1)
        XCTAssertEqual(CalendarMath.days(year: 2024, month: 2, day: 29), CalendarMath.days(year: 2024, month: 3, day: 1) - 1)
        for d in [0, 59, 365, 11_016, 19_782, 20_000, 30_000] {
            let c = CalendarMath.civil(UInt32(d))
            XCTAssertEqual(CalendarMath.days(year: c.year, month: c.month, day: c.day), UInt32(d))
        }
        XCTAssertEqual(CalendarMath.weekday(CalendarMath.days(year: 2026, month: 12, day: 7)), 0)
    }

    func testDaysComeBackOnRhythm() {
        let daily = Repeat(unit: .day, every: 1)
        XCTAssertEqual(daily.next(due: 100, today: 100), 101)
        XCTAssertEqual(daily.next(due: 100, today: 103), 104)
        XCTAssertEqual(daily.next(due: 105, today: 100), 106)

        let every3 = Repeat(unit: .day, every: 3)
        XCTAssertEqual(every3.next(due: 100, today: 104), 106)
        XCTAssertEqual(every3.next(due: 100, today: 1_000_000), 1_000_000 + (3 - (1_000_000 - 100) % 3))
    }

    func testWeeksMonthsYears() {
        let mon = CalendarMath.days(year: 2026, month: 12, day: 7)
        let mwf = Repeat(unit: .week, every: 1, weekdays: 0b10101, day: 0)
        XCTAssertEqual(mwf.next(due: mon, today: mon), mon + 2)
        XCTAssertEqual(mwf.next(due: mon + 4, today: mon + 4), mon + 7)

        let biweekly = Repeat(unit: .week, every: 2)
        XCTAssertEqual(biweekly.next(due: mon, today: mon), mon + 14)
        XCTAssertEqual(biweekly.next(due: mon, today: mon + 15), mon + 28)
        XCTAssertEqual(biweekly.first(today: mon), mon)

        let fri = Repeat(unit: .week, every: 1, weekdays: 0b10000, day: 0)
        XCTAssertEqual(fri.first(today: mon), mon + 4)

        let jan31 = CalendarMath.days(year: 2027, month: 1, day: 31)
        let monthly = Repeat(unit: .month, every: 1).anchored(due: jan31)
        let feb = monthly.next(due: jan31, today: jan31)
        let febC = CalendarMath.civil(feb)
        XCTAssertEqual(febC.year, 2027); XCTAssertEqual(febC.month, 2); XCTAssertEqual(febC.day, 28)
        let marC = CalendarMath.civil(monthly.next(due: feb, today: feb))
        XCTAssertEqual(marC.year, 2027); XCTAssertEqual(marC.month, 3); XCTAssertEqual(marC.day, 31)

        let leapDay = CalendarMath.days(year: 2028, month: 2, day: 29)
        let yearly = Repeat(unit: .year, every: 1).anchored(due: leapDay)
        let nextY = CalendarMath.civil(yearly.next(due: leapDay, today: leapDay))
        XCTAssertEqual(nextY.year, 2029); XCTAssertEqual(nextY.month, 2); XCTAssertEqual(nextY.day, 28)

        let on15 = Repeat(unit: .month, every: 1, weekdays: 0, day: 15)
        XCTAssertEqual(CalendarMath.civil(on15.first(today: CalendarMath.days(year: 2026, month: 12, day: 20))).month, 1)
        XCTAssertEqual(CalendarMath.civil(on15.first(today: CalendarMath.days(year: 2026, month: 12, day: 10))).day, 15)
    }

    func testRepeatEncodeDecodeValidation() {
        let r = Repeat(unit: .week, every: 2, weekdays: 0b11111, day: 0)
        XCTAssertEqual(Repeat.decode(r.encode()), r)
        XCTAssertNil(Repeat.decode([9, 1, 0, 0, 0]))
        XCTAssertNil(Repeat.decode([1, 0, 0, 0, 0]))
        XCTAssertNil(Repeat.decode([1, 1, 0, 0]))
    }

    // MARK: - ChaffPolicy (spec §9)

    func testBurstsAreRareLargeAndInRange() {
        var rng = TestLcg(seed: 1)
        let draws = 400_000
        var bursts: [Int] = []
        for _ in 0..<draws {
            let b = ChaffPolicy.burst(&rng, policy: .standard)
            if b > 0 { bursts.append(b) }
        }
        let rate = Double(bursts.count) / Double(draws)
        XCTAssertGreaterThanOrEqual(rate, 0.004)
        XCTAssertLessThanOrEqual(rate, 0.006)
        XCTAssertTrue(bursts.allSatisfy { $0 >= 64 && $0 <= 2048 })
        let mean = Double(bursts.reduce(0, +)) / Double(bursts.count)
        XCTAssertGreaterThanOrEqual(mean, 950.0)
        XCTAssertLessThanOrEqual(mean, 1160.0)
        XCTAssertEqual(ChaffPolicy.burstMean(.standard), 5.28, accuracy: 1e-9)
    }

    // MARK: - VaultState (spec §7)

    func testStateEditSupersedesAndMarksDead() {
        let entryId = RandomBytes.id()
        var ops: [Id: Op] = [:]
        func makePut(hlc: UInt64, parents: [Id]) -> Id {
            var sup: [Id] = []
            for p in parents {
                if let o = ops[p] { sup.append(contentsOf: o.supersedes) }
                sup.append(p)
            }
            let opId = RandomBytes.id()
            ops[opId] = .put(PutOp(
                opId: opId, hlc: hlc, sessionId: RandomBytes.id(), entryId: entryId,
                supersedes: sup, entryType: 1, createdMs: 0, diaryDate: nil,
                title: "t\(hlc)", body: "", tags: [], unknown: []
            ))
            return opId
        }
        let a = makePut(hlc: 1, parents: [])
        let b = makePut(hlc: 2, parents: [a])
        let state = VaultState.compute(ops: ops)
        XCTAssertEqual(state.entries[entryId]?.head, b)
        XCTAssertEqual(state.dead, [a])
    }

    func testStateConcurrentEditsConflictAndResurrection() {
        let entryId = RandomBytes.id()
        var ops: [Id: Op] = [:]
        func put(hlc: UInt64, parents: [Id]) -> Id {
            var sup: [Id] = []
            for p in parents {
                if let o = ops[p] { sup.append(contentsOf: o.supersedes) }
                sup.append(p)
            }
            let opId = RandomBytes.id()
            ops[opId] = .put(PutOp(
                opId: opId, hlc: hlc, sessionId: RandomBytes.id(), entryId: entryId,
                supersedes: sup, entryType: 1, createdMs: 0, diaryDate: nil,
                title: "t\(hlc)", body: "", tags: [], unknown: []
            ))
            return opId
        }
        let a = put(hlc: 1, parents: [])
        _ = put(hlc: 2, parents: [a])
        _ = put(hlc: 3, parents: [a])
        XCTAssertEqual(VaultState.compute(ops: ops).entries[entryId]?.others.count, 1)

        let b = put(hlc: 4, parents: [a])
        let c = put(hlc: 5, parents: [b])
        ops.removeValue(forKey: b) // purged; a comes back from old copy
        ops[a] = .put(PutOp(opId: a, hlc: 1, sessionId: RandomBytes.id(), entryId: entryId, supersedes: [], entryType: 1, createdMs: 0, diaryDate: nil, title: "t1", body: "", tags: [], unknown: []))
        let s = VaultState.compute(ops: ops)
        XCTAssertEqual(s.entries[entryId]?.head, c)
        XCTAssertTrue(s.dead.contains(a))
    }

    func testStateDeleteVsConcurrentPut() {
        let entryId = RandomBytes.id()
        var ops: [Id: Op] = [:]
        let a = RandomBytes.id()
        ops[a] = .put(PutOp(opId: a, hlc: 1, sessionId: RandomBytes.id(), entryId: entryId, supersedes: [], entryType: 1, createdMs: 0, diaryDate: nil, title: "a", body: "", tags: [], unknown: []))
        let d = RandomBytes.id()
        ops[d] = .delete(DeleteOp(opId: d, hlc: 2, sessionId: RandomBytes.id(), entryId: entryId, supersedes: [a]))
        XCTAssertNil(VaultState.compute(ops: ops).entries[entryId])
        let p = RandomBytes.id()
        ops[p] = .put(PutOp(opId: p, hlc: 3, sessionId: RandomBytes.id(), entryId: entryId, supersedes: [a], entryType: 1, createdMs: 0, diaryDate: nil, title: "p", body: "", tags: [], unknown: []))
        XCTAssertNotNil(VaultState.compute(ops: ops).entries[entryId])
    }
}
