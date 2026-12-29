// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Ports CryptoTest.kt and verifies exact test vectors from test-vectors/primitives.json.
final class CryptoAndVectorTests: XCTestCase {

    func testBlake2bKnownVectors() {
        // Standard BLAKE2b-512 empty message vector (RFC 7693)
        let empty512 = Blake2b.hash(of: [], outLen: 64)
        let expectedEmpty = "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"
        XCTAssertEqual(Format.hex(empty512), expectedEmpty)

        // BLAKE2b-256 empty message
        let empty256 = Blake2b.hash(of: [], outLen: 32)
        let expectedEmpty256 = "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8"
        XCTAssertEqual(Format.hex(empty256), expectedEmpty256)

        // Multi-block input (>128 bytes)
        let longMsg = [UInt8](repeating: 0x61, count: 300)
        let longHash = Blake2b.hash(of: longMsg, outLen: 32)
        XCTAssertEqual(longHash.count, 32)
    }

    func testPrimitivesVectorMasterAndKeyedHash() {
        // Values from upstream test-vectors/primitives.json
        let master = Format.parseHex("0e2d4c6b8aa9c8e70625446382a1c0dffe1d3c5b7a99b8d7f61534537291b0cf")!
        let r = Format.parseHex("1c3b5a7998b7d6f51433527190afceed")!
        let key = Key(master)

        // locator nonce = r || loc(key, r) matches primitives.json "locator_nonce"
        let loc = Locator.of(key: key, r: r)
        let locNonce = r + loc
        XCTAssertEqual(Format.hex(locNonce), "1c3b5a7998b7d6f51433527190afceed2abc3990f899b17d")

        // keyed_hash16 matches primitives.json
        let kh16 = Crypto.keyedHash16(key: key, message: r)
        XCTAssertEqual(Format.hex(kh16), "2abc3990f899b17d6e8c3b7c57cfe22f")

        // XChaCha20-Poly1305 AEAD vectors from primitives.json
        let aeadNonce = Format.parseHex("1534537291b0cfee0d2c4b6a89a8c7e60524436281a0bfde")!
        let aeadAd = Format.parseHex("706c6d70312d626c6f636b0726456483a2c1e0ff1e3d5c7b9ab9d8")!
        let aeadPt = Format.parseHex("50616c696d707365737420e2809420d182d0b5d181d18220e29c93")!
        let expectedCt = "777a2713ef712e7c4fb4bcab94b73f3c1046acf089744a2b0fba98b98480059fa907f434fe5738c3d59f52"

        let sealed = XChaCha20Poly1305.seal(key: master, nonce: aeadNonce, plaintext: aeadPt, aad: aeadAd)
        XCTAssertEqual(Format.hex(sealed), expectedCt)

        let opened = XChaCha20Poly1305.open(key: master, nonce: aeadNonce, ciphertextWithTag: sealed, aad: aeadAd)
        XCTAssertEqual(opened, aeadPt)

        // Tampered ciphertext must fail authentication
        var tampered = sealed
        tampered[0] ^= 0x01
        XCTAssertNil(XChaCha20Poly1305.open(key: master, nonce: aeadNonce, ciphertextWithTag: tampered, aad: aeadAd))

        // Tampered AAD must fail authentication
        var badAd = aeadAd
        badAd[0] ^= 0xFF
        XCTAssertNil(XChaCha20Poly1305.open(key: master, nonce: aeadNonce, ciphertextWithTag: sealed, aad: badAd))
    }

    func testPrimitivesVectorArgon2idAndKdf() {
        // Full Argon2id (64 MiB, t=3) against primitives.json vector
        let salt = Format.parseHex("0726456483a2c1e0ff1e3d5c7b9ab9d8")!
        let pw = "correct horse battery staple"

        let pk = PasswordKeys.derive(password: pw, keyfile: nil, salt: salt)
        // Verify K_pw_loc and K_pw_wrap match primitives.json
        XCTAssertEqual(Format.hex(pk.loc.bytes), "725d6d70e9e267760e9312e63427c3b70bc350a9683a32e6b3127cfe1deb3906")
        XCTAssertEqual(Format.hex(pk.wrap.bytes), "c7b15d60aecf4e022522f7c9784fb03e37d94184b3d66971f3f4f7ceb7407c73")

        // Verify KDF vectors kdf_vk_1, kdf_vk_5, kdf_pw_2 from primitives.json
        let master = Key(Format.parseHex("0e2d4c6b8aa9c8e70625446382a1c0dffe1d3c5b7a99b8d7f61534537291b0cf")!)
        XCTAssertEqual(Format.hex(Crypto.kdf(master: master, subkeyId: 1, context: Format.CTX_VK).bytes), "9e0f6259349e3664dbb2da01a2b1179613c588d6933fa5f3b11142afa46bb2c2")
        XCTAssertEqual(Format.hex(Crypto.kdf(master: master, subkeyId: 5, context: Format.CTX_VK).bytes), "00ab70138314348f38accbc00fe271274d4a73ba546049596819d29f10c170e3")
        XCTAssertEqual(Format.hex(Crypto.kdf(master: master, subkeyId: 2, context: Format.CTX_PW).bytes), "a2256ac7a2340dd0a7d36a91fe600b8c74ad66cdfc6ca18152e04b105f3a0441")
    }

