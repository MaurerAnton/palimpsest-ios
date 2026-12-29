// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Security

/// Fixed-size 16-byte identifier (object, entry, folder, session, seed, keywrap).
public typealias Id = [UInt8]

/// Fixed-size 24-byte block nonce (16 random bytes + 8 locator bytes).
public typealias Nonce = [UInt8]

/// Constant-time byte comparison equivalent to libsodium's sodium_memcmp.
public func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count {
        diff |= a[i] ^ b[i]
    }
    return diff == 0
}

/// OS cryptographic randomness.
public enum RandomBytes {
    public static func bytes(_ count: Int) -> [UInt8] {
        guard count > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &out)
        if status != errSecSuccess {
            // Fallback using SystemRandomNumberGenerator (also cryptographically secure on Apple platforms).
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count {
                out[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return out
    }

    public static func id() -> Id {
        bytes(16)
    }

    public static func nonce() -> Nonce {
        bytes(24)
    }

    /// Uniform integer in [0, bound) by rejection sampling, matching libsodium randombytes_uniform.
    public static func below(_ bound: UInt32) -> UInt32 {
        precondition(bound > 0, "bound must be positive")
        let minVal = (0 &- bound) % bound
        while true {
            let raw = bytes(4)
            let r = UInt32(raw[0])
                | (UInt32(raw[1]) << 8)
                | (UInt32(raw[2]) << 16)
                | (UInt32(raw[3]) << 24)
            if r >= minVal {
                return r % bound
            }
        }
    }
}

/// Zeroes a mutable byte buffer in place.
public func zeroize(_ bytes: inout [UInt8]) {
    for i in 0..<bytes.count {
        bytes[i] = 0
    }
}

/// 32×64-bit word using 32-bit limbs to avoid any UInt64 overflow trap in pure Swift.
private struct U128 {
    var lo: UInt64
    var hi: UInt64

    @inline(__always)
    init(_ lo: UInt64, _ hi: UInt64 = 0) {
        self.lo = lo
        self.hi = hi
    }

    @inline(__always)
    static func + (lhs: U128, rhs: U128) -> U128 {
        let (newLo, carry) = lhs.lo.addingReportingOverflow(rhs.lo)
        let newHi = lhs.hi &+ rhs.hi &+ (carry ? 1 : 0)
        return U128(newLo, newHi)
    }

    @inline(__always)
    static func ^ (lhs: U128, rhs: U128) -> U128 {
        U128(lhs.lo ^ rhs.lo, lhs.hi ^ rhs.hi)
    }

    @inline(__always)
    static func rotR(_ x: UInt64, _ c: UInt64) -> UInt64 {
        (x >> c) | (x << (64 &- c))
    }

    @inline(__always)
    mutating func rotateRight(_ n: UInt64) {
        if n == 32 {
            swap(&lo, &hi)
        } else if n < 32 {
            let newLo = (lo >> n) | (hi << (64 &- n))
            let newHi = (hi >> n) | (lo << (64 &- n))
            lo = newLo
            hi = newHi
        } else {
            let r = 64 &- n
            let newLo = (hi >> r) | (lo << n)
            let newHi = (lo >> r) | (hi << n)
            lo = newLo
            hi = newHi
        }
    }
}

/// Pure Swift BLAKE2b implementation supporting arbitrary digest length, key, salt, and personalization.
/// Byte-identical to libsodium's crypto_generichash and crypto_kdf_derive_from_key.
public struct Blake2b {
    private static let iv: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b,
        0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f,
        0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
    ]
    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3]
    ]

    private var h: [UInt64]
    private var t0: UInt64 = 0
    private var t1: UInt64 = 0
    private var buf: [UInt8] = [UInt8](repeating: 0, count: 128)
    private var bufLen: Int = 0
    private let outLen: Int

    public init(outLen: Int, key: [UInt8] = [], salt: [UInt8] = [], personal: [UInt8] = []) {
        precondition(outLen >= 1 && outLen <= 64, "Invalid BLAKE2b outLen")
        precondition(key.count <= 64, "Invalid BLAKE2b key length")
        precondition(salt.isEmpty || salt.count == 16, "BLAKE2b salt must be 16 bytes")
        precondition(personal.isEmpty || personal.count == 16, "BLAKE2b personal must be 16 bytes")
        self.outLen = outLen
        var state = Self.iv
        state[0] ^= 0x01010000 ^ (UInt64(key.count) << 8) ^ UInt64(outLen)
        if salt.count == 16 {
            state[4] ^= Self.loadLE64(salt, 0)
            state[5] ^= Self.loadLE64(salt, 8)
        }
        if personal.count == 16 {
            state[6] ^= Self.loadLE64(personal, 0)
            state[7] ^= Self.loadLE64(personal, 8)
        }
        self.h = state
        if !key.isEmpty {
            for i in 0..<key.count {
                buf[i] = key[i]
            }
            // Remaining bytes of buf are already zero.
            bufLen = 128
        }
    }

    public mutating func update(_ data: [UInt8]) {
        update(data, start: 0, length: data.count)
    }

    public mutating func update(_ data: [UInt8], start: Int, length: Int) {
        guard length > 0 else { return }
        var idx = start
        let end = start + length

        if bufLen == 128 {
            compress(block: buf, blockLen: 128, isLast: false)
            bufLen = 0
        }

        if bufLen > 0 {
            let take = min(128 - bufLen, end - idx)
            for k in 0..<take {
                buf[bufLen + k] = data[idx + k]
            }
            bufLen += take
            idx += take
            if idx == end {
                return
            }
            compress(block: buf, blockLen: 128, isLast: false)
            bufLen = 0
        }

        while end - idx > 128 {
            compress(block: data, offset: idx, blockLen: 128, isLast: false)
            idx += 128
        }

        if idx < end {
            let rem = end - idx
            for k in 0..<rem {
                buf[k] = data[idx + k]
            }
            bufLen = rem
        }
    }

    public mutating func finalize() -> [UInt8] {
        if bufLen < 128 {
            for i in bufLen..<128 {
                buf[i] = 0
            }
        }
        compress(block: buf, blockLen: bufLen, isLast: true)
        var out = [UInt8](repeating: 0, count: outLen)
        for i in 0..<outLen {
            let word = h[i >> 3]
            out[i] = UInt8((word >> (UInt64(i & 7) * 8)) & 0xFF)
        }
        return out
    }

    @inline(__always)
    private static func loadLE64(_ b: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(b[offset])
            | (UInt64(b[offset + 1]) << 8)
            | (UInt64(b[offset + 2]) << 16)
            | (UInt64(b[offset + 3]) << 24)
            | (UInt64(b[offset + 4]) << 32)
            | (UInt64(b[offset + 5]) << 40)
            | (UInt64(b[offset + 6]) << 48)
            | (UInt64(b[offset + 7]) << 56)
    }

    @inline(__always)
    private static func rot(_ x: UInt64, _ n: UInt64) -> UInt64 {
        (x >> n) | (x << (64 &- n))
    }

    @inline(__always)
    private static func g(_ v: inout [UInt64], _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt64, _ y: UInt64) {
        v[a] = v[a] &+ v[b] &+ x
        v[d] = rot(v[d] ^ v[a], 32)
        v[c] = v[c] &+ v[d]
        v[b] = rot(v[b] ^ v[c], 24)
        v[a] = v[a] &+ v[b] &+ y
        v[d] = rot(v[d] ^ v[a], 16)
        v[c] = v[c] &+ v[d]
        v[b] = rot(v[b] ^ v[c], 63)
    }

    private mutating func compress(block: [UInt8], offset: Int = 0, blockLen: Int, isLast: Bool) {
        var m = [UInt64](repeating: 0, count: 16)
        for i in 0..<16 {
            let o = offset + i * 8
            m[i] = UInt64(block[o])
                | (UInt64(block[o + 1]) << 8)
                | (UInt64(block[o + 2]) << 16)
                | (UInt64(block[o + 3]) << 24)
                | (UInt64(block[o + 4]) << 32)
                | (UInt64(block[o + 5]) << 40)
                | (UInt64(block[o + 6]) << 48)
                | (UInt64(block[o + 7]) << 56)
        }

        t0 = t0 &+ UInt64(blockLen)
        if t0 < UInt64(blockLen) {
            t1 = t1 &+ 1
        }

        var v = [UInt64](repeating: 0, count: 16)
        for i in 0..<8 {
            v[i] = h[i]
            v[i + 8] = Self.iv[i]
        }
        v[12] ^= t0
        v[13] ^= t1
        if isLast {
            v[14] = ~v[14]
        }

        for r in 0..<12 {
            let s = Self.sigma[r]
            Self.g(&v, 0, 4, 8, 12, m[s[0]], m[s[1]])
            Self.g(&v, 1, 5, 9, 13, m[s[2]], m[s[3]])
            Self.g(&v, 2, 6, 10, 14, m[s[4]], m[s[5]])
            Self.g(&v, 3, 7, 11, 15, m[s[6]], m[s[7]])
            Self.g(&v, 0, 5, 10, 15, m[s[8]], m[s[9]])
            Self.g(&v, 1, 6, 11, 12, m[s[10]], m[s[11]])
            Self.g(&v, 2, 7, 8, 13, m[s[12]], m[s[13]])
            Self.g(&v, 3, 4, 9, 14, m[s[14]], m[s[15]])
        }

        for i in 0..<8 {
            h[i] ^= v[i] ^ v[i + 8]
        }
    }
}

