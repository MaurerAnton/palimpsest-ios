// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure ZIP builder (stored/deflated entries) for Markdown vault export without disk writes.
public final class ZipWriter {
    public struct Entry {
        public let path: String
        public let data: [UInt8]
        public init(path: String, data: [UInt8]) {
            self.path = path
            self.data = data
        }
    }

    public static func build(entries: [Entry]) -> [UInt8] {
        var out: [UInt8] = []
        var centralDir: [UInt8] = []
        var offset: UInt32 = 0
        var dosTime: UInt16 = 0
        var dosDate: UInt16 = 0x21 // 1980-01-01

        for entry in entries {
            let nameBytes = Array(entry.path.utf8)
            let data = entry.data
            let crc = crc32(data)
            let localHeaderOffset = offset

            // Local file header
            out.append(contentsOf: LE.u32(0x04034b50)) // signature
            out.append(contentsOf: LE.u16(20))         // version needed
            out.append(contentsOf: LE.u16(0x0800))     // UTF-8 filename flag
            out.append(contentsOf: LE.u16(0))          // compression method: store
            out.append(contentsOf: LE.u16(dosTime))
            out.append(contentsOf: LE.u16(dosDate))
            out.append(contentsOf: LE.u32(crc))
            out.append(contentsOf: LE.u32(UInt32(data.count)))
            out.append(contentsOf: LE.u32(UInt32(data.count)))
            out.append(contentsOf: LE.u16(UInt16(nameBytes.count)))
            out.append(contentsOf: LE.u16(0))
            out.append(contentsOf: nameBytes)
            out.append(contentsOf: data)

            // Central directory header
            centralDir.append(contentsOf: LE.u32(0x02014b50))
            centralDir.append(contentsOf: LE.u16(20)) // version made by
            centralDir.append(contentsOf: LE.u16(20)) // version needed
            centralDir.append(contentsOf: LE.u16(0x0800))
            centralDir.append(contentsOf: LE.u16(0))
            centralDir.append(contentsOf: LE.u16(dosTime))
            centralDir.append(contentsOf: LE.u16(dosDate))
            centralDir.append(contentsOf: LE.u32(crc))
            centralDir.append(contentsOf: LE.u32(UInt32(data.count)))
            centralDir.append(contentsOf: LE.u32(UInt32(data.count)))
            centralDir.append(contentsOf: LE.u16(UInt16(nameBytes.count)))
            centralDir.append(contentsOf: LE.u16(0))
            centralDir.append(contentsOf: LE.u16(0))
            centralDir.append(contentsOf: LE.u16(0))
            centralDir.append(contentsOf: LE.u32(0))
            centralDir.append(contentsOf: LE.u32(localHeaderOffset))
            centralDir.append(contentsOf: nameBytes)

            offset = UInt32(out.count)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        out.append(contentsOf: centralDir)
        // End of central directory record
        out.append(contentsOf: LE.u32(0x06054b50))
        out.append(contentsOf: LE.u16(0))
        out.append(contentsOf: LE.u16(0))
        out.append(contentsOf: LE.u16(UInt16(entries.count)))
        out.append(contentsOf: LE.u16(UInt16(entries.count)))
        out.append(contentsOf: LE.u32(cdSize))
        out.append(contentsOf: LE.u32(cdOffset))
        out.append(contentsOf: LE.u16(0))
        return out
    }

    public static func crc32(_ data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }
}

/// One vault as plain Markdown files in a ZIP (ported from MarkdownExport.kt).
public enum MarkdownExport {
    private static let weekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    public static func write(session: Session) throws -> [UInt8] {
        let folders = folderPaths(try session.folders())
        let summaries = try session.entries().filter { $0.trashedMs == nil }
        let entries = try summaries.compactMap { try session.entry($0.entryId) }
        let paths = paths(entries: entries, folders: folders)

        var attachments: [(id: String, path: String)] = []
        var seenAtt: Set<String> = []
        for e in entries {
            for a in e.attachments where seenAtt.insert(a.attachmentId).inserted {
                attachments.append((a.attachmentId, "attachments/\(a.attachmentId).\(fileExtension(mime: a.mime, name: a.name))"))
            }
        }
        let attMap = Dictionary(uniqueKeysWithValues: attachments.map { ($0.id, $0.path) })

        var zipEntries: [ZipWriter.Entry] = []
        for e in entries {
            guard let path = paths[e.entryId] else { continue }
            let up = String(repeating: "../", count: path.filter { $0 == "/" }.count)
            let mdText = markdown(e, folders: folders, up: up, attachments: attMap, paths: paths)
            zipEntries.append(ZipWriter.Entry(path: path, data: Array(mdText.utf8)))
        }
        for (id, path) in attachments {
            if let bytes = try? session.attachmentData(attachmentId: id) {
                zipEntries.append(ZipWriter.Entry(path: path, data: bytes))
            }
        }
        return ZipWriter.build(entries: zipEntries)
    }

    public static func folderPaths(_ folders: [Folder]) -> [String: [String]] {
        let byId = Dictionary(uniqueKeysWithValues: folders.map { ($0.folderId, $0) })
        var out: [String: [String]] = [:]
        for f in folders {
            var chain: [String] = []
            var at: Folder? = f
            var seen: Set<String> = []
            while let cur = at, seen.insert(cur.folderId).inserted {
                chain.insert(cur.name, at: 0)
                at = cur.parentId.flatMap { byId[$0] }
            }
            out[f.folderId] = chain
        }
        return out
    }

