// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

/// ViewModel coordinating all vault, entry, draft, attachment, sync, and settings operations.
/// Ported from app/src/main/kotlin/app/palimpsest/ui/AppViewModel.kt.
public final class AppViewModel: ObservableObject {
    public static let wrongPasswordDelayMs: UInt64 = 1_000
    public static let embedSide = 1440
    public static let syncEveryMs: Double = 15 * 60.0
    public static let autosaveMs: Double = 120.0
    public static let burnCheckMs: Double = 20.0

    public let repo: VaultRepository
    public let settings: AppSettings
    public let clipboard: ClipboardGuard
    public let crashLog: CrashLog?
    public let syncTransport: VaultRepository.SyncTransport?

    @Published public var ui: UiState

    private let saveLock = NSRecursiveLock()
    private var thumbCache: [String: [UInt8]] = [:]
    private var embedCache: [String: [UInt8]] = [:]
    private var pendingExportURL: URL?
    private var cropFor: DraftRef?
    private var lastSyncTime: TimeInterval = 0
    private var readingBurntId: String?
    private var wrongDelayOverride: TimeInterval? = nil

    public init(
        repo: VaultRepository,
        settings: AppSettings = AppSettings(defaults: UserDefaults(suiteName: "palimpsest.app") ?? .standard),
        clipboard: ClipboardGuard? = nil,
        crashLog: CrashLog? = nil,
        syncTransport: VaultRepository.SyncTransport? = nil
    ) {
        self.repo = repo
        self.settings = settings
        self.clipboard = clipboard ?? ClipboardGuard(settings: settings)
        self.crashLog = crashLog
        self.syncTransport = syncTransport
        self.ui = UiState(appSettings: settings.current)

        wireRepositoryCallbacks()
    }

    /// Convenience initializer using application support directory for container and caches.
    public convenience init(defaultFileURL: URL, transfersURL: URL) {
        let repo = VaultRepository(fileURL: defaultFileURL, transfersURL: transfersURL)
        let settings = AppSettings(defaults: UserDefaults.standard)
        self.init(repo: repo, settings: settings)
    }

    private func wireRepositoryCallbacks() {
        repo.beforeLock = { [weak self] session in
            guard let self = self else { return }
            self.burnOpen(session: session)
            do {
                try self.saveDraft(session: session)
            } catch {
                self.sealUnsaved(session: session)
            }
        }
        repo.onBackground = { [weak self] session in
            guard let self = self else { return }
            if let s = session {
                try? self.autosave(session: s)
            }
            self.autoSync(throttled: true)
        }
        repo.afterLock = { [weak self] in
            self?.autoSync()
        }
        repo.onLocked = { [weak self] in
            guard let self = self else { return }
            self.clipboard.clearOnLock()
            self.cropFor = nil
            self.ui.playingId = nil
            self.thumbCache.removeAll()
            self.embedCache.removeAll()
            self.ui = UiState(appSettings: self.settings.current, syncName: self.currentSyncName())
        }
    }

    /// Called after unlock succeeded to load entries and restore any sealed unsaved draft.
    public func onVaultUnlocked() {
        guard let session = repo.session else { return }
        showList(session: session)
        restoreUnsaved(session: session)
        autoSync()
    }

    // MARK: - Unlock / Create / Lock

    public func unlock(password: String, keyfile: [UInt8]?) {
        if password.isEmpty {
            fail("Password cannot be empty")
            return
        }
        work {
            if !(try self.repo.unlock(password: password, keyfile: keyfile)) {
                self.slowFail("Wrong password")
            } else {
                self.onVaultUnlocked()
            }
        }
    }

    public func openAppSettings() {
        ui.screen = .appPrefs(returnTo: ui.screen)
        ui.error = nil
        ui.info = nil
    }

    public func closeAppSettings() {
        guard case .appPrefs(let returnTo) = ui.screen else { return }
        if repo.session == nil && returnTo != .createVault {
            ui.screen = .unlock
        } else {
            ui.screen = returnTo
        }
    }

    public func clearMessages() {
        ui.info = nil
        ui.error = nil
    }

    public func updateAppSettings(_ values: AppSettings.Values) {
        settings.update(values)
        ui.appSettings = values
    }

    public func createVault(password: String, repeatPassword: String, keyfile: [UInt8]?) {
        if password.isEmpty {
            fail("Password cannot be empty")
        } else if password != repeatPassword {
            fail("Passwords do not match")
        } else {
            work {
                if !(try self.repo.createVault(password: password, keyfile: keyfile)) {
                    self.slowFail("This password already opens a vault. Choose another.")
                } else {
                    self.onVaultUnlocked()
                }
            }
        }
    }

    public func showCreate() {
        ui.screen = .createVault
        ui.error = nil
    }

    public func showUnlock() {
        ui.screen = .unlock
        ui.error = nil
    }

    public func lock() {
        repo.lock()
        if repo.session == nil {
            clipboard.clearOnLock()
            ui = UiState(appSettings: settings.current, syncName: currentSyncName())
        }
    }

    // MARK: - Opening entries & graph

    public func openEntry(id: String) {
        work {
            guard let session = self.repo.session else { return }
            self.open(session: session, id: id)
        }
    }

    public func openLinked(id: String) {
        work {
            guard let session = self.repo.session else { return }
            let back: BackTarget?
            switch self.ui.screen {
            case .editor(let draft, _, let b):
                if let eid = draft.entryId {
                    back = .entry(id: eid, then: b)
                } else {
                    back = b
                }
            case .graph(let focus, let b):
                back = .graph(focus: focus, then: b)
            default:
                back = nil
            }
            try self.saveDraft(session: session)
            try self.refresh(session: session)
            self.open(session: session, id: id, back: back)
        }
    }

    public func openGraph() {
        work {
            guard let session = self.repo.session else { return }
            try self.refresh(session: session)
            self.ui.screen = .graph(focus: nil, back: nil)
            self.ui.links = try session.noteLinks()
            self.ui.selection = []
        }
    }

    public func openGraphHere() {
        guard let draft = currentDraft() else { return }
        openGraphHere(token: draft.token)
    }

    private func openGraphHere(token: Int64) {
        work {
            self.stopVoice()
            guard let session = self.repo.session else { return }
            try self.saveDraft(session: session, only: token)
            guard case .editor(let draft, _, let back) = self.ui.screen, draft.token == token else { return }
            guard let id = draft.entryId else { return }
            try self.refresh(session: session)
            self.ui.screen = .graph(focus: id, back: .entry(id: id, then: back))
            self.ui.links = try session.noteLinks()
        }
    }

