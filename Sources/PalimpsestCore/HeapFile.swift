// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// On-device container heap: salt block followed by blocks (format-spec.md §4.3).
/// Block index `i` lives at file offset `(i + 1) * BLOCK_SIZE`.
///
/// `<path>.nonces` caches every block's 24-byte nonce, rebuilt whenever its length
/// disagrees or its first/last entries differ from the heap.
public final class HeapFile {
    private static let tailCheck: UInt32 = 64

    public let path: String
    public let cachePath: String
    private let lock = NSLock()
    private var copiesCount: UInt64 = 0
    /// Test hook: when true, nonce-cache writes fail so heap operations must succeed without cache.
    public var cacheWriteFaultEnabled: Bool = false

    public init(path: String) {
        self.path = path
        self.cachePath = path + ".nonces"
    }

    private func sibling(_ suffix: String) -> String {
        path + suffix
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    public func exists() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? UInt64 else {
            return false
        }
        return size >= UInt64(Format.BLOCK_SIZE)
    }

    /// Creates a new heap file containing `saltBlock` atomically, removing any stale cache.
    public func create(saltBlock: [UInt8]) throws {
        precondition(saltBlock.count == Format.BLOCK_SIZE, "Salt block must be BLOCK_SIZE")
        try withLock {
            try? FileManager.default.removeItem(atPath: cachePath)
            try? FileManager.default.removeItem(atPath: cachePath + ".tmp")
            let tmp = sibling(".tmp")
            let fm = FileManager.default
            if fm.fileExists(atPath: tmp) {
                try? fm.removeItem(atPath: tmp)
            }
            fm.createFile(atPath: tmp, contents: Data(saltBlock))
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: tmp))
            try handle.synchronize()
            try handle.close()
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
            try fm.moveItem(atPath: tmp, toPath: path)
        }
    }

    /// Drops a torn trailing block left by an interrupted append.
    public func repairTail() throws {
        try withLock {
            let fm = FileManager.default
            guard fm.fileExists(atPath: path),
                  let attrs = try? fm.attributesOfItem(atPath: path),
                  let len = attrs[.size] as? UInt64 else {
                return
            }
            let bs = UInt64(Format.BLOCK_SIZE)
            let whole = len - (len % bs)
            if whole != len {
                let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
                try fh.truncate(atOffset: whole)
                try fh.synchronize()
                try fh.close()
                try? fm.removeItem(atPath: cachePath)
            }
        }
    }

    public func blockCount() throws -> UInt32 {
        try withLock {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            guard let len = attrs[.size] as? UInt64 else { return 0 }
            let blocks = len / UInt64(Format.BLOCK_SIZE)
            return UInt32(blocks > 0 ? blocks - 1 : 0)
        }
    }

    public func readSalt() throws -> [UInt8] {
        try withLock {
            let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? fh.close() }
            let data = try fh.read(upToCount: Format.SALT_LEN) ?? Data()
            guard data.count >= Format.SALT_LEN else {
                throw CoreError.io("heap shorter than salt")
            }
            return Array(data)
        }
    }

    public func readNonces() throws -> [Nonce] {
        try withLock {
            let n = try blockCountUnlocked()
            if cacheValid(n: n) {
                if let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath)),
                   data.count == Int(n) * Format.NONCE_LEN,
                   try tailMatches(cache: data, n: n) {
                    let bytes = Array(data)
                    var out: [Nonce] = []
                    out.reserveCapacity(Int(n))
                    for i in 0..<Int(n) {
                        out.append(Array(bytes[(i * Format.NONCE_LEN)..<((i + 1) * Format.NONCE_LEN)]))
                    }
                    return out
                }
            }
            let rebuilt = try rebuildCache(n: n)
            var out: [Nonce] = []
            out.reserveCapacity(Int(n))
            for i in 0..<Int(n) {
                out.append(Array(rebuilt[(i * Format.NONCE_LEN)..<((i + 1) * Format.NONCE_LEN)]))
            }
            return out
        }
    }

    private func tailMatches(cache: Data, n: UInt32) throws -> Bool {
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        let from = n > Self.tailCheck ? (n - Self.tailCheck) : 0
        var indices: [UInt32] = []
        if n > 0 {
            indices.append(0)
        }
        let startTail = max(from, 1)
        if startTail < n {
            for i in startTail..<n {
                indices.append(i)
            }
        }
        let cacheBytes = Array(cache)
        let cacheLen = cacheBytes.count
        for i in indices {
            let atInCache = Int(i) * Format.NONCE_LEN
            if atInCache + Format.NONCE_LEN > cacheLen {
                return false
            }
            try fh.seek(toOffset: Self.offset(for: i))
            let data = try fh.read(upToCount: Format.NONCE_LEN) ?? Data()
            guard data.count == Format.NONCE_LEN else { return false }
            let slice = Array(data)
            let cached = Array(cacheBytes[atInCache..<(atInCache + Format.NONCE_LEN)])
            if slice != cached {
                return false
            }
        }
        return true
    }

    public func readBlock(_ index: UInt32) throws -> [UInt8] {
        try withLock {
            let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? fh.close() }
            return try readAt(handle: fh, index: index)
        }
    }

    public func readBlocks(_ indices: [UInt32], consumer: (UInt32, [UInt8]) throws -> Void) throws {
        try withLock {
            let sorted = indices.sorted()
            let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? fh.close() }
            for i in sorted {
                let block = try readAt(handle: fh, index: i)
                try consumer(i, block)
            }
        }
    }

    /// Appends blocks and fsyncs; returns the index of the first appended block.
    @discardableResult
    public func append(_ blocks: [[UInt8]]) throws -> UInt32 {
        try withLock {
            guard !blocks.isEmpty else {
                return try blockCountUnlocked()
            }
            let fm = FileManager.default
            if !fm.fileExists(atPath: path) {
                throw CoreError.io("heap file missing")
            }
            let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? fh.close() }
            let attrs = try fm.attributesOfItem(atPath: path)
            let len = (attrs[.size] as? UInt64) ?? 0
            let bs = UInt64(Format.BLOCK_SIZE)
            let whole = len - (len % bs)
            if whole != len {
                // Reclaim torn block before appending so subsequent blocks align to block grid.
                try fh.truncate(atOffset: whole)
            }
            let base = UInt32(whole / bs > 0 ? (whole / bs) - 1 : 0)
            let cacheWasValid = cacheValid(n: base)
            do {
                try fh.seek(toOffset: whole)
                for b in blocks {
                    precondition(b.count == Format.BLOCK_SIZE, "Block must be BLOCK_SIZE")
                    try fh.write(contentsOf: Data(b))
                }
                try fh.synchronize()
            } catch {
                // Roll back partial append so failed writes leave no orphan blocks.
                try? fh.truncate(atOffset: whole)
                try? fh.synchronize()
                throw CoreError.io(String(describing: error))
            }
            if cacheWasValid {
                do {
                    try appendCache(blocks)
                } catch {
                    dropCache()
                }
            }
            return base
        }
    }

    private func appendCache(_ blocks: [[UInt8]]) throws {
        if cacheWriteFaultEnabled {
            throw CoreError.io("cache write fault (test)")
        }
        guard FileManager.default.fileExists(atPath: cachePath) else {
            throw CoreError.io("cache missing")
        }
        let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: cachePath))
        defer { try? fh.close() }
        try fh.seekToEnd()
        var buf: [UInt8] = []
        buf.reserveCapacity(blocks.count * Format.NONCE_LEN)
        for b in blocks {
            buf.append(contentsOf: b[0..<Format.NONCE_LEN])
        }
        try fh.write(contentsOf: Data(buf))
    }

    private func dropCache() {
        try? FileManager.default.removeItem(atPath: cachePath)
        try? FileManager.default.removeItem(atPath: cachePath + ".tmp")
    }

    /// In-place overwrite used only for purge and shredding (spec §8.2, §10).
    public func overwrite(_ writes: [(Int, [UInt8])]) throws {
        try withLock {
            if writes.isEmpty { return }
            let n = try blockCountUnlocked()
            let existingCache: [UInt8]? = cacheValid(n: n) ? (try? Array(Data(contentsOf: URL(fileURLWithPath: cachePath)))) : nil

            // Remove cache before touching heap so a crash never leaves a stale cache.
            let fm = FileManager.default
            if fm.fileExists(atPath: cachePath) {
                try fm.removeItem(atPath: cachePath)
                syncParentDirectory()
            }

            let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? fh.close() }
            for (i, b) in writes {
                precondition(b.count == Format.BLOCK_SIZE && i < Int(n), "Invalid overwrite")
                try fh.seek(toOffset: Self.offset(for: UInt32(i)))
                try fh.write(contentsOf: Data(b))
            }
            try fh.synchronize()

            if var cache = existingCache {
                for (i, b) in writes {
                    let at = i * Format.NONCE_LEN
                    cache.replaceSubrange(at..<(at + Format.NONCE_LEN), with: b[0..<Format.NONCE_LEN])
                }
                do {
                    try writeCache(cache)
                } catch {
                    dropCache()
                }
            }
        }
    }

    /// Rewrites the heap without blocks in `remove`. Returns mapping oldIndex -> newIndex?.
    public func compact(remove: Set<UInt32>) throws -> [UInt32?] {
        try withLock {
            let n = Int(try blockCountUnlocked())
            let tmp = sibling(".tmp")
            let fm = FileManager.default
            if fm.fileExists(atPath: tmp) {
                try? fm.removeItem(atPath: tmp)
            }
            fm.createFile(atPath: tmp, contents: nil)
            let src = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            let dst = try FileHandle(forWritingTo: URL(fileURLWithPath: tmp))
            var mapping: [UInt32?] = []
            mapping.reserveCapacity(n)
            var newNonces: [UInt8] = []
            newNonces.reserveCapacity(n * Format.NONCE_LEN)

            do {
                guard let saltBlock = try src.read(upToCount: Format.BLOCK_SIZE), saltBlock.count == Format.BLOCK_SIZE else {
                    throw CoreError.io("heap shorter than salt block")
                }
                try dst.write(contentsOf: saltBlock)
                var next: UInt32 = 0
                for i in 0..<n {
                    guard let block = try src.read(upToCount: Format.BLOCK_SIZE), block.count == Format.BLOCK_SIZE else {
                        throw CoreError.io("truncated heap during compact")
                    }
                    if remove.contains(UInt32(i)) {
                        mapping.append(nil)
                    } else {
                        try dst.write(contentsOf: block)
                        newNonces.append(contentsOf: block.prefix(Format.NONCE_LEN))
                        mapping.append(next)
                        next += 1
                    }
                }
                try dst.synchronize()
                try src.close()
                try dst.close()
            } catch {
                try? src.close()
                try? dst.close()
                try? fm.removeItem(atPath: tmp)
                throw error
            }

            dropCache()
            if fm.fileExists(atPath: path) {
                try fm.removeItem(atPath: path)
            }
            try fm.moveItem(atPath: tmp, toPath: path)
            do {
                try writeCache(newNonces)
            } catch {
                dropCache()
            }
            return mapping
        }
    }

    /// Copies the heap consistently to `dest`, incrementing `copies` counter.
    public func copyTo(dest: String) throws {
        try withLock {
            copiesCount &+= 1
            let fm = FileManager.default
            if fm.fileExists(atPath: dest) {
                try fm.removeItem(atPath: dest)
            }
            try fm.copyItem(atPath: path, toPath: dest)
            let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: dest))
            try fh.synchronize()
            try fh.close()
        }
    }

    /// Atomically replaces the heap with the file at `source`; nonce cache is dropped.
    public func replaceWith(source: String) throws {
        try withLock {
            let tmp = sibling(".tmp")
            let fm = FileManager.default
            if fm.fileExists(atPath: tmp) {
                try fm.removeItem(atPath: tmp)
            }
            try fm.copyItem(atPath: source, toPath: tmp)
            let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: tmp))
            try fh.synchronize()
            try fh.close()
            try? fm.removeItem(atPath: cachePath)
            if fm.fileExists(atPath: path) {
                try fm.removeItem(atPath: path)
            }
            try fm.moveItem(atPath: tmp, toPath: path)
        }
    }

    public func copies() -> UInt64 {
        try withLock { copiesCount }
    }

    private func blockCountUnlocked() throws -> UInt32 {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard let len = attrs[.size] as? UInt64 else { return 0 }
        let blocks = len / UInt64(Format.BLOCK_SIZE)
        return UInt32(blocks > 0 ? blocks - 1 : 0)
    }

    private func cacheValid(n: UInt32) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: cachePath),
              let len = attrs[.size] as? UInt64 else {
            return false
        }
        return len == UInt64(n) * UInt64(Format.NONCE_LEN)
    }

    private func rebuildCache(n: UInt32) throws -> [UInt8] {
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        guard let salt = try fh.read(upToCount: Format.BLOCK_SIZE), salt.count == Format.BLOCK_SIZE else {
            throw CoreError.io("heap shorter than salt block")
        }
        var out: [UInt8] = []
        out.reserveCapacity(Int(n) * Format.NONCE_LEN)
        for _ in 0..<Int(n) {
            guard let block = try fh.read(upToCount: Format.BLOCK_SIZE), block.count == Format.BLOCK_SIZE else {
                throw CoreError.io("truncated heap during cache rebuild")
            }
            out.append(contentsOf: block.prefix(Format.NONCE_LEN))
        }
        do {
            try writeCache(out)
        } catch {
            dropCache()
        }
        return out
    }

    private func syncParentDirectory() {
        let dir = (path as NSString).deletingLastPathComponent
        if !dir.isEmpty {
            let fh = try? FileHandle(forReadingFrom: URL(fileURLWithPath: dir))
            try? fh?.synchronize()
            try? fh?.close()
        }
    }

    private func writeCache(_ bytes: [UInt8]) throws {
        if cacheWriteFaultEnabled {
            throw CoreError.io("cache write fault (test)")
        }
        let tmp = cachePath + ".tmp"
        let fm = FileManager.default
        if fm.fileExists(atPath: tmp) {
            try? fm.removeItem(atPath: tmp)
        }
        fm.createFile(atPath: tmp, contents: Data(bytes))
        let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: tmp))
        try fh.synchronize()
        try fh.close()
        if fm.fileExists(atPath: cachePath) {
            try? fm.removeItem(atPath: cachePath)
        }
        try fm.moveItem(atPath: tmp, toPath: cachePath)
    }

    private func readAt(handle: FileHandle, index: UInt32) throws -> [UInt8] {
        try handle.seek(toOffset: Self.offset(for: index))
        guard let data = try handle.read(upToCount: Format.BLOCK_SIZE),
              data.count == Format.BLOCK_SIZE else {
            throw CoreError.io("short block read at \(index)")
        }
        return Array(data)
    }

    private static func offset(for index: UInt32) -> UInt64 {
        (UInt64(index) + 1) * UInt64(Format.BLOCK_SIZE)
    }
}
