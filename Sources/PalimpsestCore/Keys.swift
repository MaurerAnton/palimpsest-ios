// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 32-byte cryptographic key stored on the heap.
public final class Key {
    private var storage: [UInt8]

    public init(_ bytes: [UInt8]) {
        precondition(bytes.count == Format.KEY_LEN, "Key must be 32 bytes")
        self.storage = bytes
    }

    public convenience init() {
        self.init(RandomBytes.bytes(Format.KEY_LEN))
    }

    public var bytes: [UInt8] {
        storage
    }

    public func copy() -> Key {
        Key(storage)
    }

    public func zeroizeKey() {
        zeroize(&storage)
    }

    deinit {
        zeroize(&storage)
    }
}

/// Password-derived keys (spec §3.1).
public struct PasswordKeys {
    public let loc: Key
    public let wrap: Key

    /// The digest of a key file: BLAKE2b-256 of its first 1 MiB (spec §3.1).
    public static func keyfileDigest(fileHead: [UInt8]) -> [UInt8] {
        let count = min(fileHead.count, Format.KEYFILE_HEAD)
        return Blake2b.hash(data: fileHead, start: 0, length: count, outLen: 32)
    }

    /// Derives K_pw_loc and K_pw_wrap from password, optional keyfile digest, and salt.
    public static func derive(password: String, keyfile: [UInt8]? = nil, salt: [UInt8]) -> PasswordKeys {
        let normalized = password.precomposedStringWithCanonicalMapping
        let pwBytes = Array(normalized.utf8)
        let pRaw = Argon2id.derive(
            password: pwBytes,
            salt: salt,
            opsLimit: Format.ARGON_OPS,
            memLimitKiB: Format.ARGON_MEM_KIB,
            parallelism: 1,
            outLen: 32
        )
        let pKey: Key
        if let digest = keyfile {
            let mixed = Blake2b.hashKeyed(key: pRaw, parts: [Format.CTX_KF, digest], outLen: 32)
            pKey = Key(mixed)
        } else {
            pKey = Key(pRaw)
        }
        return PasswordKeys(
            loc: Crypto.kdf(master: pKey, subkeyId: 1, context: Format.CTX_PW),
            wrap: Crypto.kdf(master: pKey, subkeyId: 2, context: Format.CTX_PW)
        )
    }
}

/// Vault subkeys derived from V (spec §3.2).
public struct VaultKeys {
    public let enc: Key
    public let metaLoc: Key
    public let blobLoc: Key
    public let padLoc: Key
    public let blobNonce: Key

    public static func derive(_ v: Key) -> VaultKeys {
        VaultKeys(
            enc: Crypto.kdf(master: v, subkeyId: 1, context: Format.CTX_VK),
            metaLoc: Crypto.kdf(master: v, subkeyId: 2, context: Format.CTX_VK),
            blobLoc: Crypto.kdf(master: v, subkeyId: 3, context: Format.CTX_VK),
            padLoc: Crypto.kdf(master: v, subkeyId: 4, context: Format.CTX_VK),
            blobNonce: Crypto.kdf(master: v, subkeyId: 5, context: Format.CTX_VK)
        )
    }

    public var ownLocators: [Key] {
        [metaLoc, blobLoc, padLoc]
    }
}

/// Core cryptographic primitives and locators.
public enum Crypto {
    /// libsodium crypto_kdf_derive_from_key:
    /// BLAKE2b(key = master, salt = LE64(id) || 0^8, personal = ctx || 0^8, empty msg), 32-byte output.
    public static func kdf(master: Key, subkeyId: UInt64, context: [UInt8]) -> Key {
        precondition(context.count == 8, "Context must be 8 bytes")
        var salt = [UInt8](repeating: 0, count: 16)
        let idBytes = LE.u64(subkeyId)
        salt[0..<8] = idBytes[0..<8]
        var personal = [UInt8](repeating: 0, count: 16)
        personal[0..<8] = context[0..<8]
        var hasher = Blake2b(outLen: 32, key: master.bytes, salt: salt, personal: personal)
        return Key(hasher.finalize())
    }

    public static func hash32(_ message: [UInt8]) -> [UInt8] {
        Blake2b.hash(of: message, outLen: 32)
    }

