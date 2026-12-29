// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum MdAlign: String, Codable, Equatable, Sendable {
    case start = "START"
    case center = "CENTER"
    case end = "END"

    public init(prefix: String?) {
        switch prefix {
        case ":-:": self = .center
        case "--:": self = .end
        default: self = .start
        }
    }
}

public enum MdSize: String, Codable, Equatable, Sendable {
    case s = "S"
    case m = "M"
    case l = "L"

    public var fraction: Double {
        switch self {
        case .s: return 0.38
        case .m: return 0.62
        case .l: return 1.0
        }
    }
}

/// Block-level Markdown subset matching Markdown.kt.
public enum MdBlock: Equatable, Sendable {
    case heading(level: Int, text: String, align: MdAlign)
    case paragraph(text: String, align: MdAlign, indent: Int)
    case embed(id: String, align: MdAlign, size: MdSize)
    case bullet(indent: Int, text: String)
    case numbered(indent: Int, number: String, text: String)
    case task(indent: Int, checked: Bool, text: String, line: Int)
    case quote(text: String)
    case code(text: String, lang: String)
    case table(header: [String], align: [MdAlign], rows: [[String]])
    case math(tex: String)
    case rule
}

/// Inline token parsed from Markdown lines.
public enum MdInlineToken: Equatable, Sendable {
    case text(String)
    case code(String)
    case bold(String)
    case strike(String)
    case italic(String)
    case link(label: String, url: String)
    case url(String)
    case formula(String)
}

/// Core Markdown parser matching Markdown.kt.
public enum Md {
    public static func alignOf(prefix: String?) -> MdAlign {
        MdAlign(prefix: prefix)
    }

    public static func embedLine(id: String, align: MdAlign = .center, size: MdSize = .l) -> String {
        let a: String
        switch align {
        case .start: a = "left"
        case .center: a = "center"
        case .end: a = "right"
        }
        return "![\(a) \(size.rawValue.lowercased())](att:\(id))"
    }

