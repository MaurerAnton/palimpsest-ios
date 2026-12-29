// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

/// Error when a sync document belongs to another container or is not a container.
public struct SyncFileProblem: Error, Equatable {
    public let otherContainer: Bool
    public let bytes: Int64

    public init(otherContainer: Bool, bytes: Int64) {
        self.otherContainer = otherContainer
        self.bytes = bytes
    }
}

/// Error when the sync document changes continuously during sync attempts.
public struct SyncFileChanging: Error, Equatable {
    public init() {}
}

/// Process-wide owner of the container and single open session (ported from VaultRepository.kt).
public final class VaultRepository {
    public static let mergeLimit: UInt32 = 12_800 // 50 MiB
    private static let blockSize: UInt64 = UInt64(Format.BLOCK_SIZE)
    private static let syncAttempts = 3
    private static let maxSealed = 8

    public let fileURL: URL
    public let transfersURL: URL

    private let stateLock = NSLock()
    private let mergeLock = NSLock()
    private let syncLock = NSLock()
    private var opened: Container?

    public private(set) var session: Session?

    /// Called right before locking so unsaved editor text is committed.
    public var beforeLock: ((Session) -> Void)?
    /// Called when app goes to background to save editor text and sync.
    public var onBackground: ((Session?) -> Void)?
    /// Called after vault is locked to sync last blocks.
    public var afterLock: (() -> Void)?
    /// Called after vault is locked or deleted.
    public var onLocked: (() -> Void)?

    /// Monotonic timestamp of last user activity, for idle lock.
    public private(set) var lastActivity: TimeInterval = Date().timeIntervalSinceReferenceDate

    private var sealedDrafts: [[UInt8]] = []

    public init(fileURL: URL, transfersURL: URL) {
        self.fileURL = fileURL
        self.transfersURL = transfersURL
        try? FileManager.default.removeItem(at: transfersURL)
        try? FileManager.default.createDirectory(at: transfersURL, withIntermediateDirectories: true)
    }

    public var container: Container {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let c = opened { return c }
        // Force-try creation; on failure, create with fallback path is not expected on valid sandbox.
        let c = try! Container.openOrCreate(path: fileURL.path)
        opened = c
        return c
    }

    public func containerChecked() throws -> Container {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let c = opened { return c }
        let c = try Container.openOrCreate(path: fileURL.path)
        opened = c
        return c
    }

    public func touch() {
        lastActivity = Date().timeIntervalSinceReferenceDate
    }

    public func unlock(password: String, keyfile: [UInt8]?) throws -> Bool {
        guard let s = try containerChecked().unlock(password: password, keyfile: keyfile) else {
            return false
        }
        touch()
        session = s
        return true
    }

    public func createVault(password: String, keyfile: [UInt8]?) throws -> Bool {
        guard let s = try containerChecked().createVault(password: password, keyfile: keyfile) else {
            return false
        }
        touch()
        session = s
        return true
    }

    public func changePassword(
        old: String,
        oldKeyfile: [UInt8]?,
        new: String,
        newKeyfile: [UInt8]?
    ) throws -> ChangePasswordResult {
        guard let s = session else { throw CoreError.locked }
        return try containerChecked().changePassword(
            session: s,
            old: old,
            oldKeyfile: oldKeyfile,
            new: new,
            newKeyfile: newKeyfile
        )
    }

    public func armWipe(targetPassword: String, keyfile: [UInt8]?) throws -> ArmWipeResult {
        guard let s = session else { throw CoreError.locked }
        return try containerChecked().armWipe(session: s, targetPassword: targetPassword, targetKeyfile: keyfile)
    }

    public func disarmWipe() throws {
        guard let s = session else { throw CoreError.locked }
        try containerChecked().disarmWipe(session: s)
    }

    public func reclaimSpace() throws -> Int {
        guard let s = session else { throw CoreError.locked }
        return Int(try containerChecked().reclaimSpace(session: s))
    }

    public func deleteVault() throws {
        guard let s = session else { throw CoreError.locked }
        try containerChecked().deleteVault(session: s)
        session = nil
        try? s.lock()
        onLocked?()
    }

    public func keepSealed(_ draft: [UInt8]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        sealedDrafts.append(draft)
        while sealedDrafts.count > Self.maxSealed {
            sealedDrafts.removeFirst()
        }
    }