    public func closeGraph() {
        work {
            guard let session = self.repo.session else { return }
            let back: BackTarget?
            if case .graph(_, let b) = self.ui.screen { back = b } else { back = nil }
            try self.refresh(session: session)
            if case .entry(let id, let then) = back, (try session.entry(id)) != nil {
                self.open(session: session, id: id, back: then)
            } else {
                self.ui.screen = .entryList
            }
        }
    }

    public func toggleLink(fromId: String, toId: String) {
        quiet {
            guard let session = self.repo.session else { return }
            let links = self.ui.links
            let forward = links.contains { $0.fromId == fromId && $0.toId == toId }
            let backward = links.contains { $0.fromId == toId && $0.toId == fromId }
            if forward || backward {
                if forward { try self.unlink(session: session, fromId: fromId, toId: toId) }
                if backward { try self.unlink(session: session, fromId: toId, toId: fromId) }
            } else {
                try self.link(session: session, fromId: fromId, toId: toId)
            }
            try self.refresh(session: session)
            self.ui.links = try session.noteLinks()
        }
    }

    public func linkHere(fromId: String) {
        guard let draft = currentDraft() else { return }
        let token = draft.token
        work {
            guard let session = self.repo.session else { return }
            try self.saveDraft(session: session, only: token)
            guard let here = self.entryOf(token: token) else { return }
            if fromId != here {
                try self.link(session: session, fromId: fromId, toId: here)
            }
            try self.refresh(session: session)
            self.ui.links = try session.noteLinks()
        }
    }

    public func unlinkHere(fromId: String) {
        guard let here = currentDraft()?.entryId else { return }
        unlink(fromId: fromId, toId: here)
    }

    private func unlink(fromId: String, toId: String) {
        work {
            guard let session = self.repo.session else { return }
            try self.unlink(session: session, fromId: fromId, toId: toId)
            try self.refresh(session: session)
            self.ui.links = try session.noteLinks()
        }
    }

    public func linkLabel(id: String) -> String? {
        if let f = ui.folders.first(where: { $0.folderId == id }) {
            return f.name
        }
        guard let e = ui.allEntries.first(where: { $0.entryId == id }) else { return nil }
        if !e.title.trimmingCharacters(in: .whitespaces).isEmpty {
            return e.title
        }
        let firstLine = Md.previewPlain(e.preview).components(separatedBy: "\n").first ?? ""
        return firstLine.isEmpty ? "Untitled" : firstLine
    }

    private func link(session: Session, fromId: String, toId: String) throws {
        guard let label = linkLabel(id: toId) else { return }
        let toFolder = ui.folders.contains { $0.folderId == toId }
        if let folder = try session.folders().first(where: { $0.folderId == fromId }) {
            let newBody = Links.append(folder.body, label: label, folder: toFolder, id: toId)
            try session.setFolderBody(folderId: fromId, body: newBody)
        } else {
            guard let from = try session.entry(fromId) else { return }
            let newBody = Links.append(from.body, label: label, folder: toFolder, id: toId)
            _ = try session.save(entryId: fromId, kind: from.kind, folderId: from.folderId, title: from.title, body: newBody)
        }
    }

    private func unlink(session: Session, fromId: String, toId: String) throws {
        if let folder = try session.folders().first(where: { $0.folderId == fromId }) {
            let body = Links.remove(folder.body, id: toId)
            if body != folder.body {
                try session.setFolderBody(folderId: fromId, body: body)
            }
            return
        }
        if let e = try session.entry(fromId) {
            let body = Links.remove(e.body, id: toId)
            if body != e.body {
                _ = try session.save(entryId: fromId, kind: e.kind, folderId: e.folderId, title: e.title, body: body)
            }
        }
    }

    public func openFolder(id: String) {
        work {
            self.stopVoice()
            guard let session = self.repo.session else { return }
            try self.saveDraft(session: session)
            self.ui.screen = .entryList
            self.ui.section = .note
            self.ui.folderFilter = id
            self.ui.query = ""
            self.ui.selection = []
            try self.refresh(session: session)
        }
    }

    private func open(session: Session, id: String, back: BackTarget? = nil) {
        guard let e = try? session.entry(id) else { return }
        let burnt = e.burnOnRead
        var draft = Draft(
            entryId: id,
            kind: e.kind,
            title: e.title,
            body: e.body,
            savedTitle: e.title,
            savedBody: e.body,
            done: e.done,
            diaryDate: e.diaryDate.map { Int($0) },
            updatedMs: e.updatedMs,
            folderId: e.folderId,
            color: Int(e.color),
            pinned: e.pinned,
            attachments: e.attachments,
            tags: e.tags,
            conflictBody: e.conflictBody,
            dueDate: e.dueDate.map { Int($0) },
            repeatRule: e.repeatRule,
            base: DraftMeta.of(e),
            readOnly: e.readOnly || burnt,
            burnAtMs: e.burnAtMs,
            burnOnRead: e.burnOnRead,
            burnt: burnt
        )
        draft.base = DraftMeta.of(e)
        ui.screen = .editor(draft: draft, visit: DocKeyGenerator.shared.next(), back: back)
        ui.links = (try? session.noteLinks()) ?? []
        ui.history = nil
        readingBurntId = burnt ? id : nil
    }

    public func newEntry(kind: EntryKind, day: Int? = nil) {
        let today = kind == .diary ? (day ?? todayEpochDay()) : nil
        let folder = kind == .note ? ui.folderFilter : nil
        let draft = Draft(
            entryId: nil,
            kind: kind,
            title: "",
            body: "",
            savedTitle: "",
            savedBody: "",
            diaryDate: today,
            folderId: folder
        )
        ui.screen = .editor(draft: draft, visit: DocKeyGenerator.shared.next(), back: nil)
    }

    public func newTask(due: Int?) {
        let draft = Draft(
            entryId: nil,
            kind: .todo,
            title: "",
            body: "",
            savedTitle: "",
            savedBody: "",
            dueDate: due
        )
        ui.screen = .editor(draft: draft, visit: DocKeyGenerator.shared.next(), back: nil)
    }

    // MARK: - Sections, filters, selection

    public func setSection(_ kind: EntryKind) {
        ui.section = kind
        ui.selection = []
        if !ui.query.trimmingCharacters(in: .whitespaces).isEmpty {
            ui.searchKind = kind
        }
    }

    public func setSearchKind(_ kind: EntryKind?) {
        ui.searchKind = kind
        if let k = kind { ui.section = k }
        ui.selection = []
    }

    public func setSearchFolder(_ folderId: String?) {
        ui.searchFolder = folderId
        ui.selection = []
        if folderId != nil {
            ui.searchKind = .note
            ui.section = .note
        }
    }

    public func setFolderFilter(_ folderId: String?) {
        ui.folderFilter = folderId
        ui.selection = []
    }

