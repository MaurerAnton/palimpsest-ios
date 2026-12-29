// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Shared per-container state behind locks so sessions and background chaff never interleave.
final class ContainerShared {
    let heap: HeapFile
    let heapLock = NSLock()
    let cipher: BlockCipher
    let salt: [UInt8]

    init(heap: HeapFile, cipher: BlockCipher, salt: [UInt8]) {
        self.heap = heap
        self.cipher = cipher
        self.salt = salt
    }

    func withHeap<T>(_ body: (HeapFile) throws -> T) rethrows -> T {
        heapLock.lock()
        defer { heapLock.unlock() }
        return try body(heap)
    }
}

private struct KeywrapInfo {
    let blockIndex: UInt32
    /// Frame's object_id, named by REVOKE_KEYWRAP (spec §6.1).
    let keywrapId: Id
    let vaultId: Id
    let v: Key
}

/// Container holding any number of deniable vaults (format-spec.md §1).
public final class Container {
    private static let mergeBatch = 256
    let shared: ContainerShared

    private init(shared: ContainerShared) {
        self.shared = shared
    }

    public static func openOrCreate(path: String) throws -> Container {
        let heap = HeapFile(path: path)
        let created = !heap.exists()
        if created {
            try heap.create(saltBlock: RandomBytes.bytes(Format.BLOCK_SIZE))
        } else {
            try heap.repairTail()
        }
        let salt = try heap.readSalt()
        let cipher = BlockCipher(salt: salt)
        if created {
            let n = ChaffPolicy.onCreate()
            let blocks = (0..<n).map { _ in cipher.chaff() }
            _ = try appendShuffled(heap: heap, blocks: blocks)
        }
        return Container(shared: ContainerShared(heap: heap, cipher: cipher, salt: salt))
    }

    private func derive(password: String, keyfile: [UInt8]?) throws -> PasswordKeys {
        let digest = try keyfileDigestArg(keyfile)
        return PasswordKeys.derive(password: password, keyfile: digest, salt: shared.salt)
    }

    private func makeSession(_ inner: VaultInner) -> Session {
        Session(shared: shared, inner: inner)
    }

    /// Unlocks a vault; returns nil if no vault opens with password (+ optional keyfile).
    public func unlock(password: String, keyfile: [UInt8]? = nil) throws -> Session? {
        let pk = try derive(password: password, keyfile: keyfile)
        return try shared.withHeap { heap in
            let cipher = shared.cipher
            let nonces = try heap.readNonces()
            let found = try findKeywraps(heap: heap, cipher: cipher, pk: pk, nonces: nonces, firstOnly: false)
            let sorted = found.sorted { a, b in
                if a.vaultId != b.vaultId { return idLess(a.vaultId, b.vaultId) }
                return a.blockIndex < b.blockIndex
            }

            var vaultGroups: [[KeywrapInfo]] = []
            for k in sorted {
                if let last = vaultGroups.last, last[0].vaultId == k.vaultId {
                    vaultGroups[vaultGroups.count - 1].append(k)
                } else {
                    vaultGroups.append([k])
                }
            }

            var erase: [UInt32] = []
            var mainInner: VaultInner? = nil
            for group in vaultGroups {
                let first = group[0]
                var loaded = try VaultInner.load(
                    heap: heap,
                    cipher: cipher,
                    vaultId: first.vaultId,
                    keywrapIndex: first.blockIndex,
                    v: first.v.copy(),
                    nonces: nonces
                )
                var live: [KeywrapInfo] = []
                for k in group {
                    if loaded.revoked.contains(k.keywrapId) {
                        erase.append(k.blockIndex)
                    } else {
                        live.append(k)
                    }
                }
                guard let kw = live.first else { continue }
                if var main = mainInner {
                    _ = try main.importFrom(heap: heap, cipher: cipher, src: &loaded, srcHeap: heap, srcCipher: cipher)
                    for k in live {
                        erase.append(k.blockIndex)
                    }
                    mainInner = main
                } else {
                    loaded.keywrapIndex = kw.blockIndex
                    mainInner = loaded
                }
            }

            if !erase.isEmpty {
                let writes = erase.map { i in (Int(i), cipher.shredded(nonce: nonces[Int(i)])) }
                try heap.overwrite(writes)
            }

            guard var inner = mainInner else { return nil }

            if let target = inner.wipeTarget() {
                try shred(heap: heap, cipher: cipher, locators: target, extra: [])
                try inner.setWipeTarget(heap: heap, cipher: cipher, target: nil)
            }

            _ = try inner.purgeExpiredTrash(heap: heap, cipher: cipher, nowMs: nowMs())

            return self.makeSession(inner)
        }
    }

