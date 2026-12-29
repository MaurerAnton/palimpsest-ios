// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Test helpers and mock ClipboardProviding (no UIKit UIPasteboard touched in unit tests).
final class MockClipboard: ClipboardProviding {
    var text: String? = nil
    var label: String? = nil
    var clearCount = 0

    var currentLabel: String? { label }

    func setSensitiveText(_ text: String, label: String) {
        self.text = text
        self.label = label
    }

    func clear(label: String, onlyIfOurs: Bool) {
        if onlyIfOurs && self.label != label { return }
        self.text = nil
        self.label = nil
        clearCount += 1
    }
}

/// Creates an isolated temporary directory URL for a test.
func makeTempDir(_ name: String = "palimpsest-test") -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Deterministic byte sequence matching GenerateVectors.kt: bytes(n, seed) = (i * 31 + seed * 7) & 0xFF.
func seqBytes(_ n: Int, seed: Int) -> [UInt8] {
    (0..<n).map { UInt8(truncatingIfNeeded: ($0 * 31 + seed * 7) & 0xFF) }
}

/// Deterministic LCG random generator for reproducible tests.
struct TestLcg: ChaffRng {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func below(_ bound: UInt32) -> UInt32 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return UInt32((state >> 33) % UInt64(bound))
    }
}
