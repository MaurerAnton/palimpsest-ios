// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Errors thrown by the core container and session operations.
public enum CoreError: Error, Equatable, LocalizedError {
    case io(String)
    case locked
    case kdf(String)
    case invalid(String)
    case tooLarge(UInt64)
    case readOnly

    public var errorDescription: String? {
        switch self {
        case .io(let msg): return "I/O error: \(msg)"
        case .locked: return "vault is locked"
        case .kdf(let msg): return "key derivation failed: \(msg)"
        case .invalid(let msg): return "invalid argument: \(msg)"
        case .tooLarge(let bytes): return "too large: \(bytes) bytes"
        case .readOnly: return "entry is read only"
        }
    }
}

public enum ChangePasswordResult: Equatable, Sendable {
    case changed
    case wrongPassword
    case passwordTaken
}

public enum ArmWipeResult: Equatable, Sendable {
    case armed
    case notFound
    case sameVault
}

public enum MergeResult: Equatable, Sendable {
    case merged(blocks: UInt32)
    case tooLarge(blocks: UInt32)
}

public struct SyncPatch: Equatable, Sendable {
    public let overwrites: UInt32
    public let appends: UInt32

    public init(overwrites: UInt32, appends: UInt32) {
        self.overwrites = overwrites
        self.appends = appends
    }
}

public enum ImportResult: Equatable, Sendable {
    case notFound
    case created(entries: UInt32)
    case merged(entries: UInt32)
}

public enum PurgeMode: String, Codable, Equatable, Sendable {
    case immediate
    case manual
}

public enum EntryKind: String, Codable, Hashable, Equatable, Sendable {
    case note
    case diary
    case todo

    public static func fromType(_ t: UInt8) -> EntryKind {
        switch t {
        case Format.ENTRY_DIARY: return .diary
        case Format.ENTRY_TODO: return .todo
        default: return .note
        }
    }

    public var entryType: UInt8 {
        switch self {
        case .note: return Format.ENTRY_NOTE
        case .diary: return Format.ENTRY_DIARY
        case .todo: return Format.ENTRY_TODO
        }
    }
}

public struct AttachmentInfo: Equatable, Codable, Sendable, Identifiable {
    /// Hex seed; pass to attachmentData / thumbnailData.
    public var attachmentId: String
    public var mime: String
    public var size: Int64
    public var hasThumbnail: Bool
    public var durationMs: Int64
    public var width: Int32
    public var height: Int32
    public var name: String

    public var id: String { attachmentId }

    public init(
        attachmentId: String,
        mime: String,
        size: Int64,
        hasThumbnail: Bool,
        durationMs: Int64,
        width: Int32,
        height: Int32,
        name: String
    ) {
        self.attachmentId = attachmentId
        self.mime = mime
        self.size = size
        self.hasThumbnail = hasThumbnail
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.name = name
    }

    public init(ref: AttachmentRef) {
        self.attachmentId = Format.hex(ref.seed)
        self.mime = ref.mime
        self.size = Int64(ref.size)
        self.hasThumbnail = ref.thumb != nil
        self.durationMs = Int64(ref.durationMs)
        self.width = Int32(ref.width)
        self.height = Int32(ref.height)
        self.name = ref.name
    }
}

public struct Snippet: Equatable, Codable, Sendable {
    public var text: String
    /// [start, end) pairs of UTF-16 offsets of matched words inside `text`.
    public var marks: [UInt32]

    public init(text: String, marks: [UInt32]) {
        self.text = text
        self.marks = marks
    }
}