    /// Creates a new vault; returns nil if password (+ keyfile) already belongs to a vault.
    public func createVault(password: String, keyfile: [UInt8]? = nil) throws -> Session? {
        let pk = try derive(password: password, keyfile: keyfile)
        return try shared.withHeap { heap in
            let cipher = shared.cipher
            let nonces = try heap.readNonces()
            if try findKeywrap(heap: heap, cipher: cipher, pk: pk, nonces: nonces) != nil {
                return nil
            }
            let inner = try newVault(heap: heap, cipher: cipher, pk: pk)
            return self.makeSession(inner)
        }
    }

    /// Copies the whole container file to `dest` (spec §11.7).
    public func backupTo(dest: String) throws {
        try shared.withHeap { heap in
            try heap.copyTo(dest: dest)
        }
    }

    /// Writes a new container at `dest` with a copy of `session`'s vault under a fresh vault key.
    @discardableResult
    public func exportVault(session: Session, dest: String, password: String) throws -> UInt32 {
        if HeapFile(path: dest).exists() {
            throw CoreError.invalid("destination exists")
        }
        let target = try Container.openOrCreate(path: dest)
        return try shared.withHeap { heap in
            let src = session.inner
            _ = try src.requireKeys()
            return try target.shared.withHeap { targetHeap in
                let targetCipher = target.shared.cipher
                let targetPk = try target.derive(password: password, keyfile: nil)
                var copy = try Container.newVault(heap: targetHeap, cipher: targetCipher, pk: targetPk)
                let n = try copy.importFrom(
                    heap: targetHeap,
                    cipher: targetCipher,
                    src: src,
                    srcHeap: heap,
                    srcCipher: self.shared.cipher
                )
                try copy.close(heap: targetHeap, cipher: targetCipher)
                return n
            }
        }
    }

    /// Imports a vault from `source` into this container (spec §11.7).
    public func importVault(
        source: String,
        password: String,
        keyfile: [UInt8]? = nil,
        current: Session? = nil
    ) throws -> ImportResult {
        let kf = try keyfileDigestArg(keyfile)
        let srcHeap = HeapFile(path: source)
        if !srcHeap.exists() {
            return .notFound
        }
        try srcHeap.repairTail()
        let srcSalt = try srcHeap.readSalt()
        let srcCipher = BlockCipher(salt: srcSalt)
        let srcNonces = try srcHeap.readNonces()
        let srcPk = PasswordKeys.derive(password: password, keyfile: kf, salt: srcSalt)
        guard let kw = try findKeywrap(heap: srcHeap, cipher: srcCipher, pk: srcPk, nonces: srcNonces) else {
            return .notFound
        }
        var src = try VaultInner.load(
            heap: srcHeap,
            cipher: srcCipher,
            vaultId: kw.vaultId,
            keywrapIndex: kw.blockIndex,
            v: kw.v,
            nonces: srcNonces
        )

        let pk = try derive(password: password, keyfile: keyfile)
        let result: ImportResult = try shared.withHeap { heap in
            let cipher = self.shared.cipher
            let nonces = try heap.readNonces()
            if let local = try findKeywrap(heap: heap, cipher: cipher, pk: pk, nonces: nonces) {
                var entries: UInt32 = 0
                if let cur = current, cur.inner.vaultId == local.vaultId, cur.inner.keys != nil {
                    entries = try cur.inner.importFrom(heap: heap, cipher: cipher, src: src, srcHeap: srcHeap, srcCipher: srcCipher)
                } else {
                    var dst = try VaultInner.load(
                        heap: heap,
                        cipher: cipher,
                        vaultId: local.vaultId,
                        keywrapIndex: local.blockIndex,
                        v: local.v,
                        nonces: nonces
                    )
                    entries = try dst.importFrom(heap: heap, cipher: cipher, src: src, srcHeap: srcHeap, srcCipher: srcCipher)
                    try dst.close(heap: heap, cipher: cipher)
                }
                return .merged(entries: entries)
            } else {
                var dst = try Container.newVault(heap: heap, cipher: cipher, pk: pk)
                let entries = try dst.importFrom(heap: heap, cipher: cipher, src: src, srcHeap: srcHeap, srcCipher: srcCipher)
                try dst.close(heap: heap, cipher: cipher)
                return .created(entries: entries)
            }
        }

        try src.close(heap: srcHeap, cipher: srcCipher)
        return result
    }

