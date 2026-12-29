// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Internal mutable state of an unlocked vault session (mirrors core-rs/src/session.rs Inner).
final class VaultInner {
    var keys: VaultKeys?
    var v: Key?
    var vaultId: Id
    var keywrapIndex: UInt32
    var sessionId: Id
    var ops: [Id: Op] = [:]
    var opBlocks: [Id: [UInt32]] = [:]
    var padBlocks: Set<UInt32> = []
    var state = VaultState()
    var lastHlc: UInt64 = 0
    var born: [Id: UInt64] = [:]
    var blobBlocks: [Nonce: UInt32] = [:]
    var bornBlocks: [UInt32: UInt64] = [:]
    var padR: [Id: UInt32] = [:] // key: 16-byte r (as [UInt8])
    var healed: UInt32 = 0
    var nonceCache: [Id: [Nonce]] = [:]
    var merged: [Id: PutOp] = [:]
    var revoked: Set<Id> = []

    init(
        keys: VaultKeys?,
        v: Key?,
        vaultId: Id,
        keywrapIndex: UInt32,
        sessionId: Id
    ) {
        self.keys = keys
        self.v = v
        self.vaultId = vaultId
        self.keywrapIndex = keywrapIndex
        self.sessionId = sessionId
    }

    func requireKeys() throws -> VaultKeys {
        guard let k = keys else { throw CoreError.locked }
        return k
    }

    func draftKey() throws -> Key {
        guard let vKey = v else { throw CoreError.locked }
        return Crypto.kdf(master: vKey, subkeyId: 1, context: Format.CTX_DRAFT)
    }

    /// KEYWRAPs revoked by vault key `v`, read directly from heap blocks without full load.
    static func revokedKeywraps(heap: HeapFile, cipher: BlockCipher, v: Key, nonces: [Nonce]) throws -> Set<Id> {
        let keys = VaultKeys.derive(v)
        var meta: [UInt32] = []
        for i in 0..<nonces.count {
            if Locator.matches(key: keys.metaLoc, nonce: nonces[i]) {
                meta.append(UInt32(i))
            }
        }
        var assembler = FrameAssembler()
        try heap.readBlocks(meta) { i, block in
            if let pt = cipher.open(key: keys.enc, block: block),
               let frame = Frame.decode(pt),
               frame.kind == .op {
                assembler.add(frame, blockIndex: i)
            }
        }
        var out: Set<Id> = []
        for obj in assembler.complete() {
            if let r = RevokeOp.decode(opId: obj.objectId, data: obj.data) {
                out.insert(r.keywrapId)
            }
        }
        return out
    }

    static func load(
        heap: HeapFile,
        cipher: BlockCipher,
        vaultId: Id,
        keywrapIndex: UInt32,
        v: Key,
        nonces: [Nonce]
    ) throws -> VaultInner {
        let keys = VaultKeys.derive(v)
        var meta: [UInt32] = []
        var padBlocks: Set<UInt32> = []
        var padR: [Id: UInt32] = [:]
        var blobBlocks: [Nonce: UInt32] = [:]

        for i in 0..<nonces.count {
            let n = nonces[i]
            if Locator.matches(key: keys.metaLoc, nonce: n) {
                meta.append(UInt32(i))
            } else if Locator.matches(key: keys.padLoc, nonce: n) {
                padBlocks.insert(UInt32(i))
                padR[Array(n[0..<Format.R_LEN])] = UInt32(i)
            } else if Locator.matches(key: keys.blobLoc, nonce: n) {
                blobBlocks[n] = UInt32(i)
            }
        }

        var assembler = FrameAssembler()
        try heap.readBlocks(meta) { i, block in
            if let pt = cipher.open(key: keys.enc, block: block),
               let frame = Frame.decode(pt),
               frame.kind == .op {
                assembler.add(frame, blockIndex: i)
            }
        }

        var ops: [Id: Op] = [:]
        var opBlocks: [Id: [UInt32]] = [:]
        var revoked: Set<Id> = []
        var lastHlc: UInt64 = 0

        for obj in assembler.complete() {
            if let op = Op.decode(opId: obj.objectId, data: obj.data) {
                opBlocks[op.opId] = obj.blocks
                ops[op.opId] = op
                if op.hlc > lastHlc { lastHlc = op.hlc }
            } else if let r = RevokeOp.decode(opId: obj.objectId, data: obj.data) {
                revoked.insert(r.keywrapId)
            }
        }

        let inner = VaultInner(
            keys: keys,
            v: v,
            vaultId: vaultId,
            keywrapIndex: keywrapIndex,
            sessionId: RandomBytes.id()
        )
        inner.ops = ops
        inner.opBlocks = opBlocks
        inner.padBlocks = padBlocks
        inner.lastHlc = lastHlc
        inner.blobBlocks = blobBlocks
        inner.padR = padR
        inner.revoked = revoked
        inner.healed = try inner.healErasedAttachments(heap: heap, cipher: cipher)
        try inner.recompute(heap: heap, cipher: cipher)
        return inner
    }

    func nextHlc() -> UInt64 {
        let next = lastHlc &+ 1
        let nowHlc = nowMs() << 16
        lastHlc = max(next, nowHlc)
        return lastHlc
    }

    func putHead(_ entryId: Id) -> PutOp? {
        if let p = merged[entryId] {
            return p
        }
        guard let head = state.entries[entryId]?.head else { return nil }
        guard let op = ops[head] else { return nil }
        if case .put(let p) = op { return p }
        return nil
    }

    /// Merges attachments and tags of concurrent PUT heads (spec §7.1).
    func mergeConcurrent() -> [Id: PutOp] {
        var out: [Id: PutOp] = [:]
        for (id, heads) in state.entries {
            if heads.others.isEmpty { continue }
            guard let headOp = ops[heads.head], case .put(let head) = headOp else { continue }
            if head.entryType == Format.ENTRY_SETTINGS { continue }

            var atts: [TlvField] = head.unknown.filter { $0.tag == Format.T_ATTACHMENT }
            var tags = head.tags

            for otherId in heads.others {
                guard let otherOp = ops[otherId], case .put(let other) = otherOp else { continue }
                let baseSet = Set(head.supersedes).intersection(Set(other.supersedes))
                let base: PutOp? = baseSet.compactMap { b -> PutOp? in
                    guard let bOp = ops[b], case .put(let bp) = bOp else { return nil }
                    return bp
                }.max { a, b in
                    if a.hlc != b.hlc { return a.hlc < b.hlc }
                    return idLess(a.sessionId, b.sessionId)
                }

                let baseFields = base?.unknown.filter { $0.tag == Format.T_ATTACHMENT } ?? []
                let otherFields = other.unknown.filter { $0.tag == Format.T_ATTACHMENT }
                atts = TextUtils.merge3(ours: atts, theirs: otherFields, base: baseFields) { f in
                    guard let ref = AttachmentRef.decode(f.value) else { return nil }
                    return Format.hex(ref.seed)
                }

                let baseTags = base?.tags ?? []
                tags = TextUtils.merge3(ours: tags, theirs: other.tags, base: baseTags) { t in
                    TextUtils.fold(t)
                }
            }

            let headAttValues = head.unknown.filter { $0.tag == Format.T_ATTACHMENT }.map { $0.value }
            let mergedAttValues = atts.map { $0.value }
            if headAttValues == mergedAttValues && tags == head.tags {
                continue
            }
            var p = head
            let nonAtt = head.unknown.filter { $0.tag != Format.T_ATTACHMENT }
            p.unknown = nonAtt + atts
            p.tags = tags
            out[id] = p
        }
        return out
    }

    func commit(heap: HeapFile, cipher: BlockCipher, op: Op) throws {
        try commitBatch(heap: heap, cipher: cipher, ops: [op])
    }

    func commitBatch(heap: HeapFile, cipher: BlockCipher, ops: [Op]) throws {
        try commitWithBlobs(heap: heap, cipher: cipher, ops: ops, blobs: [])
    }

    func commitWithBlobs(
        heap: HeapFile,
        cipher: BlockCipher,
        ops opsBatch: [Op],
        blobs: [(Nonce, [UInt8])]
    ) throws {
        let keys = try requireKeys()
        for op in opsBatch {
            guard case .put(let p) = op else { continue }
            var sizes: [Int] = [p.title.utf8.count, p.body.utf8.count, p.supersedes.count * 16]
            sizes.append(contentsOf: p.tags.map { $0.utf8.count })
            sizes.append(contentsOf: p.unknown.map { $0.value.count })
            if let big = sizes.max(), big > Tlv.MAX_LEN {
                throw CoreError.tooLarge(UInt64(big))
            }
        }

        let encoded = opsBatch.map { $0.encode() }
        if let tooBig = encoded.first(where: { Frame.partCount($0.count) > Format.MAX_OP_PARTS }) {
            throw CoreError.tooLarge(UInt64(tooBig.count))
        }

        var data: [[UInt8]] = []
        var spans: [Range<Int>] = []
        for (op, enc) in zip(opsBatch, encoded) {
            let start = data.count
            for frame in Frame.split(kind: .op, objectId: op.opId, data: enc) {
                let nonce = Locator.nonce(key: keys.metaLoc)
                data.append(cipher.seal(key: keys.enc, nonce: nonce, plaintext: frame.encode()))
            }
            spans.append(start..<data.count)
        }

        let blobStart = data.count
        let blobNonces = blobs.map { $0.0 }
        for (_, b) in blobs {
            data.append(b)
        }
        let written = data.count
        var batch = data
        batch.append(contentsOf: (0..<ChaffPolicy.onCommit(written: written)).map { _ in cipher.chaff() })

        let positions = try Container.appendShuffled(heap: heap, blocks: batch)
        for (op, span) in zip(opsBatch, spans) {
            opBlocks[op.opId] = Array(positions[span])
            born[op.opId] = heap.copies()
            ops[op.opId] = op
        }
        for (k, nonce) in blobNonces.enumerated() {
            let at = positions[blobStart + k]
            blobBlocks[nonce] = at
            bornBlocks[at] = heap.copies()
        }
        try recompute(heap: heap, cipher: cipher)
    }

