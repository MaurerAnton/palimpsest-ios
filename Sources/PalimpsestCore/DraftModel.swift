// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// An entry's settings besides its text, as held by the editor (ported from AppViewModel.kt Meta).
public struct DraftMeta: Equatable, Codable, Sendable {
    public var done: Bool
    public var diaryDate: Int?
    public var folderId: String?
    public var color: Int
    public var pinned: Bool
    public var tags: [String]
    public var dueDate: Int?
    public var repeatRule: Repeat?

    public init(
        done: Bool = false,
        diaryDate: Int? = nil,
        folderId: String? = nil,
        color: Int = 0,
        pinned: Bool = false,
        tags: [String] = [],
        dueDate: Int? = nil,
        repeatRule: Repeat? = nil
    ) {
        self.done = done
        self.diaryDate = diaryDate
        self.folderId = folderId
        self.color = color
        self.pinned = pinned
        self.tags = tags
        self.dueDate = dueDate
        self.repeatRule = repeatRule
    }

    public static func of(_ e: EntryDetail) -> DraftMeta {
        DraftMeta(
            done: e.done,
            diaryDate: e.diaryDate.map { Int($0) },
            folderId: e.folderId,
            color: Int(e.color),
            pinned: e.pinned,
            tags: e.tags,
            dueDate: e.dueDate.map { Int($0) },
            repeatRule: e.repeatRule
        )
    }
}

/// Which draft work was started for, without its text (see Draft.token).
public struct DraftRef: Equatable, Sendable {
    public let token: Int64
    public let entryId: String?

    public init(token: Int64, entryId: String?) {
        self.token = token
        self.entryId = entryId
    }

    public init(_ d: Draft) {
        self.token = d.token
        self.entryId = d.entryId
    }
}

/// Atomic token counter for Draft.token.
public enum DraftTokenGenerator {
    private static var counter: Int64 = 0
    private static let lock = NSLock()
    public static func next() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        return counter
    }
}

/// Open entry draft in the editor (ported from AppViewModel.kt Draft).
public struct Draft: Equatable, Sendable {
    public var entryId: String?
    public var kind: EntryKind
    public var title: String
    public var body: String
    public var savedTitle: String
    public var savedBody: String
    public var done: Bool
    public var diaryDate: Int?
    public var updatedMs: Int64?
    public var folderId: String?
    public var color: Int
    public var pinned: Bool
    public var attachments: [AttachmentInfo]
    public var tags: [String]
    public var conflictBody: String?
    public var dueDate: Int?
    public var repeatRule: Repeat?
    /// The settings below the text as stored: only those changed here are written back.
    public var base: DraftMeta
    /// Distinguishes this opening of the editor from any later one.
    public var token: Int64
    public var readOnly: Bool
    public var burnAtMs: Int64?
    public var burnOnRead: Bool
    /// Opened to be read once (or burnt on time while open): never saved, burns on close.
    public var burnt: Bool

    public init(
        entryId: String?,
        kind: EntryKind,
        title: String,
        body: String,
        savedTitle: String,
        savedBody: String,
        done: Bool = false,
        diaryDate: Int? = nil,
        updatedMs: Int64? = nil,
        folderId: String? = nil,
        color: Int = 0,
        pinned: Bool = false,
        attachments: [AttachmentInfo] = [],
        tags: [String] = [],
        conflictBody: String? = nil,
        dueDate: Int? = nil,
        repeatRule: Repeat? = nil,
        base: DraftMeta = DraftMeta(),
        token: Int64 = DraftTokenGenerator.next(),
        readOnly: Bool = false,
        burnAtMs: Int64? = nil,
        burnOnRead: Bool = false,
        burnt: Bool = false
    ) {
        self.entryId = entryId
        self.kind = kind
        self.title = title
        self.body = body
        self.savedTitle = savedTitle
        self.savedBody = savedBody
        self.done = done
        self.diaryDate = diaryDate
        self.updatedMs = updatedMs
        self.folderId = folderId
        self.color = color
        self.pinned = pinned
        self.attachments = attachments
        self.tags = tags
        self.conflictBody = conflictBody
        self.dueDate = dueDate
        self.repeatRule = repeatRule
        self.base = base
        self.token = token
        self.readOnly = readOnly
        self.burnAtMs = burnAtMs
        self.burnOnRead = burnOnRead
        self.burnt = burnt
    }