    /// Adds or changes a key file or changes password (spec §11.4).
    public func changePassword(
        session: Session,
        old: String,
        oldKeyfile: [UInt8]?,
        new: String,
        newKeyfile: [UInt8]?
    ) throws -> ChangePasswordResult {
        let oldPk = try derive(password: old, keyfile: oldKeyfile)
        let newPk = try derive(password: new, keyfile: newKeyfile)
        return try shared.withHeap { heap in
            let inner = session.inner
            _ = try inner.requireKeys()
            let cipher = self.shared.cipher
            let nonces = try heap.readNonces()
            guard let kw = try findKeywrap(heap: heap, cipher: cipher, pk: oldPk, nonces: nonces),
                  kw.vaultId == inner.vaultId else {
                return .wrongPassword
            }
            if try findKeywrap(heap: heap, cipher: cipher, pk: newPk, nonces: nonces) != nil {
                return .passwordTaken
            }
            let block = Container.keywrapBlock(cipher: cipher, pk: newPk, vaultId: inner.vaultId, v: kw.v)
            let positions = try inner.appendWithRevoke(heap: heap, cipher: cipher, keywrapId: kw.keywrapId, extra: [block])
            try heap.overwrite([(Int(kw.blockIndex), cipher.shredded(nonce: nonces[Int(kw.blockIndex)]))])
            inner.keywrapIndex = positions[0]
            return .changed
        }
    }

    /// Arms one-shot wipe rule targeting the vault opened by `targetPassword`.
    public func armWipe(
        session: Session,
        targetPassword: String,
        targetKeyfile: [UInt8]? = nil
    ) throws -> ArmWipeResult {
        let pk = try derive(password: targetPassword, keyfile: targetKeyfile)
        return try shared.withHeap { heap in
            let inner = session.inner
            _ = try inner.requireKeys()
            let cipher = self.shared.cipher
            let nonces = try heap.readNonces()
            guard let kw = try findKeywrap(heap: heap, cipher: cipher, pk: pk, nonces: nonces) else {
                return .notFound
            }
            if kw.vaultId == inner.vaultId {
                return .sameVault
            }
            let vk = VaultKeys.derive(kw.v)
            try inner.setWipeTarget(heap: heap, cipher: cipher, target: [pk.loc, vk.metaLoc, vk.blobLoc, vk.padLoc])
            return .armed
        }
    }

    public func disarmWipe(session: Session) throws {
        try shared.withHeap { heap in
            try session.inner.setWipeTarget(heap: heap, cipher: self.shared.cipher, target: nil)
        }
    }

    /// Shreds every block of session's vault, then closes the session.
    public func deleteVault(session: Session) throws {
        try shared.withHeap { heap in
            let inner = session.inner
            let cipher = self.shared.cipher
            let keys = try inner.requireKeys()
            try Container.shred(heap: heap, cipher: cipher, locators: keys.ownLocators, extra: [inner.keywrapIndex])
            try inner.close(heap: heap, cipher: cipher)
        }
    }

    /// Removes own PAD blocks and compacts the file (spec §8.3). Returns blocks freed.
    public func reclaimSpace(session: Session) throws -> UInt32 {
        try shared.withHeap { heap in
            let inner = session.inner
            _ = try inner.requireKeys()
            if inner.padBlocks.isEmpty { return 0 }
            let remove = inner.padBlocks
            let mapping = try heap.compact(remove: remove)
            inner.remap(mapping)
            return UInt32(remove.count)
        }
    }