/// Pure Swift Argon2id (version 0x13, type 2), byte-identical to libsodium crypto_pwhash
/// with ALG_ARGON2ID13 (64 MiB, t=3, p=1, out=32).
public enum Argon2id {
    /// 1024-byte block = 64 pairs of 64-bit words (128 QWORDS).
    private static let blockWords = 64
    private static let syncPoints = 4
    private static let addressesInBlock = 128

    public static func derive(
        password: [UInt8],
        salt: [UInt8],
        opsLimit: UInt32 = 3,
        memLimitKiB: UInt32 = 64 * 1024,
        parallelism: UInt32 = 1,
        outLen: Int = 32
    ) -> [UInt8] {
        precondition(outLen >= 4 && outLen <= 64, "Invalid Argon2 outLen")
        precondition(salt.count >= 8, "Invalid Argon2 salt length")
        precondition(parallelism >= 1, "Invalid Argon2 parallelism")
        precondition(opsLimit >= 1, "Invalid Argon2 opsLimit")
        precondition(memLimitKiB >= 8 * parallelism, "Invalid Argon2 memLimit")

        var p = parallelism
        var m = memLimitKiB
        let minBlocks = 8 * p
        if m < minBlocks { m = minBlocks }
        // Round down memory to a multiple of 4 * lanes.
        let align = 4 * p
        let memoryBlocks = (m / align) * align
        let laneLength = memoryBlocks / p
        let segmentLength = laneLength / UInt32(syncPoints)
        precondition(memoryBlocks >= 8 * p, "Argon2 memory too small")

        // H0 = BLAKE2b-512(p || T || m || t || v || y || |P| || P || |S| || S || |K| || K || |X| || X)
        var h0Hasher = Blake2b(outLen: 64)
        var leP = le32(p)
        h0Hasher.update(leP)
        var leOutLen = le32(UInt32(outLen))
        h0Hasher.update(leOutLen)
        var leM = le32(m)
        h0Hasher.update(leM)
        var leT2 = le32(UInt32(opsLimit))
        h0Hasher.update(leT2)
        var leV = le32(0x13)
        h0Hasher.update(leV)
        var leY = le32(2) // Argon2id
        h0Hasher.update(leY)
        var lePwLen = le32(UInt32(password.count))
        h0Hasher.update(lePwLen)
        h0Hasher.update(password)
        var leSaltLen = le32(UInt32(salt.count))
        h0Hasher.update(leSaltLen)
        h0Hasher.update(salt)
        var zero32 = le32(0)
        h0Hasher.update(zero32) // secret length = 0
        h0Hasher.update(zero32) // ad length = 0
        let h0 = h0Hasher.finalize()

        // Allocate memory as flat [U128] array of memoryBlocks * 128 words.
        // For 64 MiB (16384 blocks), this is ~1,048,576 U128 values (~64 MiB if packed as 16 bytes).
        let totalWords = Int(memoryBlocks) * blockWords
        var memory = [U128](repeating: U128(0, 0), count: totalWords)

        // Compute initial blocks B[i][0] and B[i][1] for each lane i.
        for lane in 0..<Int(p) {
            for idx in 0..<2 {
                var hInput = h0
                hInput.append(contentsOf: le32(UInt32(idx)))
                hInput.append(contentsOf: le32(UInt32(lane)))
                let blockBytes = Blake2b.hash512(hInput)
                let base = (lane * Int(laneLength) + idx) * blockWords
                for w in 0..<blockWords {
                    memory[base + w] = loadBlockWord(blockBytes, w)
                }
            }
        }

        let zeroBlock = [U128](repeating: U128(0, 0), count: blockWords)

        for pass in 0..<Int(opsLimit) {
            for slice in 0..<syncPoints {
                for lane in 0..<Int(p) {
                    fillSegment(
                        memory: &memory,
                        pass: pass,
                        lane: lane,
                        slice: slice,
                        parallelism: Int(p),
                        laneLength: Int(laneLength),
                        segmentLength: Int(segmentLength),
                        memoryBlocks: Int(memoryBlocks),
                        totalPasses: UInt32(opsLimit),
                        zeroBlock: zeroBlock
                    )
                }
            }
        }

        // Finalization: XOR the last block of every lane, then H'(finalBlock).
        let lastBase = ((Int(p) - 1) * Int(laneLength) + Int(laneLength) - 1) * blockWords
        var finalBlock = Array(memory[lastBase..<(lastBase + blockWords)])
        if p > 1 {
            for lane in 0..<(Int(p) - 1) {
                let base = (lane * Int(laneLength) + Int(laneLength) - 1) * blockWords
                for w in 0..<blockWords {
                    finalBlock[w] = finalBlock[w] ^ memory[base + w]
                }
            }
        }
        // Make sure memory array is released before finalization.
        memory.removeAll(keepingCapacity: false)

        var finalBytes = [UInt8](repeating: 0, count: 1024)
        for w in 0..<blockWords {
            storeBlockWord(finalBlock[w], into: &finalBytes, offset: w * 16)
        }

        if outLen <= 64 {
            var hasher = Blake2b(outLen: outLen)
            var leOutLen = le32(UInt32(outLen))
            hasher.update(leOutLen)
            hasher.update(finalBytes)
            return hasher.finalize()
        } else {
            // H' variable-length hash: V1 = H_64(LE32(outLen) || A)
            var v = [UInt8](repeating: 0, count: outLen)
            var hasher = Blake2b(outLen: 64)
            var leOutLen = le32(UInt32(outLen))
            hasher.update(leOutLen)
            hasher.update(finalBytes)
            var first = hasher.finalize()
            for i in 0..<32 { v[i] = first[i] }
            var pos = 32
            var remaining = outLen - 32
            while remaining > 64 {
                first = Blake2b.hash64(first)
                for i in 0..<32 { v[pos + i] = first[i] }
                pos += 32
                remaining -= 32
            }
            let last = Blake2b.hash(of: first, outLen: remaining)
            for i in 0..<remaining { v[pos + i] = last[i] }
            return v
        }
    }

    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    private static func loadBlockWord(_ bytes: [UInt8], _ w: Int) -> U128 {
        let o = w * 16
        let lo = UInt64(bytes[o])
            | (UInt64(bytes[o + 1]) << 8)
            | (UInt64(bytes[o + 2]) << 16)
            | (UInt64(bytes[o + 3]) << 24)
            | (UInt64(bytes[o + 4]) << 32)
            | (UInt64(bytes[o + 5]) << 40)
            | (UInt64(bytes[o + 6]) << 48)
            | (UInt64(bytes[o + 7]) << 56)
        let hi = UInt64(bytes[o + 8])
            | (UInt64(bytes[o + 9]) << 8)
            | (UInt64(bytes[o + 10]) << 16)
            | (UInt64(bytes[o + 11]) << 24)
            | (UInt64(bytes[o + 12]) << 32)
            | (UInt64(bytes[o + 13]) << 40)
            | (UInt64(bytes[o + 14]) << 48)
            | (UInt64(bytes[o + 15]) << 56)
        return U128(lo, hi)
    }

