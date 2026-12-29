// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Attachment reference stored in TLV tag 0x09 nested TLV (spec §6.4).
public struct AttachmentRef: Equatable {
    private static let A_SEED: UInt8 = 0x01
    private static let A_PARTS: UInt8 = 0x02
    private static let A_SIZE: UInt8 = 0x03
    private static let A_MIME: UInt8 = 0x04
    private static let A_THUMB_SEED: UInt8 = 0x05
    private static let A_THUMB_PARTS: UInt8 = 0x06
    private static let A_DURATION: UInt8 = 0x07
    private static let A_WIDTH: UInt8 = 0x08
    private static let A_HEIGHT: UInt8 = 0x09
    private static let A_NAME: UInt8 = 0x0A

    public var seed: Id
    public var parts: UInt32
    public var size: UInt64
    public var mime: String
    public var thumb: (seed: Id, parts: UInt32)?
    public var durationMs: UInt64
    public var width: UInt32
    public var height: UInt32
    /// File name for attached files; empty for photos and voice notes.
    public var name: String

    public init(
        seed: Id,
        parts: UInt32,
        size: UInt64,
        mime: String,
        thumb: (seed: Id, parts: UInt32)? = nil,
        durationMs: UInt64 = 0,
        width: UInt32 = 0,
        height: UInt32 = 0,
        name: String = ""
    ) {
        self.seed = seed
        self.parts = parts
        self.size = size
        self.mime = mime
        self.thumb = thumb
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.name = name
    }

    public static func == (lhs: AttachmentRef, rhs: AttachmentRef) -> Bool {
        lhs.seed == rhs.seed
            && lhs.parts == rhs.parts
            && lhs.size == rhs.size
            && lhs.mime == rhs.mime
            && lhs.durationMs == rhs.durationMs
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.name == rhs.name
            && lhs.thumb?.seed == rhs.thumb?.seed
            && lhs.thumb?.parts == rhs.thumb?.parts
    }

    public func encode() -> [UInt8] {
        var w = Tlv.Writer()
        w.put(Self.A_SEED, seed)
        w.putU32(Self.A_PARTS, parts)
        w.putU64(Self.A_SIZE, size)
        w.put(Self.A_MIME, Array(mime.utf8))
        if let t = thumb {
            w.put(Self.A_THUMB_SEED, t.seed)
            w.putU32(Self.A_THUMB_PARTS, t.parts)
        }
        if durationMs > 0 {
            w.putU64(Self.A_DURATION, durationMs)
        }
        if width > 0 {
            w.putU32(Self.A_WIDTH, width)
        }
        if height > 0 {
            w.putU32(Self.A_HEIGHT, height)
        }
        if !name.isEmpty {
            w.put(Self.A_NAME, Array(name.utf8))
        }
        return w.bytes()
    }

    public static func decode(_ b: [UInt8]) -> AttachmentRef? {
        guard let fields = Tlv.parse(b, offset: 0) else { return nil }
        func get(_ t: UInt8) -> [UInt8]? {
            fields.first(where: { $0.tag == t })?.value
        }
        func u32Of(_ t: UInt8) -> UInt32? {
            guard let v = get(t), v.count == 4 else { return nil }
            return LE.readU32(v, 0)
        }
        func u64Of(_ t: UInt8) -> UInt64? {
            guard let v = get(t), v.count == 8 else { return nil }
            return LE.readU64(v, 0)
        }

        guard let seed = get(A_SEED), seed.count == 16 else { return nil }
        guard let parts = u32Of(A_PARTS), parts > 0, parts <= Format.MAX_BLOB_PARTS else { return nil }
        guard let size = u64Of(A_SIZE) else { return nil }
        guard let mimeBytes = get(A_MIME), let mime = String(bytes: mimeBytes, encoding: .utf8) else { return nil }

        var thumb: (seed: Id, parts: UInt32)? = nil
        if let ts = get(A_THUMB_SEED), ts.count == 16,
           let tp = u32Of(A_THUMB_PARTS), tp > 0, tp <= Format.MAX_BLOB_PARTS {
            thumb = (ts, tp)
        }

        let durationMs = u64Of(A_DURATION) ?? 0
        let width = u32Of(A_WIDTH) ?? 0
        let height = u32Of(A_HEIGHT) ?? 0
        let name: String
        if let rawName = get(A_NAME), let s = String(bytes: rawName, encoding: .utf8) {
            name = s
        } else {
            name = ""
        }

        return AttachmentRef(
            seed: seed,
            parts: parts,
            size: size,
            mime: mime,
            thumb: thumb,
            durationMs: durationMs,
            width: width,
            height: height,
            name: name
        )
    }

    public func field() -> TlvField {
        TlvField(tag: Format.T_ATTACHMENT, value: encode())
    }

    /// Every (seed, parts) BLOB this reference keeps alive: file and optional thumbnail.
    public func blobs() -> [(seed: Id, parts: UInt32)] {
        var out: [(seed: Id, parts: UInt32)] = [(seed, parts)]
        if let t = thumb {
            out.append(t)
        }
        return out
    }

    /// Extracts all valid attachment references from TLV fields.
    public static func refs(from fields: [TlvField]) -> [AttachmentRef] {
        fields.compactMap { f in
            guard f.tag == Format.T_ATTACHMENT else { return nil }
            return AttachmentRef.decode(f.value)
        }
    }

    /// Deterministic part nonce for BLOB `seed` part `i` (spec §6.4).
    public static func partNonce(blobNonce: Key, blobLoc: Key, seed: Id, index: UInt32) -> Nonce {
        let msg = seed + LE.u32(index)
        let r = Crypto.keyedHash16(key: blobNonce, message: msg)
        let loc = Locator.of(key: blobLoc, r: r)
        return r + loc
    }

    public static func partsFor(length: Int) -> UInt32 {
        let p = (length + Format.FRAME_CAP - 1) / Format.FRAME_CAP
        return UInt32(max(1, p))
    }
}
