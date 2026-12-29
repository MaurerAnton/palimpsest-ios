// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Constants of container format v1 (format-spec.md §2).
public enum Format {
    public static let BLOCK_SIZE = 4096
    public static let SALT_LEN = 16
    public static let R_LEN = 16
    public static let LOC_LEN = 8
    public static let NONCE_LEN = R_LEN + LOC_LEN
    public static let TAG_LEN = 16
    public static let PT_LEN = BLOCK_SIZE - NONCE_LEN - TAG_LEN
    public static let FRAME_HDR = 27
    public static let FRAME_CAP = PT_LEN - FRAME_HDR
    public static let KEY_LEN = 32

    /// Argon2id parameters fixed by the format.
    public static let ARGON_OPS: UInt32 = 3
    public static let ARGON_MEM_KIB: UInt32 = 64 * 1024

    public static let MAX_OP_PARTS: UInt32 = 256
    public static let MAX_BLOB_PARTS: UInt32 = 65_536

    public static let AAD_PREFIX: [UInt8] = Array("plmp1-block".utf8)
    public static let CTX_PW: [UInt8] = Array("plmp1-pw".utf8)
    public static let CTX_VK: [UInt8] = Array("plmp1-vk".utf8)
    public static let CTX_KF: [UInt8] = Array("plmp1-keyfile".utf8)
    public static let CTX_DRAFT: [UInt8] = Array("plmp1-dr".utf8)
    public static let DRAFT_AD: [UInt8] = Array("plmp1-draft-in-memory".utf8)
    public static let KEYFILE_HEAD = 1024 * 1024

    public static let ENTRY_DIARY: UInt8 = 1
    public static let ENTRY_NOTE: UInt8 = 2
    public static let ENTRY_TODO: UInt8 = 3
    public static let ENTRY_FOLDER: UInt8 = 4
    public static let ENTRY_SETTINGS: UInt8 = 0xFF

    public static let T_ENTRY_ID: UInt8 = 0x01
    public static let T_SUPERSEDES: UInt8 = 0x02
    public static let T_ENTRY_TYPE: UInt8 = 0x03
    public static let T_CREATED: UInt8 = 0x04
    public static let T_DIARY_DATE: UInt8 = 0x05
    public static let T_TITLE: UInt8 = 0x06
    public static let T_BODY: UInt8 = 0x07
    public static let T_TAG: UInt8 = 0x08
    public static let T_ATTACHMENT: UInt8 = 0x09
    public static let T_KEYWRAP_ID: UInt8 = 0x0A

    public static let T_DONE: UInt8 = 0x10
    public static let T_FOLDER: UInt8 = 0x11
    public static let T_COLOR: UInt8 = 0x12
    public static let T_PINNED: UInt8 = 0x13
    public static let T_TRASHED: UInt8 = 0x14
    public static let T_ORDER: UInt8 = 0x15
    public static let T_DUE: UInt8 = 0x16
    public static let T_REPEAT: UInt8 = 0x17
    public static let T_READ_ONLY: UInt8 = 0x18
    public static let T_BURN_AT: UInt8 = 0x19
    public static let T_BURN_ON_READ: UInt8 = 0x1A
    public static let T_DOING: UInt8 = 0x1B

    public static let T_PURGE_MODE: UInt8 = 0x41
    public static let T_WIPE_TARGET: UInt8 = 0x45

    public static let MAX_ATTACHMENT_BYTES = 25 * 1024 * 1024
    public static let TRASH_RETENTION_MS: UInt64 = 30 * 24 * 60 * 60 * 1000
    public static let SETTINGS_ID: Id = [UInt8](repeating: 0, count: 16)

    public static func hex(_ bytes: [UInt8]) -> String {
        let digits: [UInt8] = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: bytes.count * 2)
        for i in 0..<bytes.count {
            let b = bytes[i]
            out[2 * i] = digits[Int(b >> 4)]
            out[2 * i + 1] = digits[Int(b & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func parseHex(_ s: String) -> [UInt8]? {
        let scalars = Array(s.unicodeScalars)
        guard scalars.count % 2 == 0 else { return nil }
        var out = [UInt8](repeating: 0, count: scalars.count / 2)
        for i in 0..<out.count {
            guard let hi = hexDigit(scalars[2 * i]), let lo = hexDigit(scalars[2 * i + 1]) else {
                return nil
            }
            out[i] = (hi << 4) | lo
        }
        return out
    }

    public static func parseId(_ s: String) -> Id? {
        guard s.utf8.count == 32 else { return nil }
        guard let bytes = parseHex(s), bytes.count == 16 else { return nil }
        return bytes
    }

    private static func hexDigit(_ c: Unicode.Scalar) -> UInt8? {
        switch c.value {
        case 48...57: return UInt8(c.value - 48)
        case 97...102: return UInt8(c.value - 87)
        case 65...70: return UInt8(c.value - 55)
        default: return nil
        }
    }
}

/// Little-endian integer helpers.
public enum LE {
    public static func u16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    public static func u32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    public static func u64(_ v: UInt64) -> [UInt8] {
        [
            UInt8(v & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 32) & 0xFF),
            UInt8((v >> 40) & 0xFF),
            UInt8((v >> 48) & 0xFF),
            UInt8((v >> 56) & 0xFF)
        ]
    }

    public static func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    public static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o])
            | (UInt32(b[o + 1]) << 8)
            | (UInt32(b[o + 2]) << 16)
            | (UInt32(b[o + 3]) << 24)
    }

    public static func readU64(_ b: [UInt8], _ o: Int) -> UInt64 {
        UInt64(b[o])
            | (UInt64(b[o + 1]) << 8)
            | (UInt64(b[o + 2]) << 16)
            | (UInt64(b[o + 3]) << 24)
            | (UInt64(b[o + 4]) << 32)
            | (UInt64(b[o + 5]) << 40)
            | (UInt64(b[o + 6]) << 48)
            | (UInt64(b[o + 7]) << 56)
    }
}