    /// Merges blocks from another copy of this container (spec §7.3).
    public func mergeFrom(other: String, maxBlocks: UInt32) throws -> MergeResult {
        let src = HeapFile(path: other)
        if !src.exists() {
            throw CoreError.invalid("not a container")
        }
        try src.repairTail()
        if try src.readSalt() != shared.salt {
            throw CoreError.invalid("not a copy of this container")
        }
        return try shared.withHeap { heap in
            let hereNonces = try heap.readNonces()
            var hereR: Set<Id> = []
            for n in hereNonces {
                hereR.insert(Array(n[0..<Format.R_LEN]))
            }
            let theirNonces = try src.readNonces()
            var seen: Set<Id> = []
            var missing: [UInt32] = []
            for i in 0..<theirNonces.count {
                let r = Array(theirNonces[i][0..<Format.R_LEN])
                if !hereR.contains(r) && seen.insert(r).inserted {
                    missing.append(UInt32(i))
                }
            }
            let n = UInt32(missing.count)
            if n > maxBlocks {
                return .tooLarge(blocks: n)
            }
            var offset = 0
            while offset < missing.count {
                let end = min(offset + Self.mergeBatch, missing.count)
                let chunk = Array(missing[offset..<end])
                var blocks: [[UInt8]] = []
                blocks.reserveCapacity(chunk.count)
                try src.readBlocks(chunk) { _, b in
                    blocks.append(b)
                }
                _ = try Container.appendShuffled(heap: heap, blocks: blocks)
                offset = end
            }
            return .merged(blocks: n)
        }
    }

