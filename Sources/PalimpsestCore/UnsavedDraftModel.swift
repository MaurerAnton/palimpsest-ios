// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Binary codec for sealing unsaved drafts under a vault's key (ported from UnsavedDraft.kt).
/// Format version 2.
public enum UnsavedDraftCodec {
    private static let version: UInt8 = 2

    public static func encode(_ d: Draft) -> [UInt8] {
        var out: [UInt8] = [version]
        writeText(d.entryId, into: &out)
        writeText(d.kind.rawValue, into: &out)
        writeText(d.title, into: &out)
        writeText(d.body, into: &out)
        out.append(d.done ? 1 : 0)
        writeOptionalInt(d.diaryDate, into: &out)
        writeText(d.folderId, into: &out)
        writeInt32(Int32(d.color), into: &out)
        out.append(d.pinned ? 1 : 0)
        writeInt32(Int32(d.tags.count), into: &out)
        for t in d.tags {
            writeText(t, into: &out)
        }
        writeOptionalInt(d.dueDate, into: &out)
        if let r = d.repeatRule {
            out.append(1)
            writeText(r.unit.rawValue, into: &out)
            writeInt32(Int32(r.every), into: &out)
            out.append(r.weekdays)
            out.append(r.day)
        } else {
            out.append(0)
        }
        writeText(d.conflictBody, into: &out)
        out.append(d.readOnly ? 1 : 0)
        if let burn = d.burnAtMs {
            out.append(1)
            writeInt64(burn, into: &out)
        } else {
            out.append(0)
        }
        out.append(d.burnOnRead ? 1 : 0)
        return out
    }

    public static func decode(_ bytes: [UInt8]) -> Draft? {
        var cursor = 0
        func readByte() -> UInt8? {
            guard cursor < bytes.count else { return nil }
            let b = bytes[cursor]
            cursor += 1
            return b
        }
        func readBool() -> Bool? {
            guard let b = readByte() else { return nil }
            return b != 0
        }
        func readInt32() -> Int32? {
            guard cursor + 4 <= bytes.count else { return nil }
            let v = Int32(bitPattern: LE.readU32(bytes, cursor))
            cursor += 4
            return v
        }
        func readInt64() -> Int64? {
            guard cursor + 8 <= bytes.count else { return nil }
            let v = Int64(bitPattern: LE.readU64(bytes, cursor))
            cursor += 8
            return v
        }
        func readText() -> String?? {
            guard let n = readInt32() else { return nil }
            if n < 0 { return .some(nil) }
            let count = Int(n)
            guard cursor + count <= bytes.count else { return nil }
            let slice = Array(bytes[cursor..<(cursor + count)])
            cursor += count
            guard let s = String(bytes: slice, encoding: .utf8) else { return nil }
            return .some(s)
        }
        func readOptionalInt() -> Int?? {
            guard let present = readBool() else { return nil }
            if !present { return .some(nil) }
            guard let v = readInt32() else { return nil }
            return .some(Int(v))
        }

        guard let ver = readByte(), ver == version else { return nil }
        guard let entryIdOpt = readText() else { return nil }
        let entryId = entryIdOpt
        guard let kindOpt = readText(), let kindStr = kindOpt, let kind = EntryKind(rawValue: kindStr) else { return nil }
        guard let titleOpt = readText() else { return nil }
        let title = titleOpt ?? ""
        guard let bodyOpt = readText() else { return nil }
        let body = bodyOpt ?? ""
        guard let done = readBool() else { return nil }
        guard let diaryDateOpt = readOptionalInt() else { return nil }
        let diaryDate = diaryDateOpt
        guard let folderIdOpt = readText() else { return nil }
        let folderId = folderIdOpt
        guard let color = readInt32() else { return nil }
        guard let pinned = readBool() else { return nil }
        guard let tagCount32 = readInt32() else { return nil }
        let tagCount = Int(tagCount32)
        if tagCount < 0 || tagCount > 10_000 { return nil }
        var tags: [String] = []
        tags.reserveCapacity(tagCount)
        for _ in 0..<tagCount {
            guard let tOpt = readText() else { return nil }
            tags.append(tOpt ?? "")
        }
        guard let dueDateOpt = readOptionalInt() else { return nil }
        let dueDate = dueDateOpt
        guard let hasRepeat = readBool() else { return nil }
        var repeatRule: Repeat? = nil
        if hasRepeat {
            guard let unitOpt = readText(),
                  let unitStr = unitOpt,
                  let unit = RepeatUnit(rawValue: unitStr),
                  let every = readInt32(),
                  let wd = readByte(),
                  let day = readByte() else {
                return nil
            }
            repeatRule = Repeat(unit: unit, every: UInt32(max(0, every)), weekdays: wd, day: day)
        }
        guard let conflictOpt = readText() else { return nil }
        let conflictBody = conflictOpt
        guard let readOnly = readBool() else { return nil }
        guard let hasBurnAt = readBool() else { return nil }
        var burnAtMs: Int64? = nil
        if hasBurnAt {
            guard let b = readInt64() else { return nil }
            burnAtMs = b
        }
        guard let burnOnRead = readBool() else { return nil }
        return Draft(
            entryId: entryId,
            kind: kind,
            title: title,
            body: body,
            savedTitle: "",
            savedBody: "",
            done: done,
            diaryDate: diaryDate,
            folderId: folderId,
            color: Int(color),
            pinned: pinned,
            tags: tags,
            conflictBody: conflictBody,
            dueDate: dueDate,
            repeatRule: repeatRule,
            readOnly: readOnly,
            burnAtMs: burnAtMs,
            burnOnRead: burnOnRead
        )
    }

    private static func writeText(_ s: String?, into out: inout [UInt8]) {
        guard let s = s else {
            appendInt32(-1, to: &out)
            return
        }
        let utf8 = Array(s.utf8)
        appendInt32(Int32(utf8.count), to: &out)
        out.append(contentsOf: utf8)
    }

    private static func writeOptionalInt(_ v: Int?, into out: inout [UInt8]) {
        out.append(v != nil ? 1 : 0)
        if let v = v {
            appendInt32(Int32(v), to: &out)
        }
    }

    private static func writeInt32(_ v: Int32, into out: inout [UInt8]) {
        appendInt32(v, to: &out)
    }

    private static func writeInt64(_ v: Int64, into out: inout [UInt8]) {
        out.append(contentsOf: LE.u64(UInt64(bitPattern: v)))
    }

    private static func appendInt32(_ v: Int32, to out: inout [UInt8]) {
        out.append(contentsOf: LE.u32(UInt32(bitPattern: v)))
    }
}
