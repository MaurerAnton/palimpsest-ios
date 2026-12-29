// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public let OP_VERSION: UInt8 = 1
public let OP_TYPE_PUT: UInt8 = 0x01
public let OP_TYPE_DELETE: UInt8 = 0x02
public let OP_TYPE_REVOKE: UInt8 = 0x03
public let OP_HEADER_SIZE = 1 + 1 + 8 + 16

private let REPEATABLE_TAGS: Set<UInt8> = [Format.T_TAG, Format.T_ATTACHMENT]
private let KNOWN_PUT_TAGS: Set<UInt8> = [
    Format.T_ENTRY_ID,
    Format.T_SUPERSEDES,
    Format.T_ENTRY_TYPE,
    Format.T_CREATED,
    Format.T_DIARY_DATE,
    Format.T_TITLE,
    Format.T_BODY,
    Format.T_TAG
]

/// A PUT operation (revision of an entry or settings, spec §6.2).
public struct PutOp: Equatable {
    public var opId: Id
    public var hlc: UInt64
    public var sessionId: Id
    public var entryId: Id
    /// Every ancestor revision this operation replaces (spec §7.1).
    public var supersedes: [Id]
    public var entryType: UInt8
    public var createdMs: UInt64
    public var diaryDate: UInt32?
    public var title: String
    public var body: String
    public var tags: [String]
    /// Fields from newer versions preserved verbatim on rewrite.
    public var unknown: [TlvField]

    public init(
        opId: Id,
        hlc: UInt64,
        sessionId: Id,
        entryId: Id,
        supersedes: [Id],
        entryType: UInt8,
        createdMs: UInt64,
        diaryDate: UInt32?,
        title: String,
        body: String,
        tags: [String],
        unknown: [TlvField]
    ) {
        self.opId = opId
        self.hlc = hlc
        self.sessionId = sessionId
        self.entryId = entryId
        self.supersedes = Array(Set(supersedes)).sorted(by: idLess)
        self.entryType = entryType
        self.createdMs = createdMs
        self.diaryDate = diaryDate
        self.title = title
        self.body = body
        self.tags = tags
        self.unknown = unknown
    }
}

/// A DELETE operation (tombstone, spec §6.2).
public struct DeleteOp: Equatable {
    public var opId: Id
    public var hlc: UInt64
    public var sessionId: Id
    public var entryId: Id
    public var supersedes: [Id]

    public init(opId: Id, hlc: UInt64, sessionId: Id, entryId: Id, supersedes: [Id]) {
        self.opId = opId
        self.hlc = hlc
        self.sessionId = sessionId
        self.entryId = entryId
        self.supersedes = Array(Set(supersedes)).sorted(by: idLess)
    }
}

/// Entry log operation.
public enum Op: Equatable {
    case put(PutOp)
    case delete(DeleteOp)

    public var opId: Id {
        switch self {
        case .put(let p): return p.opId
        case .delete(let d): return d.opId
        }
    }

    public var hlc: UInt64 {
        switch self {
        case .put(let p): return p.hlc
        case .delete(let d): return d.hlc
        }
    }

    public var entryId: Id {
        switch self {
        case .put(let p): return p.entryId
        case .delete(let d): return d.entryId
        }
    }

    public var supersedes: [Id] {
        switch self {
        case .put(let p): return p.supersedes
        case .delete(let d): return d.supersedes
        }
    }

    public func encode() -> [UInt8] {
        let type: UInt8
        let hlcVal: UInt64
        let sessionIdVal: Id
        let entryIdVal: Id
        let supersedesVal: [Id]
        switch self {
        case .put(let p):
            type = OP_TYPE_PUT
            hlcVal = p.hlc
            sessionIdVal = p.sessionId
            entryIdVal = p.entryId
            supersedesVal = p.supersedes.sorted(by: idLess)
        case .delete(let d):
            type = OP_TYPE_DELETE
            hlcVal = d.hlc
            sessionIdVal = d.sessionId
            entryIdVal = d.entryId
            supersedesVal = d.supersedes.sorted(by: idLess)
        }

        var out: [UInt8] = []
        out.reserveCapacity(OP_HEADER_SIZE + 128)
        out.append(OP_VERSION)
        out.append(type)
        out.append(contentsOf: LE.u64(hlcVal))
        out.append(contentsOf: sessionIdVal)

        var w = Tlv.Writer()
        w.put(Format.T_ENTRY_ID, entryIdVal)
        var supBytes: [UInt8] = []
        supBytes.reserveCapacity(supersedesVal.count * 16)
        for id in supersedesVal {
            supBytes.append(contentsOf: id)
        }
        w.put(Format.T_SUPERSEDES, supBytes)

        if case .put(let p) = self {
            w.putU8(Format.T_ENTRY_TYPE, p.entryType)
            w.putU64(Format.T_CREATED, p.createdMs)
            if let d = p.diaryDate {
                w.putU32(Format.T_DIARY_DATE, d)
            }
            w.put(Format.T_TITLE, Array(p.title.utf8))
            w.put(Format.T_BODY, Array(p.body.utf8))
            for t in p.tags {
                w.put(Format.T_TAG, Array(t.utf8))
            }
            for f in p.unknown {
                w.put(f.tag, f.value)
            }
        }
        out.append(contentsOf: w.bytes())
        return out
    }