    /// Produces a patch file turning `remote` into a copy with the same blocks as this container.
    public func syncPatch(remote: String, patch: String) throws -> SyncPatch? {
        let src = HeapFile(path: remote)
        guard src.exists() else { return nil }
        let attrs = try FileManager.default.attributesOfItem(atPath: remote)
        let remoteLen = (attrs[.size] as? UInt64) ?? 0
        if remoteLen % UInt64(Format.BLOCK_SIZE) != 0 {
            return nil
        }
        if try src.readSalt() != shared.salt {
            throw CoreError.invalid("not a copy of this container")
        }
        return try shared.withLockedHeap { heap in
            let ours = try heap.readNonces()
            let theirs = try src.readNonces()
            var here: [Id: UInt32] = [:]
            for (i, n) in ours.enumerated() {
                let r = Array(n[0..<Format.R_LEN])
                if here[r] == nil { here[r] = UInt32(i) }
            }
            var overwrites: [(UInt32, UInt32)] = []
            for (j, n) in theirs.enumerated() {
                let r = Array(n[0..<Format.R_LEN])
                guard let i = here[r] else { return nil }
                if ours[Int(i)] != n {
                    overwrites.append((UInt32(j), i))
                }
            }
            if overwrites.count * 2 > theirs.count {
                return nil
            }
            var thereR: Set<Id> = []
            for n in theirs {
                thereR.insert(Array(n[0..<Format.R_LEN]))
            }
            var added: Set<Id> = []
            var appends: [UInt32] = []
            for i in 0..<ours.count {
                let r = Array(ours[i][0..<Format.R_LEN])
                if !thereR.contains(r) && added.insert(r).inserted {
                    appends.append(UInt32(i))
                }
            }

            func offset(_ j: UInt64) -> UInt64 {
                (j + 1) * UInt64(Format.BLOCK_SIZE)
            }

            var outData: [UInt8] = []
            var writeBlock: (UInt64, [UInt8]) throws -> Void = { at, block in
                outData.append(contentsOf: LE.u64(at))
                outData.append(contentsOf: block)
            }

            for (j, i) in overwrites {
                let block = try heap.readBlock(i)
                try writeBlock(offset(UInt64(j)), block)
            }
            var c = 0
            var appOffset = 0
            while appOffset < appends.count {
                let end = min(appOffset + Self.mergeBatch, appends.count)
                let chunk = Array(appends[appOffset..<end])
                var blocks: [[UInt8]] = []
                blocks.reserveCapacity(chunk.count)
                try heap.readBlocks(chunk) { _, b in
                    blocks.append(b)
                }
                for (k, b) in blocks.enumerated() {
                    let j = UInt64(theirs.count + c * Self.mergeBatch + k)
                    try writeBlock(offset(j), b)
                }
                c += 1
                appOffset = end
            }

            let fm = FileManager.default
            if fm.fileExists(atPath: patch) {
                try? fm.removeItem(atPath: patch)
            }
            fm.createFile(atPath: patch, contents: Data(outData))
            let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: patch))
            try fh.synchronize()
            try fh.close()
            return SyncPatch(overwrites: UInt32(overwrites.count), appends: UInt32(appends.count))
        }
    }

    public func addBackgroundChaff() throws {
        try shared.withHeap { heap in
            let n = ChaffPolicy.background()
            if n > 0 {
                let blocks = (0..<n).map { _ in self.shared.cipher.chaff() }
                _ = try Container.appendShuffled(heap: heap, blocks: blocks)
            }
        }
    }

    public func blockCount() throws -> UInt32 {
        try shared.withHeap { heap in
            try heap.blockCount()
        }
    }

    // MARK: - Internal helpers

    static func appendShuffled(heap: HeapFile, blocks: [[UInt8]]) throws -> [UInt32] {
        var order = Array(0..<blocks.count)
        if order.count > 1 {
            for i in stride(from: order.count - 1, through: 1, by: -1) {
                let j = Int(RandomBytes.below(UInt32(i + 1)))
                order.swapAt(i, j)
            }
        }
        let shuffled = order.map { blocks[$0] }
        let base = try heap.append(shuffled)
        var positions = [UInt32](repeating: 0, count: blocks.count)
        for (slot, source) in order.enumerated() {
            positions[source] = base + UInt32(slot)
        }
        return positions
    }

    private static func keywrapBlock(cipher: BlockCipher, pk: PasswordKeys, vaultId: Id, v: Key) -> [UInt8] {
        let data = vaultId + v.bytes + LE.u64(nowMs() << 16)
        let frame = Frame(kind: .keywrap, objectId: RandomBytes.id(), partIndex: 0, partCount: 1, data: data)
        return cipher.seal(key: pk.wrap, nonce: Locator.nonce(key: pk.loc), plaintext: frame.encode())
    }

    private static func findKeywrap(
        heap: HeapFile,
        cipher: BlockCipher,
        pk: PasswordKeys,
        nonces: [Nonce]
    ) throws -> KeywrapInfo? {
        try findKeywraps(heap: heap, cipher: cipher, pk: pk, nonces: nonces, firstOnly: true).first
    }

    private static func findKeywraps(
        heap: HeapFile,
        cipher: BlockCipher,
        pk: PasswordKeys,
        nonces: [Nonce],
        firstOnly: Bool
    ) throws -> [KeywrapInfo] {
        var out: [KeywrapInfo] = []
        for (i, n) in nonces.enumerated() {
            if !Locator.matches(key: pk.loc, nonce: n) { continue }
            let block = try heap.readBlock(UInt32(i))
            guard let pt = cipher.open(key: pk.wrap, block: block),
                  let frame = Frame.decode(pt),
                  frame.kind == .keywrap,
                  frame.data.count == 16 + Format.KEY_LEN + 8 else {
                continue
            }
            let vaultId = Array(frame.data[0..<16])
            let v = Key(Array(frame.data[16..<(16 + Format.KEY_LEN)]))
            out.append(KeywrapInfo(blockIndex: UInt32(i), keywrapId: frame.objectId, vaultId: vaultId, v: v))
            if firstOnly { break }
        }
        return out
    }

    static func shred(heap: HeapFile, cipher: BlockCipher, locators: [Key], extra: [UInt32]) throws {
        let nonces = try heap.readNonces()
        var targets: Set<UInt32> = []
        for i in 0..<nonces.count {
            if locators.contains(where: { Locator.matches(key: $0, nonce: nonces[i]) }) {
                targets.insert(UInt32(i))
            }
        }
        for e in extra { targets.insert(e) }
        let writes = targets.sorted().map { i in (Int(i), cipher.shredded(nonce: nonces[Int(i)])) }
        if !writes.isEmpty {
            try heap.overwrite(writes)
        }
    }

    private static func newVault(heap: HeapFile, cipher: BlockCipher, pk: PasswordKeys) throws -> VaultInner {
        let v = Key()
        var batch: [[UInt8]] = [keywrapBlock(cipher: cipher, pk: pk, vaultId: RandomBytes.id(), v: v)]
        let chaffCount = ChaffPolicy.onCommit(written: 1)
        batch.append(contentsOf: (0..<chaffCount).map { _ in cipher.chaff() })
        _ = try appendShuffled(heap: heap, blocks: batch)
        let nonces = try heap.readNonces()
        guard let kw = try findKeywrap(heap: heap, cipher: cipher, pk: pk, nonces: nonces) else {
            throw CoreError.io("new vault not found")
        }
        return try VaultInner.load(
            heap: heap,
            cipher: cipher,
            vaultId: kw.vaultId,
            keywrapIndex: kw.blockIndex,
            v: kw.v,
            nonces: nonces
        )
    }
}

