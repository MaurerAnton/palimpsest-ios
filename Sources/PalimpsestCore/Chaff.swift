// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uniform random generator in [0, bound) for chaff policy (OS-backed or deterministic LCG in tests).
public protocol ChaffRng {
    mutating func below(_ bound: UInt32) -> UInt32
}

public struct SystemChaffRng: ChaffRng {
    public init() {}
    public mutating func below(_ bound: UInt32) -> UInt32 {
        RandomBytes.below(bound)
    }
}

/// Simple 64-bit LCG matching the reference simulation tests.
public struct LcgRng: ChaffRng {
    public var state: UInt64
    public init(seed: UInt64) {
        self.state = seed
    }
    public mutating func below(_ bound: UInt32) -> UInt32 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return UInt32((state >> 33) % UInt64(bound))
    }
}

/// Rare large bursts give unattributed growth a heavy tail (format-spec.md §9).
public struct ChaffPolicy: Equatable, Sendable {
    public let burstPer10k: UInt32
    public let burstMin: UInt32
    public let burstMax: UInt32

    public static let standard = ChaffPolicy(burstPer10k: 50, burstMin: 64, burstMax: 2048)

    public init(burstPer10k: UInt32, burstMin: UInt32, burstMax: UInt32) {
        self.burstPer10k = burstPer10k
        self.burstMin = burstMin
        self.burstMax = burstMax
    }

    public static func onCreate() -> Int {
        16 + Int(RandomBytes.below(49))
    }

    public static func onCommit(written: Int, policy: ChaffPolicy = .standard) -> Int {
        var rng = SystemChaffRng()
        return onCommit(written: written, rng: &rng, policy: policy)
    }

    public static func onSessionEnd(policy: ChaffPolicy = .standard) -> Int {
        var rng = SystemChaffRng()
        return onSessionEnd(rng: &rng, policy: policy)
    }

    public static func background(policy: ChaffPolicy = .standard) -> Int {
        var rng = SystemChaffRng()
        return background(rng: &rng, policy: policy)
    }

    public static func onCommit<R: ChaffRng>(written: Int, rng: inout R, policy: ChaffPolicy = .standard) -> Int {
        let u = Double(rng.below(1_000_000)) / 1_000_000.0
        let correlated = Int(ceil(u * Double(written)))
        return geometric(&rng) + correlated + burst(&rng, policy: policy)
    }

    public static func onSessionEnd<R: ChaffRng>(rng: inout R, policy: ChaffPolicy = .standard) -> Int {
        geometric(&rng) + burst(&rng, policy: policy)
    }

    public static func background<R: ChaffRng>(rng: inout R, policy: ChaffPolicy = .standard) -> Int {
        if rng.below(2) == 0 {
            return 0
        }
        return geometric(&rng) + burst(&rng, policy: policy)
    }

    public static func burstMean(_ policy: ChaffPolicy = .standard) -> Double {
        Double(policy.burstPer10k) / 10_000.0 * Double(policy.burstMin + policy.burstMax) / 2.0
    }

    public static func burst<R: ChaffRng>(_ rng: inout R, policy: ChaffPolicy) -> Int {
        if rng.below(10_000) < policy.burstPer10k {
            return Int(policy.burstMin + rng.below(policy.burstMax - policy.burstMin + 1))
        }
        return 0
    }

    private static func geometric<R: ChaffRng>(_ rng: inout R) -> Int {
        var n = 0
        while n < 64 && rng.below(2) == 0 {
            n += 1
        }
        return n
    }
}