    public static func keyedHash32(key: Key, parts: [[UInt8]]) -> Key {
        Key(Blake2b.hashKeyed(key: key.bytes, parts: parts, outLen: 32))
    }

    public static func keyedHash16(key: Key, message: [UInt8]) -> [UInt8] {
        Blake2b.hashKeyed(key: key.bytes, data: message, outLen: 16)
    }

    public static func keyedHash16(key: Key, parts: [[UInt8]]) -> [UInt8] {
        Blake2b.hashKeyed(key: key.bytes, parts: parts, outLen: 16)
    }

    public static func seal(key: Key, nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]) -> [UInt8] {
        XChaCha20Poly1305.seal(key: key.bytes, nonce: nonce, plaintext: plaintext, aad: aad)
    }

    public static func open(key: Key, nonce: [UInt8], ciphertext: [UInt8], aad: [UInt8]) -> [UInt8]? {
        XChaCha20Poly1305.open(key: key.bytes, nonce: nonce, ciphertextWithTag: ciphertext, aad: aad)
    }
}

/// Keyed locator and nonce generation (spec §3.3).
public enum Locator {
    public static func of(key: Key, r: [UInt8]) -> [UInt8] {
        let h = Crypto.keyedHash16(key: key, message: r)
        return Array(h[0..<Format.LOC_LEN])
    }

    public static func nonce(key: Key) -> Nonce {
        let r = RandomBytes.bytes(Format.R_LEN)
        let loc = of(key: key, r: r)
        return r + loc
    }

    public static func matches(key: Key, nonce: [UInt8]) -> Bool {
        guard nonce.count >= Format.NONCE_LEN else { return false }
        let expected = of(key: key, r: Array(nonce[0..<Format.R_LEN]))
        let actual = Array(nonce[Format.R_LEN..<Format.NONCE_LEN])
        return constantTimeEquals(expected, actual)
    }
}

/// Block-level sealing with container salt in associated data (spec §3.4).
public struct BlockCipher {
    private let ad: [UInt8]

    public init(salt: [UInt8]) {
        self.ad = Format.AAD_PREFIX + salt
    }

    public func seal(key: Key, nonce: Nonce, plaintext: [UInt8]) -> [UInt8] {
        precondition(plaintext.count == Format.PT_LEN, "Plaintext must be PT_LEN")
        let ct = Crypto.seal(key: key, nonce: nonce, plaintext: plaintext, aad: ad)
        return nonce + ct
    }

    public func open(key: Key, block: [UInt8]) -> [UInt8]? {
        guard block.count == Format.BLOCK_SIZE else { return nil }
        let nonce = Array(block[0..<Format.NONCE_LEN])
        let ct = Array(block[Format.NONCE_LEN..<Format.BLOCK_SIZE])
        guard let pt = Crypto.open(key: key, nonce: nonce, ciphertext: ct, aad: ad) else { return nil }
        guard pt.count == Format.PT_LEN else { return nil }
        return pt
    }

    public func chaff() -> [UInt8] {
        RandomBytes.bytes(Format.BLOCK_SIZE)
    }

    /// What purge leaves of an own block (spec §8.2): keeps old nonce r and writes PAD locator + random body.
    public func erased(padLoc: Key, nonce: Nonce) -> [UInt8] {
        let r = Array(nonce[0..<Format.R_LEN])
        let loc = Locator.of(key: padLoc, r: r)
        let body = RandomBytes.bytes(Format.BLOCK_SIZE - Format.NONCE_LEN)
        return r + loc + body
    }

    /// What shredding another vault leaves (spec §8.2, §10.1): keeps r, randomizes locator + body.
    public func shredded(nonce: Nonce) -> [UInt8] {
        let r = Array(nonce[0..<Format.R_LEN])
        return r + RandomBytes.bytes(Format.BLOCK_SIZE - Format.R_LEN)
    }

    /// Own placeholder left behind by purge before 0.4.0 (spec §6.5).
    public func pad(padLoc: Key) -> [UInt8] {
        let n = Locator.nonce(key: padLoc)
        return n + RandomBytes.bytes(Format.BLOCK_SIZE - Format.NONCE_LEN)
    }
}