extension ContainerShared {
    func withLockedHeap<T>(_ body: (HeapFile) throws -> T) rethrows -> T {
        heapLock.lock()
        defer { heapLock.unlock() }
        return try body(heap)
    }
}

/// Top-level helpers matching core-rs/src/container.rs exported functions.

/// Replaces container file at `path` with backup at `source` if password opens a vault in it.
public func restoreContainer(path: String, source: String, password: String, keyfile: [UInt8]? = nil) throws -> Bool {
    if !(try backupOpens(source: source, password: password, keyfile: keyfile)) {
        return false
    }
    try HeapFile(path: path).replaceWith(source: source)
    return true
}

/// Checks whether `password` opens a non-revoked vault in container file `source` (read-only).
public func backupOpens(source: String, password: String, keyfile: [UInt8]? = nil) throws -> Bool {
    let digest = try keyfileDigestArg(keyfile)
    let attrs = try FileManager.default.attributesOfItem(atPath: source)
    let len = (attrs[.size] as? UInt64) ?? 0
    if len < UInt64(2 * Format.BLOCK_SIZE) || len % UInt64(Format.BLOCK_SIZE) != 0 {
        throw CoreError.invalid("not a container")
    }
    let src = HeapFile(path: source)
    let salt = try src.readSalt()
    let pk = PasswordKeys.derive(password: password, keyfile: digest, salt: salt)
    let cipher = BlockCipher(salt: salt)
    let nonces = try src.readNonces()
    let keywraps = try Container.findKeywrapsPublic(heap: src, cipher: cipher, pk: pk, nonces: nonces)
    for kw in keywraps {
        let revoked = try VaultInner.revokedKeywraps(heap: src, cipher: cipher, v: kw.v, nonces: nonces)
        if !revoked.contains(kw.keywrapId) {
            return true
        }
    }
    return false
}

/// BLAKE2b-256 of the key file's first 1 MiB (format-spec.md §3.1). Errors on empty input.
public func keyfileDigest(fileHead: [UInt8]) throws -> [UInt8] {
    if fileHead.isEmpty {
        throw CoreError.invalid("empty key file")
    }
    return PasswordKeys.keyfileDigest(fileHead: fileHead)
}

private func keyfileDigestArg(_ keyfile: [UInt8]?) throws -> [UInt8]? {
    guard let d = keyfile else { return nil }
    if d.count != 32 {
        throw CoreError.invalid("key file digest must be 32 bytes")
    }
    return d
}

extension Container {
    fileprivate static func findKeywrapsPublic(
        heap: HeapFile,
        cipher: BlockCipher,
        pk: PasswordKeys,
        nonces: [Nonce]
    ) throws -> [KeywrapInfo] {
        try findKeywraps(heap: heap, cipher: cipher, pk: pk, nonces: nonces, firstOnly: false)
    }
}