    private static func storeBlockWord(_ value: U128, into bytes: inout [UInt8], offset: Int) {
        let lo = value.lo
        let hi = value.hi
        for i in 0..<8 {
            bytes[offset + i] = UInt8((lo >> (UInt64(i) * 8)) & 0xFF)
        }
        for i in 0..<8 {
            bytes[offset + 8 + i] = UInt8((hi >> (UInt64(i) * 8)) & 0xFF)
        }
    }

    /// Argon2 compression function G: next = P(R) ^ R, where R = X ^ Y.
    private static func compressBlock(
        memory: inout [U128],
        dstBase: Int,
        srcXBase: Int,
        srcYBase: Int,
        xorWithExisting: Bool
    ) {
        var r = [U128](repeating: U128(0, 0), count: blockWords)
        for i in 0..<blockWords {
            r[i] = memory[srcXBase + i] ^ memory[srcYBase + i]
        }

        // Apply P row-wise on 8 rows of 16 QWORDS (each 16 QWORDS = 8 U128).
        var q = [UInt64](repeating: 0, count: blockWords * 2)
        for i in 0..<blockWords {
            q[2 * i] = r[i].lo
            q[2 * i + 1] = r[i].hi
        }

        // Row step: 8 rows of 16 64-bit words.
        for row in 0..<8 {
            let base = row * 16
            blakeRound(&q, base + 0, base + 1, base + 2, base + 3, base + 4, base + 5, base + 6, base + 7, base + 8, base + 9, base + 10, base + 11, base + 12, base + 13, base + 14, base + 15)
        }

        // Column step: 8 columns, each taking 2 consecutive 64-bit words from each of the 8 rows.
        for col in 0..<8 {
            blakeRound(
                &q,
                (0 * 8 + col) * 2, (0 * 8 + col) * 2 + 1,
                (1 * 8 + col) * 2, (1 * 8 + col) * 2 + 1,
                (2 * 8 + col) * 2, (2 * 8 + col) * 2 + 1,
                (3 * 8 + col) * 2, (3 * 8 + col) * 2 + 1,
                (4 * 8 + col) * 2, (4 * 8 + col) * 2 + 1,
                (5 * 8 + col) * 2, (5 * 8 + col) * 2 + 1,
                (6 * 8 + col) * 2, (6 * 8 + col) * 2 + 1,
                (7 * 8 + col) * 2, (7 * 8 + col) * 2 + 1
            )
        }

        for i in 0..<blockWords {
            let res = U128(q[2 * i], q[2 * i + 1]) ^ r[i]
            if xorWithExisting {
                memory[dstBase + i] = memory[dstBase + i] ^ res
            } else {
                memory[dstBase + i] = res
            }
        }
    }