    @discardableResult
    func appendWithRevoke(
        heap: HeapFile,
        cipher: BlockCipher,
        keywrapId: Id,
        extra: [[UInt8]]
    ) throws -> [UInt32] {
        let op = RevokeOp(
            opId: RandomBytes.id(),
            hlc: nextHlc(),
            sessionId: sessionId,
            keywrapId: keywrapId
        )
        let keys = try requireKeys()
        let n = extra.count
        var batch = extra
        for frame in Frame.split(kind: .op, objectId: op.opId, data: op.encode()) {
            let nonce = Locator.nonce(key: keys.metaLoc)
            batch.append(cipher.seal(key: keys.enc, nonce: nonce, plaintext: frame.encode()))
        }
        let written = batch.count
        batch.append(contentsOf: (0..<ChaffPolicy.onCommit(written: written)).map { _ in cipher.chaff() })
        let positions = try Container.appendShuffled(heap: heap, blocks: batch)
        revoked.insert(keywrapId)
        return Array(positions[0..<n])
    }

    func partNonces(seed: Id, parts: UInt32) throws -> [Nonce] {
        if let cached = nonceCache[seed], cached.count == Int(parts) {
            return cached
        }
        let keys = try requireKeys()
        let nonces = (0..<parts).map { i in
            AttachmentRef.partNonce(blobNonce: keys.blobNonce, blobLoc: keys.blobLoc, seed: seed, index: i)
        }
        nonceCache[seed] = nonces
        return nonces
    }

    func referencedBlobNonces() throws -> Set<Nonce> {
        try blobNoncesOf(liveOnly: false)
    }

    func blobNoncesOf(liveOnly: Bool) throws -> Set<Nonce> {
        let dead = state.dead
        var pairs: [(Id, UInt32)] = []
        for (opId, o) in ops {
            if liveOnly && dead.contains(opId) { continue }
            if case .put(let p) = o {
                for ref in AttachmentRef.refs(from: p.unknown) {
                    for b in ref.blobs() {
                        pairs.append(b)
                    }
                }
            }
        }
        var out: Set<Nonce> = []
        for (seed, parts) in pairs {
            for n in try partNonces(seed: seed, parts: parts) {
                out.insert(n)
            }
        }
        return out
    }

    func sealBlob(cipher: BlockCipher, seed: Id, data: [UInt8]) throws -> [(Nonce, [UInt8])] {
        if Frame.partCount(data.count) > Format.MAX_BLOB_PARTS {
            throw CoreError.tooLarge(UInt64(data.count))
        }
        let frames = Frame.split(kind: .blob, objectId: seed, data: data)
        let nonces = try partNonces(seed: seed, parts: UInt32(frames.count))
        let keys = try requireKeys()
        var out: [(Nonce, [UInt8])] = []
        out.reserveCapacity(frames.count)
        for (f, n) in zip(frames, nonces) {
            out.append((n, cipher.seal(key: keys.enc, nonce: n, plaintext: f.encode())))
        }
        return out
    }

    func addAttachment(
        heap: HeapFile,
        cipher: BlockCipher,
        entryId: Id,
        data: [UInt8],
        mime: String,
        thumbnail: [UInt8]?,
        durationMs: UInt64,
        width: UInt32,
        height: UInt32,
        name: String
    ) throws -> AttachmentInfo {
        _ = try requireKeys()
        if data.isEmpty || data.count > Format.MAX_ATTACHMENT_BYTES || (thumbnail?.count ?? 0) > Format.MAX_ATTACHMENT_BYTES {
            throw CoreError.invalid("attachment is empty or too large")
        }
        guard let prev = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        try checkWritable(prev)
        let seed = RandomBytes.id()
        var blobs = try sealBlob(cipher: cipher, seed: seed, data: data)
        var thumb: (seed: Id, parts: UInt32)? = nil
        if let t = thumbnail {
            let tseed = RandomBytes.id()
            blobs.append(contentsOf: try sealBlob(cipher: cipher, seed: tseed, data: t))
            thumb = (tseed, AttachmentRef.partsFor(length: t.count))
        }
        let ref = AttachmentRef(
            seed: seed,
            parts: AttachmentRef.partsFor(length: data.count),
            size: UInt64(data.count),
            mime: mime,
            thumb: thumb,
            durationMs: durationMs,
            width: width,
            height: height,
            name: TextUtils.cleanName(name)
        )
        var unknown = prev.unknown
        unknown.append(ref.field())
        let op = revision(entryId: entryId, prev: prev, entryType: prev.entryType, title: prev.title, body: prev.body, unknown: unknown)
        try commitWithBlobs(heap: heap, cipher: cipher, ops: [op], blobs: blobs)
        return AttachmentInfo(ref: ref)
    }