public struct EntrySummary: Equatable, Codable, Sendable, Identifiable {
    public var entryId: String
    public var kind: EntryKind
    public var title: String
    public var preview: String
    public var diaryDate: Int32?
    public var createdMs: Int64
    public var updatedMs: Int64
    public var done: Bool
    public var hasConflict: Bool
    public var folderId: String?
    public var color: Int32
    public var pinned: Bool
    public var trashedMs: Int64?
    public var attachments: [AttachmentInfo]
    public var tags: [String]
    public var dueDate: Int32?
    public var repeatRule: Repeat?
    public var snippet: Snippet?
    public var readOnly: Bool
    public var burnAtMs: Int64?
    public var burnOnRead: Bool
    public var doing: Bool
    public var checksDone: UInt32
    public var checksTotal: UInt32

    public var id: String { entryId }

    public init(
        entryId: String,
        kind: EntryKind,
        title: String,
        preview: String,
        diaryDate: Int32?,
        createdMs: Int64,
        updatedMs: Int64,
        done: Bool,
        hasConflict: Bool,
        folderId: String?,
        color: Int32,
        pinned: Bool,
        trashedMs: Int64?,
        attachments: [AttachmentInfo],
        tags: [String],
        dueDate: Int32?,
        repeatRule: Repeat?,
        snippet: Snippet?,
        readOnly: Bool,
        burnAtMs: Int64?,
        burnOnRead: Bool,
        doing: Bool,
        checksDone: UInt32,
        checksTotal: UInt32
    ) {
        self.entryId = entryId
        self.kind = kind
        self.title = title
        self.preview = preview
        self.diaryDate = diaryDate
        self.createdMs = createdMs
        self.updatedMs = updatedMs
        self.done = done
        self.hasConflict = hasConflict
        self.folderId = folderId
        self.color = color
        self.pinned = pinned
        self.trashedMs = trashedMs
        self.attachments = attachments
        self.tags = tags
        self.dueDate = dueDate
        self.repeatRule = repeatRule
        self.snippet = snippet
        self.readOnly = readOnly
        self.burnAtMs = burnAtMs
        self.burnOnRead = burnOnRead
        self.doing = doing
        self.checksDone = checksDone
        self.checksTotal = checksTotal
    }
}

public struct EntryDetail: Equatable, Sendable {
    public var entryId: String
    public var kind: EntryKind
    public var title: String
    public var body: String
    public var diaryDate: Int32?
    public var createdMs: Int64
    public var updatedMs: Int64
    public var done: Bool
    public var folderId: String?
    public var color: Int32
    public var pinned: Bool
    public var trashedMs: Int64?
    public var attachments: [AttachmentInfo]
    public var tags: [String]
    public var dueDate: Int32?
    public var repeatRule: Repeat?
    public var conflictBody: String?
    public var readOnly: Bool
    public var burnAtMs: Int64?
    public var burnOnRead: Bool
    public var doing: Bool

    public init(
        entryId: String,
        kind: EntryKind,
        title: String,
        body: String,
        diaryDate: Int32?,
        createdMs: Int64,
        updatedMs: Int64,
        done: Bool,
        folderId: String?,
        color: Int32,
        pinned: Bool,
        trashedMs: Int64?,
        attachments: [AttachmentInfo],
        tags: [String],
        dueDate: Int32?,
        repeatRule: Repeat?,
        conflictBody: String?,
        readOnly: Bool,
        burnAtMs: Int64?,
        burnOnRead: Bool,
        doing: Bool
    ) {
        self.entryId = entryId
        self.kind = kind
        self.title = title
        self.body = body
        self.diaryDate = diaryDate
        self.createdMs = createdMs
        self.updatedMs = updatedMs
        self.done = done
        self.folderId = folderId
        self.color = color
        self.pinned = pinned
        self.trashedMs = trashedMs
        self.attachments = attachments
        self.tags = tags
        self.dueDate = dueDate
        self.repeatRule = repeatRule
        self.conflictBody = conflictBody
        self.readOnly = readOnly
        self.burnAtMs = burnAtMs
        self.burnOnRead = burnOnRead
        self.doing = doing
    }
}

public struct Revision: Equatable, Sendable, Identifiable {
    public var revisionId: String
    public var updatedMs: Int64
    public var title: String
    public var body: String

