// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// TLV field: tag u8 + LEB128 length (max 4 bytes, max 2^20, canonical) + value (format-spec.md §6.3).
public struct TlvField: Equatable, Hashable {
    public var tag: UInt8
    public var value: [UInt8]

    public init(tag: UInt8, value: [UInt8]) {
        self.tag = tag
        self.value = value
    }
}

public enum Tlv {
    public static let MAX_LEN = 1 << 20

    /// Parses TLV fields starting at `offset`. Returns nil on any malformed/overlong/truncated input.
    public static func parse(_ buf: [UInt8], offset: Int = 0) -> [TlvField]? {
        var fields: [TlvField] = []
        var p = offset
        let n = buf.count
        while p < n {
            let tag = buf[p]
            p += 1
            var len = 0
            var bytes = 0
            while true {
                if p >= n || bytes == 4 {
                    return nil
                }
                let b = buf[p]
                p += 1
                len |= Int(b & 0x7F) << (7 * bytes)
                bytes += 1
                if (b & 0x80) == 0 {
                    if bytes > 1 && b == 0 {
                        return nil // overlong encoding
                    }
                    break
                }
            }
            if len > MAX_LEN || len > n - p {
                return nil
            }
            fields.append(TlvField(tag: tag, value: Array(buf[p..<(p + len)])))
            p += len
        }
        return fields
    }

    public struct Writer {
        public var out: [UInt8] = []

        public init() {}

        public mutating func put(_ tag: UInt8, _ value: [UInt8]) {
            precondition(value.count <= MAX_LEN, "TLV value exceeds MAX_LEN")
            out.append(tag)
            var len = value.count
            while true {
                let b = UInt8(len & 0x7F)
                len >>= 7
                if len != 0 {
                    out.append(b | 0x80)
                } else {
                    out.append(b)
                    break
                }
            }
            out.append(contentsOf: value)
        }

        public mutating func putU8(_ tag: UInt8, _ v: UInt8) {
            put(tag, [v])
        }

        public mutating func putU32(_ tag: UInt8, _ v: UInt32) {
            put(tag, LE.u32(v))
        }

        public mutating func putU64(_ tag: UInt8, _ v: UInt64) {
            put(tag, LE.u64(v))
        }

        public func bytes() -> [UInt8] {
            out
        }
    }
}