    func reorderAttachments(heap: HeapFile, cipher: BlockCipher, entryId: Id, seeds: [Id]) throws {
        _ = try requireKeys()
        guard let prev = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        try checkWritable(prev)
        let atts = prev.unknown.filter { $0.tag == Format.T_ATTACHMENT }
        let others = prev.unknown.filter { $0.tag != Format.T_ATTACHMENT }
        let before = atts.map { $0.value }
        let sortedAtts = atts.enumerated().sorted { a, b in
            let ra = AttachmentRef.decode(a.element.value).flatMap { r in seeds.firstIndex(of: r.seed) } ?? Int.max
            let rb = AttachmentRef.decode(b.element.value).flatMap { r in seeds.firstIndex(of: r.seed) } ?? Int.max
            if ra != rb { return ra < rb }
            return a.offset < b.offset
        }.map { $0.element }
        if sortedAtts.map({ $0.value }) == before {
            return
        }
        let unknown = others + sortedAtts
        let op = revision(entryId: entryId, prev: prev, entryType: prev.entryType, title: prev.title, body: prev.body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func removeAttachment(heap: HeapFile, cipher: BlockCipher, entryId: Id, seed: Id) throws {
        _ = try requireKeys()
        guard let prev = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        try checkWritable(prev)
        let unknown = prev.unknown.filter { f in
            if f.tag != Format.T_ATTACHMENT { return true }
            return AttachmentRef.decode(f.value)?.seed != seed
        }
        if unknown.count == prev.unknown.count {
            return
        }
        let op = revision(entryId: entryId, prev: prev, entryType: prev.entryType, title: prev.title, body: prev.body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func readBlob(heap: HeapFile, cipher: BlockCipher, seed: Id) throws -> [UInt8] {
        var parts: UInt32? = nil
        outer: for o in ops.values {
            guard case .put(let p) = o else { continue }
            for ref in AttachmentRef.refs(from: p.unknown) {
                for b in ref.blobs() where b.seed == seed {
                    parts = b.parts
                    break outer
                }
            }
        }
        guard let partCount = parts else {
            throw CoreError.invalid("no such attachment")
        }
        let nonces = try partNonces(seed: seed, parts: partCount)
        let keys = try requireKeys()
        var out: [UInt8] = []
        for (i, n) in nonces.enumerated() {
            guard let at = blobBlocks[n] else {
                throw CoreError.io("attachment part missing")
            }
            let block = try heap.readBlock(at)
            guard let pt = cipher.open(key: keys.enc, block: block),
                  let frame = Frame.decode(pt),
                  frame.kind == .blob,
                  frame.objectId == seed,
                  frame.partIndex == UInt32(i),
                  frame.partCount == partCount else {
                throw CoreError.io("attachment part corrupt")
            }
            out.append(contentsOf: frame.data)
        }
        return out
    }

    func recompute(heap: HeapFile, cipher: BlockCipher) throws {
        state = VaultState.compute(ops: ops)
        merged = mergeConcurrent()
        _ = try purgeDead(heap: heap, cipher: cipher, everything: false, burn: [])
    }

    func purgeMode() -> PurgeMode {
        guard let val = setting(Format.T_PURGE_MODE), val == [1] else {
            return .immediate
        }
        return .manual
    }

    func deferred(id: Id, copies: UInt64) -> Bool {
        guard purgeMode() == .manual else { return false }
        guard born[id] != copies else { return false }
        guard let op = ops[id], op.entryId != Format.SETTINGS_ID else { return false }
        return true
    }

    func healErasedAttachments(heap: HeapFile, cipher: BlockCipher) throws -> UInt32 {
        var seeds: Set<String> = []
        var pairs: [(Id, UInt32)] = []
        for o in ops.values {
            guard case .put(let p) = o else { continue }
            for ref in AttachmentRef.refs(from: p.unknown) {
                for b in ref.blobs() {
                    let key = Format.hex(b.seed) + ":" + String(b.parts)
                    if seeds.insert(key).inserted {
                        pairs.append(b)
                    }
                }
            }
        }
        var writes: [(Int, [UInt8])] = []
        for (seed, parts) in pairs {
            let nonces = try partNonces(seed: seed, parts: parts)
            for n in nonces {
                if blobBlocks[n] != nil { continue }
                let r = Array(n[0..<Format.R_LEN])
                if let at = padR.removeValue(forKey: r) {
                    padBlocks.remove(at)
                    writes.append((Int(at), cipher.chaff()))
                }
            }
        }
        if !writes.isEmpty {
            try heap.overwrite(writes)
        }
        return UInt32(writes.count)
    }

    @discardableResult
    func purgeDead(heap: HeapFile, cipher: BlockCipher, everything: Bool, burn: Set<Id>) throws -> UInt32 {
        let copies = heap.copies()
        var burnBlobs: Set<Nonce> = []
        for o in ops.values where burn.contains(o.entryId) {
            if case .put(let p) = o {
                for ref in AttachmentRef.refs(from: p.unknown) {
                    for (seed, parts) in ref.blobs() {
                        for n in try partNonces(seed: seed, parts: parts) {
                            burnBlobs.insert(n)
                        }
                    }
                }
            }
        }

        let deadIds: [Id] = state.dead.filter { id in
            if everything { return true }
            if let o = ops[id], burn.contains(o.entryId) { return true }
            return !deferred(id: id, copies: copies)
        }

        var targets: [UInt32] = []
        for id in deadIds {
            if let blocks = opBlocks.removeValue(forKey: id) {
                targets.append(contentsOf: blocks)
            }
            ops.removeValue(forKey: id)
        }

        let keys = try requireKeys()
        let padLoc = keys.padLoc
        var writes: [(Int, [UInt8])] = []
        if !targets.isEmpty {
            let nonces = try heap.readNonces()
            for b in targets {
                let n = nonces[Int(b)]
                padBlocks.insert(b)
                padR[Array(n[0..<Format.R_LEN])] = b
                writes.append((Int(b), cipher.erased(padLoc: padLoc, nonce: n)))
            }
        }

        let manual = purgeMode() == .manual
        let referenced = try referencedBlobNonces()
        let orphans: [(Nonce, UInt32)] = blobBlocks.filter { n, at in
            if referenced.contains(n) { return false }
            if everything { return true }
            if burnBlobs.contains(n) { return true }
            if !manual { return true }
            return bornBlocks[at] == copies
        }.map { ($0.key, $0.value) }

        for (n, at) in orphans {
            blobBlocks.removeValue(forKey: n)
            padBlocks.insert(at)
            padR[Array(n[0..<Format.R_LEN])] = at
            writes.append((Int(at), cipher.erased(padLoc: padLoc, nonce: n)))
        }

        if !writes.isEmpty {
            try heap.overwrite(writes)
        }
        return UInt32(writes.count)
    }

    func pendingPurgeBlocks() -> UInt32 {
        var opCount: UInt32 = 0
        for id in state.dead {
            if let blocks = opBlocks[id] {
                opCount += UInt32(blocks.count)
            }
        }
        let referenced = Set((try? blobNoncesOf(liveOnly: true)) ?? [])
        let blobCount = UInt32(blobBlocks.keys.filter { !referenced.contains($0) }.count)
        return opCount + blobCount
    }

    @discardableResult
    func purgeNow(heap: HeapFile, cipher: BlockCipher) throws -> UInt32 {
        _ = try requireKeys()
        return try purgeDead(heap: heap, cipher: cipher, everything: true, burn: [])
    }

    func setPurgeMode(heap: HeapFile, cipher: BlockCipher, mode: PurgeMode) throws {
        let val: [UInt8]? = (mode == .manual) ? [1] : nil
        try setSetting(heap: heap, cipher: cipher, tag: Format.T_PURGE_MODE, value: val)
    }

    func save(
        heap: HeapFile,
        cipher: BlockCipher,
        entryId: Id?,
        kind: EntryKind,
        folder: Id?,
        title: String,
        body: String
    ) throws -> Id {
        _ = try requireKeys()
        let id = entryId ?? RandomBytes.id()
        let prev = putHead(id)
        if let p = prev, p.title != title || p.body != body {
            try checkWritable(p)
        }
        let unknown: [TlvField]
        if let p = prev {
            unknown = p.unknown
        } else {
            unknown = withAttr([], tag: Format.T_FOLDER, value: folder)
        }
        let op = revision(entryId: id, prev: prev, entryType: kind.entryType, title: title, body: body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
        return id
    }

    func setDiaryDate(heap: HeapFile, cipher: BlockCipher, entryId: Id, day: UInt32) throws {
        _ = try requireKeys()
        guard let prev = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        if prev.entryType != Format.ENTRY_DIARY || prev.diaryDate == day {
            return
        }
        var op = revision(entryId: entryId, prev: prev, entryType: prev.entryType, title: prev.title, body: prev.body, unknown: prev.unknown)
        if case .put(var q) = op {
            q.diaryDate = day
            op = .put(q)
        }
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func setDone(heap: HeapFile, cipher: BlockCipher, entryId: Id, done: Bool) throws {
        var changes: [(UInt8, [UInt8]?)] = [(Format.T_DONE, done ? [1] : nil)]
        if done {
            changes.append((Format.T_DOING, nil))
        }
        _ = try setAttrsMany(heap: heap, cipher: cipher, ids: [entryId], changes: changes)
    }

    @discardableResult
    func setDoing(heap: HeapFile, cipher: BlockCipher, ids: [Id], doing: Bool) throws -> UInt32 {
        var changes: [(UInt8, [UInt8]?)] = [(Format.T_DOING, doing ? [1] : nil)]
        if doing {
            changes.append((Format.T_DONE, nil))
        }
        return try setAttrsMany(heap: heap, cipher: cipher, ids: ids, changes: changes)
    }

    @discardableResult
    func complete(heap: HeapFile, cipher: BlockCipher, entryId: Id, today: UInt32) throws -> UInt32? {
        guard let p = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        guard let due = dueOf(p), let rule = repeatOf(p) else {
            try setDone(heap: heap, cipher: cipher, entryId: entryId, done: true)
            return nil
        }
        let next = rule.next(due: due, today: today)
        var unknown = p.unknown
        unknown = withAttr(unknown, tag: Format.T_DONE, value: nil)
        unknown = withAttr(unknown, tag: Format.T_DOING, value: nil)
        unknown = withAttr(unknown, tag: Format.T_DUE, value: LE.u32(next))
        let op = revision(entryId: entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
        return next
    }

    func setRepeat(heap: HeapFile, cipher: BlockCipher, entryId: Id, rule: Repeat?, today: UInt32) throws {
        guard let p = putHead(entryId) else {
            throw CoreError.invalid("no such entry")
        }
        var unknown = p.unknown
        if let rule = rule {
            if rule.every < 1 || rule.every > Repeat.maxEvery {
                throw CoreError.invalid("every \(rule.every)")
            }
            let due = dueOf(p) ?? rule.first(today: today)
            unknown = withAttr(unknown, tag: Format.T_DUE, value: LE.u32(due))
            unknown = withAttr(unknown, tag: Format.T_REPEAT, value: rule.anchored(due: due).encode())
        } else {
            unknown = withAttr(unknown, tag: Format.T_REPEAT, value: nil)
        }
        if unknown.map({ [$0.tag] + $0.value }) == p.unknown.map({ [$0.tag] + $0.value }) {
            return
        }
        let op = revision(entryId: entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func revision(
        entryId: Id,
        prev: PutOp?,
        entryType: UInt8,
        title: String,
        body: String,
        unknown: [TlvField]
    ) -> Op {
        let actualType = prev?.entryType ?? entryType
        let finalBody = (actualType == Format.ENTRY_SETTINGS) ? body : carryConcurrent(entryId: entryId, body: body)
        let diaryDate: UInt32?
        if let p = prev {
            diaryDate = p.diaryDate
        } else if actualType == Format.ENTRY_DIARY {
            diaryDate = UInt32(nowMs() / 86_400_000)
        } else {
            diaryDate = nil
        }
        return .put(PutOp(
            opId: RandomBytes.id(),
            hlc: nextHlc(),
            sessionId: sessionId,
            entryId: entryId,
            supersedes: state.supersedesFor(entryId: entryId, ops: ops),
            entryType: actualType,
            createdMs: prev?.createdMs ?? nowMs(),
            diaryDate: diaryDate,
            title: title,
            body: finalBody,
            tags: prev?.tags ?? [],
            unknown: unknown
        ))
    }

    func carryConcurrent(entryId: Id, body: String) -> String {
        guard let heads = state.entries[entryId],
              let headOp = ops[heads.head], case .put(let head) = headOp else {
            return body
        }
        var out = body
        for o in heads.others {
            guard let otherOp = ops[o], case .put(let other) = otherOp else { continue }
            let baseSet = Set(head.supersedes).intersection(Set(other.supersedes))
            let base: PutOp? = baseSet.compactMap { b -> PutOp? in
                guard let bOp = ops[b], case .put(let bp) = bOp else { return nil }
                return bp
            }.max { a, b in
                if a.hlc != b.hlc { return a.hlc < b.hlc }
                return idLess(a.sessionId, b.sessionId)
            }
            let changedTitle = other.title != head.title && !other.title.trimmingCharacters(in: .whitespaces).isEmpty && (base == nil || base!.title != other.title)
            let changedBody = other.body != head.body && (base == nil || base!.body != other.body)
            if !changedTitle && !changedBody { continue }
            if changedBody && !changedTitle && out == head.body && base != nil && base!.body == head.body {
                out = other.body
                continue
            }
            let text = changedTitle ? "\(other.title)\n\n\(other.body)" : other.body
            if text.trimmingCharacters(in: .whitespaces).isEmpty || out.contains(text) || (!changedTitle && out.contains(other.body)) {
                continue
            }
            let trimmedOut = out.replacingOccurrences(of: "[ \t\n]+$", with: "", options: .regularExpression)
            out = trimmedOut.isEmpty ? text : "\(trimmedOut)\n\n\u{2014}\u{2014}\u{2014}\n\n\(text)"
        }
        return out
    }

    func deleteOp(entryId: Id) -> Op {
        .delete(DeleteOp(
            opId: RandomBytes.id(),
            hlc: nextHlc(),
            sessionId: sessionId,
            entryId: entryId,
            supersedes: state.supersedesFor(entryId: entryId, ops: ops)
        ))
    }

    func targets(_ ids: [Id]) -> [PutOp] {
        var seen: Set<Id> = []
        var out: [PutOp] = []
        for id in ids {
            if id == Format.SETTINGS_ID { continue }
            if !seen.insert(id).inserted { continue }
            if let p = putHead(id) {
                out.append(p)
            }
        }
        return out
    }

    @discardableResult
    func setAttrMany(heap: HeapFile, cipher: BlockCipher, ids: [Id], tag: UInt8, value: [UInt8]?) throws -> UInt32 {
        try setAttrsMany(heap: heap, cipher: cipher, ids: ids, changes: [(tag, value)])
    }

    @discardableResult
    func setAttrsMany(heap: HeapFile, cipher: BlockCipher, ids: [Id], changes: [(UInt8, [UInt8]?)]) throws -> UInt32 {
        _ = try requireKeys()
        var opsBatch: [Op] = []
        for p in targets(ids) {
            if changes.allSatisfy({ attr(p, tag: $0.0) == $0.1 }) {
                continue
            }
            var unknown = p.unknown
            for (tag, value) in changes {
                unknown = withAttr(unknown, tag: tag, value: value)
            }
            opsBatch.append(revision(entryId: p.entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: unknown))
        }
        let n = UInt32(opsBatch.count)
        if !opsBatch.isEmpty {
            try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
        }
        return n
    }

    @discardableResult
    func deleteMany(heap: HeapFile, cipher: BlockCipher, ids: [Id]) throws -> UInt32 {
        _ = try requireKeys()
        let opsBatch = targets(ids).map { deleteOp(entryId: $0.entryId) }
        let n = UInt32(opsBatch.count)
        if !opsBatch.isEmpty {
            try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
        }
        return n
    }

    func createFolder(heap: HeapFile, cipher: BlockCipher, name: String, parent: Id?) throws -> Id {
        _ = try requireKeys()
        if let parent = parent {
            _ = try folderHead(parent)
        }
        let id = RandomBytes.id()
        let unknown = withAttr([], tag: Format.T_FOLDER, value: parent)
        let op = revision(entryId: id, prev: nil, entryType: Format.ENTRY_FOLDER, title: name, body: "", unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
        return id
    }

    func folderHead(_ id: Id) throws -> PutOp {
        guard let p = putHead(id), p.entryType == Format.ENTRY_FOLDER else {
            throw CoreError.invalid("no such folder")
        }
        return p
    }

    func moveFolder(heap: HeapFile, cipher: BlockCipher, id: Id, parent: Id?) throws {
        _ = try requireKeys()
        let p = try folderHead(id)
        if let parent = parent {
            _ = try folderHead(parent)
            let parents = folderParents()
            if ancestors(parents, id: parent).contains(where: { $0 == id }) {
                throw CoreError.invalid("a folder cannot go into itself")
            }
        }
        if folderOf(p) == parent {
            return
        }
        var unknown = withAttr(p.unknown, tag: Format.T_FOLDER, value: parent)
        unknown = withAttr(unknown, tag: Format.T_ORDER, value: nil)
        let op = revision(entryId: id, prev: p, entryType: Format.ENTRY_FOLDER, title: p.title, body: p.body, unknown: unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func folderParents() -> [Id: Id?] {
        var folders: [PutOp] = []
        for id in state.entries.keys {
            if let p = putHead(id), p.entryType == Format.ENTRY_FOLDER {
                folders.append(p)
            }
        }
        let ids = Set(folders.map { $0.entryId })
        var parents: [Id: Id?] = [:]
        for p in folders {
            if let f = folderOf(p), ids.contains(f), f != p.entryId {
                parents[p.entryId] = f
            } else {
                parents[p.entryId] = .some(nil)
            }
        }
        var done: Set<Id> = []
        let starts = ids.sorted(by: idLess)
        for start in starts {
            var path: [Id] = []
            var onPath: Set<Id> = []
            var cur: Id? = start
            while let c = cur {
                if done.contains(c) { break }
                if !onPath.insert(c).inserted {
                    let from = path.firstIndex(of: c) ?? 0
                    let cut = path[from...].min(by: idLess) ?? c
                    parents[cut] = .some(nil)
                    break
                }
                path.append(c)
                cur = parents[c] ?? nil
            }
            for p in path {
                done.insert(p)
            }
        }
        return parents
    }

    func ancestors(_ parents: [Id: Id?], id: Id) -> [Id] {
        var out: [Id] = []
        var cur: Id? = id
        let limit = parents.count + 1
        while let c = cur, out.count < limit {
            out.append(c)
            cur = parents[c] ?? nil
        }
        return out
    }

    func renameFolder(heap: HeapFile, cipher: BlockCipher, id: Id, name: String) throws {
        _ = try requireKeys()
        let p = try folderHead(id)
        let op = revision(entryId: id, prev: p, entryType: Format.ENTRY_FOLDER, title: name, body: p.body, unknown: p.unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func setFolderBody(heap: HeapFile, cipher: BlockCipher, id: Id, body: String) throws {
        _ = try requireKeys()
        let p = try folderHead(id)
        if p.body == body { return }
        let op = revision(entryId: id, prev: p, entryType: Format.ENTRY_FOLDER, title: p.title, body: body, unknown: p.unknown)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func deleteFolder(heap: HeapFile, cipher: BlockCipher, id: Id) throws {
        _ = try requireKeys()
        guard let head = putHead(id), head.entryType == Format.ENTRY_FOLDER else {
            return
        }
        let up: Id? = folderParents()[id] ?? nil
        var members: [PutOp] = heads().filter { folderOf($0) == id }
        let existingNames = Set(members.map { $0.entryId })
        for child in folderChildren(id) where !existingNames.contains(child.entryId) {
            members.append(child)
        }
        var opsBatch: [Op] = []
        for p in members {
            let unknown = withAttr(p.unknown, tag: Format.T_FOLDER, value: up)
            opsBatch.append(revision(entryId: p.entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: unknown))
        }
        opsBatch.append(deleteOp(entryId: id))
        try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
    }

    @discardableResult
    func purgeExpiredTrash(heap: HeapFile, cipher: BlockCipher, nowMs: UInt64) throws -> UInt32 {
        let expired: [Id] = heads().filter { p in
            guard let t = trashedMsOf(p) else { return false }
            return nowMs > t && (nowMs - t) > Format.TRASH_RETENTION_MS
        }.map { $0.entryId }
        return try deleteMany(heap: heap, cipher: cipher, ids: expired)
    }

    func trashedIds() -> [Id] {
        heads().filter { trashedMsOf($0) != nil }.map { $0.entryId }
    }

    func delete(heap: HeapFile, cipher: BlockCipher, entryId: Id) throws {
        _ = try requireKeys()
        if state.entries[entryId] == nil { return }
        let op = deleteOp(entryId: entryId)
        try commit(heap: heap, cipher: cipher, op: op)
    }

    @discardableResult
    func burn(heap: HeapFile, cipher: BlockCipher, ids: [Id]) throws -> UInt32 {
        _ = try requireKeys()
        let targetIds = targets(ids).map { $0.entryId }
        if targetIds.isEmpty { return 0 }
        let opsBatch = targetIds.map { deleteOp(entryId: $0) }
        let n = UInt32(opsBatch.count)
        try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
        _ = try purgeDead(heap: heap, cipher: cipher, everything: false, burn: Set(targetIds))
        return n
    }

    @discardableResult
    func burnDue(heap: HeapFile, cipher: BlockCipher, nowMs: UInt64) throws -> UInt32 {
        let due: [Id] = heads().filter { p in
            guard let at = burnAt(p) else { return false }
            return at <= nowMs
        }.map { $0.entryId }
        return try burn(heap: heap, cipher: cipher, ids: due)
    }

    func history(_ id: Id) -> [Revision] {
        guard let head = putHead(id) else { return [] }
        var list: [PutOp] = []
        for o in ops.values {
            if case .put(let p) = o, p.entryId == id, p.opId != head.opId {
                list.append(p)
            }
        }
        list.sort { a, b in
            if a.hlc != b.hlc { return a.hlc > b.hlc }
            return idLess(b.sessionId, a.sessionId)
        }
        var seen: [(String, String)] = [(head.title, head.body)]
        var out: [Revision] = []
        for p in list {
            if seen.contains(where: { $0.0 == p.title && $0.1 == p.body }) { continue }
            seen.append((p.title, p.body))
            out.append(Revision(
                revisionId: Format.hex(p.opId),
                updatedMs: Int64(p.hlc >> 16),
                title: p.title,
                body: p.body
            ))
        }
        return out
    }

    func restoreRevision(heap: HeapFile, cipher: BlockCipher, id: Id, rev: Id) throws {
        guard let op = ops[rev], op.entryId == id, case .put(let old) = op else {
            throw CoreError.invalid("no such version")
        }
        guard let head = putHead(id) else {
            throw CoreError.invalid("no such entry")
        }
        try checkWritable(head)
        if let h = state.entries[id] {
            for v in [h.head] + h.others {
                born.removeValue(forKey: v)
            }
        }
        let newOp = revision(entryId: id, prev: head, entryType: head.entryType, title: old.title, body: old.body, unknown: head.unknown)
        try commit(heap: heap, cipher: cipher, op: newOp)
    }

    func reload(heap: HeapFile, cipher: BlockCipher) throws -> UInt32 {
        guard let vKey = v else { throw CoreError.locked }
        let nonces = try heap.readNonces()
        let fresh = try VaultInner.load(
            heap: heap,
            cipher: cipher,
            vaultId: vaultId,
            keywrapIndex: keywrapIndex,
            v: vKey.copy(),
            nonces: nonces
        )
        fresh.sessionId = sessionId
        fresh.lastHlc = max(fresh.lastHlc, lastHlc)
        fresh.born = born
        fresh.bornBlocks = bornBlocks

        let healedCount = fresh.healed
        keys = fresh.keys
        v = fresh.v
        vaultId = fresh.vaultId
        keywrapIndex = fresh.keywrapIndex
        ops = fresh.ops
        opBlocks = fresh.opBlocks
        padBlocks = fresh.padBlocks
        state = fresh.state
        lastHlc = fresh.lastHlc
        born = fresh.born
        blobBlocks = fresh.blobBlocks
        bornBlocks = fresh.bornBlocks
        padR = fresh.padR
        healed = fresh.healed
        nonceCache = fresh.nonceCache
        merged = fresh.merged
        revoked = fresh.revoked
        return healedCount
    }

    func setting(_ tag: UInt8) -> [UInt8]? {
        putHead(Format.SETTINGS_ID)?.unknown.first(where: { $0.tag == tag })?.value
    }

    func wipeTarget() -> [Key]? {
        guard let raw = setting(Format.T_WIPE_TARGET), raw.count == 4 * Format.KEY_LEN else {
            return nil
        }
        var out: [Key] = []
        for i in 0..<4 {
            out.append(Key(Array(raw[(i * Format.KEY_LEN)..<((i + 1) * Format.KEY_LEN)])))
        }
        return out
    }

    func setWipeTarget(heap: HeapFile, cipher: BlockCipher, target: [Key]?) throws {
        var value: [UInt8]? = nil
        if let keys = target {
            var bytes: [UInt8] = []
            for k in keys {
                bytes.append(contentsOf: k.bytes)
            }
            value = bytes
        }
        try setSetting(heap: heap, cipher: cipher, tag: Format.T_WIPE_TARGET, value: value)
    }

    func setSetting(heap: HeapFile, cipher: BlockCipher, tag: UInt8, value: [UInt8]?) throws {
        _ = try requireKeys()
        let prev = putHead(Format.SETTINGS_ID)
        let hadTag = prev?.unknown.contains(where: { $0.tag == tag }) ?? false
        if !hadTag && value == nil {
            return
        }
        var unknown = prev?.unknown.filter { $0.tag != tag } ?? []
        if let v = value {
            unknown.append(TlvField(tag: tag, value: v))
        }
        let op = Op.put(PutOp(
            opId: RandomBytes.id(),
            hlc: nextHlc(),
            sessionId: sessionId,
            entryId: Format.SETTINGS_ID,
            supersedes: state.supersedesFor(entryId: Format.SETTINGS_ID, ops: ops),
            entryType: Format.ENTRY_SETTINGS,
            createdMs: prev?.createdMs ?? nowMs(),
            diaryDate: nil,
            title: "",
            body: "",
            tags: [],
            unknown: unknown
        ))
        try commit(heap: heap, cipher: cipher, op: op)
    }

    func close(heap: HeapFile, cipher: BlockCipher) throws {
        if keys == nil { return }
        let n = ChaffPolicy.onSessionEnd()
        var savedError: Error? = nil
        if n > 0 {
            do {
                let blocks = (0..<n).map { _ in cipher.chaff() }
                _ = try Container.appendShuffled(heap: heap, blocks: blocks)
            } catch {
                savedError = error
            }
        }
        wipe()
        if let e = savedError { throw e }
    }

    func wipe() {
        keys = nil
        v = nil
        ops.removeAll()
        opBlocks.removeAll()
        state = VaultState()
        merged.removeAll()
    }

    func remap(_ mapping: [UInt32?]) {
        for (k, blocks) in opBlocks {
            opBlocks[k] = blocks.compactMap { b in Int(b) < mapping.count ? mapping[Int(b)] : nil }
        }
        if Int(keywrapIndex) < mapping.count, let newK = mapping[Int(keywrapIndex)] {
            keywrapIndex = newK
        }
        padBlocks = Set(padBlocks.compactMap { b in Int(b) < mapping.count ? mapping[Int(b)] : nil })
        var newPadR: [Id: UInt32] = [:]
        for (r, b) in padR {
            if Int(b) < mapping.count, let m = mapping[Int(b)] {
                newPadR[r] = m
            }
        }
        padR = newPadR
        var newBlobBlocks: [Nonce: UInt32] = [:]
        for (n, b) in blobBlocks {
            if Int(b) < mapping.count, let m = mapping[Int(b)] {
                newBlobBlocks[n] = m
            }
        }
        blobBlocks = newBlobBlocks
        var newBornBlocks: [UInt32: UInt64] = [:]
        for (b, epoch) in bornBlocks {
            if Int(b) < mapping.count, let m = mapping[Int(b)] {
                newBornBlocks[m] = epoch
            }
        }
        bornBlocks = newBornBlocks
    }

    @discardableResult
    func importFrom(
        heap: HeapFile,
        cipher: BlockCipher,
        src: VaultInner,
        srcHeap: HeapFile,
        srcCipher: BlockCipher
    ) throws -> UInt32 {
        _ = try requireKeys()
        _ = try src.requireKeys()
        var headsCopy: [PutOp] = []
        for id in src.state.entries.keys {
            if let p = src.putHead(id), p.entryType != Format.ENTRY_SETTINGS {
                headsCopy.append(p)
            }
        }
        headsCopy.sort { a, b in
            let aFolder = a.entryType == Format.ENTRY_FOLDER ? 0 : 1
            let bFolder = b.entryType == Format.ENTRY_FOLDER ? 0 : 1
            if aFolder != bFolder { return aFolder < bFolder }
            return a.hlc < b.hlc
        }

        var local: [Id: UInt64] = [:]
        for o in ops.values {
            let cur = local[o.entryId] ?? 0
            if o.hlc > cur { local[o.entryId] = o.hlc }
        }

        var taken: UInt32 = 0
        for p in headsCopy {
            if let h = local[p.entryId], h >= p.hlc { continue }
            var blobs: [(Nonce, [UInt8])] = []
            var body = p.body
            var unknown: [TlvField] = []
            unknown.reserveCapacity(p.unknown.count)
            for f in p.unknown {
                if f.tag != Format.T_ATTACHMENT {
                    unknown.append(f)
                    continue
                }
                guard var r = AttachmentRef.decode(f.value) else { continue }
                let oldSeed = r.seed
                let copied = try copyBlob(cipher: cipher, src: src, srcHeap: srcHeap, srcCipher: srcCipher, seed: oldSeed, out: &blobs)
                r.seed = copied.seed
                r.parts = copied.parts
                if let t = r.thumb {
                    r.thumb = try copyBlob(cipher: cipher, src: src, srcHeap: srcHeap, srcCipher: srcCipher, seed: t.seed, out: &blobs)
                }
                body = body.replacingOccurrences(
                    of: "att:\(Format.hex(oldSeed))",
                    with: "att:\(Format.hex(r.seed))"
                )
                unknown.append(r.field())
            }
            let prev = putHead(p.entryId)
            var op = revision(entryId: p.entryId, prev: prev, entryType: p.entryType, title: p.title, body: body, unknown: unknown)
            if case .put(var q) = op {
                q.hlc = p.hlc
                q.entryType = p.entryType
                q.createdMs = p.createdMs
                q.diaryDate = p.diaryDate
                q.tags = p.tags
                op = .put(q)
            }
            try commitWithBlobs(heap: heap, cipher: cipher, ops: [op], blobs: blobs)
            taken += 1
        }
        return taken
    }

    func copyBlob(
        cipher: BlockCipher,
        src: VaultInner,
        srcHeap: HeapFile,
        srcCipher: BlockCipher,
        seed: Id,
        out: inout [(Nonce, [UInt8])]
    ) throws -> (seed: Id, parts: UInt32) {
        let data = try src.readBlob(heap: srcHeap, cipher: srcCipher, seed: seed)
        let parts = Frame.partCount(data.count)
        let keys = try requireKeys()
        let ctx = Array("plmp1-import-content".utf8)
        var round: UInt32 = 0
        var newSeed: Id = []
        var nonces: [Nonce] = []
        while true {
            var partsOf: [[UInt8]] = [ctx, data]
            if round > 0 {
                partsOf.append(LE.u32(round))
            }
            let s = Crypto.keyedHash16(key: keys.blobNonce, parts: partsOf)
            let n = try partNonces(seed: s, parts: parts)
            if !n.contains(where: { padR[Array($0[0..<Format.R_LEN])] != nil }) {
                newSeed = s
                nonces = n
                break
            }
            round += 1
        }
        let allPresent = nonces.allSatisfy { n in blobBlocks[n] != nil || out.contains(where: { $0.0 == n }) }
        if !allPresent {
            out.append(contentsOf: try sealBlob(cipher: cipher, seed: newSeed, data: data))
        }
        return (newSeed, parts)
    }

    func heads() -> [PutOp] {
        var list: [PutOp] = []
        for id in state.entries.keys {
            if let p = putHead(id), p.entryType != Format.ENTRY_SETTINGS, p.entryType != Format.ENTRY_FOLDER {
                list.append(p)
            }
        }
        list.sort { a, b in
            let da = Int32(a.diaryDate ?? 0)
            let db = Int32(b.diaryDate ?? 0)
            if da != db { return da > db }
            return a.createdMs > b.createdMs
        }
        return list
    }

    func summary(_ p: PutOp) -> EntrySummary {
        let (doneChecks, totalChecks) = TextUtils.checks(p.body)
        return EntrySummary(
            entryId: Format.hex(p.entryId),
            kind: EntryKind.fromType(p.entryType),
            title: p.title,
            preview: TextUtils.preview(p.body),
            diaryDate: p.diaryDate.map { Int32($0) },
            createdMs: Int64(p.createdMs),
            updatedMs: Int64(p.hlc >> 16),
            done: isDone(p),
            hasConflict: conflict(p) != nil,
            folderId: folderOf(p).map { Format.hex($0) },
            color: Int32(colorOf(p)),
            pinned: attr(p, tag: Format.T_PINNED) == [1],
            trashedMs: trashedMsOf(p).map { Int64($0) },
            attachments: p.unknown.compactMap { f -> AttachmentInfo? in
                guard f.tag == Format.T_ATTACHMENT, let r = AttachmentRef.decode(f.value) else { return nil }
                return AttachmentInfo(ref: r)
            },
            tags: p.tags,
            dueDate: dueOf(p).map { Int32($0) },
            repeatRule: repeatOf(p),
            snippet: nil,
            readOnly: flag(p, Format.T_READ_ONLY),
            burnAtMs: burnAt(p).map { Int64($0) },
            burnOnRead: flag(p, Format.T_BURN_ON_READ),
            doing: flag(p, Format.T_DOING),
            checksDone: doneChecks,
            checksTotal: totalChecks
        )
    }

    func noteLinks() -> [NoteLink] {
        var live = heads().filter { trashedMsOf($0) == nil }
        for id in state.entries.keys {
            if let p = putHead(id), p.entryType == Format.ENTRY_FOLDER {
                live.append(p)
            }
        }
        let ids = Set(live.map { $0.entryId })
        var out: [NoteLink] = []
        for p in live {
            for to in TextUtils.noteTargets(p.body) {
                if to != p.entryId && ids.contains(to) {
                    out.append(NoteLink(fromId: Format.hex(p.entryId), toId: Format.hex(to)))
                }
            }
        }
        return out
    }

    func allTags() -> [TagCount] {
        var counts: [String: (String, UInt32)] = [:]
        for p in heads() where trashedMsOf(p) == nil {
            for t in p.tags {
                let f = TextUtils.fold(t)
                if var existing = counts[f] {
                    existing.1 += 1
                    counts[f] = existing
                } else {
                    counts[f] = (t, 1)
                }
            }
        }
        return counts.values.map { TagCount(name: $0.0, count: $0.1) }.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.name.lowercased() < b.name.lowercased()
        }
    }

    func retag(heap: HeapFile, cipher: BlockCipher, ids: [Id], change: ([String]) -> [String]) throws -> UInt32 {
        try retagWith(heap: heap, cipher: cipher, ids: ids, respell: true, change: change)
    }

    func retagWith(
        heap: HeapFile,
        cipher: BlockCipher,
        ids: [Id],
        respell: Bool,
        change: ([String]) -> [String]
    ) throws -> UInt32 {
        _ = try requireKeys()
        var spelling: [String: String] = [:]
        if respell {
            for p in heads() {
                for t in p.tags {
                    let f = TextUtils.fold(t)
                    if spelling[f] == nil { spelling[f] = t }
                }
            }
        }
        var opsBatch: [Op] = []
        for p in targets(ids) {
            let changed = change(p.tags)
            let normalizedChanged: [String] = changed.map { t in
                guard let n = TextUtils.normalizeTag(t) else { return "" }
                return spelling[TextUtils.fold(n)] ?? n
            }
            let tags = TextUtils.normalizeTags(normalizedChanged)
            if tags == p.tags { continue }
            var op = revision(entryId: p.entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: p.unknown)
            if case .put(var put) = op {
                put.tags = tags
                op = .put(put)
            }
            opsBatch.append(op)
        }
        let n = UInt32(opsBatch.count)
        if !opsBatch.isEmpty {
            try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
        }
        return n
    }

    func tagged(_ tag: String) -> [Id] {
        let f = TextUtils.fold(tag)
        return heads().filter { p in p.tags.contains(where: { TextUtils.fold($0) == f }) }.map { $0.entryId }
    }

    func renameTag(heap: HeapFile, cipher: BlockCipher, old: String, new: String) throws -> UInt32 {
        guard let normalizedNew = TextUtils.normalizeTag(new) else {
            throw CoreError.invalid("empty tag")
        }
        let oldF = TextUtils.fold(old)
        let ids = tagged(old)
        let respell = TextUtils.fold(normalizedNew) != oldF
        return try retagWith(heap: heap, cipher: cipher, ids: ids, respell: respell) { tags in
            tags.map { TextUtils.fold($0) == oldF ? normalizedNew : $0 }
        }
    }

    func deleteTag(heap: HeapFile, cipher: BlockCipher, tag: String) throws -> UInt32 {
        let f = TextUtils.fold(tag)
        let ids = tagged(tag)
        return try retag(heap: heap, cipher: cipher, ids: ids) { tags in
            tags.filter { TextUtils.fold($0) != f }
        }
    }

    func reorderFolders(heap: HeapFile, cipher: BlockCipher, ids: [Id]) throws {
        _ = try requireKeys()
        var opsBatch: [Op] = []
        for (i, id) in ids.enumerated() {
            guard let p = putHead(id), p.entryType == Format.ENTRY_FOLDER else { continue }
            let val = LE.u32(UInt32(i))
            if attr(p, tag: Format.T_ORDER) == val { continue }
            let unknown = withAttr(p.unknown, tag: Format.T_ORDER, value: val)
            opsBatch.append(revision(entryId: p.entryId, prev: p, entryType: p.entryType, title: p.title, body: p.body, unknown: unknown))
        }
        if !opsBatch.isEmpty {
            try commitBatch(heap: heap, cipher: cipher, ops: opsBatch)
        }
    }

    func folderChildren(_ id: Id) -> [PutOp] {
        var out: [PutOp] = []
        for e in state.entries.keys {
            if let p = putHead(e), p.entryType == Format.ENTRY_FOLDER, folderOf(p) == id {
                out.append(p)
            }
        }
        return out
    }

    func folders() -> [Folder] {
        let parents = folderParents()
        var notes: [Id: UInt32] = [:]
        for p in heads() {
            guard let f = folderOf(p), parents[f] != nil else { continue }
            if trashedMsOf(p) == nil {
                notes[f, default: 0] += 1
            }
        }
        var children: [Id?: [(order: UInt32, name: String, id: Id)]] = [:]
        for (id, parent) in parents {
            guard let f = putHead(id) else { continue }
            let order: UInt32
            if let raw = attr(f, tag: Format.T_ORDER), raw.count == 4 {
                order = LE.readU32(raw, 0)
            } else {
                order = UInt32.max
            }
            children[parent, default: []].append((order, f.title, id))
        }
        for (k, list) in children {
            children[k] = list.sorted { a, b in
                if a.order != b.order { return a.order < b.order }
                let an = a.name.lowercased()
                let bn = b.name.lowercased()
                if an != bn { return an < bn }
                return idLess(a.id, b.id)
            }
        }
        var out: [Folder] = []
        out.reserveCapacity(parents.count)
        var stack: [(Id, UInt32)] = (children[nil] ?? []).reversed().map { ($0.id, 0) }
        while let (id, depth) = stack.popLast() {
            let parent: Id? = parents[id] ?? nil
            let p = putHead(id)
            out.append(Folder(
                folderId: Format.hex(id),
                name: p?.title ?? "",
                parentId: parent.map { Format.hex($0) },
                depth: depth,
                noteCount: notes[id] ?? 0,
                body: p?.body ?? ""
            ))
            if let sub = children[id] {
                stack.append(contentsOf: sub.reversed().map { ($0.id, depth + 1) })
            }
        }
        return out
    }

    func summaries() -> [EntrySummary] {
        heads().map { summary($0) }
    }

    func search(_ query: String) -> [EntrySummary] {
        let foldedWords = TextUtils.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if foldedWords.isEmpty {
            return summaries()
        }
        let tagWords = foldedWords.filter { $0.hasPrefix("#") && $0.count > 1 }.map { String($0.dropFirst()) }
        let textWords = foldedWords.filter { !($0.hasPrefix("#") && $0.count > 1) }

        return heads().compactMap { p -> EntrySummary? in
            let foldedTags = p.tags.map { TextUtils.fold($0) }
            if !tagWords.allSatisfy({ tw in foldedTags.contains(tw) }) {
                return nil
            }
            let text = TextUtils.fold(p.title + "\n" + p.body)
            if !textWords.allSatisfy({ text.contains($0) }) {
                return nil
            }
            var s = summary(p)
            if !textWords.isEmpty {
                s.snippet = SnippetBuilder.build(title: p.title, body: p.body, words: textWords)
            }
            return s
        }
    }

    func conflict(_ head: PutOp) -> PutOp? {
        guard let others = state.entries[head.entryId]?.others else { return nil }
        for o in others {
            if let op = ops[o], case .put(let other) = op, other.title != head.title || other.body != head.body {
                return other
            }
        }
        return nil
    }

    func detail(_ id: Id) -> EntryDetail? {
        guard let p = putHead(id) else { return nil }
        if p.entryType == Format.ENTRY_SETTINGS || p.entryType == Format.ENTRY_FOLDER {
            return nil
        }
        let conflictBody = conflict(p)?.body
        return EntryDetail(
            entryId: Format.hex(id),
            kind: EntryKind.fromType(p.entryType),
            title: p.title,
            body: p.body,
            diaryDate: p.diaryDate.map { Int32($0) },
            createdMs: Int64(p.createdMs),
            updatedMs: Int64(p.hlc >> 16),
            done: isDone(p),
            folderId: folderOf(p).map { Format.hex($0) },
            color: Int32(colorOf(p)),
            pinned: attr(p, tag: Format.T_PINNED) == [1],
            trashedMs: trashedMsOf(p).map { Int64($0) },
            attachments: p.unknown.compactMap { f -> AttachmentInfo? in
                guard f.tag == Format.T_ATTACHMENT, let r = AttachmentRef.decode(f.value) else { return nil }
                return AttachmentInfo(ref: r)
            },
            tags: p.tags,
            dueDate: dueOf(p).map { Int32($0) },
            repeatRule: repeatOf(p),
            conflictBody: conflictBody,
            readOnly: flag(p, Format.T_READ_ONLY),
            burnAtMs: burnAt(p).map { Int64($0) },
            burnOnRead: flag(p, Format.T_BURN_ON_READ),
            doing: flag(p, Format.T_DOING)
        )
    }
}

/// Public helper accessors on PutOp TLV attributes.
func attr(_ p: PutOp, tag: UInt8) -> [UInt8]? {
    p.unknown.first(where: { $0.tag == tag })?.value
}

func withAttr(_ fields: [TlvField], tag: UInt8, value: [UInt8]?) -> [TlvField] {
    var out = fields.filter { $0.tag != tag }
    if let v = value {
        out.append(TlvField(tag: tag, value: v))
    }
    return out
}

func isDone(_ p: PutOp) -> Bool {
    attr(p, tag: Format.T_DONE) == [1]
}

func folderOf(_ p: PutOp) -> Id? {
    guard let b = attr(p, tag: Format.T_FOLDER), b.count == 16 else { return nil }
    return b
}

func trashedMsOf(_ p: PutOp) -> UInt64? {
    guard let b = attr(p, tag: Format.T_TRASHED), b.count == 8 else { return nil }
    return LE.readU64(b, 0)
}

func dueOf(_ p: PutOp) -> UInt32? {
    guard let b = attr(p, tag: Format.T_DUE), b.count == 4 else { return nil }
    return LE.readU32(b, 0)
}

func repeatOf(_ p: PutOp) -> Repeat? {
    guard dueOf(p) != nil, let raw = attr(p, tag: Format.T_REPEAT) else { return nil }
    return Repeat.decode(raw)
}

func flag(_ p: PutOp, _ tag: UInt8) -> Bool {
    attr(p, tag: tag) == [1]
}

func checkWritable(_ p: PutOp) throws {
    if flag(p, Format.T_READ_ONLY) {
        throw CoreError.readOnly
    }
}

func burnAt(_ p: PutOp) -> UInt64? {
    guard let b = attr(p, tag: Format.T_BURN_AT), b.count == 8 else { return nil }
    return LE.readU64(b, 0)
}

func colorOf(_ p: PutOp) -> UInt8 {
    guard let b = attr(p, tag: Format.T_COLOR), b.count == 1, b[0] >= 1, b[0] <= 8 else {
        return 0
    }
    return b[0]
}

func nowMs() -> UInt64 {
    UInt64(max(0, Date().timeIntervalSince1970 * 1000.0))
}

func requireId(_ hex: String) throws -> Id {
    guard let id = Format.parseId(hex) else {
        throw CoreError.invalid("bad entry id \"\(hex)\"")
    }
    return id
}

func requireDay(_ d: Int32) throws -> UInt32 {
    guard d >= 0 else { throw CoreError.invalid("day \(d)") }
    return UInt32(d)
}

/// Public Session facade wrapping mutable VaultInner behind a lock.
public final class Session {
    let shared: ContainerShared
    let inner: VaultInner
    private let innerLock = NSRecursiveLock()

    init(shared: ContainerShared, inner: VaultInner) {
        self.shared = shared
        self.inner = inner
    }

    private func withLockedInner<T>(_ body: (VaultInner) throws -> T) throws -> T {
        innerLock.lock()
        defer { innerLock.unlock() }
        return try body(inner)
    }

    private func withHeapAndInner<T>(_ body: (HeapFile, BlockCipher, VaultInner) throws -> T) throws -> T {
        try shared.withHeap { heap in
            try withLockedInner { inner in
                try body(heap, shared.cipher, inner)
            }
        }
    }

    private func setAttr(entryIds: [String], tag: UInt8, value: [UInt8]?) throws -> UInt32 {
        let ids = try entryIds.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            try inner.setAttrMany(heap: heap, cipher: cipher, ids: ids, tag: tag, value: value)
        }
    }

    // MARK: - Queries

    public func entries() throws -> [EntrySummary] {
        try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.summaries()
        }
    }

    public func entry(_ entryId: String) throws -> EntryDetail? {
        let id = try requireId(entryId)
        return try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.detail(id)
        }
    }

    public func search(_ query: String) throws -> [EntrySummary] {
        try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.search(query)
        }
    }

    // MARK: - Writing entries

    @discardableResult
    public func save(
        entryId: String?,
        kind: EntryKind,
        folderId: String?,
        title: String,
        body: String
    ) throws -> String {
        let id = try entryId.map { try requireId($0) }
        let folder = try folderId.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            let saved = try inner.save(heap: heap, cipher: cipher, entryId: id, kind: kind, folder: folder, title: title, body: body)
            return Format.hex(saved)
        }
    }

    public func setTags(entryId: String, tags: [String]) throws {
        let id = try requireId(entryId)
        try withHeapAndInner { heap, cipher, inner in
            _ = try inner.retag(heap: heap, cipher: cipher, ids: [id]) { _ in tags }
        }
    }

    @discardableResult
    public func addTag(entryIds: [String], tag: String) throws -> UInt32 {
        let ids = try entryIds.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            try inner.retag(heap: heap, cipher: cipher, ids: ids) { old in
                var t = old
                t.append(tag)
                return t
            }
        }
    }

    public func noteLinks() throws -> [NoteLink] {
        try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.noteLinks()
        }
    }

    public func tags() throws -> [TagCount] {
        try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.allTags()
        }
    }

    @discardableResult
    public func renameTag(old: String, new: String) throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            try inner.renameTag(heap: heap, cipher: cipher, old: old, new: new)
        }
    }

    @discardableResult
    public func deleteTag(tag: String) throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            try inner.deleteTag(heap: heap, cipher: cipher, tag: tag)
        }
    }

    public func reorderFolders(folderIds: [String]) throws {
        let ids = try folderIds.map { try requireId($0) }
        try withHeapAndInner { heap, cipher, inner in
            try inner.reorderFolders(heap: heap, cipher: cipher, ids: ids)
        }
    }

    public func folders() throws -> [Folder] {
        try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.folders()
        }
    }

    public func createFolder(name: String, parentId: String?) throws -> String {
        let parent = try parentId.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            Format.hex(try inner.createFolder(heap: heap, cipher: cipher, name: name, parent: parent))
        }
    }

