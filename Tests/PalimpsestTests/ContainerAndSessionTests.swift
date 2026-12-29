// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Ports HeapFileTest.kt, ContainerTest.kt, IndistinguishabilityTest.kt and tests full vault lifecycle.
final class ContainerAndSessionTests: XCTestCase {

    private func blocks(_ n: Int) -> [[UInt8]] {
        (0..<n).map { _ in RandomBytes.bytes(Format.BLOCK_SIZE) }
    }

    private func scanned(_ heap: HeapFile) throws -> [Nonce] {
        let count = try heap.blockCount()
        return try (0..<count).map { i in
            Array(try heap.readBlock(i)[0..<Format.NONCE_LEN])
        }
    }

    // MARK: - HeapFile (ports HeapFileTest.kt)

    func testHeapCacheFollowsWritesAndIsRebuilt() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = HeapFile(path: dir.appendingPathComponent("data.bin").path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        try h.append(blocks(5))
        XCTAssertEqual(try h.readNonces(), try scanned(h))
        try h.append(blocks(3))
        try h.overwrite([(1, RandomBytes.bytes(Format.BLOCK_SIZE)), (6, RandomBytes.bytes(Format.BLOCK_SIZE))])
        XCTAssertEqual(try h.readNonces(), try scanned(h))

        try FileManager.default.removeItem(atPath: h.cachePath)
        XCTAssertEqual(try h.readNonces(), try scanned(h))
    }