    @inline(__always)
    private static func fBlaMka64(_ x: UInt64, _ y: UInt64) -> UInt64 {
        let xLo = x & 0xFFFFFFFF
        let yLo = y & 0xFFFFFFFF
        return ((xLo &* yLo) &<< 1) &+ x &+ y
    }

    @inline(__always)
    private static func blakeRound(
        _ q: inout [UInt64],
        _ v0: Int, _ v1: Int, _ v2: Int, _ v3: Int,
        _ v4: Int, _ v5: Int, _ v6: Int, _ v7: Int,
        _ v8: Int, _ v9: Int, _ v10: Int, _ v11: Int,
        _ v12: Int, _ v13: Int, _ v14: Int, _ v15: Int
    ) {
        gQ(&q, v0, v4, v8, v12)
        gQ(&q, v1, v5, v9, v13)
        gQ(&q, v2, v6, v10, v14)
        gQ(&q, v3, v7, v11, v15)
        gQ(&q, v0, v5, v10, v15)
        gQ(&q, v1, v6, v11, v12)
        gQ(&q, v2, v7, v8, v13)
        gQ(&q, v3, v4, v9, v14)
    }

    @inline(__always)
    private static func gQ(_ q: inout [UInt64], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        let va = fBlaMka64(q[a], q[b])
        let vd = U128.rotR(q[d] ^ va, 32)
        let vc = fBlaMka64(q[c], vd)
        let vb = U128.rotR(q[b] ^ vc, 24)
        let va2 = fBlaMka64(va, vb)
        let vd2 = U128.rotR(vd ^ va2, 16)
        let vc2 = fBlaMka64(vc, vd2)
        let vb2 = U128.rotR(vb ^ vc2, 63)
        q[a] = va2
        q[b] = vb2
        q[c] = vc2
        q[d] = vd2
    }

    private static func nextAddresses(
        inputBlock: inout [UInt64],
        zeroBlock: [UInt64],
        addressBlock: inout [UInt64]
    ) {
        inputBlock[6] = inputBlock[6] &+ 1
        // addressBlock = G(zeroBlock, G(zeroBlock, inputBlock))
        var tmp = compressWords(zeroBlock, inputBlock, xorWith: nil)
        let out = compressWords(zeroBlock, tmp, xorWith: nil)
        addressBlock = out
        zeroizeWords(&tmp)
    }

    private static func compressWords(_ x: [UInt64], _ y: [UInt64], xorWith: [UInt64]?) -> [UInt64] {
        var r = [UInt64](repeating: 0, count: 128)
        for i in 0..<128 { r[i] = x[i] ^ y[i] }
        var q = r
        for row in 0..<8 {
            let b = row * 16
            blakeRound(&q, b, b+1, b+2, b+3, b+4, b+5, b+6, b+7, b+8, b+9, b+10, b+11, b+12, b+13, b+14, b+15)
        }
        for col in 0..<8 {
            blakeRound(
                &q,
                (0 * 8 + col) * 2, (0 * 8 + col) * 2 + 1,
                (1 * 8 + col) * 2, (1 * 8 + col) * 2 + 1,
                (2 * 8 + col) * 2, (2 * 8 + col) * 2 + 1,
                (3 * 8 + col) * 2, (3 * 8 + col) * 2 + 1,
                (4 * 8 + col) * 2, (4 * 8 + col) * 2 + 1,
                (5 * 8 + col) * 2, (5 * 8 + col) * 2 + 1,
                (6 * 8 + col) * 2, (6 * 8 + col) * 2 + 1,
                (7 * 8 + col) * 2, (7 * 8 + col) * 2 + 1
            )
        }
        var out = [UInt64](repeating: 0, count: 128)
        for i in 0..<128 {
            let g = q[i] ^ r[i]
            out[i] = xorWith != nil ? (xorWith![i] ^ g) : g
        }
        return out
    }

