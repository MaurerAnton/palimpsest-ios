// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Markdown links between entries and folders (ported from Links.kt).
public enum Links {
    private static let linkRegex = try! NSRegularExpression(
        pattern: #"\[([^\]\n]*)\]\((note|folder):([0-9a-f]{32})\)"#
    )

    /// IDs linked from `text`, in order, without repeats.
    public static func targets(_ text: String) -> [String] {
        let ns = text as NSString
        let matches = linkRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var out: [String] = []
        for m in matches {
            let id = ns.substring(with: m.range(at: 3))
            if seen.insert(id).inserted {
                out.append(id)
            }
        }
        return out
    }

    /// A link that fits in Markdown: no brackets or line breaks in the label.
    public static func link(label: String, folder: Bool, id: String) -> String {
        var clean = label
            .replacingOccurrences(of: #"[\[\]\n]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if clean.isEmpty { clean = "\u{2026}" }
        return "[\(clean)](\(folder ? "folder" : "note"):\(id))"
    }

    /// `text` with a link to `id` on a line of its own at the end.
    public static func append(_ text: String, label: String, folder: Bool, id: String) -> String {
        let trimmed = text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        let prefix = trimmed.isEmpty ? "" : "\(trimmed)\n\n"
        return prefix + link(label: label, folder: folder, id: id)
    }

    /// Removes every link to `id`; a link alone on its line goes with the line.
    public static func remove(_ text: String, id: String) -> String {
        let oneRegex = try! NSRegularExpression(pattern: "\\[([^\\]\\n]*)\\]\\((?:note|folder):\(id)\\)")
        let keptLines = text.components(separatedBy: "\n").filter { rawLine in
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            guard let m = oneRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else {
                return true
            }
            return m.range != NSRange(location: 0, length: ns.length)
        }
        var result = ""
        for (idx, line) in keptLines.enumerated() {
            var processed = line
            let ns = processed as NSString
            let matches = oneRegex.matches(in: processed, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = ""
                var at = 0
                for m in matches {
                    if m.range.location > at {
                        out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                    }
                    out += ns.substring(with: m.range(at: 1))
                    at = m.range.location + m.range.length
                }
                if at < ns.length {
                    out += ns.substring(from: at)
                }
                processed = out
            }
            if idx > 0 { result += "\n" }
            result += processed
        }
        result = result
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        return result
    }

    /// Folder links as plain words, for files outside the app.
    public static func unlinkFolders(_ text: String) -> String {
        let regex = try! NSRegularExpression(pattern: #"\[([^\]\n]*)\]\(folder:[0-9a-f]{32}\)"#)
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out = ""
        var at = 0
        for m in matches {
            if m.range.location > at {
                out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            }
            out += ns.substring(with: m.range(at: 1))
            at = m.range.location + m.range.length
        }
        if at < ns.length {
            out += ns.substring(from: at)
        }
        return out
    }
}

/// What a node in the graph stands for.
public enum NodeKind: String, Codable, Hashable, Equatable, Sendable {
    case note = "NOTE"
    case diary = "DIARY"
    case todo = "Todo"
    case folder = "FOLDER"
}

/// An entry or folder shown in link lists and graph.
public struct GNode: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let kind: NodeKind

    public var isFolder: Bool { kind == .folder }

    public init(id: String, title: String, kind: NodeKind) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}

extension EntryKind {
    public var nodeKind: NodeKind {
        switch self {
        case .note: return .note
        case .diary: return .diary
        case .todo: return .todo
        }
    }
}

/// What the insert menu ("/" or "+") offers (ported from Insert.kt).
public enum InsertItem: String, CaseIterable, Equatable, Sendable {
    case h1, h2, h3
    case bullets, numbers, tasks, toggle, quote, table, code, formula, divider
    case noteLink, webLink, date
    case photo, camera, video, file, voice

    public var label: String {
        switch self {
        case .h1: return "Heading 1"
        case .h2: return "Heading 2"
        case .h3: return "Heading 3"
        case .bullets: return "Bulleted list"
        case .numbers: return "Numbered list"
        case .tasks: return "Checklist"
        case .toggle: return "Toggle"
        case .quote: return "Quote"
        case .table: return "Table"
        case .code: return "Code block"
        case .formula: return "Formula"
        case .divider: return "Divider"
        case .noteLink: return "Link to entry"
        case .webLink: return "Web link"
        case .date: return "Today's date"
        case .photo: return "Photo from library"
        case .camera: return "Take photo"
        case .video: return "Video"
        case .file: return "File"
        case .voice: return "Voice note"
        }
    }

    public var keys: String {
        switch self {
        case .h1: return "h1 heading title"
        case .h2: return "h2 heading subtitle"
        case .h3: return "h3 heading"
        case .bullets: return "bullet list ul"
        case .numbers: return "numbered list ol"
        case .tasks: return "todo task checkbox check"
        case .toggle: return "toggle details collapse fold spoiler"
        case .quote: return "quote blockquote citation"
        case .table: return "table grid"
        case .code: return "code fence snippet"
        case .formula: return "math formula latex equation"
        case .divider: return "divider hr line rule separator"
        case .noteLink: return "link note page mention entry"
        case .webLink: return "link url web"
        case .date: return "date today"
        case .photo: return "photo image picture gallery"
        case .camera: return "camera photo"
        case .video: return "video movie clip"
        case .file: return "file document pdf attach"
        case .voice: return "voice audio record mic"
        }
    }

    public var glyph: String {
        switch self {
        case .h1: return "H1"
        case .h2: return "H2"
        case .h3: return "H3"
        case .table: return "\u{25A6}"
        case .formula: return "\u{2211}"
        default: return "\u{2022}"
        }
    }

    public func matches(query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        let l = label.lowercased()
        if l.hasPrefix(q) { return true }
        if l.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return true }
        return keys.split(separator: " ").contains(where: { $0.hasPrefix(q) })
    }

    public static func filtered(_ query: String) -> [InsertItem] {
        allCases.filter { $0.matches(query: query) }
    }
}

/// Active tag filters in a search query (`#tag` words, lower-cased).
public func activeTags(_ query: String) -> Set<String> {
    var out: Set<String> = []
    for part in query.split(separator: " ", omittingEmptySubsequences: true) {
        let s = String(part)
        if s.hasPrefix("#") && s.count > 1 {
            out.insert(String(s.dropFirst()).lowercased())
        }
    }
    return out
}

/// Folders in a tree list, depth-first.
public extension Array where Element == Folder {
    func subtree(_ id: String) -> Set<String> {
        guard let i = firstIndex(where: { $0.folderId == id }) else { return [] }
        let depth = self[i].depth
        var out: Set<String> = [id]
        for j in (i + 1)..<count {
            if self[j].depth <= depth { break }
            out.insert(self[j].folderId)
        }
        return out
    }

    func path(_ id: String?) -> [Folder] {
        guard let id = id else { return [] }
        let byId = Dictionary(uniqueKeysWithValues: map { ($0.folderId, $0) })
        var chain: [Folder] = []
        var cur = byId[id]
        var seen: Set<String> = []
        while let f = cur, seen.insert(f.folderId).inserted {
            chain.append(f)
            cur = f.parentId.flatMap { byId[$0] }
        }
        return chain.reversed()
    }
}