    public func toggleSelect(id: String) {
        if ui.selection.contains(id) {
            ui.selection.remove(id)
        } else {
            ui.selection.insert(id)
        }
    }

    public func selectAll() {
        let visible = ui.screen == .trash ? ui.trashed() : ui.visible()
        ui.selection = Set(visible.map { $0.entryId })
    }

    public func clearSelection() {
        ui.selection = []
    }

    private func onSelection(_ action: (Session, [String]) throws -> Void) {
        quiet {
            guard let session = self.repo.session else { return }
            let ids = Array(self.ui.selection)
            if ids.isEmpty { return }
            try action(session, ids)
            self.ui.selection = []
            try self.refresh(session: session)
        }
    }

    public func trashSelected() {
        onSelection { s, ids in
            _ = try s.trash(entryIds: ids)
            self.ui.justTrashed = ids
        }
    }

    public func undoTrash() {
        quiet {
            guard let session = self.repo.session else { return }
            _ = try session.restore(entryIds: self.ui.justTrashed)
            self.ui.justTrashed = []
            try self.refresh(session: session)
        }
    }

    public func trashMessageShown() {
        ui.justTrashed = []
    }

    public func togglePinSelected() {
        onSelection { s, ids in
            let anyUnpinned = self.ui.entries.contains { e in ids.contains(e.entryId) && !e.pinned }
            _ = try s.setPinned(entryIds: ids, pinned: anyUnpinned)
        }
    }

    public func colorSelected(color: Int) {
        onSelection { s, ids in _ = try s.setColor(entryIds: ids, color: Int32(color)) }
    }

    public func moveSelected(folderId: String?) {
        onSelection { s, ids in _ = try s.moveToFolder(entryIds: ids, folderId: folderId) }
    }

    public func moveNotes(ids: [String], folderId: String?) {
        quiet {
            guard let session = self.repo.session else { return }
            _ = try session.moveToFolder(entryIds: ids, folderId: folderId)
            self.ui.selection = []
            try self.refresh(session: session)
        }
    }

    public func restoreSelected() {
        onSelection { s, ids in _ = try s.restore(entryIds: ids) }
    }

    public func deleteSelected() {
        onSelection { s, ids in _ = try s.deleteMany(entryIds: ids) }
    }

    public func emptyTrash() {
        quiet {
            guard let session = self.repo.session else { return }
            _ = try session.emptyTrash()
            try self.refresh(session: session)
        }
    }

    public func openTrash() {
        ui.screen = .trash
        ui.selection = []
    }

    public func closeTrash() {
        ui.screen = .entryList
        ui.selection = []
    }

    // MARK: - Folders