    private static let embedRegex = try! NSRegularExpression(
        pattern: #"^!\[(left|center|right)?(?:\s+(s|m|l))?\]\(att:([0-9a-f]{32})\)\s*$"#
    )
    private static let headingRegex = try! NSRegularExpression(pattern: #"^(#{1,3})\s+(.*)$"#)
    private static let alignRegex = try! NSRegularExpression(pattern: #"^(:-:|--:)\s"#)
    private static let taskRegex = try! NSRegularExpression(pattern: #"^(\s*)[-*+]\s+\[([ xX])\](?:\s+(.*))?$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+])\s+(.*)$"#)
    private static let numberedRegex = try! NSRegularExpression(pattern: #"^(\s*)(\d{1,9})([.)])\s+(.*)$"#)
    private static let quoteRegex = try! NSRegularExpression(pattern: #"^>\s?(.*)$"#)
    private static let ruleRegex = try! NSRegularExpression(pattern: #"^\s*([-*_])(\s*\1){2,}\s*$"#)
    private static let tableDelimiterRegex = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)
    private static let displayMathRegex = try! NSRegularExpression(pattern: #"^\s*\$\$(.+)\$\$\s*$"#)
    private static let mathFenceRegex = try! NSRegularExpression(pattern: #"^\s*\$\$\s*$"#)
    private static let fenceLangRegex = try! NSRegularExpression(pattern: #"^\s*```\s*([\w+#.-]*)"#)
    private static let tableSplitRegex = try! NSRegularExpression(pattern: #"(?<!\\)\|"#)

    public static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }

    public static func parseEmbed(_ line: String) -> MdBlock? {
        guard let m = firstMatch(embedRegex, in: line) else { return nil }
        let alignStr = group(m, 1, in: line) ?? ""
        let sizeStr = group(m, 2, in: line) ?? ""
        let id = group(m, 3, in: line) ?? ""
        let align: MdAlign
        switch alignStr {
        case "left": align = .start
        case "right": align = .end
        default: align = .center
        }
        let size: MdSize
        switch sizeStr {
        case "s": size = .s
        case "m": size = .m
        default: size = .l
        }
        return .embed(id: id, align: align, size: size)
    }

    public static func embedInfo(_ line: String) -> (id: String, align: MdAlign, size: MdSize)? {
        guard case .embed(let id, let align, let size) = parseEmbed(line) else { return nil }
        return (id, align, size)
    }

    public static func tableCells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        let ns = t as NSString
        let matches = tableSplitRegex.matches(in: t, range: NSRange(location: 0, length: ns.length))
        var parts: [String] = []
        var lastEnd = 0
        for m in matches {
            parts.append(ns.substring(with: NSRange(location: lastEnd, length: m.range.location - lastEnd)))
            lastEnd = m.range.location + m.range.length
        }
        parts.append(ns.substring(from: lastEnd))
        return parts.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|") }
    }

    public static func table(_ lines: [String], at: Int) -> (MdBlock, Int)? {
        guard at + 1 < lines.count else { return nil }
        let headerLine = lines[at]
        let delimiterLine = lines[at + 1]
        guard headerLine.contains("|"), delimiterLine.contains("|") else { return nil }
        guard matchesEntire(tableDelimiterRegex, in: delimiterLine) else { return nil }
        let header = tableCells(headerLine)
        let delimiter = tableCells(delimiterLine)
        guard header.count == delimiter.count else { return nil }
        let align = delimiter.map { cell -> MdAlign in
            if cell.hasPrefix(":") && cell.hasSuffix(":") { return .center }
            if cell.hasSuffix(":") { return .end }
            return .start
        }
        var rows: [[String]] = []
        var i = at + 2
        while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty && lines[i].contains("|") {
            let cells = tableCells(lines[i])
            var padded = [String](repeating: "", count: header.count)
            for c in 0..<min(cells.count, header.count) {
                padded[c] = cells[c]
            }
            rows.append(padded)
            i += 1
        }
        return (.table(header: header, align: align, rows: rows), i)
    }

    public static func parse(_ body: String) -> [MdBlock] {
        parseLines(body).blocks
    }

    public static func parseLines(_ body: String) -> (blocks: [MdBlock], starts: [Int]) {
        let lines = body.components(separatedBy: "\n")
        var out: [MdBlock] = []
        var starts: [Int] = []
        var para = ""
        var paraAlign: MdAlign = .start
        var paraIndent = 0
        var paraStart = 0
        var at = 0

        func add(_ b: MdBlock) {
            out.append(b)
            starts.append(at)
        }

        func flush() {
            if !para.isEmpty {
                out.append(.paragraph(text: para, align: paraAlign, indent: paraIndent))
                starts.append(paraStart)
            }
            para = ""
            paraAlign = .start
            paraIndent = 0
        }

        func appendParagraph(_ text: String, align: MdAlign, indent: Int) {
            if !para.isEmpty && (paraAlign != align || paraIndent != indent) {
                flush()
            }
            if para.isEmpty {
                paraStart = at
            } else {
                para += "\n"
            }
            para += text
            paraAlign = align
            paraIndent = indent
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            at = i

            if isFence(line) {
                flush()
                let lang: String
                if let m = firstMatch(fenceLangRegex, in: line), let raw = group(m, 1, in: line) {
                    lang = raw.lowercased()
                } else {
                    lang = ""
                }
                var code = ""
                i += 1
                while i < lines.count && !isFence(lines[i]) {
                    if !code.isEmpty { code += "\n" }
                    code += lines[i]
                    i += 1
                }
                add(.code(text: code, lang: lang))
                i += 1
                continue
            }

            if let tbl = table(lines, at: i) {
                flush()
                add(tbl.0)
                i = tbl.1
                continue
            }

            if let m = firstMatch(displayMathRegex, in: line), let tex = group(m, 1, in: line) {
                flush()
                add(.math(tex: tex.trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }

            if matchesEntire(mathFenceRegex, in: line) {
                if let close = (i + 1..<lines.count).first(where: { matchesEntire(mathFenceRegex, in: lines[$0]) }) {
                    flush()
                    let tex = lines[(i + 1)..<close].joined(separator: "\n").trimmingCharacters(in: .whitespaces)
                    add(.math(tex: tex))
                    i = close + 1
                    continue
                }
            }

            if let embed = parseEmbed(line) {
                flush()
                add(embed)
                i += 1
                continue
            }

            var align: MdAlign = .start
            var text = line
            if let alignMatch = firstMatch(alignRegex, in: line) {
                let prefix = group(alignMatch, 1, in: line)
                align = MdAlign(prefix: prefix)
                _ = alignMatch
                text = String(line.dropFirst(4))
            }

            if let hm = firstMatch(headingRegex, in: text),
               let hashes = group(hm, 1, in: text),
               let hText = group(hm, 2, in: text) {
                flush()
                add(.heading(level: hashes.count, text: hText, align: align))
                i += 1
                continue
            }

            if align != .start && !text.trimmingCharacters(in: .whitespaces).isEmpty {
                appendParagraph(text, align: align, indent: 0)
                i += 1
                continue
            }

            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
                i += 1
                continue
            }

            if matchesEntire(ruleRegex, in: line) {
                flush()
                add(.rule)
                i += 1
                continue
            }

            if let tm = firstMatch(taskRegex, in: line),
               let ws = group(tm, 1, in: line),
               let mark = group(tm, 2, in: line) {
                flush()
                let textVal = group(tm, 3, in: line) ?? ""
                add(.task(indent: ws.count / 2, checked: mark != " ", text: textVal, line: i))
                i += 1
                continue
            }

            if let bm = firstMatch(bulletRegex, in: line),
               let ws = group(bm, 1, in: line),
               let textVal = group(bm, 3, in: line) {
                flush()
                add(.bullet(indent: ws.count / 2, text: textVal))
                i += 1
                continue
            }

            if let nm = firstMatch(numberedRegex, in: line),
               let ws = group(nm, 1, in: line),
               let num = group(nm, 2, in: line),
               let textVal = group(nm, 4, in: line) {
                flush()
                add(.numbered(indent: ws.count / 2, number: num, text: textVal))
                i += 1
                continue
            }

            if let qm = firstMatch(quoteRegex, in: line),
               let qText = group(qm, 1, in: line) {
                flush()
                if let last = out.last, case .quote(let prev) = last {
                    out[out.count - 1] = .quote(text: prev + "\n" + qText)
                } else {
                    add(.quote(text: qText))
                }
                i += 1
                continue
            }

            let lead = line.prefix(while: { $0 == " " || $0 == "\t" })
            let spaces = lead.filter { $0 == " " }.count
            let tabs = lead.filter { $0 == "\t" }.count
            let indent = (spaces + 2 * tabs) / 2
            let stripped = indent > 0 ? String(line.dropFirst(lead.count)) : line
            appendParagraph(stripped, align: .start, indent: indent)
            i += 1
        }
        flush()
        return (out, starts)
    }

    /// Ticks or unticks the task checkbox on source line `line`.
    public static func toggleTask(body: String, line: Int) -> String {
        var lines = body.components(separatedBy: "\n")
        guard line >= 0 && line < lines.count, let tm = firstMatch(taskRegex, in: lines[line]) else {
            return body
        }
        let markRange = tm.range(at: 2)
        guard markRange.location != NSNotFound else { return body }
        let ns = lines[line] as NSString
        let current = ns.substring(with: markRange)
        let updated = (lines[line] as NSString).replacingCharacters(in: markRange, with: current == " " ? "x" : " ")
        lines[line] = updated
        return lines.joined(separator: "\n")
    }

    public static func wordCount(_ text: String) -> Int {
        let regex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    public static func findTerms(_ query: String) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for part in query.split(separator: " ", omittingEmptySubsequences: true) {
            let s = String(part)
            if s.hasPrefix("#") { continue }
            let f = foldSameLength(s)
            if seen.insert(f).inserted {
                out.append(f)
            }
        }
        return out
    }

    /// Case and Cyrillic yo/ye insensitive fold preserving UTF-16 character length.
    public static func foldSameLength(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.lowercased().unicodeScalars {
            if scalar.value == 0x0451 {
                out.unicodeScalars.append(Unicode.Scalar(0x0435)!)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    public static func findRanges(_ text: String, terms: [String]) -> [Range<Int>] {
        if terms.isEmpty || text.isEmpty { return [] }
        let folded = foldSameLength(text)
        let nsFolded = folded as NSString
        var hits: [Range<Int>] = []
        for term in terms where !term.isEmpty {
            let termLen = (term as NSString).length
            var searchStart = 0
            while searchStart <= nsFolded.length - termLen {
                let r = nsFolded.range(of: term, options: [], range: NSRange(location: searchStart, length: nsFolded.length - searchStart))
                if r.location == NSNotFound { break }
                hits.append(r.location..<(r.location + r.length))
                searchStart = r.location + 1
            }
        }
        hits.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for h in hits {
            if let last = merged.last, h.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, h.upperBound)
            } else {
                merged.append(h)
            }
        }
        return merged
    }

    public static func countMatches(_ text: String, terms: [String]) -> Int {
        findRanges(text, terms: terms).count
    }

    /// Parses inline tokens from a line (earliest match wins, matching Markdown.kt INLINE regex).
    public static func parseInline(_ text: String) -> [MdInlineToken] {
        let pattern =
            "`([^`\\n]+)`" +
            "|\\*\\*(.+?)\\*\\*" +
            "|__(.+?)__" +
            "|~~(.+?)~~" +
            "|\\*(?![\\s*])(.+?)(?<![\\s*])\\*" +
            "|(?<![\\p{L}\\p{N}_])_(?![\\s_])(.+?)(?<![\\s_])_(?![\\p{L}\\p{N}_])" +
            "|\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)" +
            "|(https?://[^\\s<>()]+[^\\s<>().,;:!?'\"])" +
            "|(?<![\\\\$\\p{L}\\p{N}])\\$(?![\\s$])([^$\\n]+?)(?<!\\s)\\\\?\\$(?![\\p{N}$])"
        // Use safe expression without optional backslash inside dollar syntax:
        let safePattern =
            "`([^`\\n]+)`" +
            "|\\*\\*(.+?)\\*\\*" +
            "|__(.+?)__" +
            "|~~(.+?)~~" +
            "|\\*(?![\\s*])(.+?)(?<![\\s*])\\*" +
            "|(?<![\\p{L}\\p{N}_])_(?![\\s_])(.+?)(?<![\\s_])_(?![\\p{L}\\p{N}_])" +
            "|\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)" +
            "|(https?://[^\\s<>()]+[^\\s<>().,;:!?'\"])" +
            "|(?<![\\\\$\\p{L}\\p{N}])\\$(?![\\s$])([^$\\n]+?)(?<![\\s\\\\])\\$(?![\\p{N}$])"
        _ = pattern
        guard let regex = inlineRegexCached(safePattern) else {
            return [.text(text)]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [MdInlineToken] = []
        var at = 0
        for m in matches {
            if m.range.location > at {
                out.append(.text(ns.substring(with: NSRange(location: at, length: m.range.location - at))))
            }
            func grp(_ idx: Int) -> String? {
                let r = m.range(at: idx)
                if r.location == NSNotFound { return nil }
                return ns.substring(with: r)
            }
            if let g1 = grp(1) {
                out.append(.code(g1))
            } else if let g2 = grp(2) {
                out.append(.bold(g2))
            } else if let g3 = grp(3) {
                out.append(.bold(g3))
            } else if let g4 = grp(4) {
                out.append(.strike(g4))
            } else if let g5 = grp(5) {
                out.append(.italic(g5))
            } else if let g6 = grp(6) {
                out.append(.italic(g6))
            } else if let g7 = grp(7), let g8 = grp(8) {
                out.append(.link(label: g7, url: g8))
            } else if let g9 = grp(9) {
                out.append(.url(g9))
            } else if let g10 = grp(10) {
                out.append(.formula(g10))
            }
            at = m.range.location + m.range.length
        }
        if at < ns.length {
            out.append(.text(ns.substring(from: at)))
        }
        return out
    }

    private static var inlineCache: [String: NSRegularExpression] = [:]
    private static func inlineRegexCached(_ pattern: String) -> NSRegularExpression? {
        if let r = inlineCache[pattern] { return r }
        guard let r = try? NSRegularExpression(pattern: pattern) else { return nil }
        inlineCache[pattern] = r
        return r
    }

    public static func isDisplayMathLine(_ line: String) -> String? {
        guard let m = firstMatch(displayMathRegex, in: line), let tex = group(m, 1, in: line) else { return nil }
        return tex.trimmingCharacters(in: .whitespaces)
    }

    public static func isMathFence(_ line: String) -> Bool {
        matchesEntire(mathFenceRegex, in: line)
    }

    public static func headingParts(_ line: String) -> (level: Int, text: String)? {
        guard let m = firstMatch(headingRegex, in: line),
              let h = group(m, 1, in: line),
              let t = group(m, 2, in: line) else { return nil }
        return (h.count, t)
    }

    public static func previewFormulas(_ preview: String) -> [String] {
        let lines = preview.components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let d = isDisplayMathLine(line) {
                out.append(d)
            } else if isMathFence(line) {
                if let close = (i + 1..<lines.count).first(where: { isMathFence(lines[$0]) }) {
                    out.append(lines[(i + 1)..<close].joined(separator: " ").trimmingCharacters(in: .whitespaces))
                    i = close
                }
            } else {
                for tok in parseInline(line) {
                    if case .formula(let f) = tok { out.append(f) }
                }
            }
            i += 1
        }
        return out
    }

    /// Plain-text rendering of a preview (for titles, labels, sorting).
    public static func previewPlain(_ preview: String) -> String {
        let lines = preview.components(separatedBy: "\n")
        var outLines: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let d = isDisplayMathLine(line) {
                outLines.append(d)
            } else if isMathFence(line) {
                if let close = (i + 1..<lines.count).first(where: { isMathFence(lines[$0]) }) {
                    outLines.append(lines[(i + 1)..<close].joined(separator: " "))
                    i = close
                }
            } else if let hp = headingParts(line) {
                outLines.append(stripInlineMarkers(hp.text))
            } else {
                outLines.append(stripInlineMarkers(line))
            }
            i += 1
        }
        return outLines.joined(separator: "\n")
    }

    private static func stripInlineMarkers(_ text: String) -> String {
        let tokens = parseInline(text)
        var out = ""
        for tok in tokens {
            switch tok {
            case .text(let s): out += s
            case .code(let s): out += s
            case .bold(let s): out += stripInlineMarkers(s)
            case .strike(let s): out += stripInlineMarkers(s)
            case .italic(let s): out += stripInlineMarkers(s)
            case .link(let label, _): out += stripInlineMarkers(label)
            case .url(let u): out += u
            case .formula(let f): out += f
            }
        }
        return out
    }

    // MARK: - Regex helpers

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func matchesEntire(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        let len = ns.length
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: len))?.range == NSRange(location: 0, length: len)
    }

    private static func group(_ m: NSTextCheckingResult, _ idx: Int, in text: String) -> String? {
        guard idx < m.numberOfRanges else { return nil }
        let r = m.range(at: idx)
        if r.location == NSNotFound { return nil }
        return (text as NSString).substring(with: r)
    }
}
