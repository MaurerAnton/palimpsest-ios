// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Stable key generator matching Doc.key().
public final class DocKeyGenerator {
    private var counter: Int64 = 0
    private let lock = NSLock()
    public static let shared = DocKeyGenerator()
    public init() {}
    public func next() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        return counter
    }
}

public struct FocusRequest: Equatable, Sendable {
    public let key: Int64
    public let offset: Int

    public init(key: Int64, offset: Int) {
        self.key = key
        self.offset = offset
    }
}

/// A block of an entry body as the editor sees it (text, photo, toggle, or table).
public enum DocBlock: Equatable, Sendable {
    case text(DocText)
    case photo(DocPhoto)
    case toggle(DocToggle)
    case table(DocTable)

    public var key: Int64 {
        switch self {
        case .text(let t): return t.key
        case .photo(let p): return p.key
        case .toggle(let t): return t.key
        case .table(let t): return t.key
        }
    }
}

public struct DocText: Equatable, Sendable {
    public var key: Int64
    public var text: String

    public init(key: Int64, text: String) {
        self.key = key
        self.text = text
    }
}

public struct DocPhoto: Equatable, Sendable {
    public var key: Int64
    public var id: String
    public var align: MdAlign
    public var size: MdSize
    /// Text beside the photo; only used when wraps is true.
    public var side: String

    public var wraps: Bool {
        size != .l && align != .center
    }

    public init(key: Int64, id: String, align: MdAlign, size: MdSize, side: String = "") {
        self.key = key
        self.id = id
        self.align = align
        self.size = size
        self.side = side
    }
}

public struct DocToggle: Equatable, Sendable {
    public var key: Int64
    public var summary: String
    public var body: String

    public init(key: Int64, summary: String, body: String) {
        self.key = key
        self.summary = summary
        self.body = body
    }
}

public struct DocTable: Equatable, Sendable {
    public var key: Int64
    /// Row 0 is the header; every row has `align.count` cells.
    public var cells: [[String]]
    public var align: [MdAlign]

    public var rows: Int { cells.count }
    public var cols: Int { align.count }

    public init(key: Int64, cells: [[String]], align: [MdAlign]) {
        self.key = key
        self.cells = cells
        self.align = align
    }

    public static func empty(key: Int64) -> DocTable {
        DocTable(
            key: key,
            cells: (0..<3).map { _ in [String](repeating: "", count: 2) },
            align: [.start, .start]
        )
    }

    public func setCell(row: Int, col: Int, text: String) -> DocTable {
        var copy = self
        if row >= 0 && row < copy.cells.count && col >= 0 && col < copy.cells[row].count {
            copy.cells[row][col] = text
        }
        return copy
    }

    public func addRow(at: Int) -> DocTable {
        var copy = self
        let idx = min(max(at, 1), copy.cells.count)
        copy.cells.insert([String](repeating: "", count: cols), at: idx)
        return copy
    }

    public func addCol(at: Int) -> DocTable {
        var copy = self
        let idx = min(max(at, 0), cols)
        copy.cells = copy.cells.map { row in
            var r = row
            r.insert("", at: min(idx, r.count))
            return r
        }
        copy.align.insert(.start, at: idx)
        return copy
    }

    public func removeRow(row: Int) -> DocTable {
        if row < 1 || row >= rows { return self }
        var copy = self
        copy.cells.remove(at: row)
        return copy
    }

    public func removeCol(col: Int) -> DocTable {
        if cols < 2 || col < 0 || col >= cols { return self }
        var copy = self
        copy.cells = copy.cells.map { row in
            var r = row
            if col < r.count { r.remove(at: col) }
            return r
        }
        copy.align.remove(at: col)
        return copy
    }

    public func setAlign(col: Int, to: MdAlign) -> DocTable {
        var copy = self
        if col >= 0 && col < copy.align.count {
            copy.align[col] = to
        }
        return copy
    }