    public func setFolderBody(folderId: String, body: String) throws {
        let id = try requireId(folderId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.setFolderBody(heap: heap, cipher: cipher, id: id, body: body)
        }
    }

    public func moveFolder(folderId: String, parentId: String?) throws {
        let id = try requireId(folderId)
        let parent = try parentId.map { try requireId($0) }
        try withHeapAndInner { heap, cipher, inner in
            try inner.moveFolder(heap: heap, cipher: cipher, id: id, parent: parent)
        }
    }

    public func renameFolder(folderId: String, name: String) throws {
        let id = try requireId(folderId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.renameFolder(heap: heap, cipher: cipher, id: id, name: name)
        }
    }

    public func deleteFolder(folderId: String) throws {
        let id = try requireId(folderId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.deleteFolder(heap: heap, cipher: cipher, id: id)
        }
    }

    @discardableResult
    public func moveToFolder(entryIds: [String], folderId: String?) throws -> UInt32 {
        let folder = try folderId.map { try requireId($0) }
        return try setAttr(entryIds: entryIds, tag: Format.T_FOLDER, value: folder)
    }

    @discardableResult
    public func setPinned(entryIds: [String], pinned: Bool) throws -> UInt32 {
        try setAttr(entryIds: entryIds, tag: Format.T_PINNED, value: pinned ? [1] : nil)
    }