    public func createFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        quiet {
            guard let session = self.repo.session else { return }
            let id = try session.createFolder(name: trimmed, parentId: self.ui.folderFilter)
            self.ui.folderFilter = id
            try self.refresh(session: session)
        }
    }

    public func createFolderForDraft(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        guard let token = currentDraft()?.token else { return }
        quiet {
            guard let session = self.repo.session else { return }
            let id = try session.createFolder(name: trimmed, parentId: nil)
            try self.refresh(session: session)
            self.editDraft { d in
                if d.token == token {
                    var c = d
                    c.folderId = id
                    return c
                }
                return d
            }
        }
    }

    public func moveSelectedToNewFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        onSelection { s, ids in
            let id = try s.createFolder(name: trimmed, parentId: self.ui.folderFilter)
            _ = try s.moveToFolder(entryIds: ids, folderId: id)
        }
    }

    public func renameFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        quiet {
            guard let session = self.repo.session else { return }
            try session.renameFolder(folderId: id, name: trimmed)
            try self.refresh(session: session)
        }
    }

    public func reorderFolders(ids: [String]) {
        quiet {
            guard let session = self.repo.session else { return }
            try session.reorderFolders(folderIds: ids)
            try self.refresh(session: session)
        }
    }

    public func moveFolder(id: String, parentId: String?) {
        quiet {
            guard let session = self.repo.session else { return }
            try session.moveFolder(folderId: id, parentId: parentId)
            try self.refresh(session: session)
        }
    }

    public func deleteFolder(id: String) {
        quiet {
            guard let session = self.repo.session else { return }
            let parent = self.ui.folders.first(where: { $0.folderId == id })?.parentId
            try session.deleteFolder(folderId: id)
            if self.ui.folderFilter == id {
                self.ui.folderFilter = parent
            }
            try self.refresh(session: session)
        }
    }

    public func setSort(_ sort: AppSettings.SortOrder) {
        var v = ui.appSettings
        v.sort = sort
        updateAppSettings(v)
    }

    public func setQuery(_ query: String) {
        repo.touch()
        if ui.query.trimmingCharacters(in: .whitespaces).isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let folder = ui.section == .note ? ui.folderFilter : nil
            ui.searchKind = folder != nil ? .note : nil
            ui.searchFolder = folder
            ui.selection = []
        }
        ui.query = query
        if let session = repo.session, let found = try? session.search(query) {
            if ui.query == query {
                ui.entries = found
            }
        }
    }

    // MARK: - Tasks & Due/Repeat

    public func setDone(id: String, done: Bool) {
        quiet {
            guard let session = self.repo.session else { return }
            if done {
                if let next = try session.complete(entryId: id, today: Int32(todayEpochDay())) {
                    let title = self.ui.entries.first(where: { $0.entryId == id })?.title ?? ""
                    self.ui.nextDue = NextDue(title: title, day: Int(next))
                }
            } else {
                try session.setDone(entryId: id, done: false)
            }
            try self.refresh(session: session)
        }
    }

    public func nextDueShown() {
        ui.nextDue = nil
    }

    public func setDraftDue(day: Int?) {
        if guarded() { return }
        editDraft { d in
            var c = d
            c.dueDate = day
            if day == nil {
                c.repeatRule = nil
            } else if let r = d.repeatRule {
                c.repeatRule = reanchorRepeat(r, old: d.dueDate)
            }
            return c
        }
    }

    public func setDraftRepeat(rule: Repeat?, start: Int? = nil) {
        if guarded() { return }
        editDraft { d in
            var c = d
            c.repeatRule = rule
            if let s = start {
                c.dueDate = s
            } else if let existing = d.dueDate {
                c.dueDate = existing
            } else if let r = rule {
                c.dueDate = firstDay(rule: r, today: todayEpochDay())
            }
            return c
        }
    }

    public func quickAddTodo(text: String, due: Int? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        quiet {
            guard let session = self.repo.session else { return }
            let id = try session.save(entryId: nil, kind: .todo, folderId: nil, title: trimmed, body: "")
            if let due = due {
                _ = try session.setDue(entryIds: [id], day: Int32(due))
            }
            try self.refresh(session: session)
        }
    }

    public func toggleDraftDone() {
        if guarded() { return }
        guard let d = currentDraft() else { return }
        if d.done || d.repeatRule == nil || d.dueDate == nil {
            editDraft { c in
                var m = c
                m.done = !m.done
                return m
            }
            return
        }
        quiet {
            guard let session = self.repo.session else { return }
            try self.saveDraft(session: session, only: d.token)
            guard let id = self.entryOf(token: d.token) else { return }
            let moved = try session.complete(entryId: id, today: Int32(todayEpochDay())).map { Int($0) }
            self.editDraftOf(id: id) { item in
                var m = item
                let newDue = moved ?? item.dueDate
                m.dueDate = newDue
                m.done = (moved == nil)
                m.base.dueDate = newDue
                m.base.done = (moved == nil)
                return m
            }
        }
    }

    public func moveTask(id: String, to column: TaskColumn) {
        quiet {
            guard let session = self.repo.session else { return }
            guard let e = self.ui.entries.first(where: { $0.entryId == id }) else { return }
            if TaskColumn.of(e) == column { return }
            switch column {
            case .todo:
                if e.doing { _ = try session.setDoing(entryIds: [id], doing: false) }
                if e.done { try session.setDone(entryId: id, done: false) }
            case .doing:
                _ = try session.setDoing(entryIds: [id], doing: true)
            case .done:
                if let next = try session.complete(entryId: id, today: Int32(todayEpochDay())) {
                    self.ui.nextDue = NextDue(title: e.title, day: Int(next))
                }
            }
            try self.refresh(session: session)
        }
    }

    public func setTodoView(_ view: AppSettings.TodoView) {
        var v = ui.appSettings
        v.todoView = view
        updateAppSettings(v)
    }

    // MARK: - Read-only, burning, history

    private func onDraftEntry(_ block: (Session, String) throws -> Void) {
        guard let d = currentDraft(), !d.burnt else { return }
        quiet {
            guard let session = self.repo.session else { return }
            try self.saveDraft(session: session, only: d.token)
            guard let id = self.entryOf(token: d.token) else { return }
            try block(session, id)
            guard let e = try session.entry(id) else { return }
            self.editDraftOf(id: id) { item in
                var c = item
                c.readOnly = e.readOnly
                c.burnAtMs = e.burnAtMs
                c.burnOnRead = e.burnOnRead
                c.updatedMs = e.updatedMs
                return c
            }
        }
    }

    public func setDraftReadOnly(on: Bool) {
        onDraftEntry { s, id in _ = try s.setReadOnly(entryIds: [id], readOnly: on) }
    }

    public func setDraftBurn(atMs: Int64?, onRead: Bool) {
        onDraftEntry { s, id in
            try s.setBurn(entryId: id, atMs: atMs, onRead: onRead)
            if let at = atMs, at <= Int64(Date().timeIntervalSince1970 * 1000.0) {
                _ = self.burnDue(session: s)
            }
        }
    }

    public func openHistory() {
        onDraftEntry { s, id in
            let h = try s.history(entryId: id)
            let manual = (try s.purgeMode()) == .manual
            if case .editor(let draft, _, _) = self.ui.screen, draft.entryId == id {
                self.ui.history = h
                self.ui.purgeManual = manual
            }
        }
    }

    public func closeHistory() {
        ui.history = nil
    }

    public func restoreRevision(_ r: Revision) {
        if guarded() { return }
        onDraftEntry { s, id in
            self.saveLock.lock()
            defer { self.saveLock.unlock() }
            try s.restoreRevision(entryId: id, revisionId: r.revisionId)
            if let e = try s.entry(id) {
                self.editDraftOf(id: id) { $0.rebase(e) }
            }
            self.ui.history = nil
        }
    }

    private func guarded() -> Bool {
        guard let d = currentDraft() else { return false }
        if !d.readOnly && !d.burnt { return false }
        fail("This entry is read-only")
        return true
    }

    private func burnOpen(session: Session) {
        guard let d = currentDraft(), d.burnt, let id = d.entryId else { return }
        burnLeft(session: session, id: id)
    }

    private func burnLeft(session: Session, id: String) {
        saveLock.lock()
        let gone = ((try? session.burn(entryIds: [id])) ?? 0) > 0
        saveLock.unlock()
        if gone {
            try? refresh(session: session)
        }
    }

    private func burnDue(session: Session) -> Bool {
        saveLock.lock()
        defer { saveLock.unlock() }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let burnt = ((try? session.burnDue(nowMs: nowMs)) ?? 0) > 0
        if burnt, let id = currentDraft()?.entryId, (try? session.entry(id)) == nil {
            editDraftOf(id: id) { c in
                var m = c
                m.burnt = true
                return m
            }
            ui.screen = .entryList
            ui.info = "This entry burnt while it was open"
            ui.history = nil
        }
        return burnt
    }

    // MARK: - Tags

    public func addDraftTag(_ tag: String) {
        editDraft { d in
            var t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            while t.hasPrefix("#") { t.removeFirst() }
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || d.tags.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
                return d
            }
            var c = d
            c.tags.append(t)
            return c
        }
    }

    public func removeDraftTag(_ tag: String) {
        editDraft { d in
            var c = d
            c.tags.removeAll { $0 == tag }
            return c
        }
    }

    public func tagSelected(tag: String) {
        onSelection { s, ids in _ = try s.addTag(entryIds: ids, tag: tag) }
    }

    public func renameTag(old: String, new: String) {
        var clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix("#") { clean.removeFirst() }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return }
        quiet {
            guard let session = self.repo.session else { return }
            _ = try session.renameTag(old: old, new: clean)
            self.replaceTagInQuery(old: old, new: clean)
            try self.refresh(session: session)
        }
    }

    public func deleteTag(_ tag: String) {
        quiet {
            guard let session = self.repo.session else { return }
            _ = try session.deleteTag(tag: tag)
            self.replaceTagInQuery(old: tag, new: nil)
            try self.refresh(session: session)
        }
    }

    private func replaceTagInQuery(old: String, new: String?) {
        let words = ui.query.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let next: [String] = words.compactMap { w in
            if w.caseInsensitiveCompare("#\(old)") == .orderedSame {
                return new.map { "#\($0)" }
            }
            return w
        }
        var dedup: [String] = []
        for w in next where !dedup.contains(w) {
            dedup.append(w)
        }
        if dedup != words {
            setQuery(dedup.joined(separator: " "))
        }
    }

    public func toggleTagFilter(tag: String) {
        let token = "#\(tag)"
        let words = ui.query.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let has = words.contains { $0.caseInsensitiveCompare(token) == .orderedSame }
        let next = has ? words.filter { $0.caseInsensitiveCompare(token) != .orderedSame } : words + [token]
        setQuery(next.joined(separator: " "))
    }

    // MARK: - Attachments

    public func reorderAttachments(order: [String]) {
        if guarded() { return }
        editDraft { d in
            var c = d
            c.attachments = order.compactMap { id in d.attachments.first(where: { $0.attachmentId == id }) }
            return c
        }
        guard let id = currentDraft()?.entryId else { return }
        quiet {
            guard let session = self.repo.session else { return }
            try session.reorderAttachments(entryId: id, attachmentIds: order)
            try self.refresh(session: session)
        }
    }

    public func thumbnail(id: String) -> [UInt8]? {
        if let cached = thumbCache[id] { return cached }
        guard let s = repo.session, let b = try? s.thumbnailData(attachmentId: id), let bytes = b else { return nil }
        thumbCache[id] = bytes
        return bytes
    }

    public func embedImage(id: String) -> [UInt8]? {
        if let cached = embedCache[id] { return cached }
        guard let s = repo.session, let bytes = try? s.attachmentData(attachmentId: id) else { return nil }
        embedCache[id] = bytes
        return bytes
    }

    public func fullImage(id: String) -> [UInt8]? {
        guard let s = repo.session else { return nil }
        return try? s.attachmentData(attachmentId: id)
    }

    private func ensureSaved(session: Session, token: Int64) throws -> String? {
        saveLock.lock()
        defer { saveLock.unlock() }
        guard let d = currentDraft(), d.token == token else { return nil }
        if let eid = d.entryId { return eid }
        let id = try session.save(entryId: nil, kind: d.kind, folderId: d.folderId, title: d.title, body: d.body)
        markSaved(d: d, id: id, meta: false)
        return id
    }

    private struct Upload {
        let data: [UInt8]
        let mime: String
        let thumbnail: [UInt8]?
        let durationMs: Int64
        let width: Int32
        let height: Int32
        let name: String
    }

    private func attach(forDraft: DraftRef? = nil, prepare: () throws -> Upload?) {
        guard let start = forDraft ?? currentDraft().map { DraftRef($0) } else { return }
        if currentDraft()?.token != start.token {
            fail("Could not attach file")
            return
        }
        if guarded() { return }
        ui.attaching = true
        defer { ui.attaching = false }
        do {
            guard let session = repo.session else { return }
            guard let u = try prepare() else { return }
            let id: String?
            if let existing = start.entryId {
                id = existing
            } else {
                id = try ensureSaved(session: session, token: start.token)
            }
            guard let targetId = id else {
                fail("Could not attach file")
                return
            }
            _ = try session.addAttachment(
                entryId: targetId,
                data: u.data,
                mime: u.mime,
                thumbnail: u.thumbnail,
                durationMs: u.durationMs,
                width: u.width,
                height: u.height,
                name: u.name
            )
            let list = (try session.entry(targetId))?.attachments ?? []
            editDraftOf(id: targetId) { d in
                var c = d
                c.attachments = list
                return c
            }
            try refresh(session: session)
        } catch CoreError.tooLarge {
            fail("File is too large (max \(FilePrep.maxMB) MB)")
        } catch {
            fail("Could not attach file")
        }
    }

    public func attachVoice(audio: [UInt8], durationMs: Int64) {
        attach {
            Upload(data: audio, mime: "audio/aac", thumbnail: nil, durationMs: durationMs, width: 0, height: 0, name: "")
        }
    }

    public func attachPreparedPhoto(_ prepared: ImagePrep.Prepared, targetDraft: DraftRef? = nil) {
        attach(forDraft: targetDraft) {
            Upload(
                data: prepared.jpeg,
                mime: "image/jpeg",
                thumbnail: prepared.thumbnail,
                durationMs: 0,
                width: Int32(prepared.width),
                height: Int32(prepared.height),
                name: ""
            )
        }
    }

    public func attachFileData(_ picked: FilePrep.Picked, videoProbe: FilePrep.Probe? = nil, audioDurationMs: Int64 = 0) {
        attach {
            if picked.mime.hasPrefix("audio/") {
                Upload(data: picked.bytes, mime: picked.mime, thumbnail: nil, durationMs: audioDurationMs, width: 0, height: 0, name: picked.name)
            } else if picked.mime.hasPrefix("video/") {
                Upload(
                    data: picked.bytes,
                    mime: picked.mime,
                    thumbnail: videoProbe?.thumbnail,
                    durationMs: videoProbe?.durationMs ?? 0,
                    width: Int32(videoProbe?.width ?? 0),
                    height: Int32(videoProbe?.height ?? 0),
                    name: picked.name
                )
            } else {
                Upload(data: picked.bytes, mime: picked.mime, thumbnail: nil, durationMs: 0, width: 0, height: 0, name: picked.name)
            }
        }
    }

    public func attachmentBytes(id: String) -> [UInt8]? {
        guard let s = repo.session else { return nil }
        return try? s.attachmentData(attachmentId: id)
    }

    public func removeAttachment(_ a: AttachmentInfo) {
        if guarded() { return }
        guard let id = currentDraft()?.entryId else { return }
        quiet {
            guard let session = self.repo.session else { return }
            if self.ui.playingId == a.attachmentId { self.stopVoice() }
            try session.removeAttachment(entryId: id, attachmentId: a.attachmentId)
            self.thumbCache.removeValue(forKey: a.attachmentId)
            self.embedCache.removeValue(forKey: a.attachmentId)
            let list = (try session.entry(id))?.attachments ?? []
            self.editDraftOf(id: id) { d in
                var c = d
                let filtered = d.body.components(separatedBy: "\n").filter { line in
                    Md.parseEmbed(line)?.embed == nil
                        ? true
                        : Md.parseEmbed(line)!.embed!.id != a.attachmentId
                }
                c.body = filtered.joined(separator: "\n")
                c.attachments = list
                return c
            }
            try self.refresh(session: session)
        }
    }

    public func toggleVoicePlaceholder(a: AttachmentInfo) {
        if ui.playingId == a.attachmentId {
            stopVoice()
        } else {
            ui.playingId = a.attachmentId
        }
    }

    public func stopVoice() {
        ui.playingId = nil
    }

    // MARK: - Draft editing & saving

    public func toggleDraftPinned() {
        editDraft { d in
            var c = d
            c.pinned = !c.pinned
            return c
        }
    }

    public func setDraftDiaryDate(day: Int) {
        if guarded() { return }
        editDraft { d in
            var c = d
            c.diaryDate = day
            return c
        }
    }

    public func setDiaryCalendar(on: Bool) {
        var v = ui.appSettings
        v.diaryCalendar = on
        updateAppSettings(v)
    }

    public func setDraftColor(color: Int) {
        editDraft { d in
            var c = d
            c.color = color
            return c
        }
    }

    public func setDraftFolder(folderId: String?) {
        editDraft { d in
            var c = d
            c.folderId = folderId
            return c
        }
    }

    public func editTitle(_ title: String) {
        repo.touch()
        if guarded() { return }
        editDraft { d in
            var c = d
            c.title = title
            return c
        }
    }

    public func editBody(_ body: String) {
        repo.touch()
        if guarded() { return }
        editDraft { d in
            var c = d
            c.body = body
            return c
        }
    }

    public func appendConflict() {
        if guarded() { return }
        editDraft { $0.withConflict() }
        quiet {
            if let s = self.repo.session {
                try self.saveDraft(session: s)
            }
        }
    }

    /// Persists the currently open draft immediately (used after link/folder changes in editor).
    public func saveCurrentDraftNow() {
        guard let session = repo.session else { return }
        try? saveDraft(session: session)
    }

    public func closeEditor() {
        work {
            self.stopVoice()
            guard let session = self.repo.session else { return }
            let back: BackTarget?
            if case .editor(_, _, let b) = self.ui.screen { back = b } else { back = nil }
            self.burnOpen(session: session)
            try self.saveDraft(session: session)
            switch back {
            case .entry(let id, let then)?:
                try self.refresh(session: session)
                if (try session.entry(id)) != nil {
                    self.open(session: session, id: id, back: then)
                } else {
                    self.showList(session: session)
                }
            case .graph(let focus, let then)?:
                try self.refresh(session: session)
                self.ui.screen = .graph(focus: focus, back: then)
                self.ui.links = try session.noteLinks()
            case nil:
                self.showList(session: session)
            }
        }
    }

    public func deleteEntry() {
        guard let start = currentDraft() else { return }
        deleteEntry(id: start.entryId)
    }

    private func deleteEntry(id: String?) {
        work {
            guard let session = self.repo.session else { return }
            if let id = id {
                _ = try session.trash(entryIds: [id])
                self.ui.justTrashed = [id]
            }
            self.showList(session: session)
        }
    }

    // MARK: - Settings, vault ops, backup, sync

    public func openSettings() {
        work {
            guard let session = self.repo.session else { return }
            self.ui.screen = .settings
            self.ui.wipeArmed = try session.wipeArmed()
            self.ui.reclaimableBlocks = Int(try session.reclaimableBlocks())
            self.ui.purgeManual = (try session.purgeMode()) == .manual
            self.ui.pendingPurgeBlocks = Int(try session.pendingPurgeBlocks())
            self.ui.info = nil
        }
    }

    public func merge(bytes: [UInt8], limit: UInt32 = VaultRepository.mergeLimit) {
        work {
            do {
                let result = try self.repo.mergeFromBytes(bytes, limit: limit)
                switch result {
                case .tooLarge(let blocks):
                    self.ui.largeMerge = LargeMerge(isSyncFile: false, blocks: blocks)
                case .merged(let blocks) where blocks == 0:
                    self.done("Already up to date")
                case .merged:
                    if let s = self.repo.session { try self.refresh(session: s) }
                    self.done("Merged")
                }
            } catch CoreError.invalid(let msg) where msg.contains("not a copy") {
                self.fail("This file is not a copy of this container")
            } catch {
                self.fail("Could not merge file")
            }
        }
    }

    public func confirmLargeMerge() {
        guard let large = ui.largeMerge else { return }
        ui.largeMerge = nil
        if large.isSyncFile {
            work { try self.syncNowWith(limit: UInt32.max) }
        }
    }

    public func dismissLargeMerge() {
        ui.largeMerge = nil
    }

    public func startSync(syncName: String, fresh: Bool = false) {
        work {
            var v = self.settings.current
            v.syncUri = "app-sync-managed"
            v.syncName = syncName.isEmpty ? "Sync file" : syncName
            self.updateAppSettings(v)
            self.ui.syncName = v.syncName
            try self.syncNowWith(limit: VaultRepository.mergeLimit, fresh: fresh)
        }
    }

    public func stopSync() {
        work {
            var v = self.settings.current
            v.syncUri = nil
            v.syncName = nil
            self.updateAppSettings(v)
            self.ui.syncName = nil
            self.done("Sync stopped")
        }
    }

    public func syncNow() {
        work { try self.syncNowWith(limit: VaultRepository.mergeLimit) }
    }

    private func syncNowWith(limit: UInt32, fresh: Bool = false) throws {
        guard let transport = syncTransport else {
            done("Synced")
            return
        }
        do {
            let result = try sync(transport: transport, limit: limit, fresh: fresh)
            switch result {
            case .tooLarge(let blocks):
                ui.largeMerge = LargeMerge(isSyncFile: true, blocks: blocks)
            case .merged:
                done("Synced")
            }
        } catch let problem as SyncFileProblem {
            if problem.otherContainer {
                ui.joinSync = true
            } else {
                fail("Sync file is not a container (\(problem.bytes) bytes)")
            }
        } catch {
            fail("Sync failed")
        }
    }

    private func autoSync(throttled: Bool = false) {
        guard let transport = syncTransport, settings.current.syncUri != nil else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if throttled && lastSyncTime != 0 && (now - lastSyncTime) < Self.syncEveryMs {
            return
        }
        _ = try? sync(transport: transport, limit: VaultRepository.mergeLimit, fresh: false)
    }

    private func sync(
        transport: VaultRepository.SyncTransport,
        limit: UInt32,
        fresh: Bool
    ) throws -> MergeResult {
        let result = try repo.syncWith(transport: transport, limit: limit, fresh: fresh)
        lastSyncTime = Date().timeIntervalSinceReferenceDate
        if case .merged(let blocks) = result, blocks > 0, let s = repo.session {
            try? refresh(session: s)
            rebaseDraft(session: s)
        }
        return result
    }

    private func currentSyncName() -> String? {
        let v = settings.current
        return v.syncUri != nil ? (v.syncName ?? "Sync file") : nil
    }

    public func dismissJoinSync() {
        ui.joinSync = false
    }

    public func exportMarkdown() {
        work {
            guard let session = self.repo.session else { return }
            _ = try MarkdownExport.write(session: session)
            self.done("Markdown archive exported")
        }
    }

    public func setPurgeManual(_ manual: Bool) {
        work {
            guard let session = self.repo.session else { return }
            try session.setPurgeMode(manual ? .manual : .immediate)
            self.ui.purgeManual = manual
        }
    }

    public func purgeNow() {
        work {
            guard let session = self.repo.session else { return }
            _ = try session.purgeNow()
            self.ui.pendingPurgeBlocks = 0
            self.ui.reclaimableBlocks = Int(try session.reclaimableBlocks())
            self.done("Replaced revisions erased")
        }
    }

    public func reclaimSpace() {
        work {
            _ = try self.repo.reclaimSpace()
            self.ui.reclaimableBlocks = 0
            self.done("Space reclaimed")
        }
    }

    public func closeSettings() {
        work {
            if let session = self.repo.session {
                self.showList(session: session)
            }
        }
    }

    public func changePassword(
        old: String,
        oldKeyfile: [UInt8]?,
        new: String,
        repeatPassword: String,
        newKeyfile: [UInt8]?
    ) {
        if old.isEmpty || new.isEmpty {
            fail("Password cannot be empty")
        } else if new != repeatPassword {
            fail("Passwords do not match")
        } else {
            work {
                let res = try self.repo.changePassword(old: old, oldKeyfile: oldKeyfile, new: new, newKeyfile: newKeyfile)
                switch res {
                case .changed: self.done("Password changed")
                case .wrongPassword: self.slowFail("Wrong password")
                case .passwordTaken: self.slowFail("This password already opens a vault. Choose another.")
                }
            }
        }
    }

    public func armWipe(targetPassword: String, keyfile: [UInt8]?) {
        if targetPassword.isEmpty {
            fail("Password cannot be empty")
            return
        }
        work {
            let res = try self.repo.armWipe(targetPassword: targetPassword, keyfile: keyfile)
            switch res {
            case .armed:
                self.ui.wipeArmed = true
                self.done("Wipe rule armed for next unlock")
            case .notFound:
                self.slowFail("No vault opens with that password")
            case .sameVault:
                self.slowFail("That is this vault's own password")
            }
        }
    }

    public func disarmWipe() {
        work {
            try self.repo.disarmWipe()
            self.ui.wipeArmed = false
            self.done("Wipe rule removed")
        }
    }

    public func deleteVault() {
        work {
            try self.repo.deleteVault()
            self.ui = UiState(appSettings: self.settings.current)
        }
    }

    public func backup() {
        work {
            _ = try self.repo.backupBytes()
            self.done("Backup saved")
        }
    }

    public func backupData() -> Data {
        do {
            return Data(try repo.backupBytes())
        } catch {
            fail("Could not create backup")
            return Data()
        }
    }

    public func backupToURL(_ url: URL) {
        work {
            let bytes = try self.repo.backupBytes()
            try Data(bytes).write(to: url, options: .atomic)
            self.done("Backup saved")
        }
    }

    public func restore(bytes: [UInt8], password: String, keyfile: [UInt8]?) {
        if password.isEmpty {
            fail("Password cannot be empty")
            return
        }
        work {
            do {
                let ok = try self.repo.restoreFromBytes(bytes, password: password, keyfile: keyfile)
                if !ok {
                    self.slowFail("No vault in this backup opens with that password")
                } else {
                    self.done("Backup restored")
                    if let s = self.repo.session {
                        self.showList(session: s)
                    }
                }
            } catch CoreError.invalid {
                self.fail("Not a valid backup container")
            } catch {
                self.fail("Could not restore backup")
            }
        }
    }

    public func importVault(bytes: [UInt8], password: String, keyfile: [UInt8]?) {
        if password.isEmpty {
            fail("Password cannot be empty")
            return
        }
        work {
            let result = try self.repo.importVault(bytes: bytes, password: password, keyfile: keyfile)
            switch result {
            case .notFound:
                self.slowFail("No vault in this file opens with that password")
            case .created:
                self.done("Vault imported as a new vault")
            case .merged(let n):
                self.done(n == 0 ? "Nothing new to import" : "Imported into existing vault")
            }
            if let s = self.repo.session {
                try self.refresh(session: s)
            }
        }
    }

    public func prepareExport(password: String, repeatPassword: String) {
        if password.isEmpty {
            fail("Password cannot be empty")
        } else if password != repeatPassword {
            fail("Passwords do not match")
        } else {
            work {
                if let old = self.pendingExportURL {
                    self.repo.discard(export: old)
                }
                self.pendingExportURL = try self.repo.exportVault(password: password)
                self.ui.exportReady = true
            }
        }
    }

    public func finishExport(saveURL: URL?) {
        ui.exportReady = false
        guard let file = pendingExportURL else { return }
        pendingExportURL = nil
        work {
            defer { self.repo.discard(export: file) }
            if let url = saveURL {
                let bytes = try Data(contentsOf: file)
                try bytes.write(to: url, options: .atomic)
                self.done("Vault exported")
            }
        }
    }

    public func pendingExportFileURL() -> URL? {
        return pendingExportURL
    }

    public func exportURL() throws -> URL {
        if let existing = pendingExportURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        return try repo.exportVault(password: "temp")
    }

    // MARK: - Draft persistence

    public func saveDraft(session: Session, only: Int64? = nil) throws {
        saveLock.lock()
        defer { saveLock.unlock() }
        guard let first = currentDraft(), only == nil || first.token == only else { return }
        if first.burnt { return }
        if first.entryId == nil && first.empty { return }
        if first.entryId != nil && !first.dirty && !first.metaDirty { return }
        // Rebase inside exclusive lock
        try repo.exclusive {
            try self.saveDraftNow(session: session, token: first.token)
        }
    }

    private func saveDraftNow(session: Session, token: Int64) throws {
        func openDraftNow() -> Draft? {
            guard let d = currentDraft(), d.token == token else { return nil }
            return d
        }
        if let id = openDraftNow()?.entryId, let e = try session.entry(id) {
            if let d = openDraftNow(), d.entryId == id, (e.title != d.savedTitle || e.body != d.savedBody || DraftMeta.of(e) != d.base) {
                editDraftOf(id: id) { $0.rebase(e) }
            }
        }
        guard let ready = openDraftNow() else { return }
        if ready.burnt { return }
        if ready.entryId == nil && ready.empty { return }
        if ready.entryId != nil && !ready.dirty && !ready.metaDirty { return }
        if ready.conflictBody != nil, let eid = ready.entryId {
            editDraftOf(id: eid) { $0.withConflict() }
        }
        guard let d = openDraftNow() else { return }
        let id: String
        if d.dirty || d.entryId == nil {
            id = try session.save(entryId: d.entryId, kind: d.kind, folderId: d.folderId, title: d.title, body: d.body)
        } else if let existing = d.entryId {
            id = existing
        } else {
            return
        }
        if d.entryId == nil {
            markSaved(d: d, id: id, meta: false)
        }
        let ids = [id]
        let b = d.base
        if d.kind == .todo {
            if d.done != b.done { try session.setDone(entryId: id, done: d.done) }
            if d.dueDate != b.dueDate { _ = try session.setDue(entryIds: ids, day: d.dueDate.map { Int32($0) }) }
            if d.dueDate != nil && (d.repeatRule != b.repeatRule || d.dueDate != b.dueDate) {
                try session.setRepeat(entryId: id, repeatRule: d.repeatRule, today: Int32(todayEpochDay()))
            }
        }
        if d.kind == .diary, let dd = d.diaryDate, dd != b.diaryDate {
            try session.setDiaryDate(entryId: id, day: Int32(dd))
        }
        if d.pinned != b.pinned { _ = try session.setPinned(entryIds: ids, pinned: d.pinned) }
        if d.color != b.color { _ = try session.setColor(entryIds: ids, color: Int32(d.color)) }
        if d.folderId != b.folderId { _ = try session.moveToFolder(entryIds: ids, folderId: d.folderId) }
        if d.tags != b.tags { try session.setTags(entryId: id, tags: d.tags) }

        guard let stored = try session.entry(id) else {
            markSaved(d: d, id: id, meta: true)
            return
        }
        editDraft { now in
            if now.token != d.token || (now.entryId != d.entryId && now.entryId != id) {
                return now
            }
            return now.afterSave(saved: d, id: id, e: stored)
        }
    }

    private func autosave(session: Session) throws {
        try saveDraft(session: session)
    }

    private func markSaved(d: Draft, id: String, meta: Bool) {
        editDraft { now in
            if now.token != d.token || now.entryId != d.entryId { return now }
            var c = now
            c.entryId = id
            c.savedTitle = d.title
            c.savedBody = d.body
            if meta { c.base = d.meta }
            return c
        }
    }

    private func entryOf(token: Int64) -> String? {
        guard let d = currentDraft(), d.token == token else { return nil }
        return d.entryId
    }

    private func editDraftOf(id: String, _ change: (Draft) -> Draft) {
        editDraft { d in
            d.entryId == id ? change(d) : d
        }
    }

    private func rebaseDraft(session: Session) {
        saveLock.lock()
        defer { saveLock.unlock() }
        guard let id = currentDraft()?.entryId, let e = try? session.entry(id) else { return }
        editDraftOf(id: id) { $0.rebase(e) }
    }

    private func refresh(session: Session) throws {
        let folders = try session.folders()
        let all = try session.entries()
        let folderIds = Set(folders.map { $0.folderId })
        ui.entries = ui.query.trimmingCharacters(in: .whitespaces).isEmpty ? all : (try session.search(ui.query))
        ui.allEntries = all
        ui.folders = folders
        ui.tags = try session.tags()
        if let ff = ui.folderFilter, !folderIds.contains(ff) {
            ui.folderFilter = nil
        }
        if let sf = ui.searchFolder, !folderIds.contains(sf) {
            ui.searchFolder = nil
        }
    }

    private func showList(session: Session) {
        _ = burnDue(session: session)
        _ = try? refresh(session: session)
        ui.screen = .entryList
        ui.error = nil
        ui.info = nil
    }

    private func quiet(_ block: () throws -> Void) {
        do {
            try block()
        } catch CoreError.readOnly {
            fail("This entry is read-only")
        } catch {
            fail("Something went wrong")
        }
    }

    private func currentDraft() -> Draft? {
        if case .editor(let d, _, _) = ui.screen { return d }
        return nil
    }

    private func editDraft(_ change: (Draft) -> Draft) {
        if case .editor(let d, let visit, let back) = ui.screen {
            ui.screen = .editor(draft: change(d), visit: visit, back: back)
        }
    }

    private func failSave(_ error: Error) {
        if let ce = error as? CoreError {
            switch ce {
            case .tooLarge: fail("Entry is too large")
            case .readOnly: fail("This entry is read-only")
            default: fail("Could not save")
            }
        } else {
            fail("Could not save")
        }
    }

    public func sealUnsaved(session: Session) {
        guard let d = currentDraft() else { return }
        if d.burnt || (!d.dirty && !d.metaDirty) { return }
        let bytes = UnsavedDraftCodec.encode(d)
        if let sealed = try? session.sealDraft(bytes) {
            repo.keepSealed(sealed)
        }
    }

    public func restoreUnsaved(session: Session) {
        let sealedList = repo.allSealedDrafts().reversed()
        var opened: ([UInt8], [UInt8])? = nil
        for s in sealedList {
            if let p = try? session.openDraft(s) {
                opened = (s, p)
                break
            }
        }
        guard let (sealed, bytes) = opened else { return }
        repo.dropSealed(sealed)
        guard let d = UnsavedDraftCodec.decode(bytes) else { return }
        var stored: EntryDetail? = nil
        if let eid = d.entryId {
            stored = try? session.entry(eid)
        }
        let burning = d.burnOnRead || d.burnAtMs != nil
        if burning {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            if stored == nil || (d.burnAtMs != nil && d.burnAtMs! <= nowMs) {
                return
            }
        }
        var draft: Draft
        if let e = stored {
            draft = d
            draft.savedTitle = e.title
            draft.savedBody = e.body
            draft.base = DraftMeta.of(e)
            draft.attachments = e.attachments
            draft.updatedMs = e.updatedMs
            draft.readOnly = e.readOnly
            draft.burnAtMs = e.burnAtMs
            draft.burnOnRead = e.burnOnRead
            draft.base = DraftMeta.of(e)
        } else {
            draft = d
            draft.entryId = nil
            draft.savedTitle = ""
            draft.savedBody = ""
            draft.base = DraftMeta()
        }
        ui.screen = .editor(draft: draft, visit: DocKeyGenerator.shared.next(), back: nil)
        ui.info = "Restored unsaved draft"
    }

    private func fail(_ message: String) {
        ui.error = message
        ui.info = nil
    }

    private func slowFail(_ message: String) {
        if let delay = wrongDelayOverride {
            if delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
        } else {
            Thread.sleep(forTimeInterval: Double(Self.wrongPasswordDelayMs) / 1000.0)
        }
        fail(message)
    }

    /// Test helper: override the 1-second pause in slowFail for fast unit tests.
    public func setWrongPasswordDelayOverride(_ seconds: TimeInterval?) {
        wrongDelayOverride = seconds
    }

    private func done(_ message: String) {
        ui.info = message
        ui.error = nil
    }

    private func work(_ block: () throws -> Void) {
        ui.busy = true
        ui.error = nil
        ui.info = nil
        defer { ui.busy = false }
        do {
            try block()
        } catch let ce as CoreError {
            switch ce {
            case .tooLarge: fail("Entry is too large")
            case .readOnly: fail("This entry is read-only")
            default: fail("Something went wrong")
            }
        } catch {
            fail("Something went wrong")
        }
    }
}

private extension MdBlock {
    var embed: (id: String, align: MdAlign, size: MdSize)? {
        if case .embed(let id, let align, let size) = self { return (id, align, size) }
        return nil
    }
}