    public func markdown() -> [String] {
        func row(_ cells: [String]) -> String {
            let escaped = cells.map { $0.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "\\|") }
            return "| " + escaped.joined(separator: " | ") + " |"
        }
        let delimiter = "|" + align.map { a -> String in
            switch a {
            case .start: return "---"
            case .center: return ":-:"
            case .end: return "--:"
            }
        }.joined(separator: "|") + "|"
        var out: [String] = []
        if !cells.isEmpty { out.append(row(cells[0])) }
        out.append(delimiter)
        if cells.count > 1 {
            for i in 1..<cells.count {
                out.append(row(cells[i]))
            }
        }
        return out
    }
}

/// Document structure operations matching Doc.kt (parse, serialize, insert, remove, move, update).
public enum Doc {
    private static let detailsOpenRegex = try! NSRegularExpression(
        pattern: #"^\s*<details(\s+open)?\s*>\s*(<summary>(.*)</summary>)?\s*$"#,
        options: [.caseInsensitive]
    )
    private static let summaryRegex = try! NSRegularExpression(
        pattern: #"^\s*<summary>(.*)</summary>\s*$"#,
        options: [.caseInsensitive]
    )
    private static let detailsCloseRegex = try! NSRegularExpression(
        pattern: #"^\s*</details>\s*$"#,
        options: [.caseInsensitive]
    )

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func matchesEntire(_ regex: NSRegularExpression, _ line: String) -> NSTextCheckingResult? {
        let ns = line as NSString
        let len = ns.length
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: len)) else { return nil }
        return m.range == NSRange(location: 0, length: len) ? m : nil
    }

    private static func group(_ m: NSTextCheckingResult, _ idx: Int, in line: String) -> String? {
        guard idx < m.numberOfRanges else { return nil }
        let r = m.range(at: idx)
        if r.location == NSNotFound { return nil }
        return (line as NSString).substring(with: r)
    }

    internal static func toggle(_ lines: [String], at: Int) -> (DocToggle, Int)? {
        guard at < lines.count, let open = matchesEntire(detailsOpenRegex, lines[at]) else { return nil }
        var i = at + 1
        let summary: String
        if open.range(at: 2).location != NSNotFound, let s = group(open, 3, in: lines[at]) {
            summary = s
        } else {
            guard i < lines.count, let sm = matchesEntire(summaryRegex, lines[i]), let s = group(sm, 1, in: lines[i]) else {
                return nil
            }
            i += 1
            summary = s
        }
        var depth = 1
        var code = false
        let start = i
        while i < lines.count {
            let line = lines[i]
            if Md.isFence(line) { code.toggle() }
            if !code {
                if matchesEntire(detailsOpenRegex, line) != nil { depth += 1 }
                if matchesEntire(detailsCloseRegex, line) != nil {
                    depth -= 1
                    if depth == 0 { break }
                }
            }
            i += 1
        }
        if i >= lines.count { return nil }
        var bodyLines = Array(lines[start..<i])
        if let first = bodyLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeFirst()
        }
        if let last = bodyLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeLast()
        }
        return (
            DocToggle(key: DocKeyGenerator.shared.next(), summary: unescape(summary).trimmingCharacters(in: .whitespaces), body: bodyLines.joined(separator: "\n")),
            i + 1
        )
    }

    public static func toggleMarkdown(_ t: DocToggle) -> [String] {
        let cleanSummary = escape(t.summary.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))
        let head = ["<details>", "<summary>\(cleanSummary)</summary>"]
        let body = t.body.replacingOccurrences(of: "\n+$", with: "", options: .regularExpression)
        return head + (body.isEmpty ? [] : ["", body]) + ["</details>"]
    }

    public static func parse(body: String) -> [DocBlock] {
        let lines = body.components(separatedBy: "\n")
        var out: [DocBlock] = []
        var textLines: [String] = []

        func flush() {
            out.append(.text(DocText(key: DocKeyGenerator.shared.next(), text: textLines.joined(separator: "\n"))))
            textLines.removeAll()
        }

        var i = 0
        var code = false
        while i < lines.count {
            if Md.isFence(lines[i]) { code.toggle() }
            if !code, let t = toggle(lines, at: i) {
                flush()
                out.append(.toggle(t.0))
                i = t.1
                continue
            }
            if !code, let tbl = Md.table(lines, at: i) {
                if case .table(let header, let align, let rows) = tbl.0 {
                    flush()
                    out.append(.table(DocTable(key: DocKeyGenerator.shared.next(), cells: [header] + rows, align: align)))
                    i = tbl.1
                    if i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        i += 1
                    }
                    continue
                }
            }
            guard let e = Md.embedInfo(lines[i]) else {
                textLines.append(lines[i])
                i += 1
                continue
            }
            flush()
            i += 1
            let photo = DocPhoto(key: DocKeyGenerator.shared.next(), id: e.id, align: e.align, size: e.size)
            if photo.wraps {
                var sideLines: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty { break }
                    if Md.parseEmbed(l) != nil { break }
                    sideLines.append(l)
                    i += 1
                }
                if i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    i += 1
                }
                var wrapped = photo
                wrapped.side = sideLines.joined(separator: "\n")
                out.append(.photo(wrapped))
            } else {
                out.append(.photo(photo))
            }
        }
        flush()
        return out
    }

    public static func serialize(_ blocks: [DocBlock]) -> String {
        var parts: [String] = []
        for (i, b) in blocks.enumerated() {
            switch b {
            case .text(let t):
                if !t.text.isEmpty { parts.append(t.text) }
            case .photo(let p):
                parts.append(Md.embedLine(id: p.id, align: p.align, size: p.size))
                if p.wraps {
                    let side = p.side.replacingOccurrences(of: "\n+$", with: "", options: .regularExpression)
                    if !side.isEmpty { parts.append(side) }
                    if i + 1 < blocks.count, case .text(let next) = blocks[i + 1], !next.text.isEmpty {
                        parts.append("")
                    }
                }
            case .table(let t):
                parts.append(contentsOf: t.markdown())
                if i + 1 < blocks.count, case .text(let next) = blocks[i + 1], !next.text.isEmpty {
                    parts.append("")
                }
            case .toggle(let t):
                parts.append(contentsOf: toggleMarkdown(t))
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func join(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public static func insert(_ blocks: [DocBlock], photo: DocBlock, textKey: Int64, offset: Int) -> [DocBlock] {
        guard let i = blocks.firstIndex(where: { $0.key == textKey }),
              case .text(let t) = blocks[i] else {
            return blocks
        }
        let at = min(max(offset, 0), t.text.count)
        let lineStart = at == 0 || t.text[t.text.index(t.text.startIndex, offsetBy: at - 1)] == "\n"
        let prefix = String(t.text.prefix(at))
        let headText = prefix.hasSuffix("\n") ? String(prefix.dropLast()) : prefix
        var suffix = String(t.text.dropFirst(at))
        if !lineStart && suffix.hasPrefix("\n") {
            suffix.removeFirst()
        }
        let head = DocBlock.text(DocText(key: t.key, text: headText))
        let tail = DocBlock.text(DocText(key: DocKeyGenerator.shared.next(), text: suffix))
        var out = Array(blocks[0..<i])
        out.append(head)
        out.append(photo)
        out.append(tail)
        out.append(contentsOf: blocks[(i + 1)...])
        return out
    }

    public static func remove(_ blocks: [DocBlock], key: Int64) -> [DocBlock] {
        guard let i = blocks.firstIndex(where: { $0.key == key }), i > 0, i + 1 < blocks.count else {
            return blocks
        }
        guard case .text(let before) = blocks[i - 1], case .text(let after) = blocks[i + 1] else {
            return blocks
        }
        var side = ""
        if case .photo(let p) = blocks[i], p.wraps {
            side = p.side
        }
        let merged = DocBlock.text(DocText(key: before.key, text: join(before.text, side, after.text)))
        var out = Array(blocks[0..<(i - 1)])
        out.append(merged)
        out.append(contentsOf: blocks[(i + 2)...])
        return out
    }

    public static func move(_ blocks: [DocBlock], key: Int64, textKey: Int64, offset: Int) -> [DocBlock] {
        guard let i = blocks.firstIndex(where: { $0.key == key }),
              case .photo(let p) = blocks[i],
              i > 0, i + 1 < blocks.count,
              case .text(let before) = blocks[i - 1],
              case .text(let after) = blocks[i + 1] else {
            return blocks
        }
        let rest = remove(blocks, key: key)
        guard i - 1 < rest.count, case .text(let merged) = rest[i - 1] else { return blocks }
        let targetKey: Int64
        let targetOff: Int
        if textKey == before.key {
            targetKey = before.key
            targetOff = offset
        } else if textKey == after.key {
            targetKey = merged.key
            targetOff = merged.text.count - after.text.count + offset
        } else {
            targetKey = textKey
            targetOff = offset
        }
        return insert(rest, photo: .photo(p), textKey: targetKey, offset: targetOff)
    }

    public static func update(_ blocks: [DocBlock], key: Int64, change: (DocPhoto) -> DocPhoto) -> [DocBlock] {
        guard let i = blocks.firstIndex(where: { $0.key == key }),
              case .photo(let p) = blocks[i] else {
            return blocks
        }
        var next = change(p)
        var out = blocks
        if p.wraps && !next.wraps && !p.side.isEmpty {
            if i + 1 < out.count, case .text(let after) = out[i + 1] {
                out[i + 1] = .text(DocText(key: after.key, text: join(p.side, after.text)))
            }
            next.side = ""
        } else if !next.wraps {
            next.side = ""
        }
        out[i] = .photo(next)
        return out
    }

    public static func updateToggle(_ blocks: [DocBlock], key: Int64, change: (DocToggle) -> DocToggle) -> [DocBlock] {
        blocks.map { b in
            if b.key == key, case .toggle(let t) = b { return .toggle(change(t)) }
            return b
        }
    }

    public static func unwrap(_ blocks: [DocBlock], key: Int64) -> (blocks: [DocBlock], focus: FocusRequest?) {
        guard let i = blocks.firstIndex(where: { $0.key == key }),
              case .toggle(let t) = blocks[i],
              i > 0, i + 1 < blocks.count,
              case .text(let before) = blocks[i - 1],
              case .text(let after) = blocks[i + 1] else {
            return (blocks, nil)
        }
        let merged = DocBlock.text(DocText(key: before.key, text: join(before.text, t.summary, t.body, after.text)))
        let at = before.text.isEmpty ? 0 : before.text.count + 1
        var out = Array(blocks[0..<(i - 1)])
        out.append(merged)
        out.append(contentsOf: blocks[(i + 2)...])
        return (out, FocusRequest(key: before.key, offset: at))
    }

    public static func updateTable(_ blocks: [DocBlock], key: Int64, change: (DocTable) -> DocTable) -> [DocBlock] {
        blocks.map { b in
            if b.key == key, case .table(let t) = b { return .table(change(t)) }
            return b
        }
    }

    public static func setText(_ blocks: [DocBlock], key: Int64, text: String) -> [DocBlock] {
        blocks.map { b in
            if b.key == key, case .text(let t) = b { return .text(DocText(key: t.key, text: text)) }
            return b
        }
    }

    public static func setSide(_ blocks: [DocBlock], key: Int64, side: String) -> (blocks: [DocBlock], movedToKey: Int64?) {
        guard let i = blocks.firstIndex(where: { $0.key == key }),
              case .photo(let p) = blocks[i] else {
            return (blocks, nil)
        }
        var out = blocks
        if let cut = side.range(of: "\n\n") {
            let firstPart = String(side[..<cut.lowerBound])
            let overflow = String(side[cut.upperBound...])
            if i + 1 < out.count, case .text(let after) = out[i + 1] {
                out[i] = .photo(DocPhoto(key: p.key, id: p.id, align: p.align, size: p.size, side: firstPart))
                out[i + 1] = .text(DocText(key: after.key, text: overflow.isEmpty ? after.text : join(overflow, after.text)))
                return (out, after.key)
            }
        }
        out[i] = .photo(DocPhoto(key: p.key, id: p.id, align: p.align, size: p.size, side: side))
        return (out, nil)
    }

    public static func embeddedIds(_ blocks: [DocBlock]) -> Set<String> {
        var out: Set<String> = []
        for b in blocks {
            if case .photo(let p) = b {
                out.insert(p.id)
            }
        }
        return out
    }
}