    public var dirty: Bool {
        title != savedTitle || body != savedBody
    }

    public var empty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var meta: DraftMeta {
        DraftMeta(done: done, diaryDate: diaryDate, folderId: folderId, color: color, pinned: pinned, tags: tags, dueDate: dueDate, repeatRule: repeatRule)
    }

    public var metaDirty: Bool {
        meta != base
    }

    /// Rebases draft after a sync brought in `e` (entry as stored now).
    public func rebase(_ e: EntryDetail) -> Draft {
        let b = base
        func pick<T: Equatable>(_ mine: T, _ was: T, _ theirs: T) -> T {
            mine == was ? theirs : mine
        }
        let clash = body != savedBody && e.body != savedBody && e.body != body
        let newConflict: String?
        if clash {
            newConflict = e.body
        } else if let existing = conflictBody {
            newConflict = existing
        } else if let c = e.conflictBody, c != body {
            newConflict = c
        } else {
            newConflict = nil
        }
        var copy = self
        copy.title = pick(title, savedTitle, e.title)
        copy.body = pick(body, savedBody, e.body)
        copy.savedTitle = e.title
        copy.savedBody = e.body
        copy.done = pick(done, b.done, e.done)
        copy.diaryDate = pick(diaryDate, b.diaryDate, e.diaryDate.map { Int($0) })
        copy.folderId = pick(folderId, b.folderId, e.folderId)
        copy.color = pick(color, b.color, Int(e.color))
        copy.pinned = pick(pinned, b.pinned, e.pinned)
        copy.tags = pick(tags, b.tags, e.tags)
        copy.dueDate = pick(dueDate, b.dueDate, e.dueDate.map { Int($0) })
        copy.repeatRule = pick(repeatRule, b.repeatRule, e.repeatRule)
        copy.base = DraftMeta.of(e)
        copy.attachments = e.attachments
        copy.updatedMs = e.updatedMs
        copy.readOnly = e.readOnly
        copy.burnAtMs = e.burnAtMs
        copy.burnOnRead = e.burnOnRead
        copy.conflictBody = newConflict
        return copy
    }

    /// Updates draft after `saved` was committed into entry `id`, now reading `e`.
    public func afterSave(saved: Draft, id: String, e: EntryDetail) -> Draft {
        func pick<T: Equatable>(_ now: T, _ then: T, _ stored: T) -> T {
            now == then ? stored : now
        }
        let added: String?
        if e.body != saved.body && e.body.hasPrefix(saved.body) {
            added = String(e.body.dropFirst(saved.body.count))
        } else {
            added = nil
        }
        let newBody: String
        if body == saved.body {
            newBody = e.body
        } else if let add = added {
            newBody = body + add
        } else {
            newBody = body
        }
        var copy = self
        copy.entryId = id
        copy.savedTitle = saved.title
        copy.body = newBody
        copy.savedBody = e.body
        copy.done = pick(done, saved.done, e.done)
        copy.diaryDate = pick(diaryDate, saved.diaryDate, e.diaryDate.map { Int($0) })
        copy.folderId = pick(folderId, saved.folderId, e.folderId)
        copy.color = pick(color, saved.color, Int(e.color))
        copy.pinned = pick(pinned, saved.pinned, e.pinned)
        copy.tags = pick(tags, saved.tags, e.tags)
        copy.dueDate = pick(dueDate, saved.dueDate, e.dueDate.map { Int($0) })
        copy.repeatRule = pick(repeatRule, saved.repeatRule, e.repeatRule)
        copy.base = DraftMeta.of(e)
        copy.updatedMs = e.updatedMs
        copy.readOnly = e.readOnly
        copy.burnAtMs = e.burnAtMs
        copy.burnOnRead = e.burnOnRead
        return copy
    }

    /// Appends `conflictBody` below the text after separator, as the core does.
    public func withConflict() -> Draft {
        guard let other = conflictBody else { return self }
        let joined: String
        if other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || body.contains(other) {
            joined = body
        } else if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            joined = other
        } else {
            let trimmed = body.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            joined = "\(trimmed)\n\n\u{2014}\u{2014}\u{2014}\n\n\(other)"
        }
        var copy = self
        copy.body = joined
        copy.conflictBody = nil
        return copy
    }
}