    public func allSealedDrafts() -> [[UInt8]] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sealedDrafts
    }

    public func dropSealed(_ draft: [UInt8]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let idx = sealedDrafts.firstIndex(where: { $0 == draft }) {
            sealedDrafts.remove(at: idx)
        }
    }

    public func flush() {
        onBackground?(session)
    }

    public func lock() {
        guard let s = session else { return }
        beforeLock?(s)
        try? s.lock()
        session = nil
        try? s.lock()
        onLocked?()
        afterLock?()
    }

    // MARK: - Backup and transfer (spec §11.7)

    private func scratchDirectory() -> URL {
        let dir = transfersURL.appendingPathComponent("\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func backupBytes() throws -> [UInt8] {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copyURL = dir.appendingPathComponent("backup.bin")
        try containerChecked().backupTo(dest: copyURL.path)
        return Array(try Data(contentsOf: copyURL))
    }

    public func restoreFromBytes(_ bytes: [UInt8], password: String, keyfile: [UInt8]?) throws -> Bool {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copyURL = dir.appendingPathComponent("restore.bin")
        try Data(bytes).write(to: copyURL, options: .atomic)
        if !(try backupOpens(source: copyURL.path, password: password, keyfile: keyfile)) {
            return false
        }
        syncLock.lock()
        defer { syncLock.unlock() }
        lock()
        stateLock.lock()
        defer { stateLock.unlock() }
        opened = nil
        return try restoreContainer(path: fileURL.path, source: copyURL.path, password: password, keyfile: keyfile)
    }

    public func mergeFromBytes(_ bytes: [UInt8], limit: UInt32 = VaultRepository.mergeLimit) throws -> MergeResult {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copyURL = dir.appendingPathComponent("merge.bin")
        try Data(bytes).write(to: copyURL, options: .atomic)
        return try mergeFile(copyURL: copyURL, limit: limit)
    }

    /// Runs `block` with no merge coming in meanwhile.
    public func exclusive<T>(_ block: () throws -> T) rethrows -> T {
        mergeLock.lock()
        defer { mergeLock.unlock() }
        return try block()
    }

    private func mergeFile(copyURL: URL, limit: UInt32) throws -> MergeResult {
        mergeLock.lock()
        defer { mergeLock.unlock() }
        let result = try containerChecked().mergeFrom(other: copyURL.path, maxBlocks: limit)
        if case .merged(let blocks) = result, blocks > 0 {
            if let s = session {
                let healed = (try? s.reload()) ?? 0
                if healed > 0 {
                    _ = try? containerChecked().mergeFrom(other: copyURL.path, maxBlocks: UInt32.max)
                    _ = try? s.reload()
                }
            }
        }
        return result
    }

    /// Transport abstraction for two-way sync with an external cloud document.
    public protocol SyncTransport {
        func openRead() -> [UInt8]?
        func writeAll(_ bytes: [UInt8]) -> Bool
        /// Optional in-place patched write: receives patch records (offset: UInt64, block: [UInt8]) and expected length/hash check.
        func writePatch(expectedLength: Int64, expectedHash: Data?, patchData: [UInt8]) -> PatchApplyOutcome
    }

    public enum PatchApplyOutcome: Equatable {
        case applied
        case unsupported
        case changed
    }

    /// Two-way sync with a cloud document (spec §7.3).
    public func syncWith(
        transport: SyncTransport,
        limit: UInt32 = VaultRepository.mergeLimit,
        fresh: Bool = false
    ) throws -> MergeResult {
        syncLock.lock()
        defer { syncLock.unlock() }
        var totalBlocks: UInt32 = 0
        for attempt in 0..<Self.syncAttempts {
            let (result, finished) = try syncOnce(
                transport: transport,
                limit: limit,
                fresh: fresh && attempt == 0
            )
            guard case .merged(let blocks) = result else {
                return result
            }
            totalBlocks += blocks
            if finished {
                return .merged(blocks: totalBlocks)
            }
        }
        throw SyncFileChanging()
    }

    private func syncOnce(
        transport: SyncTransport,
        limit: UInt32,
        fresh: Bool
    ) throws -> (MergeResult, Bool) {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remoteURL = dir.appendingPathComponent("remote.bin")

        var seenHash: Data? = nil
        let remoteLen: UInt64
        if fresh {
            remoteLen = 0
        } else {
            guard let remoteBytes = transport.openRead() else {
                throw CoreError.io("cannot read the sync file")
            }
            try Data(remoteBytes).write(to: remoteURL, options: .atomic)
            seenHash = Data(SHA256.hash(data: Data(remoteBytes)))
            remoteLen = UInt64(remoteBytes.count)
        }

        let result: MergeResult
        if remoteLen > 0 {
            do {
                result = try mergeFile(copyURL: remoteURL, limit: limit)
            } catch CoreError.invalid(let msg) {
                let otherContainer = msg.contains("not a copy")
                throw SyncFileProblem(otherContainer: otherContainer, bytes: Int64(remoteLen))
            }
        } else {
            result = .merged(blocks: 0)
        }
        if case .tooLarge = result {
            return (result, true)
        }

        let whole = remoteLen > 0 && (remoteLen % Self.blockSize == 0)
        let patchURL = dir.appendingPathComponent("patch.bin")
        let patch: SyncPatch? = whole ? (try? containerChecked().syncPatch(remote: remoteURL.path, patch: patchURL.path)) : nil

        let done: PatchStatus
        if let p = patch {
            if p.overwrites == 0 && p.appends == 0 {
                done = .yes
            } else {
                let patchBytes = (try? Array(Data(contentsOf: patchURL))) ?? []
                let outcome = transport.writePatch(expectedLength: Int64(remoteLen), expectedHash: seenHash, patchData: patchBytes)
                switch outcome {
                case .applied: done = .yes
                case .changed: done = .changed
                case .unsupported: done = .no
                }
            }
        } else {
            done = .no
        }

        if done == .changed {
            return (result, false)
        }

        if done == .no {
            let localBytes = try backupBytes()
            let remoteBytes = remoteLen > 0 ? (try? Array(Data(contentsOf: remoteURL))) ?? [] : []
            if localBytes != remoteBytes {
                if let expected = seenHash {
                    guard let current = transport.openRead(), Data(SHA256.hash(data: Data(current))) == expected else {
                        return (result, false)
                    }
                }
                guard transport.writeAll(localBytes) else {
                    throw CoreError.io("cannot write the sync file")
                }
            }
        }
        return (result, true)
    }

    private enum PatchStatus {
        case yes, no, changed
    }

    public func exportVault(password: String) throws -> URL {
        guard let s = session else { throw CoreError.locked }
        let dir = scratchDirectory()
        let copyURL = dir.appendingPathComponent("export.bin")
        _ = try containerChecked().exportVault(session: s, dest: copyURL.path, password: password)
        return copyURL
    }

    public func discard(export: URL) {
        try? FileManager.default.removeItem(at: export.deletingLastPathComponent())
    }

    public func importVault(bytes: [UInt8], password: String, keyfile: [UInt8]?) throws -> ImportResult {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copyURL = dir.appendingPathComponent("import.bin")
        try Data(bytes).write(to: copyURL, options: .atomic)
        return try containerChecked().importVault(
            source: copyURL.path,
            password: password,
            keyfile: keyfile,
            current: session
        )
    }

    /// Applies binary patch records (u64 LE offset + 4096-byte block) to a Data buffer.
    public static func applyPatchData(to data: inout Data, expectedLength: Int64, expectedHash: Data?, patchBytes: [UInt8]) -> Bool {
        if Int64(data.count) != expectedLength { return false }
        if let expected = expectedHash {
            guard Data(SHA256.hash(data: data)) == expected else { return false }
        }
        let recordSize = 8 + Format.BLOCK_SIZE
        guard patchBytes.count % recordSize == 0 else { return false }
        var pos = 0
        while pos < patchBytes.count {
            let offset = LE.readU64(patchBytes, pos)
            let blockStart = pos + 8
            let blockEnd = blockStart + Format.BLOCK_SIZE
            let offsetInt = Int(offset)
            if offsetInt >= 0 && offsetInt + Format.BLOCK_SIZE <= data.count {
                data.replaceSubrange(offsetInt..<(offsetInt + Format.BLOCK_SIZE), with: patchBytes[blockStart..<blockEnd])
            } else if offsetInt == data.count {
                data.append(contentsOf: patchBytes[blockStart..<blockEnd])
            } else {
                return false
            }
            pos += recordSize
        }
        return true
    }
}

/// In-memory data buffer transport for sync testing and local file sync.
public final class DataSyncTransport: VaultRepository.SyncTransport {
    public var data: Data
    private let lock = NSLock()

    public init(data: Data = Data()) {
        self.data = data
    }

    public func openRead() -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        return Array(data)
    }

    public func writeAll(_ bytes: [UInt8]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        data = Data(bytes)
        return true
    }

    public func writePatch(expectedLength: Int64, expectedHash: Data?, patchData: [UInt8]) -> VaultRepository.PatchApplyOutcome {
        lock.lock()
        defer { lock.unlock() }
        var copy = data
        let ok = VaultRepository.applyPatchData(to: &copy, expectedLength: expectedLength, expectedHash: expectedHash, patchBytes: patchData)
        if !ok {
            return .changed
        }
        data = copy
        return .applied
    }
}