    func testArgon2idReducedParamsAndNfcNormalization() {
        let salt = seqBytes(16, seed: 1)
        // NFC: composed vs decomposed Unicode produce identical derived keys
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        let pk1 = PasswordKeys.derive(password: composed, keyfile: nil, salt: salt)
        let pk2 = PasswordKeys.derive(password: decomposed, keyfile: nil, salt: salt)
        XCTAssertEqual(pk1.loc.bytes, pk2.loc.bytes)
        XCTAssertEqual(pk1.wrap.bytes, pk2.wrap.bytes)

        // Keyfile digest mixing changes derived password keys
        let kfBytes = seqBytes(64, seed: 9)
        let kfDigest = PasswordKeys.keyfileDigest(fileHead: kfBytes)
        XCTAssertEqual(kfDigest.count, 32)
        let pkWithKf = PasswordKeys.derive(password: composed, keyfile: kfDigest, salt: salt)
        XCTAssertNotEqual(pk1.loc.bytes, pkWithKf.loc.bytes)
    }

    func testKeyfileDigestFirstMiBOnly() {
        var big = [UInt8](repeating: 0x42, count: Format.KEYFILE_HEAD + 1000)
        let d1 = PasswordKeys.keyfileDigest(fileHead: big)
        for i in Format.KEYFILE_HEAD..<big.count {
            big[i] = 0x99
        }
        let d2 = PasswordKeys.keyfileDigest(fileHead: big)
        XCTAssertEqual(d1, d2)
    }

    func testBlockCipherSealOpenErasedShreddedPad() {
        let salt = RandomBytes.bytes(16)
        let cipher = BlockCipher(salt: salt)
        let encKey = Key()
        let padLoc = Key()
        let nonce = Locator.nonce(key: encKey)
        let frame = Frame(kind: .op, objectId: RandomBytes.id(), partIndex: 0, partCount: 1, data: [1, 2, 3, 4])
        let pt = frame.encode()
        XCTAssertEqual(pt.count, Format.PT_LEN)

        let block = cipher.seal(key: encKey, nonce: nonce, plaintext: pt)
        XCTAssertEqual(block.count, Format.BLOCK_SIZE)
        XCTAssertEqual(Array(block[0..<24]), nonce)

        let opened = cipher.open(key: encKey, block: block)
        XCTAssertEqual(opened, pt)

        // Wrong key fails
        XCTAssertNil(cipher.open(key: Key(), block: block))

        // Erased keeps r and matches padLoc
        let erased = cipher.erased(padLoc: padLoc, nonce: nonce)
        XCTAssertEqual(erased.count, Format.BLOCK_SIZE)
        XCTAssertEqual(Array(erased[0..<16]), Array(nonce[0..<16]))
        XCTAssertTrue(Locator.matches(key: padLoc, nonce: erased))
        XCTAssertFalse(Locator.matches(key: encKey, nonce: erased))

        // Shredded keeps r but randomizes locator and body
        let shredded = cipher.shredded(nonce: nonce)
        XCTAssertEqual(shredded.count, Format.BLOCK_SIZE)
        XCTAssertEqual(Array(shredded[0..<16]), Array(nonce[0..<16]))
        XCTAssertFalse(Locator.matches(key: encKey, nonce: shredded))
        XCTAssertFalse(Locator.matches(key: padLoc, nonce: shredded))

        // Legacy pad creates fresh nonce matching padLoc
        let pad = cipher.pad(padLoc: padLoc)
        XCTAssertEqual(pad.count, Format.BLOCK_SIZE)
        XCTAssertTrue(Locator.matches(key: padLoc, nonce: pad))
    }

    func testConstantTimeEqualsAndRandomBelow() {
        XCTAssertTrue(constantTimeEquals([1, 2, 3], [1, 2, 3]))
        XCTAssertFalse(constantTimeEquals([1, 2, 3], [1, 2, 4]))
        XCTAssertFalse(constantTimeEquals([1, 2], [1, 2, 3]))
        for _ in 0..<50 {
            let v = RandomBytes.below(7)
            XCTAssertLessThan(v, 7)
        }
    }
}