    private static func zeroizeWords(_ w: inout [UInt64]) {
        for i in 0..<w.count { w[i] = 0 }
    }

    private static func fillSegment(
        memory: inout [U128],
        pass: Int,
        lane: Int,
        slice: Int,
        parallelism: Int,
        laneLength: Int,
        segmentLength: Int,
        memoryBlocks: Int,
        totalPasses: UInt32,
        zeroBlock: [U128]
    ) {
        let dataIndependent = (pass == 0 && slice < 2)

        var inputBlock = [UInt64](repeating: 0, count: 128)
        inputBlock[0] = UInt64(pass)
        inputBlock[1] = UInt64(lane)
        inputBlock[2] = UInt64(slice)
        inputBlock[3] = UInt64(memoryBlocks)
        inputBlock[4] = UInt64(totalPasses)
        inputBlock[5] = 2 // Argon2id

        var zeroWords = [UInt64](repeating: 0, count: 128)
        var addressBlock = [UInt64](repeating: 0, count: 128)

        var startingIndex = 0
        if pass == 0 && slice == 0 {
            startingIndex = 2
            if dataIndependent {
                nextAddresses(inputBlock: &inputBlock, zeroBlock: zeroWords, addressBlock: &addressBlock)
            }
        }

        let xorWithExisting = (pass > 0)
        let sliceStart = slice * segmentLength

        for i in startingIndex..<segmentLength {
            let currOffset = sliceStart + i
            let currGlobal = lane * laneLength + currOffset
            let prevGlobal: Int
            if currOffset == 0 {
                prevGlobal = lane * laneLength + laneLength - 1
            } else {
                prevGlobal = lane * laneLength + currOffset - 1
            }

            let pseudoRand: UInt64
            if dataIndependent {
                if i % addressesInBlock == 0 {
                    nextAddresses(inputBlock: &inputBlock, zeroBlock: zeroWords, addressBlock: &addressBlock)
                }
                pseudoRand = addressBlock[i % addressesInBlock]
            } else {
                pseudoRand = memory[prevGlobal * blockWords].lo
            }

            let j1 = pseudoRand & 0xFFFFFFFF
            let j2 = pseudoRand >> 32
            let refLane: Int
            if pass == 0 && slice == 0 {
                refLane = lane
            } else {
                refLane = Int(j2 % UInt64(parallelism))
            }

            let refIndex = indexAlpha(
                pass: pass,
                slice: slice,
                index: i,
                lane: lane,
                refLane: refLane,
                j1: j1,
                sameLane: refLane == lane,
                laneLength: laneLength,
                segmentLength: segmentLength
            )
            let refGlobal = refLane * laneLength + refIndex

            compressBlock(
                memory: &memory,
                dstBase: currGlobal * blockWords,
                srcXBase: prevGlobal * blockWords,
                srcYBase: refGlobal * blockWords,
                xorWithExisting: xorWithExisting
            )
        }
    }

    private static func indexAlpha(
        pass: Int,
        slice: Int,
        index: Int,
        lane: Int,
        refLane: Int,
        j1: UInt64,
        sameLane: Bool,
        laneLength: Int,
        segmentLength: Int
    ) -> Int {
        let refAreaSize: Int
        if pass == 0 {
            if slice == 0 {
                refAreaSize = index - 1
            } else if sameLane {
                refAreaSize = slice * segmentLength + index - 1
            } else {
                refAreaSize = slice * segmentLength - (index == 0 ? 1 : 0)
            }
        } else {
            if sameLane {
                refAreaSize = laneLength - segmentLength + index - 1
            } else {
                refAreaSize = laneLength - segmentLength - (index == 0 ? 1 : 0)
            }
        }

        let relPos = (j1 &* j1) >> 32
        let rel = UInt64(refAreaSize) - 1 - ((UInt64(refAreaSize) * relPos) >> 32)
        let startPos: Int
        if pass != 0 && slice != syncPoints - 1 {
            startPos = ((slice + 1) * segmentLength) % laneLength
        } else {
            startPos = 0
        }
        _ = lane
        return (startPos + Int(rel)) % laneLength
    }
}

/// Convenience static hashing helpers for BLAKE2b.
extension Blake2b {
    public static func hash(of data: [UInt8], outLen: Int = 32) -> [UInt8] {
        var h = Blake2b(outLen: outLen)
        h.update(data)
        return h.finalize()
    }

    public static func hash(data: [UInt8], start: Int, length: Int, outLen: Int = 32) -> [UInt8] {
        var h = Blake2b(outLen: outLen)
        h.update(data, start: start, length: length)
        return h.finalize()
    }

    public static func hashKeyed(key: [UInt8], data: [UInt8], outLen: Int = 32) -> [UInt8] {
        var h = Blake2b(outLen: outLen, key: key)
        h.update(data)
        return h.finalize()
    }