    public var id: String { revisionId }

    public init(revisionId: String, updatedMs: Int64, title: String, body: String) {
        self.revisionId = revisionId
        self.updatedMs = updatedMs
        self.title = title
        self.body = body
    }
}

public struct NoteLink: Equatable, Codable, Sendable {
    public var fromId: String
    public var toId: String

    public init(fromId: String, toId: String) {
        self.fromId = fromId
        self.toId = toId
    }
}

public struct TagCount: Equatable, Codable, Sendable, Identifiable {
    public var name: String
    public var count: UInt32

    public var id: String { name }

    public init(name: String, count: UInt32) {
        self.name = name
        self.count = count
    }
}

public struct Folder: Equatable, Codable, Sendable, Identifiable {
    public var folderId: String
    public var name: String
    public var parentId: String?
    public var depth: UInt32
    public var noteCount: UInt32
    public var body: String

    public var id: String { folderId }

    public init(folderId: String, name: String, parentId: String?, depth: UInt32, noteCount: UInt32, body: String) {
        self.folderId = folderId
        self.name = name
        self.parentId = parentId
        self.depth = depth
        self.noteCount = noteCount
        self.body = body
    }
}

/// Text utilities ported from core-rs/src/session.rs.
public enum TextUtils {
    /// Case-, accent- and Cyrillic yo/ye-insensitive fold for search (ASCII-only source: uses scalar 0x0451/0x0435).
    public static func fold(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.lowercased().unicodeScalars {
            if scalar.value == 0x0451 {
                // Fold Cyrillic small letter io to Cyrillic small letter ie.
                out.unicodeScalars.append(Unicode.Scalar(0x0435)!)
            } else if scalar.value < 0x0250 && scalar.value >= 0x80 {
                // Strip combining accents/diacritics 0x0300...0x036F only from Latin-script range below 0x0250.
                let norm = String(scalar).decomposedStringWithCanonicalMapping
                for u in norm.unicodeScalars {
                    if !(u.value >= 0x0300 && u.value <= 0x036F) {
                        out.unicodeScalars.append(u)
                    }
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Counts ticked and total task boxes (`- [ ]` / `- [x]`, `*`, `+`, `1.`), in quotes too, outside code fences.
    public static func checks(_ body: String) -> (done: UInt32, total: UInt32) {
        var done: UInt32 = 0
        var all: UInt32 = 0
        var fence = false
        for rawLine in body.split(separator: "\n", omittingEmptySubsequences: false) {
            var l = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if l.hasPrefix("```") {
                fence.toggle()
                continue
            }
            if fence { continue }
            while l.hasPrefix(">") {
                l = String(l.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            }
            let rest: Substring
            if let first = l.first, first == "-" || first == "*" || first == "+" {
                rest = l.dropFirst()
            } else {
                let digits = l.prefix(while: { $0.isASCII && $0.isNumber })
                if digits.isEmpty || digits.count > 9 { continue }
                let afterDigits = l.dropFirst(digits.count)
                if afterDigits.hasPrefix(".") || afterDigits.hasPrefix(")") {
                    rest = afterDigits.dropFirst()
                } else {
                    continue
                }
            }
            guard let firstRest = rest.first, firstRest == " " || firstRest == "\t" else { continue }
            let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let bytes = Array(trimmed.utf8)
            guard bytes.count >= 3, bytes[0] == 0x5B /* '[' */, bytes[2] == 0x5D /* ']' */ else { continue }
            if bytes.count > 3 && bytes[3] != 0x20 && bytes[3] != 0x09 { continue }
            let mark = bytes[1]
            if mark == 0x20 {
                all += 1
            } else if mark == 0x78 || mark == 0x58 { // 'x' or 'X'
                all += 1
                done += 1
            }
        }
        return (done, all)
    }

    /// IDs of every `](note:<32 hex>)` and `](folder:<32 hex>)` in `text`, in order, without duplicates.
    public static func noteTargets(_ text: String) -> [Id] {
        let chars = Array(text.utf8)
        var found: [(Int, Id)] = []
        let schemes: [[UInt8]] = [
            Array("](note:".utf8),
            Array("](folder:".utf8)
        ]
        for scheme in schemes {
            let m = scheme.count
            if chars.count < m + 33 { continue }
            var i = 0
            while i <= chars.count - (m + 33) {
                var matched = true
                for k in 0..<m {
                    if chars[i + k] != scheme[k] {
                        matched = false
                        break
                    }
                }
                if matched {
                    let idStart = i + m
                    if chars[idStart + 32] == 0x29 /* ')' */ {
                        let idBytes = Array(chars[idStart..<(idStart + 32)])
                        if let idStr = String(bytes: idBytes, encoding: .utf8),
                           let id = Format.parseId(idStr) {
                            found.append((i, id))
                        }
                    }
                }
                i += 1
            }
        }
        found.sort { $0.0 < $1.0 }
        var out: [Id] = []
        for (_, id) in found {
            if !out.contains(id) {
                out.append(id)
            }
        }
        return out
    }

    /// `[text](url)` becomes `text`.
    public static func stripLinks(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let open = rest.firstIndex(of: "[") {
            let after = rest[rest.index(after: open)...]
            guard let closeRange = after.range(of: "](") else { break }
            let afterClose = after[closeRange.upperBound...]
            guard let end = afterClose.firstIndex(of: ")") else { break }
            let label = after[..<closeRange.lowerBound]
            let target = afterClose[..<end]
            if label.contains("\n") || target.contains(where: { $0.isWhitespace }) {
                out.append(contentsOf: rest[..<rest.index(after: open)])
                rest = after
                continue
            }
            out.append(contentsOf: rest[..<open])
            out.append(contentsOf: label)
            rest = afterClose[afterClose.index(after: end)...]
        }
        out.append(contentsOf: rest)
        return out
    }

    /// Preview line for entry lists (matches session.rs preview_line).
    public static func previewLine(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") { return nil }
        let lower = t.lowercased()
        if let open = lower.range(of: "<summary>"), lower.hasSuffix("</summary>") {
            let startIdx = t.index(t.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: open.upperBound))
            let endIdx = t.index(t.endIndex, offsetBy: -"</summary>".count)
            if startIdx <= endIdx {
                var summary = String(t[startIdx..<endIdx])
                summary = summary
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&amp;", with: "&")
                return "\u{25B8} " + stripLinks(summary.trimmingCharacters(in: .whitespaces))
            }
        }
        if lower.hasPrefix("<details") || lower == "</details>" {
            return nil
        }
        if t.count >= 2 && t.hasPrefix("|") && t.hasSuffix("|") {
            let allTableChars = t.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " || $0 == "\t" }
            if allTableChars { return nil }
            let inner = String(t.dropFirst().dropLast())
            let cells = inner.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return stripLinks(cells.joined(separator: " \u{00B7} "))
        }
        let nonWs = t.filter { !$0.isWhitespace }
        if let m = nonWs.first, m == "-" || m == "*" || m == "_" {
            if nonWs.count >= 3 && nonWs.allSatisfy({ $0 == m }) {
                return nil
            }
        }
        if line.hasPrefix(">") {
            var rest = line.dropFirst()
            if let first = rest.first, first.isWhitespace {
                rest = rest.dropFirst()
            }
            return stripLinks(String(rest).trimmingCharacters(in: .whitespaces))
        }
        let body = line.drop(while: { $0 == " " || $0 == "\t" })
        let indent = String(line[..<body.startIndex])
        var outLine = line
        if let first = body.first, first == "-" || first == "*" || first == "+" {
            let afterMarker = body.dropFirst()
            if let ws = afterMarker.first, ws.isWhitespace {
                let item = String(afterMarker.dropFirst()).trimmingCharacters(in: .whitespaces)
                var taskMatch: (Bool, String)? = nil
                for box in ["[ ]", "[x]", "[X]"] {
                    if item.hasPrefix(box) {
                        let remainder = String(item.dropFirst(box.count))
                        if remainder.isEmpty || remainder.first!.isWhitespace {
                            taskMatch = (box == "[ ]", remainder.trimmingCharacters(in: .whitespaces))
                            break
                        }
                    }
                }
                if let (open, r) = taskMatch {
                    outLine = "\(indent)\(open ? "\u{2610}" : "\u{2611}") \(r)"
                } else {
                    outLine = "\(indent)\u{2022} \(item)"
                }
            }
        }
        return stripLinks(outLine)
    }

    /// First lines preview string for lists.
    public static func preview(_ body: String) -> String {
        var lines: [String] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmedEnd = String(raw).replacingOccurrences(of: "[ \t]+$", with: "", options: .regularExpression)
            if trimmedEnd.hasPrefix("![") && trimmedEnd.contains("](att:") && trimmedEnd.hasSuffix(")") {
                continue
            }
            var aligned = trimmedEnd
            if aligned.hasPrefix(":-: ") {
                aligned = String(aligned.dropFirst(4))
            } else if aligned.hasPrefix("--: ") {
                aligned = String(aligned.dropFirst(4))
            }
            guard let pl = previewLine(aligned), !pl.trimmingCharacters(in: .whitespaces).isEmpty else {
                continue
            }
            lines.append(pl)
            if lines.count == 4 { break }
        }
        let joined = lines.joined(separator: "\n")
        return String(joined.prefix(240))
    }

    /// One tag normalized: trimmed, without leading '#', inner spaces as '-', max 40 chars.
    public static func normalizeTag(_ t: String) -> String? {
        var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") {
            s.removeFirst()
        }
        let parts = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        s = parts.joined(separator: "-")
        s = String(s.prefix(40))
        return s.isEmpty ? nil : s
    }

    /// Normalized, de-duplicated ignoring case (fold), first spelling wins.
    public static func normalizeTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for t in tags {
            guard let n = normalizeTag(t) else { continue }
            let f = fold(n)
            if seen.insert(f).inserted {
                out.append(n)
            }
        }
        return out
    }

    /// Cleans a filename to store: no path, no control characters, max 200 characters.
    public static func cleanName(_ name: String) -> String {
        let comps = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        let base = comps.last.map(String.init) ?? ""
        let filtered = base.filter { !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }
        return String(filtered.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Three-way merge of two lists keyed by `key`: ours, then what only theirs added since base.
    public static func merge3<T>(ours: [T], theirs: [T], base: [T], key: (T) -> String?) -> [T] {
        func has(_ list: [T], _ k: String) -> Bool {
            list.contains { key($0) == k }
        }
        var out: [T] = []
        for x in ours {
            if let k = key(x) {
                if has(theirs, k) || !has(base, k) {
                    out.append(x)
                }
            } else {
                out.append(x)
            }
        }
        for x in theirs {
            if let k = key(x) {
                if !has(out, k) && !has(ours, k) && !has(base, k) {
                    out.append(x)
                }
            }
        }
        return out
    }
}

/// Search snippet builder matching core-rs/src/session.rs.
public enum SnippetBuilder {
    private static let snippetBefore = 40
    private static let snippetAfter = 100

    private static func foldSpans(_ s: String) -> (String, [(Int, Int, Int, Int)]) {
        var out = ""
        var spans: [(Int, Int, Int, Int)] = []
        var byteIndex = 0
        for c in s {
            let startByte = out.utf8.count
            let folded = TextUtils.fold(String(c))
            out += folded
            let endByte = out.utf8.count
            let charLen = String(c).utf8.count
            spans.append((startByte, endByte, byteIndex, byteIndex + charLen))
            byteIndex += charLen
        }
        return (out, spans)
    }

    private static func matchRanges(_ s: String, words: [String]) -> [(Int, Int)] {
        let (folded, spans) = foldSpans(s)
        let foldedBytes = Array(folded.utf8)
        var hits: [(Int, Int)] = []
        for w in words where !w.isEmpty {
            let wBytes = Array(w.utf8)
            if wBytes.count > foldedBytes.count { continue }
            var idx = 0
            while idx <= foldedBytes.count - wBytes.count {
                var ok = true
                for k in 0..<wBytes.count {
                    if foldedBytes[idx + k] != wBytes[k] {
                        ok = false
                        break
                    }
                }
                if ok {
                    let a = idx
                    let b = idx + wBytes.count
                    if let first = spans.first(where: { $0.1 > a }),
                       let last = spans.reversed().first(where: { $0.0 < b }) {
                        hits.append((first.2, last.3))
                    }
                }
                idx += 1
            }
        }
        hits.sort { $0.0 < $1.0 }
        var merged: [(Int, Int)] = []
        for h in hits {
            if let last = merged.last, h.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, h.1)
            } else {
                merged.append(h)
            }
        }
        return merged
    }

    private static func cutAround(_ line: String, hit: (Int, Int), words: [String]) -> Snippet {
        var charOffsets: [(Int, Character)] = []
        var bIdx = 0
        for c in line {
            charOffsets.append((bIdx, c))
            bIdx += String(c).utf8.count
        }
        let first = charOffsets.firstIndex(where: { $0.0 >= hit.0 }) ?? 0
        let last = charOffsets.firstIndex(where: { $0.0 >= hit.1 }) ?? charOffsets.count
        var start = max(0, first - snippetBefore)
        if start > 0 {
            if let sp = charOffsets[start..<first].firstIndex(where: { $0.1.isWhitespace }) {
                start = sp + 1
            }
        }
        var end = min(charOffsets.count, last + snippetAfter)
        if end < charOffsets.count {
            if let sp = charOffsets[last..<end].lastIndex(where: { $0.1.isWhitespace }) {
                end = sp
            }
        }
        func byteAt(_ i: Int) -> Int {
            if i < charOffsets.count { return charOffsets[i].0 }
            return line.utf8.count
        }
        let lineUtf8 = Array(line.utf8)
        let body = String(bytes: lineUtf8[byteAt(start)..<byteAt(end)], encoding: .utf8)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let text = (start > 0 ? "\u{2026}" : "") + body + (end < charOffsets.count ? "\u{2026}" : "")
        let ranges = matchRanges(text, words: words)
        let tUtf8 = Array(text.utf8)
        func utf16Offset(_ b: Int) -> UInt32 {
            let prefixStr = String(bytes: tUtf8[0..<b], encoding: .utf8) ?? ""
            return UInt32(prefixStr.utf16.count)
        }
        var marks: [UInt32] = []
        for (a, b) in ranges {
            marks.append(utf16Offset(a))
            marks.append(utf16Offset(b))
        }
        return Snippet(text: text, marks: marks)
    }

    public static func build(title: String, body: String, words: [String]) -> Snippet? {
        let shown = TextUtils.fold(title + "\n" + TextUtils.preview(body))
        let hidden = words.filter { !shown.contains($0) }
        if hidden.isEmpty { return nil }
        for rawLine in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(rawLine).trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("![") && raw.contains("](att:") && raw.hasSuffix(")") {
                continue
            }
            var aligned = raw
            if aligned.hasPrefix(":-: ") {
                aligned = String(aligned.dropFirst(4))
            } else if aligned.hasPrefix("--: ") {
                aligned = String(aligned.dropFirst(4))
            }
            let shownLine = TextUtils.previewLine(aligned).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            var candidates: [String] = []
            if let s = shownLine { candidates.append(s) }
            candidates.append(raw)
            for line in candidates {
                if let hit = matchRanges(line, words: hidden).first {
                    return cutAround(line, hit: hit, words: words)
                }
            }
        }
        return nil
    }
}