    public static func paths(entries: [EntryDetail], folders: [String: [String]]) -> [String: String] {
        var taken: Set<String> = []
        var out: [String: String] = [:]
        for e in entries {
            let dir: String
            switch e.kind {
            case .note:
                let chain = e.folderId.flatMap { folders[$0] } ?? []
                let suffix = chain.map { "/" + fileName($0).ifBlankOr("untitled") }.joined()
                dir = "Notes" + suffix
            case .diary:
                dir = "Diary"
            case .todo:
                dir = "To-do"
            }
            let rawTitle = MaďMarkdownPlain(e.title)
            let firstBodyLine = e.body.components(separatedBy: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            let baseTitle = fileName(rawTitle.ifBlankOr(Md.previewPlain(firstBodyLine))).ifBlankOr("untitled")
            let base = e.kind == .diary ? "\(dayString(e)) \(baseTitle)" : baseTitle
            var path = "\(dir)/\(base).md"
            var n = 2
            while !taken.insert(path.lowercased()).inserted {
                path = "\(dir)/\(base) (\(n)).md"
                n += 1
            }
            out[e.entryId] = path
        }
        return out
    }

    private static func MaďMarkdownPlain(_ s: String) -> String {
        Md.previewPlain(s)
    }

    public static func markdown(
        _ e: EntryDetail,
        folders: [String: [String]],
        up: String,
        attachments: [String: String],
        paths: [String: String]
    ) -> String {
        var out = ""
        out += "---\n"
        out += "title: \(yamlQuote(e.title))\n"
        out += "kind: \(e.kind.rawValue.lowercased())\n"
        if e.kind == .diary {
            out += "date: \(dayString(e))\n"
        }
        out += "created: \(isoInstant(e.createdMs))\n"
        out += "updated: \(isoInstant(e.updatedMs))\n"
        if let fid = e.folderId, let chain = folders[fid], !chain.isEmpty {
            out += "folder: \(yamlQuote(chain.last!))\n"
            if chain.count > 1 {
                out += "folders: [\(chain.map { yamlQuote($0) }.joined(separator: ", "))]\n"
            }
        }
        if !e.tags.isEmpty {
            out += "tags: [\(e.tags.map { yamlQuote($0) }.joined(separator: ", "))]\n"
        }
        if e.kind == .todo {
            out += "done: \(e.done)\n"
            if let due = e.dueDate {
                out += "due: \(dayString(epochDay: due, fallbackMs: e.createdMs))\n"
                if let r = e.repeatRule {
                    out += repeatYaml(r)
                }
            }
        }
        if e.pinned { out += "pinned: true\n" }
        if e.color != 0 { out += "color: \(e.color)\n" }
        out += "---\n\n"

        var body = e.body
        for (id, path) in attachments {
            body = body.replacingOccurrences(of: "](att:\(id))", with: "](\(linkEscape(up + path)))")
        }
        for (id, path) in paths {
            body = body.replacingOccurrences(of: "](note:\(id))", with: "](\(linkEscape(up + path)))")
        }
        body = Links.unlinkFolders(body)
        out += body
        if !body.hasSuffix("\n") { out += "\n" }
        if let conflict = e.conflictBody {
            out += "\n<!-- A concurrent version of this entry: -->\n\n"
            out += conflict
            if !conflict.hasSuffix("\n") { out += "\n" }
        }
        return out
    }

    private static func dayString(_ e: EntryDetail) -> String {
        dayString(epochDay: e.diaryDate, fallbackMs: e.createdMs)
    }

    private static func dayString(epochDay: Int32?, fallbackMs: Int64) -> String {
        let day: UInt32
        if let d = epochDay, d >= 0 {
            day = UInt32(d)
        } else {
            day = UInt32(max(0, fallbackMs / 86_400_000))
        }
        let c = CalendarMath.civil(day)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    private static func isoInstant(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    public static func fileName(_ s: String) -> String {
        var cleaned = s.replacingOccurrences(of: #"[\\/:*?"<>|\u0000-\u001f]"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasSuffix(".") {
            cleaned.removeLast()
        }
        cleaned = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return cleaned
    }

    public static func repeatYaml(_ r: Repeat) -> String {
        var out = "repeat:\n"
        out += "  unit: \(r.unit.rawValue.lowercased())\n"
        out += "  every: \(r.every)\n"
        let days = Int(r.weekdays)
        if r.unit == .week && days != 0 {
            let names = weekdays.enumerated().filter { ($0.offset < 7) && ((days & (1 << $0.offset)) != 0) }.map { $0.element }
            out += "  weekdays: [\(names.joined(separator: ", "))]\n"
        }
        if (r.unit == .month || r.unit == .year) && r.day != 0 {
            out += "  day: \(r.day)\n"
        }
        return out
    }

    public static func fileExtension(mime: String, name: String = "") -> String {
        let own: String
        if let dot = name.lastIndex(of: ".") {
            own = String(name[name.index(after: dot)...]).lowercased()
        } else {
            own = ""
        }
        if !own.isEmpty && own.count <= 8 && own.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }) {
            return own
        }
        switch mime {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "audio/aac": return "aac"
        case "audio/mp4", "audio/m4a": return "m4a"
        case "audio/mpeg": return "mp3"
        case "audio/ogg": return "ogg"
        case "video/mp4": return "mp4"
        case "video/webm": return "webm"
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        default: return "bin"
        }
    }

    private static func linkEscape(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { seg in
            String(seg).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(.init(charactersIn: "%")))?.replacingOccurrences(of: "+", with: "%20") ?? String(seg)
        }.joined(separator: "/")
    }

    private static func yamlQuote(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }
}

extension String {
    fileprivate func ifBlankOr(_ fallback: String) -> String {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : self
    }

    fileprivate func joined(_ transform: (String) -> String) -> String {
        guard let first = first else { return "" }
        let restTail = dropFirst()
        var result = transform(String(first))
        for ch in restTail {
            result += transform(String(ch))
        }
        return result
    }
}