    /// Decodes a PUT or DELETE operation; returns nil for malformed input.
    public static func decode(opId: Id, data: [UInt8]) -> Op? {
        guard data.count >= OP_HEADER_SIZE, data[0] == OP_VERSION else { return nil }
        let type = data[1]
        let hlc = LE.readU64(data, 2)
        let sessionId = Array(data[10..<26])
        guard let fields = Tlv.parse(data, offset: OP_HEADER_SIZE) else { return nil }

        var seen: Set<UInt8> = []
        for f in fields {
            if !REPEATABLE_TAGS.contains(f.tag) {
                if seen.contains(f.tag) {
                    return nil
                }
                seen.insert(f.tag)
            }
        }

        func single(_ tag: UInt8) -> [UInt8]? {
            fields.first(where: { $0.tag == tag })?.value
        }

        guard let entryIdVal = single(Format.T_ENTRY_ID), entryIdVal.count == 16 else { return nil }
        guard let supRaw = single(Format.T_SUPERSEDES), let supersedes = parseIds(supRaw) else { return nil }
        if supersedes.contains(opId) {
            return nil
        }

        switch type {
        case OP_TYPE_PUT:
            guard let entryTypeRaw = single(Format.T_ENTRY_TYPE), entryTypeRaw.count == 1 else { return nil }
            let entryType = entryTypeRaw[0]
            guard let createdRaw = single(Format.T_CREATED), createdRaw.count == 8 else { return nil }
            let createdMs = LE.readU64(createdRaw, 0)
            var diaryDate: UInt32? = nil
            if let ddRaw = single(Format.T_DIARY_DATE) {
                guard ddRaw.count == 4 else { return nil }
                diaryDate = LE.readU32(ddRaw, 0)
            }
            func utf8Field(_ tag: UInt8) -> String? {
                guard let raw = single(tag) else { return "" }
                return String(bytes: raw, encoding: .utf8)
            }
            guard let title = utf8Field(Format.T_TITLE) else { return nil }
            guard let body = utf8Field(Format.T_BODY) else { return nil }
            var tags: [String] = []
            for f in fields where f.tag == Format.T_TAG {
                guard let s = String(bytes: f.value, encoding: .utf8) else { return nil }
                tags.append(s)
            }
            let unknown = fields.filter { !KNOWN_PUT_TAGS.contains($0.tag) }
            return .put(PutOp(
                opId: opId,
                hlc: hlc,
                sessionId: sessionId,
                entryId: entryIdVal,
                supersedes: supersedes,
                entryType: entryType,
                createdMs: createdMs,
                diaryDate: diaryDate,
                title: title,
                body: body,
                tags: tags,
                unknown: unknown
            ))
        case OP_TYPE_DELETE:
            return .delete(DeleteOp(
                opId: opId,
                hlc: hlc,
                sessionId: sessionId,
                entryId: entryIdVal,
                supersedes: supersedes
            ))
        default:
            return nil
        }
    }
}

/// REVOKE_KEYWRAP operation (spec §6.2, §11.4): tombstone revoking a previous KEYWRAP.
public struct RevokeOp: Equatable {
    public var opId: Id
    public var hlc: UInt64
    public var sessionId: Id
    public var keywrapId: Id

    public init(opId: Id, hlc: UInt64, sessionId: Id, keywrapId: Id) {
        self.opId = opId
        self.hlc = hlc
        self.sessionId = sessionId
        self.keywrapId = keywrapId
    }

    public func encode() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(OP_HEADER_SIZE + 18)
        out.append(OP_VERSION)
        out.append(OP_TYPE_REVOKE)
        out.append(contentsOf: LE.u64(hlc))
        out.append(contentsOf: sessionId)
        var w = Tlv.Writer()
        w.put(Format.T_KEYWRAP_ID, keywrapId)
        out.append(contentsOf: w.bytes())
        return out
    }

    public static func decode(opId: Id, data: [UInt8]) -> RevokeOp? {
        guard data.count >= OP_HEADER_SIZE, data[0] == OP_VERSION, data[1] == OP_TYPE_REVOKE else { return nil }
        let hlc = LE.readU64(data, 2)
        let sessionId = Array(data[10..<26])
        guard let fields = Tlv.parse(data, offset: OP_HEADER_SIZE) else { return nil }
        let kwFields = fields.filter { $0.tag == Format.T_KEYWRAP_ID }
        guard kwFields.count == 1, kwFields[0].value.count == 16 else { return nil }
        return RevokeOp(opId: opId, hlc: hlc, sessionId: sessionId, keywrapId: kwFields[0].value)
    }
}

/// Lexicographic unsigned comparison of 16-byte IDs.
public func idLess(_ a: Id, _ b: Id) -> Bool {
    let len = min(a.count, b.count)
    for i in 0..<len {
        if a[i] != b[i] {
            return a[i] < b[i]
        }
    }
    return a.count < b.count
}

/// Concatenated 16-byte IDs, strictly ascending (canonical, no duplicates).
private func parseIds(_ b: [UInt8]) -> [Id]? {
    guard b.count % 16 == 0 else { return nil }
    var ids: [Id] = []
    ids.reserveCapacity(b.count / 16)
    for i in stride(from: 0, to: b.count, by: 16) {
        ids.append(Array(b[i..<(i + 16)]))
    }
    for i in 1..<ids.count {
        if !idLess(ids[i - 1], ids[i]) {
            return nil
        }
    }
    return ids
}