    @discardableResult
    public func setColor(entryIds: [String], color: Int32) throws -> UInt32 {
        let val: [UInt8]?
        if color == 0 {
            val = nil
        } else if color >= 1 && color <= 8 {
            val = [UInt8(color)]
        } else {
            throw CoreError.invalid("colour \(color)")
        }
        return try setAttr(entryIds: entryIds, tag: Format.T_COLOR, value: val)
    }

    @discardableResult
    public func trash(entryIds: [String]) throws -> UInt32 {
        try setAttr(entryIds: entryIds, tag: Format.T_TRASHED, value: LE.u64(nowMs()))
    }

    @discardableResult
    public func restore(entryIds: [String]) throws -> UInt32 {
        try setAttr(entryIds: entryIds, tag: Format.T_TRASHED, value: nil)
    }

    @discardableResult
    public func emptyTrash() throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            let ids = inner.trashedIds()
            return try inner.deleteMany(heap: heap, cipher: cipher, ids: ids)
        }
    }

    // MARK: - Attachments

    public func addAttachment(
        entryId: String,
        data: [UInt8],
        mime: String,
        thumbnail: [UInt8]?,
        durationMs: Int64,
        width: Int32,
        height: Int32,
        name: String
    ) throws -> AttachmentInfo {
        let id = try requireId(entryId)
        return try withHeapAndInner { heap, cipher, inner in
            try inner.addAttachment(
                heap: heap,
                cipher: cipher,
                entryId: id,
                data: data,
                mime: mime,
                thumbnail: thumbnail,
                durationMs: UInt64(max(0, durationMs)),
                width: UInt32(max(0, width)),
                height: UInt32(max(0, height)),
                name: name
            )
        }
    }

    public func reorderAttachments(entryId: String, attachmentIds: [String]) throws {
        let id = try requireId(entryId)
        let seeds = try attachmentIds.map { try requireId($0) }
        try withHeapAndInner { heap, cipher, inner in
            try inner.reorderAttachments(heap: heap, cipher: cipher, entryId: id, seeds: seeds)
        }
    }

    public func removeAttachment(entryId: String, attachmentId: String) throws {
        let id = try requireId(entryId)
        let seed = try requireId(attachmentId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.removeAttachment(heap: heap, cipher: cipher, entryId: id, seed: seed)
        }
    }

    public func attachmentData(attachmentId: String) throws -> [UInt8] {
        let seed = try requireId(attachmentId)
        return try withHeapAndInner { heap, cipher, inner in
            try inner.readBlob(heap: heap, cipher: cipher, seed: seed)
        }
    }

    public func thumbnailData(attachmentId: String) throws -> [UInt8]? {
        let seed = try requireId(attachmentId)
        return try withHeapAndInner { heap, cipher, inner in
            var thumb: (seed: Id, parts: UInt32)? = nil
            outer: for o in inner.ops.values {
                guard case .put(let p) = o else { continue }
                for ref in AttachmentRef.refs(from: p.unknown) where ref.seed == seed {
                    if let t = ref.thumb {
                        thumb = t
                        break outer
                    }
                }
            }
            guard let tseed = thumb?.seed else { return nil }
            return try inner.readBlob(heap: heap, cipher: cipher, seed: tseed)
        }
    }

    // MARK: - Bulk delete / to-dos / burn

    @discardableResult
    public func deleteMany(entryIds: [String]) throws -> UInt32 {
        let ids = try entryIds.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            try inner.deleteMany(heap: heap, cipher: cipher, ids: ids)
        }
    }

    public func setDiaryDate(entryId: String, day: Int32) throws {
        let id = try requireId(entryId)
        let d = try requireDay(day)
        try withHeapAndInner { heap, cipher, inner in
            try inner.setDiaryDate(heap: heap, cipher: cipher, entryId: id, day: d)
        }
    }

    public func setDone(entryId: String, done: Bool) throws {
        let id = try requireId(entryId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.setDone(heap: heap, cipher: cipher, entryId: id, done: done)
        }
    }

    public func complete(entryId: String, today: Int32) throws -> Int32? {
        let id = try requireId(entryId)
        let t = try requireDay(today)
        return try withHeapAndInner { heap, cipher, inner in
            try inner.complete(heap: heap, cipher: cipher, entryId: id, today: t).map { Int32($0) }
        }
    }

    @discardableResult
    public func setDue(entryIds: [String], day: Int32?) throws -> UInt32 {
        let val: [UInt8]? = try day.map { try requireDay($0) }.map { LE.u32($0) }
        let cleared = (val == nil)
        let n = try setAttr(entryIds: entryIds, tag: Format.T_DUE, value: val)
        if cleared {
            _ = try setAttr(entryIds: entryIds, tag: Format.T_REPEAT, value: nil)
        }
        return n
    }

    public func setRepeat(entryId: String, repeatRule: Repeat?, today: Int32) throws {
        let id = try requireId(entryId)
        let t = try requireDay(today)
        try withHeapAndInner { heap, cipher, inner in
            try inner.setRepeat(heap: heap, cipher: cipher, entryId: id, rule: repeatRule, today: t)
        }
    }

    @discardableResult
    public func setReadOnly(entryIds: [String], readOnly: Bool) throws -> UInt32 {
        try setAttr(entryIds: entryIds, tag: Format.T_READ_ONLY, value: readOnly ? [1] : nil)
    }

    public func setBurn(entryId: String, atMs: Int64?, onRead: Bool) throws {
        let id = try requireId(entryId)
        var atBytes: [UInt8]? = nil
        if let at = atMs {
            guard at >= 0 else { throw CoreError.invalid("time \(at)") }
            atBytes = LE.u64(UInt64(at))
        }
        try withHeapAndInner { heap, cipher, inner in
            _ = try inner.setAttrsMany(
                heap: heap,
                cipher: cipher,
                ids: [id],
                changes: [
                    (Format.T_BURN_AT, atBytes),
                    (Format.T_BURN_ON_READ, onRead ? [1] : nil)
                ]
            )
        }
    }

    @discardableResult
    public func burn(entryIds: [String]) throws -> UInt32 {
        let ids = try entryIds.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            try inner.burn(heap: heap, cipher: cipher, ids: ids)
        }
    }

    @discardableResult
    public func burnDue(nowMs: Int64) throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            try inner.burnDue(heap: heap, cipher: cipher, nowMs: UInt64(max(0, nowMs)))
        }
    }

    @discardableResult
    public func setDoing(entryIds: [String], doing: Bool) throws -> UInt32 {
        let ids = try entryIds.map { try requireId($0) }
        return try withHeapAndInner { heap, cipher, inner in
            try inner.setDoing(heap: heap, cipher: cipher, ids: ids, doing: doing)
        }
    }

    public func history(entryId: String) throws -> [Revision] {
        let id = try requireId(entryId)
        return try withLockedInner { inner in
            _ = try inner.requireKeys()
            return inner.history(id)
        }
    }

    public func restoreRevision(entryId: String, revisionId: String) throws {
        let id = try requireId(entryId)
        let rev = try requireId(revisionId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.restoreRevision(heap: heap, cipher: cipher, id: id, rev: rev)
        }
    }

    public func delete(entryId: String) throws {
        let id = try requireId(entryId)
        try withHeapAndInner { heap, cipher, inner in
            try inner.delete(heap: heap, cipher: cipher, entryId: id)
        }
    }

    // MARK: - Vault state & lifecycle

    public func wipeArmed() throws -> Bool {
        try withLockedInner { inner in
            inner.wipeTarget() != nil
        }
    }

    public func purgeMode() throws -> PurgeMode {
        try withLockedInner { inner in
            inner.purgeMode()
        }
    }

    public func reload() throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            try inner.reload(heap: heap, cipher: cipher)
        }
    }

    public func setPurgeMode(_ mode: PurgeMode) throws {
        try withHeapAndInner { heap, cipher, inner in
            try inner.setPurgeMode(heap: heap, cipher: cipher, mode: mode)
        }
    }

    public func pendingPurgeBlocks() throws -> UInt32 {
        try withLockedInner { inner in
            inner.pendingPurgeBlocks()
        }
    }

    @discardableResult
    public func purgeNow() throws -> UInt32 {
        try withHeapAndInner { heap, cipher, inner in
            try inner.purgeNow(heap: heap, cipher: cipher)
        }
    }

    public func reclaimableBlocks() throws -> UInt32 {
        try withLockedInner { inner in
            UInt32(inner.padBlocks.count)
        }
    }

    public func lock() throws {
        shared.heapLock.lock()
        defer { shared.heapLock.unlock() }
        innerLock.lock()
        defer { innerLock.unlock() }
        try inner.close(heap: shared.heap, cipher: shared.cipher)
    }

    public func isLocked() -> Bool {
        innerLock.lock()
        defer { innerLock.unlock() }
        return inner.keys == nil
    }

    public func sealDraft(_ data: [UInt8]) throws -> [UInt8] {
        try withLockedInner { inner in
            let key = try inner.draftKey()
            let nonce = RandomBytes.nonce()
            let ct = Crypto.seal(key: key, nonce: nonce, plaintext: data, aad: Format.DRAFT_AD)
            return nonce + ct
        }
    }

    public func openDraft(_ sealed: [UInt8]) throws -> [UInt8]? {
        try withLockedInner { inner in
            let key = try inner.draftKey()
            guard sealed.count >= Format.NONCE_LEN else { return nil }
            let nonce = Array(sealed[0..<Format.NONCE_LEN])
            let ct = Array(sealed[Format.NONCE_LEN..<sealed.count])
            return Crypto.open(key: key, nonce: nonce, ciphertext: ct, aad: Format.DRAFT_AD)
        }
    }
}
