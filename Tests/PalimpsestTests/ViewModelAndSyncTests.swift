// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Integration tests for AppViewModel, VaultRepository, AppSettings, ClipboardGuard, PasswordStrength, Sync.
final class ViewModelAndSyncTests: XCTestCase {

    private func makeViewModel() -> (AppViewModel, URL) {
        let dir = makeTempDir("vm")
        let fileURL = dir.appendingPathComponent("container.bin")
        let transfersURL = dir.appendingPathComponent("transfers")
        let defaults = UserDefaults(suiteName: "palimpsest.test.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let mockClip = MockClipboard()
        let clipboard = ClipboardGuard(clipboard: mockClip, settings: settings)
        let repo = VaultRepository(fileURL: fileURL, transfersURL: transfersURL)
        let vm = AppViewModel(repo: repo, settings: settings, clipboard: clipboard)
        vm.setWrongPasswordDelayOverride(0.0)
        return (vm, dir)
    }

    func testViewModelCreateUnlockEntryCrudAndTrash() {
        let (vm, dir) = makeViewModel()
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertEqual(vm.ui.screen, .unlock)
        vm.showCreate()
        XCTAssertEqual(vm.ui.screen, .createVault)
        vm.createVault(password: "decoy password", repeatPassword: "decoy password", keyfile: nil)
        XCTAssertEqual(vm.ui.screen, .entryList)
        XCTAssertNotNil(vm.repo.session)

        // Create note via editor flow
        vm.newEntry(kind: .note)
        vm.editTitle("First Note")
        vm.editBody("Hello **world**")
        vm.addDraftTag("personal")
        vm.toggleDraftPinned()
        vm.closeEditor()

        XCTAssertEqual(vm.ui.entries.count, 1)
        let created = vm.ui.entries[0]
        XCTAssertEqual(created.title, "First Note")
        XCTAssertTrue(created.pinned)
        XCTAssertEqual(created.tags, ["personal"])

        // Open, edit, verify history / save
        vm.openEntry(id: created.entryId)
        if case .editor(let d, _, _) = vm.ui.screen {
            XCTAssertEqual(d.title, "First Note")
            vm.editBody("Updated **body**")
        } else {
            XCTFail("Expected editor")
        }
        vm.closeEditor()
        XCTAssertEqual(vm.ui.entries.first?.preview.contains("Updated") ?? false, true)

        // Search
        vm.setQuery("Updated")
        XCTAssertEqual(vm.ui.visible().count, 1)
        vm.setQuery("nomatch")
        XCTAssertEqual(vm.ui.visible().count, 0)
        vm.setQuery("")

        // Trash and undo
        vm.toggleSelect(id: created.entryId)
        vm.trashSelected()
        XCTAssertEqual(vm.ui.entries.first?.trashedMs != nil, true)
        vm.undoTrash()
        XCTAssertNil(vm.ui.entries.first?.trashedMs)

        // Lock
        vm.lock()
        XCTAssertEqual(vm.ui.screen, .unlock)
        XCTAssertNil(vm.repo.session)
    }

    func testViewModelTasksFoldersLinksAndGraph() {
        let (vm, dir) = makeViewModel()
        defer { try? FileManager.default.removeItem(at: dir) }

        vm.createVault(password: "test password 123", repeatPassword: "test password 123", keyfile: nil)

        // Folders
        vm.createFolder(name: "Projects")
        let folderId = vm.ui.folderFilter
        XCTAssertNotNil(folderId)
        XCTAssertEqual(vm.ui.folders.first?.name, "Projects")

        // Notes with links
        vm.newEntry(kind: .note)
        vm.editTitle("Alpha")
        vm.editBody("Body A")
        vm.closeEditor()
        let alpha = vm.ui.entries.first!.entryId

        vm.newEntry(kind: .note)
        vm.editTitle("Beta")
        vm.editBody("Body B")
        vm.closeEditor()
        let beta = vm.ui.entries.first(where: { $0.title == "Beta" })!.entryId

        vm.toggleLink(fromId: alpha, toId: beta)
        XCTAssertTrue(vm.ui.links.contains { $0.fromId == alpha && $0.toId == beta })

        // To-do with due date and repeat
        vm.newTask(due: 20_000)
        vm.editTitle("Weekly Gym")
        vm.setDraftRepeat(rule: Repeat(unit: .week, every: 1, weekdays: WORKDAYS, day: 0), start: 20_000)
        vm.closeEditor()
        let todo = vm.ui.entries.first(where: { $0.kind == .todo })!
        XCTAssertEqual(todo.title, "Weekly Gym")
        XCTAssertEqual(todo.dueDate, 20_000)
        XCTAssertNotNil(todo.repeatRule)

        // Mark doing and move on board
        vm.moveTask(id: todo.entryId, to: .doing)
        XCTAssertEqual(vm.ui.entries.first(where: { $0.entryId == todo.entryId })?.doing, true)
        vm.moveTask(id: todo.entryId, to: .todo)
        XCTAssertEqual(vm.ui.entries.first(where: { $0.entryId == todo.entryId })?.doing, false)

        // Diary calendar grouping
        vm.newEntry(kind: .diary, day: 20_000)
        vm.editTitle("Dear diary")
        vm.editBody("Today was good")
        vm.closeEditor()
        let diary = vm.ui.entries.first(where: { $0.kind == .diary })!
        let chosen = DiaryCalendarHelper.chosenEntries(items: vm.ui.entries, day: 20_000)
        XCTAssertEqual(chosen.map { $0.entryId }, [diary.entryId])

        // Graph nodes include all live entries and folders
        let nodes = vm.ui.graphNodes()
        XCTAssertGreaterThanOrEqual(nodes.count, 4)
    }

    func testViewModelSettingsBackupRestoreAndWipe() {
        let (vm, dir) = makeViewModel()
        defer { try? FileManager.default.removeItem(at: dir) }

        // App settings persistence
        var vals = vm.ui.appSettings
        vals.theme = .dark
        vals.sort = .title
        vals.todoView = .board
        vals.diaryCalendar = true
        vm.updateAppSettings(vals)
        XCTAssertEqual(vm.settings.current.theme, .dark)
        XCTAssertEqual(vm.settings.current.sort, .title)
        XCTAssertEqual(vm.settings.current.todoView, .board)
        XCTAssertTrue(vm.settings.current.diaryCalendar)

        // Create decoy and secret vaults, arm wipe from decoy targeting secret
        vm.createVault(password: "decoy", repeatPassword: "decoy", keyfile: nil)
        vm.newEntry(kind: .note)
        vm.editTitle("Decoy note")
        vm.closeEditor()
        vm.lock()

        vm.createVault(password: "secret", repeatPassword: "secret", keyfile: nil)
        vm.newEntry(kind: .note)
        vm.editTitle("Secret note")
        vm.closeEditor()
        vm.lock()

        vm.unlock(password: "decoy", keyfile: nil)
        XCTAssertEqual(vm.ui.screen, .entryList)
        vm.openSettings()
        XCTAssertTrue(vm.ui.wipeArmed == false)
        vm.armWipe(targetPassword: "secret", keyfile: nil)
        XCTAssertTrue(vm.ui.wipeArmed)
        vm.closeSettings()
        vm.lock()

        // Next unlock of decoy triggers wipe of secret
        vm.unlock(password: "decoy", keyfile: nil)
        vm.openSettings()
        XCTAssertFalse(vm.ui.wipeArmed)
        vm.closeSettings()
        vm.lock()

        // Secret vault destroyed
        vm.unlock(password: "secret", keyfile: nil)
        XCTAssertEqual(vm.ui.screen, .unlock)
        XCTAssertNotNil(vm.ui.error)
    }

    func testSyncBetweenTwoRepositories() throws {
        let (vmA, dirA) = makeViewModel()
        let (vmB, dirB) = makeViewModel()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        // A creates vault and note
        vmCreateVault(vmA, pw: "shared-pass")
        vmA.newEntry(kind: .note)
        vmA.editTitle("From A")
        vmA.editBody("Alpha text")
        vmA.closeEditor()

        // B starts as a copy of A's container (restore) then syncs via in-memory DataSyncTransport
        let backup = try vmA.repo.backupBytes()
        let transport = DataSyncTransport(data: Data(backup))

        vmCreateVault(vmB, pw: "second-pass")
        vmB.newEntry(kind: .note)
        vmB.editTitle("From B")
        vmB.editBody("Beta text")
        vmB.closeEditor()

        // Sync B into shared transport: merges A and B blocks
        _ = try vmB.repo.syncWith(transport: transport, limit: VaultRepository.mergeLimit)
        // Sync A with transport: receives B's blocks
        _ = try vmA.repo.syncWith(transport: transport, limit: VaultRepository.mergeLimit)

        // Reopen A and verify both vaults still unlock
        vmA.lock()
        vmA.unlock(password: "shared-pass", keyfile: nil)
        XCTAssertEqual(vmA.ui.entries.first?.title, "From A")
        vmA.lock()
        vmA.unlock(password: "second-pass", keyfile: nil)
        XCTAssertEqual(vmA.ui.entries.first?.title, "From B")
    }

    private func vmCreateVault(_ vm: AppViewModel, pw: String) {
        vm.createVault(password: pw, repeatPassword: pw, keyfile: nil)
    }

    func testClipboardGuardAndPasswordStrengthAndZip() {
        let defaults = UserDefaults(suiteName: "palimpsest.clip.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let mock = MockClipboard()
        let guardObj = ClipboardGuard(clipboard: mock, settings: settings)
        guardObj.copy("secret text")
        XCTAssertEqual(mock.text, "secret text")
        XCTAssertEqual(mock.currentLabel, "palimpsest")
        guardObj.clearOnLock()
        XCTAssertNil(mock.text)

        // Password strength checks
        XCTAssertEqual(PasswordStrength.estimate("password").score, 0)
        XCTAssertEqual(PasswordStrength.estimate("123456").score, 0)
        XCTAssertGreaterThanOrEqual(PasswordStrength.estimate("correct-horse-battery-staple-99!").score, 2)
        XCTAssertGreaterThan(PasswordStrength.estimate("correct-horse-battery-staple-99!").seconds, PasswordStrength.estimate("decoy").seconds)

        // ZIP builder validity
        let zip = ZipWriter.build(entries: [
            ZipWriter.Entry(path: "Notes/a.md", data: Array("hello".utf8)),
            ZipWriter.Entry(path: "Diary/b.md", data: Array("world".utf8))
        ])
        // Local file signature PK\x03\x04 and end of central directory PK\x05\x06
        XCTAssertEqual(Array(zip[0..<4]), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertTrue(zip.contains(0x50))
        let tail = Array(zip.suffix(22))
        XCTAssertEqual(Array(tail[0..<4]), [0x50, 0x4B, 0x05, 0x06])

        // CrashLog round trip
        let dir = makeTempDir("crash")
        defer { try? FileManager.default.removeItem(at: dir) }
        let crash = CrashLog(directory: dir)
        XCTAssertNil(crash.read())
        crash.writeReport(version: "0.6.0", threadName: "Main", error: CoreError.invalid("sample"), frames: ["A.swift:10"])
        let readBack = crash.read()
        XCTAssertTrue(readBack?.contains("Palimpsest 0.6.0") ?? false)
        crash.delete()
        XCTAssertNil(crash.read())
    }
}
