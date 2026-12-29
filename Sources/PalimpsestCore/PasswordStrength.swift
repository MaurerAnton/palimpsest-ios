// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Offline crack-time estimation for Argon2id 64 MiB / t=3 (ported from PasswordStrength.kt).
/// Assumes well-funded attacker with ~10,000 guesses/second effective rate and password found halfway.
public enum PasswordStrength {
    public static let guessesPerSecond: Double = 1e4

    public struct Estimate: Equatable, Sendable {
        /// Score 0 (too guessable) to 4 (very unguessable).
        public let score: Int
        /// Estimated seconds to crack offline.
        public let seconds: Double
    }

    public static func estimate(_ password: String) -> Estimate {
        if password.isEmpty {
            return Estimate(score: 0, seconds: 0)
        }
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let len = trimmed.count

        // Check character class richness and dictionary/common pattern penalties.
        let hasLower = trimmed.rangeOfCharacter(from: .lowercaseLetters) != nil
        let hasUpper = trimmed.rangeOfCharacter(from: .uppercaseLetters) != nil
        let hasDigit = trimmed.rangeOfCharacter(from: .decimalDigits) != nil
        let hasSymbol = trimmed.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) && !$0.properties.isWhitespace }
        let classes = [hasLower, hasUpper, hasDigit, hasSymbol].filter { $0 }.count

        let lower = trimmed.lowercased()
        let commonPasswords: Set<String> = [
            "password", "123456", "12345678", "qwerty", "abc123", "letmein", "111111", "12345",
            "123456789", "iloveyou", "000000", "password1", "admin", "welcome", "monkey", "dragon",
            "decoy", "secret", "palimpsest", "test", "pass", "login", "master", "sunshine", "football"
        ]
        let isCommon = commonPasswords.contains(lower)
        let isSequential = isSequence(lower)
        let isRepeated = len >= 2 && Set(trimmed).count <= 2

        // Base alphabet estimation (zxcvbn-inspired cardinality buckets).
        let alphabet: Double
        switch classes {
        case 1: alphabet = hasDigit ? 10 : 26
        case 2: alphabet = hasDigit && hasLower ? 36 : 52
        case 3: alphabet = hasDigit ? 62 : 72
        default: alphabet = 94
        }

        // Detect common dictionary words inside the password to reduce effective entropy.
        let dictionaryWords = ["password", "admin", "welcome", "secret", "monkey", "dragon", "decoy", "qwerty", "hello", "world", "love", "star", "house"]
        var dictHits = 0
        for w in dictionaryWords where lower.contains(w) {
            dictHits += 1
        }

        var log2Guesses: Double
        if isCommon {
            log2Guesses = 4.0
        } else if isSequential || isRepeated {
            log2Guesses = Double(len) * 1.5 + 1.0
        } else {
            // Effective length penalizes dictionary words
            let effectiveLen = max(1.0, Double(len) - Double(dictHits) * 2.5)
            let perChar = log2(alphabet)
            log2Guesses = effectiveLen * perChar
            if dictHits > 0 && len <= 12 {
                log2Guesses *= 0.65
            }
            // Bonus for length >= 20 (passphrases)
            if len >= 20 {
                log2Guesses += Double(len - 20) * 1.5
            }
        }

        let guesses = pow(2.0, min(log2Guesses, 1000.0))
        let seconds = guesses / 2.0 / guessesPerSecond

        let score: Int
        if isCommon || log2Guesses < 22.0 {
            score = 0
        } else if log2Guesses < 34.0 {
            score = 1
        } else if log2Guesses < 48.0 {
            score = 2
        } else if log2Guesses < 68.0 {
            score = 3
        } else {
            score = 4
        }
        return Estimate(score: score, seconds: seconds)
    }

    private static func isSequence(_ s: String) -> Bool {
        let scalars = Array(s.unicodeScalars)
        guard scalars.count >= 4 else { return false }
        var ascending = true
        var descending = true
        for i in 1..<scalars.count {
            let diff = Int(scalars[i].value) - Int(scalars[i - 1].value)
            if diff != 1 { ascending = false }
            if diff != -1 { descending = false }
        }
        return ascending || descending
    }

    public static func scoreLabel(_ score: Int) -> String {
        switch score {
        case 0: return "Very weak"
        case 1: return "Weak"
        case 2: return "Fair"
        case 3: return "Strong"
        default: return "Very strong"
        }
    }

    public static func durationText(seconds: Double) -> String {
        let minute = 60.0
        let hour = 60 * minute
        let day = 24 * hour
        let year = 365.25 * day
        if seconds < minute { return "instantly" }
        if seconds < hour { return "\(Int(seconds / minute)) minutes" }
        if seconds < day { return "\(Int(seconds / hour)) hours" }
        if seconds < year { return "\(Int(seconds / day)) days" }
        if seconds < 100 * year {
            let y = Int(seconds / year)
            return y == 1 ? "1 year" : "\(y) years"
        }
        return "centuries"
    }
}