    public static func hashKeyed(key: [UInt8], parts: [[UInt8]], outLen: Int = 32) -> [UInt8] {
        var h = Blake2b(outLen: outLen, key: key)
        for p in parts {
            h.update(p)
        }
        return h.finalize()
    }

    public static func hash512(_ data: [UInt8]) -> [UInt8] {
        hash(of: data, outLen: 64)
    }

    public static func hash64(_ data: [UInt8]) -> [UInt8] {
        hash(of: data, outLen: 64)
    }
}

/// XChaCha20-Poly1305 (IETF) AEAD matching libsodium crypto_aead_xchacha20poly1305_ietf_encrypt/decrypt.
public enum XChaCha20Poly1305 {
    /// Seals plaintext and appends the 16-byte Poly1305 tag: returns ciphertext || tag.
    public static func seal(key: [UInt8], nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]) -> [UInt8] {
        precondition(key.count == 32, "XChaCha20-Poly1305 key must be 32 bytes")
        precondition(nonce.count == 24, "XChaCha20-Poly1305 nonce must be 24 bytes")
        let subkey = hChaCha20(key: Array(key[0..<16]), nonce16: Array(nonce[0..<16]))
        let chachaNonce = [UInt8](repeating: 0, count: 4) + Array(nonce[16..<24])
        return chacha20Poly1305Seal(key: subkey, nonce12: chachaNonce, plaintext: plaintext, aad: aad)
    }

    /// Opens ciphertext || tag; returns nil if authentication fails or inputs are short.
    public static func open(key: [UInt8], nonce: [UInt8], ciphertextWithTag: [UInt8], aad: [UInt8]) -> [UInt8]? {
        precondition(key.count == 32, "XChaCha20-Poly1305 key must be 32 bytes")
        precondition(nonce.count == 24, "XChaCha20-Poly1305 nonce must be 24 bytes")
        guard ciphertextWithTag.count >= 16 else { return nil }
        let subkey = hChaCha20(key: Array(key[0..<16]), nonce16: Array(nonce[0..<16]))
        let chachaNonce = [UInt8](repeating: 0, count: 4) + Array(nonce[16..<24])
        return chacha20Poly1305Open(key: subkey, nonce12: chachaNonce, ciphertextWithTag: ciphertextWithTag, aad: aad)
    }

    private static func hChaCha20(key: [UInt8], nonce16: [UInt8]) -> [UInt8] {
        var state = [UInt32](repeating: 0, count: 16)
        state[0] = 0x61707865
        state[1] = 0x3320646e
        state[2] = 0x79622d32
        state[3] = 0x6b206574
        for i in 0..<8 {
            state[4 + i] = loadLE32(key, i * 4)
        }
        for i in 0..<4 {
            state[12 + i] = loadLE32(nonce16, i * 4)
        }
        for _ in 0..<10 {
            quarterRound(&state, 0, 4, 8, 12)
            quarterRound(&state, 1, 5, 9, 13)
            quarterRound(&state, 2, 6, 10, 14)
            quarterRound(&state, 3, 7, 11, 15)
            quarterRound(&state, 0, 5, 10, 15)
            quarterRound(&state, 1, 6, 11, 12)
            quarterRound(&state, 2, 7, 8, 13)
            quarterRound(&state, 3, 4, 9, 14)
        }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<4 {
            storeLE32(state[i], into: &out, offset: i * 4)
            storeLE32(state[12 + i], into: &out, offset: 16 + i * 4)
        }
        return out
    }

    private static func quarterRound(_ s: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        s[a] = s[a] &+ s[b]; s[d] = rotl(s[d] ^ s[a], 16)
        s[c] = s[c] &+ s[d]; s[b] = rotl(s[b] ^ s[c], 12)
        s[a] = s[a] &+ s[b]; s[d] = rotl(s[d] ^ s[a], 8)
        s[c] = s[c] &+ s[d]; s[b] = rotl(s[b] ^ s[c], 7)
    }

    @inline(__always)
    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 &- n))
    }

    private static func chacha20Block(key: [UInt8], counter: UInt32, nonce12: [UInt8]) -> [UInt8] {
        var initial = [UInt32](repeating: 0, count: 16)
        initial[0] = 0x61707865
        initial[1] = 0x3320646e
        initial[2] = 0x79622d32
        initial[3] = 0x6b206574
        for i in 0..<8 {
            initial[4 + i] = loadLE32(key, i * 4)
        }
        initial[12] = counter
        for i in 0..<3 {
            initial[13 + i] = loadLE32(nonce12, i * 4)
        }
        var working = initial
        for _ in 0..<10 {
            quarterRound(&working, 0, 4, 8, 12)
            quarterRound(&working, 1, 5, 9, 13)
            quarterRound(&working, 2, 6, 10, 14)
            quarterRound(&working, 3, 7, 11, 15)
            quarterRound(&working, 0, 5, 10, 15)
            quarterRound(&working, 1, 6, 11, 12)
            quarterRound(&working, 2, 7, 8, 13)
            quarterRound(&working, 3, 4, 9, 14)
        }
        var out = [UInt8](repeating: 0, count: 64)
        for i in 0..<16 {
            storeLE32(working[i] &+ initial[i], into: &out, offset: i * 4)
        }
        return out
    }

    private static func xorChaCha20(key: [UInt8], counterStart: UInt32, nonce12: [UInt8], input: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var counter = counterStart
        var offset = 0
        while offset < input.count {
            let stream = chacha20Block(key: key, counter: counter, nonce12: nonce12)
            let chunk = min(64, input.count - offset)
            for i in 0..<chunk {
                out[offset + i] = input[offset + i] ^ stream[i]
            }
            offset += chunk
            counter &+= 1
        }
        return out
    }

    private static func chacha20Poly1305Seal(key: [UInt8], nonce12: [UInt8], plaintext: [UInt8], aad: [UInt8]) -> [UInt8] {
        let otkBlock = chacha20Block(key: key, counter: 0, nonce12: nonce12)
        let polyKey = Array(otkBlock[0..<32])

        let ciphertext = xorChaCha20(key: key, counterStart: 1, nonce12: nonce12, input: plaintext)

        // Construct Poly1305 MAC input: aad || pad16(aad) || ciphertext || pad16(ciphertext) || LE64(aadLen) || LE64(ctLen)
        var macData = [UInt8]()
        macData.reserveCapacity(aad.count + ciphertext.count + 64)
        macData.append(contentsOf: aad)
        let aadPad = (16 - (aad.count % 16)) % 16
        if aadPad > 0 { macData.append(contentsOf: [UInt8](repeating: 0, count: aadPad)) }
        macData.append(contentsOf: ciphertext)
        let ctPad = (16 - (ciphertext.count % 16)) % 16
        if ctPad > 0 { macData.append(contentsOf: [UInt8](repeating: 0, count: ctPad)) }
        var aadLenBytes = [UInt8](repeating: 0, count: 8)
        var aadLen = UInt64(aad.count)
        for i in 0..<8 { aadLenBytes[i] = UInt8((aadLen >> (UInt64(i) * 8)) & 0xFF) }
        macData.append(contentsOf: aadLenBytes)
        var ctLenBytes = [UInt8](repeating: 0, count: 8)
        var ctLen = UInt64(ciphertext.count)
        for i in 0..<8 { ctLenBytes[i] = UInt8((ctLen >> (UInt64(i) * 8)) & 0xFF) }
        macData.append(contentsOf: ctLenBytes)
        _ = (aadLen, ctLen)

        let tag = poly1305(key: polyKey, message: macData)
        return ciphertext + tag
    }

    private static func chacha20Poly1305Open(key: [UInt8], nonce12: [UInt8], ciphertextWithTag: [UInt8], aad: [UInt8]) -> [UInt8]? {
        let ctCount = ciphertextWithTag.count - 16
        let ciphertext = Array(ciphertextWithTag[0..<ctCount])
        let providedTag = Array(ciphertextWithTag[ctCount..<ciphertextWithTag.count])

        let otkBlock = chacha20Block(key: key, counter: 0, nonce12: nonce12)
        let polyKey = Array(otkBlock[0..<32])

        var macData = [UInt8]()
        macData.reserveCapacity(aad.count + ciphertext.count + 64)
        macData.append(contentsOf: aad)
        let aadPad = (16 - (aad.count % 16)) % 16
        if aadPad > 0 { macData.append(contentsOf: [UInt8](repeating: 0, count: aadPad)) }
        macData.append(contentsOf: ciphertext)
        let ctPad = (16 - (ciphertext.count % 16)) % 16
        if ctPad > 0 { macData.append(contentsOf: [UInt8](repeating: 0, count: ctPad)) }
        var aadLen = UInt64(aad.count)
        for i in 0..<8 { macData.append(UInt8((aadLen >> (UInt64(i) * 8)) & 0xFF)) }
        var ctLen = UInt64(ciphertext.count)
        for i in 0..<8 { macData.append(UInt8((ctLen >> (UInt64(i) * 8)) & 0xFF)) }
        _ = (aadLen, ctLen)

        let expectedTag = poly1305(key: polyKey, message: macData)
        guard constantTimeEquals(expectedTag, providedTag) else { return nil }

        return xorChaCha20(key: key, counterStart: 1, nonce12: nonce12, input: ciphertext)
    }

    /// Poly1305 one-time authenticator (RFC 8439), pure Swift using 26-bit limbs (5 limbs = 130-bit).
    public static func poly1305(key: [UInt8], message: [UInt8]) -> [UInt8] {
        precondition(key.count == 32)
        let r0 = (loadLE32(key, 0) & 0x3ffffff)
        let r1 = ((loadLE32(key, 3) >> 2) & 0x3ffff03)
        let r2 = ((loadLE32(key, 6) >> 4) & 0x3ffc0ff)
        let r3 = ((loadLE32(key, 9) >> 6) & 0x3f03fff)
        let r4 = ((loadLE32(key, 12) >> 8) & 0x00fffff)

        let s1 = r1 * 5
        let s2 = r2 * 5
        let s3 = r3 * 5
        let s4 = r4 * 5

        var h0: UInt32 = 0
        var h1: UInt32 = 0
        var h2: UInt32 = 0
        var h3: UInt32 = 0
        var h4: UInt32 = 0

        var offset = 0
        var remaining = message.count
        while remaining > 0 {
            let chunkLen = min(16, remaining)
            var block = [UInt8](repeating: 0, count: 17)
            for i in 0..<chunkLen {
                block[i] = message[offset + i]
            }
            block[chunkLen] = 1
            let bit = (UInt32(block[16]) << 24)
            h0 &+= loadLE32(block, 0) & 0x3ffffff
            h1 &+= (loadLE32(block, 3) >> 2) & 0x3ffffff
            h2 &+= (loadLE32(block, 6) >> 4) & 0x3ffffff
            h3 &+= (loadLE32(block, 9) >> 6) & 0x3ffffff
            h4 &+= (loadLE32(block, 12) >> 8) | bit

            let d0 = UInt64(h0) * UInt64(r0) &+ UInt64(h1) * UInt64(s4) &+ UInt64(h2) * UInt64(s3) &+ UInt64(h3) * UInt64(s2) &+ UInt64(h4) * UInt64(s1)
            var d1 = UInt64(h0) * UInt64(r1) &+ UInt64(h1) * UInt64(r0) &+ UInt64(h2) * UInt64(s4) &+ UInt64(h3) * UInt64(s3) &+ UInt64(h4) * UInt64(s2)
            var d2 = UInt64(h0) * UInt64(r2) &+ UInt64(h1) * UInt64(r1) &+ UInt64(h2) * UInt64(r0) &+ UInt64(h3) * UInt64(s4) &+ UInt64(h4) * UInt64(s3)
            var d3 = UInt64(h0) * UInt64(r3) &+ UInt64(h1) * UInt64(r2) &+ UInt64(h2) * UInt64(r1) &+ UInt64(h3) * UInt64(r0) &+ UInt64(h4) * UInt64(s4)
            var d4 = UInt64(h0) * UInt64(r4) &+ UInt64(h1) * UInt64(r3) &+ UInt64(h2) * UInt64(r2) &+ UInt64(h3) * UInt64(r1) &+ UInt64(h4) * UInt64(r0)

            var carry: UInt64 = d0 >> 26
            h0 = UInt32(truncatingIfNeeded: d0) & 0x3ffffff
            d1 &+= carry; carry = d1 >> 26; h1 = UInt32(truncatingIfNeeded: d1) & 0x3ffffff
            d2 &+= carry; carry = d2 >> 26; h2 = UInt32(truncatingIfNeeded: d2) & 0x3ffffff
            d3 &+= carry; carry = d3 >> 26; h3 = UInt32(truncatingIfNeeded: d3) & 0x3ffffff
            d4 &+= carry; carry = d4 >> 26; h4 = UInt32(truncatingIfNeeded: d4) & 0x3ffffff
            h0 &+= UInt32(truncatingIfNeeded: carry * 5)
            carry = UInt64(h0 >> 26); h0 &= 0x3ffffff
            h1 &+= UInt32(truncatingIfNeeded: carry)

            offset += chunkLen
            remaining -= chunkLen
        }

        // Final reduction
        var c = h1 >> 26; h1 &= 0x3ffffff
        h2 &+= c; c = h2 >> 26; h2 &= 0x3ffffff
        h3 &+= c; c = h3 >> 26; h3 &= 0x3ffffff
        h4 &+= c; c = h4 >> 26; h4 &= 0x3ffffff
        h0 &+= c * 5; c = h0 >> 26; h0 &= 0x3ffffff
        h1 &+= c

        // Compute h + -p = h + 5 - 2^130
        var g0 = h0 &+ 5; c = g0 >> 26; g0 &= 0x3ffffff
        var g1 = h1 &+ c; c = g1 >> 26; g1 &= 0x3ffffff
        var g2 = h2 &+ c; c = g2 >> 26; g2 &= 0x3ffffff
        var g3 = h3 &+ c; c = g3 >> 26; g3 &= 0x3ffffff
        let g4 = h4 &+ c &- (1 << 26)

        // Select h if h < p, or g if h >= p
        let mask = (g4 >> 31) &- 1
        g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask
        let nmask = ~mask
        h0 = (h0 & nmask) | g0
        h1 = (h1 & nmask) | g1
        h2 = (h2 & nmask) | g2
        h3 = (h3 & nmask) | g3
        h4 = (h4 & nmask) | (UInt32(truncatingIfNeeded: g4) & mask)

        // h = h % 2^128
        c = h1 >> 26; h1 &= 0x3ffffff
        h2 &+= c; c = h2 >> 26; h2 &= 0x3ffffff
        h3 &+= c; c = h3 >> 26; h3 &= 0x3ffffff
        h4 &+= c; c = h4 >> 26; h4 &= 0x3ffffff
        h0 &+= c * 5; c = h0 >> 26; h0 &= 0x3ffffff
        h1 &+= c

        // h += pad (key[16..<32])
        var f0 = UInt64(h0) | (UInt64(h1) << 26)
        var f1 = UInt64(h1 >> 6) | (UInt64(h2) << 20)
        var f2 = UInt64(h2 >> 12) | (UInt64(h3) << 14)
        var f3 = UInt64(h3 >> 18) | (UInt64(h4) << 8)

        f0 += UInt64(loadLE32(key, 16))
        var carry64 = f0 >> 32
        f1 += UInt64(loadLE32(key, 20)) &+ carry64
        carry64 = f1 >> 32
        f2 += UInt64(loadLE32(key, 24)) &+ carry64
        carry64 = f2 >> 32
        f3 += UInt64(loadLE32(key, 28)) &+ carry64

        var tag = [UInt8](repeating: 0, count: 16)
        storeLE32(UInt32(truncatingIfNeeded: f0), into: &tag, offset: 0)
        storeLE32(UInt32(truncatingIfNeeded: f1), into: &tag, offset: 4)
        storeLE32(UInt32(truncatingIfNeeded: f2), into: &tag, offset: 8)
        storeLE32(UInt32(truncatingIfNeeded: f3), into: &tag, offset: 12)
        return tag
    }

    @inline(__always)
    private static func loadLE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o])
            | (UInt32(b[o + 1]) << 8)
            | (UInt32(b[o + 2]) << 16)
            | (UInt32(b[o + 3]) << 24)
    }

    @inline(__always)
    private static func storeLE32(_ v: UInt32, into b: inout [UInt8], offset: Int) {
        b[offset] = UInt8(v & 0xFF)
        b[offset + 1] = UInt8((v >> 8) & 0xFF)
        b[offset + 2] = UInt8((v >> 16) & 0xFF)
        b[offset + 3] = UInt8((v >> 24) & 0xFF)
    }
}
