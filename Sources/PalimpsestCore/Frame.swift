// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Frame kind: 0x01 KEYWRAP, 0x02 OP, 0x04 BLOB (format-spec.md §5).
public enum FrameKind: UInt8, Equatable {
    case keywrap = 0x01
    case op = 0x02
    case blob = 0x04

    public var maxParts: UInt32 {
        switch self {
        case .keywrap: return 1
        case .op: return Format.MAX_OP_PARTS
        case .blob: return Format.MAX_BLOB_PARTS
        }
    }
}

/// Block plaintext frame (27-byte header + up to 4029 bytes data, zero-padded to 4056).
public struct Frame: Equatable {
    public var kind: FrameKind
    public var objectId: Id
    public var partIndex: UInt32
    public var partCount: UInt32
    public var data: [UInt8]

    public init(kind: FrameKind, objectId: Id, partIndex: UInt32, partCount: UInt32, data: [UInt8]) {
        self.kind = kind
        self.objectId = objectId
        self.partIndex = partIndex
        self.partCount = partCount
        self.data = data
    }

    public func encode() -> [UInt8] {
        precondition(data.count <= Format.FRAME_CAP, "Frame data exceeds FRAME_CAP")
        var out = [UInt8](repeating: 0, count: Format.PT_LEN)
        out[0] = kind.rawValue
        out[1..<17] = objectId[0..<16]
        let idxBytes = LE.u32(partIndex)
        out[17..<21] = idxBytes[0..<4]
        let cntBytes = LE.u32(partCount)
        out[21..<25] = cntBytes[0..<4]
        let lenBytes = LE.u16(UInt16(data.count))
        out[25..<27] = lenBytes[0..<2]
        out[Format.FRAME_HDR..<(Format.FRAME_HDR + data.count)] = data[0..<data.count]
        return out
    }

    /// Decodes a 4056-byte plaintext; returns nil for any frame violating spec §5.1.
    public static func decode(_ pt: [UInt8]) -> Frame? {
        guard pt.count == Format.PT_LEN else { return nil }
        guard let kind = FrameKind(rawValue: pt[0]) else { return nil }
        let objectId = Array(pt[1..<17])
        let index = LE.readU32(pt, 17)
        let count = LE.readU32(pt, 21)
        let len = Int(LE.readU16(pt, 25))
        if count == 0 || count > kind.maxParts || index >= count || len > Format.FRAME_CAP {
            return nil
        }
        if index < count - 1 && len != Format.FRAME_CAP {
            return nil
        }
        let padStart = Format.FRAME_HDR + len
        for i in padStart..<Format.PT_LEN {
            if pt[i] != 0 {
                return nil
            }
        }
        return Frame(
            kind: kind,
            objectId: objectId,
            partIndex: index,
            partCount: count,
            data: Array(pt[Format.FRAME_HDR..<(Format.FRAME_HDR + len)])
        )
    }

    public static func partCount(_ len: Int) -> UInt32 {
        let parts = (len + Format.FRAME_CAP - 1) / Format.FRAME_CAP
        return UInt32(max(1, parts))
    }

    public static func split(kind: FrameKind, objectId: Id, data: [UInt8]) -> [Frame] {
        let count = Int(partCount(data.count))
        precondition(UInt32(count) <= kind.maxParts, "Object too large: \(count) parts")
        var frames: [Frame] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let from = i * Format.FRAME_CAP
            let to = min(from + Format.FRAME_CAP, data.count)
            frames.append(Frame(
                kind: kind,
                objectId: objectId,
                partIndex: UInt32(i),
                partCount: UInt32(count),
                data: Array(data[from..<to])
            ))
        }
        return frames
    }
}

/// An assembled object from frames.
public struct AssembledObject: Equatable {
    public let objectId: Id
    public let data: [UInt8]
    public let blocks: [UInt32]
}

/// Collects frames into complete objects; incomplete and corrupt objects are dropped (spec §5.3).
public struct FrameAssembler {
    private struct Pending {
        var kind: FrameKind
        var parts: [[UInt8]?]
        var blocks: [UInt32]
        var corrupt: Bool
    }

    private var pending: [Id: Pending] = [:]

    public init() {}

    public mutating func add(_ frame: Frame, blockIndex: UInt32) {
        if pending[frame.objectId] == nil {
            pending[frame.objectId] = Pending(
                kind: frame.kind,
                parts: [[UInt8]?](repeating: nil, count: Int(frame.partCount)),
                blocks: [],
                corrupt: false
            )
        }
        pending[frame.objectId]!.blocks.append(blockIndex)
        if pending[frame.objectId]!.kind != frame.kind || pending[frame.objectId]!.parts.count != Int(frame.partCount) {
            pending[frame.objectId]!.corrupt = true
            return
        }
        let idx = Int(frame.partIndex)
        if let existing = pending[frame.objectId]!.parts[idx] {
            if existing != frame.data {
                pending[frame.objectId]!.corrupt = true
            }
        }
        pending[frame.objectId]!.parts[idx] = frame.data
    }

    public func complete() -> [AssembledObject] {
        var out: [AssembledObject] = []
        for (id, p) in pending {
            if p.corrupt { continue }
            if p.parts.contains(where: { $0 == nil }) { continue }
            var data: [UInt8] = []
            for part in p.parts {
                data.append(contentsOf: part!)
            }
            out.append(AssembledObject(objectId: id, data: data, blocks: p.blocks))
        }
        return out
    }
}
