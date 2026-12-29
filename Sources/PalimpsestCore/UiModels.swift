// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Back navigation target from entry/graph links.
public indirect enum BackTarget: Equatable, Sendable {
    case entry(id: String, then: BackTarget?)
    case graph(focus: String?, then: BackTarget?)
}

/// Where a large merge or sync needs user confirmation.
public struct LargeMerge: Equatable, Sendable {
    public let isSyncFile: Bool
    public let blocks: UInt32

    public init(isSyncFile: Bool, blocks: UInt32) {
        self.isSyncFile = isSyncFile
        self.blocks = blocks
    }
}

/// Screens of the app (ported from AppViewModel.kt Screen).
public indirect enum AppScreen: Equatable, Sendable {
    case unlock
    case createVault
    case entryList
    case editor(draft: Draft, visit: Int64, back: BackTarget?)
    case graph(focus: String?, back: BackTarget?)
    case settings
    case trash
    case appPrefs(returnTo: AppScreen)
}

/// Complete UI state (ported from AppViewModel.kt UiState).
public struct UiState: Equatable, Sendable {
    public var screen: AppScreen
    public var busy: Bool
    public var error: String?
    public var info: String?
    public var entries: [EntrySummary]
    public var section: EntryKind
    public var query: String
    public var selection: Set<String>
    public var folders: [Folder]
    public var tags: [TagCount]
    public var folderFilter: String?
    public var searchKind: EntryKind?
    public var searchFolder: String?
    public var justTrashed: [String]
    public var attaching: Bool
    public var playingId: String?
    public var wipeArmed: Bool
    public var reclaimableBlocks: Int
    public var purgeManual: Bool
    public var syncName: String?
    public var largeMerge: LargeMerge?
    public var nextDue: NextDue?
    public var joinSync: Bool
    public var pendingPurgeBlocks: Int
    public var appSettings: AppSettings.Values
    public var allEntries: [EntrySummary]
    public var links: [NoteLink]
    public var exportReady: Bool
    public var history: [Revision]?

    public init(appSettings: AppSettings.Values = AppSettings.Values()) {
        self.screen = .unlock
        self.busy = false
        self.error = nil
        self.info = nil
        self.entries = []
        self.section = .note
        self.query = ""
        self.selection = []
        self.folders = []
        self.tags = []
        self.folderFilter = nil
        self.searchKind = nil
        self.searchFolder = nil
        self.justTrashed = []
        self.attaching = false
        self.playingId = nil
        self.wipeArmed = false
        self.reclaimableBlocks = 0
        self.purgeManual = false
        self.syncName = nil
        self.largeMerge = nil
        self.nextDue = nil
        self.joinSync = false
        self.pendingPurgeBlocks = 0
        self.appSettings = appSettings
        self.allEntries = []
        self.links = []
        self.exportReady = false
        self.history = nil
    }

    /// Search matches in scope (section + folder with subfolders).
    public func searchResults(kind: EntryKind? = nil) -> [EntrySummary] {
        let effectiveKind = kind ?? searchKind
        let inFolder: Set<String>? = searchFolder.map { folders.subtree($0) }
        return entries.filter { e in
            if e.trashedMs != nil { return false }
            if let k = effectiveKind, e.kind != k { return false }
            if let allowed = inFolder {
                guard let fid = e.folderId, allowed.contains(fid) else { return false }
            }
            return true
        }
    }

    /// What the home screen shows: current section and folder, not trashed, sorted.
    public func visible() -> [EntrySummary] {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return searchResults().sorted(by: orderComparator())
        }
        let filtered = entries.filter { e in
            if e.trashedMs != nil { return false }
            if e.kind != section { return false }
            if section == .note, let ff = folderFilter, e.folderId != ff { return false }
            return true
        }
        return filtered.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return orderComparator(a, b)
        }
    }

    public func trashed() -> [EntrySummary] {
        entries.filter { $0.trashedMs != nil }.sorted { ($0.trashedMs ?? 0) > ($1.trashedMs ?? 0) }
    }

    private func orderComparator() -> (EntrySummary, EntrySummary) -> Bool {
        let sort = appSettings.sort
        return { a, b in
            switch sort {
            case .updated:
                return a.updatedMs > b.updatedMs
            case .created:
                return a.createdMs > b.createdMs
            case .title:
                let at = a.title.trimmingCharacters(in: .whitespaces).isEmpty
                    ? Md.previewPlain(a.preview)
                    : a.title
                let bt = b.title.trimmingCharacters(in: .whitespaces).isEmpty
                    ? Md.previewPlain(b.preview)
                    : b.title
                return at.lowercased() < bt.lowercased()
            }
        }
    }

    private func orderComparator(_ a: EntrySummary, _ b: EntrySummary) -> Bool {
        orderComparator()(a, b)
    }

    /// Every live entry and folder as graph nodes.
    public func graphNodes() -> [GNode] {
        var out: [GNode] = []
        for e in allEntries where e.trashedMs == nil {
            let title = e.title.trimmingCharacters(in: .whitespaces).isEmpty
                ? Md.previewPlain(e.preview).components(separatedBy: "\n").first ?? "Untitled"
                : e.title
            out.append(GNode(id: e.entryId, title: title, kind: e.kind.nodeKind))
        }
        for f in folders {
            out.append(GNode(id: f.folderId, title: f.name, kind: .folder))
        }
        return out
    }
}

/// Helpers for display titles on EntrySummary.
public extension EntrySummary {
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let line = Md.previewPlain(preview).components(separatedBy: "\n").first ?? ""
        return line.isEmpty ? "Untitled" : line
    }
}

/// Formatting helpers for dates (ported from Dates.kt).
public enum DateFormatUtil {
    public static func dayFrom(epochDay: Int32?, fallbackMs: Int64) -> Int {
        if let d = epochDay, d >= 0 { return Int(d) }
        return todayEpochDay(date: Date(timeIntervalSince1970: Double(fallbackMs) / 1000.0))
    }

    public static func shortWhen(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let cal = Calendar.current
        let today = Date()
        let fmt = DateFormatter()
        if cal.isDate(date, inSameDayAs: today) {
            fmt.dateFormat = "HH:mm"
        } else if cal.component(.year, from: date) == cal.component(.year, from: today) {
            fmt.dateFormat = "d MMM"
        } else {
            fmt.dateStyle = .medium
        }
        return fmt.string(from: date)
    }

    public static func dateTime(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }

    public static func formatter() -> DateFormatter {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }

    /// Formats epoch day as "Tuesday, 7 December" (or "Today" / "Yesterday").
    public static func dayHeader(_ epochDay: Int, today: Int) -> String {
        if epochDay == today { return "Today" }
        if epochDay == today - 1 { return "Yesterday" }
        let date = dateFromEpochDay(epochDay)
        let df = DateFormatter()
        df.dateFormat = "EEEE, d MMMM"
        let s = df.string(from: date)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// Formats (year, month) as "December 2026".
    public static func monthYearTitle(year: Int, month: UInt32) -> String {
        let monthNames = [
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December"
        ]
        let m = Int(min(max(month, 1), 12)) - 1
        return "\(monthNames[m]) \(year)"
    }
}