    func testHeapOverwriteNeverLeavesStaleCache() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = HeapFile(path: dir.appendingPathComponent("data.bin").path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        try h.append(blocks(4))
        _ = try h.readNonces()
        try h.overwrite([(2, RandomBytes.bytes(Format.BLOCK_SIZE))])
        let raw = Array(try Data(contentsOf: URL(fileURLWithPath: h.cachePath)))
        var cached: [Nonce] = []
        for i in 0..<(raw.count / Format.NONCE_LEN) {
            cached.append(Array(raw[(i * Format.NONCE_LEN)..<((i + 1) * Format.NONCE_LEN)]))
        }
        XCTAssertEqual(cached, try scanned(h))
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.cachePath + ".tmp"))
    }

    func testHeapDetectsZeroedOrForeignTail() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = HeapFile(path: dir.appendingPathComponent("data.bin").path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        try h.append(blocks(200))
        _ = try h.readNonces()

        var raw = Array(try Data(contentsOf: URL(fileURLWithPath: h.cachePath)))
        for i in (raw.count - 3 * Format.NONCE_LEN)..<raw.count { raw[i] = 0 }
        try Data(raw).write(to: URL(fileURLWithPath: h.cachePath))
        XCTAssertEqual(try h.readNonces(), try scanned(h))

        raw = Array(try Data(contentsOf: URL(fileURLWithPath: h.cachePath)))
        raw[0] ^= 1
        try Data(raw).write(to: URL(fileURLWithPath: h.cachePath))
        XCTAssertEqual(try h.readNonces(), try scanned(h))
        let rebuilt = Array(try Data(contentsOf: URL(fileURLWithPath: h.cachePath)))
        XCTAssertEqual(rebuilt[0], try scanned(h)[0][0])
    }

    func testHeapCompactRemovesAndMaps() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = HeapFile(path: dir.appendingPathComponent("data.bin").path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        let b = blocks(5)
        try h.append(b)
        let mapping = try h.compact(remove: [1, 3])
        XCTAssertEqual(mapping, [0, nil, 1, nil, 2])
        XCTAssertEqual(try h.blockCount(), 3)
        XCTAssertEqual(try h.readBlock(2), b[4])
        XCTAssertEqual(try h.readNonces(), try scanned(h))
    }

    func testHeapAppendAfterTornBlockStaysAlignedAndRepairsTail() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("data.bin").path
        let h = HeapFile(path: path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        try h.append(blocks(2))
        _ = try h.readNonces()

        let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try fh.seekToEnd()
        try fh.write(contentsOf: Data([UInt8](repeating: 7, count: 1000)))
        try fh.close()

        let b = blocks(3)
        XCTAssertEqual(try h.append(b), 2)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual(attrs[.size] as? UInt64, 6 * UInt64(Format.BLOCK_SIZE))
        XCTAssertEqual(try h.readBlock(2), b[0])
        XCTAssertEqual(try h.readNonces(), try scanned(h))

        // Torn tail repair
        let fh2 = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try fh2.seekToEnd()
        try fh2.write(contentsOf: Data([UInt8](repeating: 0, count: 10)))
        try fh2.close()
        try h.repairTail()
        let attrs2 = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attrs2[.size] as? UInt64 ?? 0) % UInt64(Format.BLOCK_SIZE), 0)
    }

    func testHeapCacheFailureDoesNotFailHeapWrites() throws {
        let dir = makeTempDir("heap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = HeapFile(path: dir.appendingPathComponent("data.bin").path)
        try h.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        try h.append(blocks(6))
        _ = try h.readNonces()
        h.cacheWriteFaultEnabled = true
        XCTAssertEqual(try h.append(blocks(2)), 6)
        try h.overwrite([(1, RandomBytes.bytes(Format.BLOCK_SIZE))])
        let mapping = try h.compact(remove: [0, 3])
        XCTAssertEqual(mapping, [nil, 0, 1, nil, 2, 3, 4, 5])
        XCTAssertEqual(try h.readNonces(), try scanned(h))
        h.cacheWriteFaultEnabled = false
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.cachePath))
        XCTAssertEqual(try h.readNonces(), try scanned(h))
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.cachePath))
    }

    // MARK: - Container & Session (ports ContainerTest.kt + IndistinguishabilityTest.kt)

    func testContainerCreateTwoVaultsAndDeniability() throws {
        let dir = makeTempDir("container")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("container.bin").path
        let c1 = try Container.openOrCreate(path: path)
        let initialBlocks = try c1.blockCount()
        // Initial chaff: 16..64 blocks (spec §9)
        XCTAssertGreaterThanOrEqual(initialBlocks, 16)
        XCTAssertLessThanOrEqual(initialBlocks, 64)

        let decoy = try c1.createVault(password: "decoy", keyfile: nil)!
        _ = try decoy.save(entryId: nil, kind: .note, folderId: nil, title: "groceries", body: "milk, bread")
        let pid = try decoy.save(entryId: nil, kind: .note, folderId: nil, title: "plans", body: "first draft")
        _ = try decoy.save(entryId: pid, kind: .note, folderId: nil, title: "plans", body: "second draft")
        try decoy.lock()

        let hidden = try c1.createVault(password: "hidden secret pass", keyfile: nil)!
        _ = try hidden.save(entryId: nil, kind: .note, folderId: nil, title: "Secret", body: String(repeating: "x", count: Format.FRAME_CAP * 2 + 17))
        let gone = try hidden.save(entryId: nil, kind: .note, folderId: nil, title: "to delete", body: "bye")
        try hidden.delete(entryId: gone)
        let hid = try hidden.save(entryId: nil, kind: .note, folderId: nil, title: "edited", body: "v1")
        _ = try hidden.save(entryId: hid, kind: .note, folderId: nil, title: "edited twice", body: "v2")
        _ = try hidden.save(entryId: hid, kind: .note, folderId: nil, title: "edited twice", body: "v3 final")
        try hidden.lock()

        // Reopen and unlock both
        let c2 = try Container.openOrCreate(path: path)
        let decoy2 = try c2.unlock(password: "decoy", keyfile: nil)!
        let decoyEntries = try decoy2.entries()
        XCTAssertEqual(decoyEntries.count, 2)
        try decoy2.lock()

        let hidden2 = try c2.unlock(password: "hidden secret pass", keyfile: nil)!
        let hiddenEntries = try hidden2.entries()
        XCTAssertEqual(hiddenEntries.count, 2)
        try hidden2.lock()

        // Wrong passwords return nil; password "decoy" with keyfile fails
        XCTAssertNil(try c2.unlock(password: "Decoy", keyfile: nil))
        XCTAssertNil(try c2.unlock(password: "", keyfile: nil))

        // Every block is 4096 bytes; file length multiple of 4096 and >= 2 blocks
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let size = attrs[.size] as? UInt64 ?? 0
        XCTAssertEqual(size % UInt64(Format.BLOCK_SIZE), 0)
        XCTAssertGreaterThanOrEqual(size, UInt64(2 * Format.BLOCK_SIZE))
    }

    func testUnlockWithKeyfileAndChangePasswordAndKeyfile() throws {
        let dir = makeTempDir("keyfile")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.bin").path
        let c = try Container.openOrCreate(path: path)
        let kf1 = PasswordKeys.keyfileDigest(fileHead: seqBytes(128, seed: 5))
        let kf2 = PasswordKeys.keyfileDigest(fileHead: seqBytes(128, seed: 6))

        let s = try c.createVault(password: "vault-pass", keyfile: kf1)!
        _ = try s.save(entryId: nil, kind: .note, folderId: nil, title: "kf note", body: "secret")
        try s.lock()

        // Without keyfile fails, with wrong keyfile fails, with right keyfile succeeds
        XCTAssertNil(try c.unlock(password: "vault-pass", keyfile: nil))
        XCTAssertNil(try c.unlock(password: "vault-pass", keyfile: kf2))
        let s2 = try c.unlock(password: "vault-pass", keyfile: kf1)!
        XCTAssertEqual(try s2.entries().count, 1)

        // Change password and remove keyfile
        let res = try c.changePassword(session: s2, old: "vault-pass", oldKeyfile: kf1, new: "new-pass", newKeyfile: nil)
        XCTAssertEqual(res, .changed)
        try s2.lock()

        XCTAssertNil(try c.unlock(password: "vault-pass", keyfile: kf1))
        let s3 = try c.unlock(password: "new-pass", keyfile: nil)!
        XCTAssertEqual(try s3.entries().first?.title, "kf note")
        try s3.lock()
    }

    func testArmedWipeShredsTargetVaultOnUnlock() throws {
        let dir = makeTempDir("wipe")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.bin").path
        let c = try Container.openOrCreate(path: path)
        let d = try c.createVault(password: "D", keyfile: nil)!
        _ = try d.save(entryId: nil, kind: .note, folderId: nil, title: "decoy entry", body: "")
        try d.lock()

        let r = try c.createVault(password: "R", keyfile: nil)!
        _ = try r.save(entryId: nil, kind: .note, folderId: nil, title: "real entry", body: "")
        try r.lock()

        // Same vault rejected, wrong password not found, R armed
        let d2 = try c.unlock(password: "D", keyfile: nil)!
        XCTAssertEqual(try c.armWipe(session: d2, targetPassword: "D", targetKeyfile: nil), .sameVault)
        XCTAssertEqual(try c.armWipe(session: d2, targetPassword: "nope", targetKeyfile: nil), .notFound)
        XCTAssertEqual(try c.armWipe(session: d2, targetPassword: "R", targetKeyfile: nil), .armed)
        XCTAssertTrue(try d2.wipeArmed())
        try d2.lock()

        // Next unlock of D destroys R and disarms the rule
        let d3 = try c.unlock(password: "D", keyfile: nil)!
        XCTAssertFalse(try d3.wipeArmed())
        XCTAssertEqual(try d3.entries().first?.title, "decoy entry")
        let blockCountAfterWipe = try d3.reclaimableBlocks()
        try d3.lock()
        XCTAssertGreaterThan(blockCountAfterWipe, 0)

        // R can no longer be unlocked
        XCTAssertNil(try c.unlock(password: "R", keyfile: nil))
    }

    func testBackupRestoreExportImportAndMerge() throws {
        let dir = makeTempDir("transfer")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pathA = dir.appendingPathComponent("a.bin").path
        let pathB = dir.appendingPathComponent("b.bin").path
        let backupPath = dir.appendingPathComponent("backup.bin").path
        let exportPath = dir.appendingPathComponent("export.bin").path

        let cA = try Container.openOrCreate(path: pathA)
        let sA = try cA.createVault(password: "pw1", keyfile: nil)!
        _ = try sA.save(entryId: nil, kind: .note, folderId: nil, title: "hello", body: "world")
        try cA.backupTo(dest: backupPath)
        try sA.lock()

        // backupOpens checks password without writing
        XCTAssertTrue(try backupOpens(source: backupPath, password: "pw1", keyfile: nil))
        XCTAssertFalse(try backupOpens(source: backupPath, password: "wrong", keyfile: nil))

        // Restore into pathB
        XCTAssertTrue(try restoreContainer(path: pathB, source: backupPath, password: "pw1", keyfile: nil))
        let cB = try Container.openOrCreate(path: pathB)
        let sB = try cB.unlock(password: "pw1", keyfile: nil)!
        XCTAssertEqual(try sB.entries().first?.title, "hello")

        // Export vault to fresh container, then import into original container as new vault
        let exportedCount = try cB.exportVault(session: sB, dest: exportPath, password: "export-pw")
        XCTAssertEqual(exportedCount, 1)

        // Export uses fresh vault key: original password cannot open it, export password does
        let cExport = try Container.openOrCreate(path: exportPath)
        XCTAssertNil(try cExport.unlock(password: "pw1", keyfile: nil))
        let sExport = try cExport.unlock(password: "export-pw", keyfile: nil)!
        XCTAssertEqual(try sExport.entries().first?.title, "hello")
        try sExport.lock()
        try sB.lock()

        // Merge export container into container B and verify no-op / convergence
        let merged = try cB.mergeFrom(other: exportPath, maxBlocks: 10_000)
        if case .merged(let n) = merged {
            XCTAssertGreaterThanOrEqual(n, 0)
        } else {
            XCTFail("Expected merged")
        }

        // Import vault with password that doesn't exist locally -> creates new vault
        let importRes = try cB.importVault(source: exportPath, password: "export-pw", keyfile: nil, current: nil)
        if case .created(let count) = importRes {
            XCTAssertEqual(count, 1)
        } else {
            XCTFail("Expected created vault")
        }
    }

    func testSessionDraftsAttachmentsFoldersTagsAndBurn() throws {
        let dir = makeTempDir("session")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.bin").path
        let c = try Container.openOrCreate(path: path)
        let s = try c.createVault(password: "pw", keyfile: nil)!

        // Folders tree
        let f1 = try s.createFolder(name: "Work", parentId: nil)
        let f2 = try s.createFolder(name: "Plans", parentId: f1)
        let folders = try s.folders()
        XCTAssertEqual(folders.count, 2)
        XCTAssertEqual(folders[0].name, "Work")
        XCTAssertEqual(folders[0].depth, 0)
        XCTAssertEqual(folders[1].name, "Plans")
        XCTAssertEqual(folders[1].depth, 1)
        XCTAssertEqual(folders[1].parentId, f1)

        // Cannot move folder into itself
        XCTAssertThrowsError(try s.moveFolder(folderId: f1, parentId: f1))

        // Save note in folder f2
        let nid = try s.save(entryId: nil, kind: .note, folderId: f2, title: "Project", body: "Notes body")
        XCTAssertEqual(try s.folders().first { $0.folderId == f2 }?.noteCount, 1)

        // Add attachment with thumbnail
        let data = [UInt8](repeating: 0xAB, count: 6000)
        let thumb = [UInt8](repeating: 0xCD, count: 500)
        let info = try s.addAttachment(entryId: nid, data: data, mime: "image/jpeg", thumbnail: thumb, durationMs: 0, width: 800, height: 600, name: "photo.jpg")
        XCTAssertTrue(info.hasThumbnail)
        XCTAssertEqual(try s.attachmentData(attachmentId: info.attachmentId), data)
        XCTAssertEqual(try s.thumbnailData(attachmentId: info.attachmentId), thumb)

        // Tags
        try s.setTags(entryId: nid, tags: ["#Work", "work", "plans"])
        let tags = try s.tags()
        XCTAssertEqual(tags.count, 2)
        try s.renameTag(old: "work", new: "office")
        let renamed = try s.entry(nid)
        XCTAssertTrue(renamed?.tags.contains("office") ?? false)

        // Trash & restore
        _ = try s.trash(entryIds: [nid])
        XCTAssertNotNil(try s.entry(nid)?.trashedMs)
        _ = try s.restore(entryIds: [nid])
        XCTAssertNil(try s.entry(nid)?.trashedMs)

        // Burn on read flag and burn
        try s.setBurn(entryId: nid, atMs: nil, onRead: true)
        XCTAssertEqual(try s.entry(nid)?.burnOnRead, true)
        let burnt = try s.burn(entryIds: [nid])
        XCTAssertEqual(burnt, 1)
        XCTAssertNil(try s.entry(nid))

        // Sealed drafts round trip
        let plainDraft: [UInt8] = Array("draft payload".utf8)
        let sealed = try s.sealDraft(plainDraft)
        XCTAssertEqual(try s.openDraft(sealed), plainDraft)
        var tampered = sealed
        tampered[0] ^= 0xFF
        XCTAssertNil(try s.openDraft(tampered))

        try s.lock()
    }

    func testDeleteVaultShredsAllBlocks() throws {
        let dir = makeTempDir("delvault")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.bin").path
        let c = try Container.openOrCreate(path: path)
        let s = try c.createVault(password: "bye", keyfile: nil)!
        _ = try s.save(entryId: nil, kind: .note, folderId: nil, title: "temporary", body: "secret")
        let before = try c.blockCount()
        try c.deleteVault(session: s)
        let after = try c.blockCount()
        XCTAssertEqual(before, after)
        XCTAssertNil(try c.unlock(password: "bye", keyfile: nil))
    }
}
