// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import PalimpsestCore

/// Ports DocTest.kt, LinksTest.kt, FoldersTest.kt, MarkdownExportTest.kt, DraftTest.kt, UnsavedDraftTest.kt.
final class DocumentAndDraftTests: XCTestCase {
    private let a = String(repeating: "a", count: 32)
    private let b = String(repeating: "b", count: 32)

    private func summarized(_ doc: [DocBlock]) -> [String] {
        doc.map { block in
            switch block {
            case .text(let t): return "T:\(t.text)"
            case .photo(let p): return "P:\(String(p.id.prefix(1)))/\(p.side)"
            case .table(let t): return "G:" + t.cells.map { $0.joined(separator: ",") }.joined(separator: ";")
            case .toggle(let t): return "V:\(t.summary)|\(t.body)"
            }
        }
    }

    // MARK: - DocTest

    func testToggles() {
        let body = "intro\n<details>\n<summary>Text &amp; more</summary>\n\nExample\n- [ ] task\n</details>\nafter"
        let doc = Doc.parse(body: body)
        XCTAssertEqual(summarized(doc), ["T:intro", "V:Text & more|Example\n- [ ] task", "T:after"])
        XCTAssertEqual(Doc.serialize(doc), body)

        let nested = "<details open><summary>Out</summary>\n<details>\n<summary>In</summary>\n</details>\n</details>"
        XCTAssertEqual(summarized(Doc.parse(body: nested)), ["T:", "V:Out|<details>\n<summary>In</summary>\n</details>", "T:"])

        XCTAssertEqual(summarized(Doc.parse(body: "<details>\n<summary>x</summary>\nbody")), ["T:<details>\n<summary>x</summary>\nbody"])
        XCTAssertEqual(Doc.parse(body: "```\n<details>\n<summary>x</summary>\n</details>\n```").count, 1)

        let made: [DocBlock] = [
            .text(DocText(key: 1, text: "a")),
            .toggle(DocToggle(key: 2, summary: "a < b", body: "")),
            .text(DocText(key: 3, text: ""))
        ]
        let serialized = Doc.serialize(made)
        XCTAssertEqual(serialized, "a\n<details>\n<summary>a &lt; b</summary>\n</details>")
        XCTAssertEqual(summarized(Doc.parse(body: serialized))[1], "V:a < b|")
    }

    func testUnwrappingToggleJoinsText() {
        let doc: [DocBlock] = [
            .text(DocText(key: 1, text: "before")),
            .toggle(DocToggle(key: 2, summary: "sum", body: "body")),
            .text(DocText(key: 3, text: "after"))
        ]
        let (out, focus) = Doc.unwrap(doc, key: 2)
        XCTAssertEqual(summarized(out), ["T:before\nsum\nbody\nafter"])
        XCTAssertEqual(focus, FocusRequest(key: 1, offset: 7))
    }

    func testInsertMenuMatches() {
        XCTAssertTrue(InsertItem.toggle.matches(query: "tog"))
        XCTAssertTrue(InsertItem.h1.matches(query: "h1"))
        XCTAssertFalse(InsertItem.h1.matches(query: "video"))
        XCTAssertTrue(InsertItem.tasks.matches(query: ""))
    }

    func testDocTables() {
        let body = "intro\n| a | b \\| c |\n|---|--:|\n| 1 | 2 |\n\nafter | not a row\n```\n| x | y |\n|---|---|\n```"
        let doc = Doc.parse(body: body)
        XCTAssertEqual(summarized(doc), [
            "T:intro",
            "G:a,b | c;1,2",
            "T:after | not a row\n```\n| x | y |\n|---|---|\n```"
        ])
        XCTAssertEqual(Doc.serialize(doc), body)

        if case .table(let t) = doc[1] {
            XCTAssertEqual(t.align, [.start, .end])
            let grown = t.addRow(at: t.rows).addCol(at: 1).setCell(row: 2, col: 1, text: "new").setAlign(col: 1, to: .center)
            XCTAssertEqual(grown.markdown(), ["| a |  | b \\| c |", "|---|:-:|--:|", "| 1 |  | 2 |", "|  | new |  |"])
            XCTAssertEqual(t.removeRow(row: 0), t)
            XCTAssertEqual(t.removeCol(col: 0).removeCol(col: 0).cols, 1)
        } else {
            XCTFail("Expected table")
        }

        let base = Doc.parse(body: "x")
        let start = Doc.insert(base, photo: .table(DocTable.empty(key: DocKeyGenerator.shared.next())), textKey: base[0].key, offset: 0)
        XCTAssertEqual(Doc.serialize(start), "|  |  |\n|---|---|\n|  |  |\n|  |  |\n\nx")
        XCTAssertEqual(Doc.serialize(Doc.remove(start, key: start[1].key)), "x")
    }

    func testDocRoundTrips() {
        let bodies = [
            "",
            "just text\n\nmore",
            "intro\n![center l](att:\(a))\nafter",
            "![left s](att:\(a))\nbeside\nstill beside\n\nbelow\n![right m](att:\(b))\n\nno side text",
            "![left m](att:\(a))\n![center l](att:\(b))",
            "x\n\n![center l](att:\(a))\n\n\ny"
        ]
        for body in bodies {
            XCTAssertEqual(Doc.serialize(Doc.parse(body: body)), body)
        }
        let doc = Doc.parse(body: bodies[3])
        XCTAssertEqual(summarized(doc), ["T:", "P:a/beside\nstill beside", "T:below", "P:b/", "T:no side text"])
    }

    func testDocMoveRemoveInsert() {
        let doc = Doc.parse(body: "one\ntwo\n![center l](att:\(a))\nthree")
        let photoKey = doc[1].key
        let firstKey = doc[0].key
        let lastKey = doc[2].key

        let moved = Doc.move(doc, key: photoKey, textKey: firstKey, offset: 4)
        XCTAssertEqual(Doc.serialize(moved), "one\n![center l](att:\(a))\ntwo\nthree")
        XCTAssertEqual(Doc.serialize(Doc.move(doc, key: photoKey, textKey: lastKey, offset: 5)), "one\ntwo\nthree\n![center l](att:\(a))")
        XCTAssertEqual(Doc.serialize(Doc.remove(doc, key: photoKey)), "one\ntwo\nthree")

        let base = Doc.parse(body: "one\ntwo")
        let added = Doc.insert(base, photo: .photo(DocPhoto(key: DocKeyGenerator.shared.next(), id: b, align: .start, size: .s)), textKey: base[0].key, offset: 3)
        XCTAssertEqual(Doc.serialize(added), "one\n![left s](att:\(b))\n\ntwo")
    }

    func testDocWrapAndSideText() {
        let doc = Doc.parse(body: "![left s](att:\(a))\nbeside\n\nbelow")
        let photoKey = doc[1].key
        let unwrapped = Doc.update(doc, key: photoKey) { p in
            var c = p; c.size = .l; return c
        }
        XCTAssertEqual(Doc.serialize(unwrapped), "![left l](att:\(a))\nbeside\nbelow")

        let (split, movedKey) = Doc.setSide(doc, key: photoKey, side: "beside\n\nnew line")
        XCTAssertEqual(movedKey, split[2].key)
        XCTAssertEqual(Doc.serialize(split), "![left s](att:\(a))\nbeside\n\nnew line\nbelow")

        let (same, noneKey) = Doc.setSide(doc, key: photoKey, side: "beside\nmore")
        XCTAssertNil(noneKey)
        XCTAssertEqual(Doc.serialize(same), "![left s](att:\(a))\nbeside\nmore\n\nbelow")
    }

    // MARK: - LinksTest

    func testLinksTargetsAppendRemoveAndUnlinkFolders() {
        let id1 = "11111111111111111111111111111111"
        let id2 = "22222222222222222222222222222222"
        XCTAssertEqual(Links.targets("see [A](note:\(id1)) and [B](folder:\(id2)) and [A2](note:\(id1))"), [id1, id2])

        let appended = Links.append("Hello\n\n", label: "Target [1]\nline", folder: false, id: id1)
        XCTAssertEqual(appended, "Hello\n\n[Target 1 line](note:\(id1))")

        let alone = "[A](note:\(id1))\nsecond"
        XCTAssertEqual(Links.remove(alone, id: id1), "second")
        let inline = "See [the plan](note:\(id1)) now"
        XCTAssertEqual(Links.remove(inline, id: id1), "See the plan now")
        XCTAssertEqual(Links.unlinkFolders("In [Work](folder:\(id2)) now"), "In Work now")
    }

    // MARK: - FoldersTest

    func testFoldersSubtreeAndPath() {
        let folders = [
            Folder(folderId: "a", name: "A", parentId: nil, depth: 0, noteCount: 0, body: ""),
            Folder(folderId: "b", name: "B", parentId: "a", depth: 1, noteCount: 0, body: ""),
            Folder(folderId: "c", name: "C", parentId: "b", depth: 2, noteCount: 0, body: ""),
            Folder(folderId: "d", name: "D", parentId: nil, depth: 0, noteCount: 0, body: "")
        ]
        XCTAssertEqual(folders.subtree("a"), ["a", "b", "c"])
        XCTAssertEqual(folders.subtree("b"), ["b", "c"])
        XCTAssertEqual(folders.subtree("missing"), [])
        XCTAssertEqual(folders.path("c").map { $0.name }, ["A", "B", "C"])
        XCTAssertEqual(folders.path(nil).count, 0)
    }

    // MARK: - MarkdownExportTest

    private func mkEntry(
        id: String,
        kind: EntryKind,
        title: String,
        body: String,
        folder: String? = nil,
        day: Int32? = nil,
        due: Int32? = nil,
        repeatRule: Repeat? = nil
    ) -> EntryDetail {
        EntryDetail(
            entryId: id, kind: kind, title: title, body: body, diaryDate: day,
            createdMs: 0, updatedMs: 0, done: false, folderId: folder, color: 0,
            pinned: false, trashedMs: nil, attachments: [], tags: ["work"],
            dueDate: due, repeatRule: repeatRule, conflictBody: nil,
            readOnly: false, burnAtMs: nil, burnOnRead: false, doing: false
        )
    }

    func testExportPathsAreUniqueAndSafe() {
        let folders = ["f": ["Work/Plans"]]
        let entries = [
            mkEntry(id: "1", kind: .note, title: "Plan: Q1?", body: "", folder: "f"),
            mkEntry(id: "2", kind: .note, title: "plan  q1", body: "", folder: "f"),
            mkEntry(id: "3", kind: .diary, title: "", body: "**Dear** diary", day: 20_000),
            mkEntry(id: "4", kind: .todo, title: "", body: "")
        ]
        let paths = MarkdownExport.paths(entries: entries, folders: folders)
        XCTAssertEqual(paths["1"], "Notes/Work Plans/Plan Q1.md")
        XCTAssertEqual(paths["2"], "Notes/Work Plans/plan q1 (2).md")
        XCTAssertEqual(paths["3"], "Diary/2024-10-04 Dear diary.md")
        XCTAssertEqual(paths["4"], "To-do/untitled.md")
    }

    func testExportLinksAndNestedFoldersAndTodos() {
        let note = mkEntry(id: "1", kind: .note, title: "Ideas", body: "see [other](note:2)\n![left s](att:\(a))", folder: "f")
        let paths = ["1": "Notes/Work/Ideas.md", "2": "Notes/Big plan.md"]
        let md = MarkdownExport.markdown(note, folders: ["f": ["Work"]], up: "../../", attachments: [a: "attachments/\(a).jpg"], paths: paths)
        XCTAssertTrue(md.hasPrefix("---\ntitle: \"Ideas\"\nkind: note\n"))
        XCTAssertTrue(md.contains("folder: \"Work\""))
        XCTAssertTrue(md.contains("tags: [\"work\"]"))
        XCTAssertTrue(md.contains("[other](../../Notes/Big%20plan.md)"))
        XCTAssertTrue(md.contains("![left s](../../attachments/\(a).jpg)"))

        let nested = MarkdownExport.folderPaths([
            Folder(folderId: "a", name: "Work", parentId: nil, depth: 0, noteCount: 0, body: ""),
            Folder(folderId: "b", name: "Plans", parentId: "a", depth: 1, noteCount: 0, body: "")
        ])
        XCTAssertEqual(nested["b"], ["Work", "Plans"])
        let nestedPaths = MarkdownExport.paths(entries: [mkEntry(id: "1", kind: .note, title: "Q1", body: "", folder: "b")], folders: nested)
        XCTAssertEqual(nestedPaths["1"], "Notes/Work/Plans/Q1.md")

        let todo = mkEntry(id: "1", kind: .todo, title: "Gym", body: "", due: 20_000, repeatRule: Repeat(unit: .week, every: 2, weekdays: 0b101, day: 0))
        let todoMd = MarkdownExport.markdown(todo, folders: [:], up: "", attachments: [:], paths: [:])
        XCTAssertTrue(todoMd.contains("due: 2024-10-04"))
        XCTAssertTrue(todoMd.contains("repeat:\n  unit: week\n  every: 2\n  weekdays: [mon, wed]\n"))

        XCTAssertEqual(MarkdownExport.fileExtension(mime: "application/octet-stream", name: "scan.PDF"), "pdf")
        XCTAssertEqual(MarkdownExport.fileExtension(mime: "video/mp4", name: "weird name"), "mp4")
    }

    // MARK: - DraftTest

    private func storedEntry(title: String = "t", body: String = "b", folder: String? = nil, tags: [String] = [], pinned: Bool = false) -> EntryDetail {
        EntryDetail(
            entryId: "e", kind: .note, title: title, body: body, diaryDate: nil,
            createdMs: 0, updatedMs: 0, done: false, folderId: folder, color: 0,
            pinned: pinned, trashedMs: nil, attachments: [], tags: tags,
            dueDate: nil, repeatRule: nil, conflictBody: nil, readOnly: false,
            burnAtMs: nil, burnOnRead: false, doing: false
        )
    }

    private func openedDraft(_ e: EntryDetail) -> Draft {
        Draft(
            entryId: e.entryId, kind: e.kind, title: e.title, body: e.body,
            savedTitle: e.title, savedBody: e.body, folderId: e.folderId,
            pinned: e.pinned, tags: e.tags, base: DraftMeta.of(e)
        )
    }

    func testDraftRebaseAndSave() {
        var d = openedDraft(storedEntry())
        d.pinned = true
        let r = d.rebase(storedEntry(folder: "f", tags: ["work"]))
        XCTAssertEqual(r.folderId, "f")
        XCTAssertEqual(r.tags, ["work"])
        XCTAssertTrue(r.pinned)
        var expectedBase = r.meta
        expectedBase.pinned = false
        XCTAssertEqual(r.base, expectedBase)

        // afterSave takes stored anchored repeat form
        let friday: Int = 20_000
        var todoEntry = storedEntry()
        todoEntry.kind = .todo
        todoEntry.dueDate = Int32(friday)
        todoEntry.repeatRule = Repeat(unit: .week, every: 1, weekdays: 1 << 4, day: 0)
        let weekly = Repeat(unit: .week, every: 1, weekdays: 0, day: 0)
        let todoDraft = Draft(
            entryId: "e", kind: .todo, title: "t", body: "b", savedTitle: "t", savedBody: "b",
            dueDate: friday, repeatRule: weekly
        )
        let saved = todoDraft.afterSave(saved: todoDraft, id: "e", e: todoEntry)
        XCTAssertEqual(saved.repeatRule, todoEntry.repeatRule)
        XCTAssertFalse(saved.metaDirty)

        let moved = saved.withDue(friday + 3)
        XCTAssertTrue(moved.metaDirty)

        // Conflict append idempotent
        var conflicted = openedDraft(storedEntry())
        conflicted.body = "mine"
        conflicted.conflictBody = "theirs"
        let merged = conflicted.withConflict()
        XCTAssertEqual(merged.body, "mine\n\n\u{2014}\u{2014}\u{2014}\n\ntheirs")
        XCTAssertNil(merged.conflictBody)
        var again = merged
        again.conflictBody = "theirs"
        XCTAssertEqual(again.withConflict().body, merged.body)

        // Core-added text on save comes into draft
        var savedDraft = openedDraft(storedEntry())
        savedDraft.body = "mine"
        let storedConflict = storedEntry(body: "mine\n\n\u{2014}\u{2014}\u{2014}\n\ntheirs")
        XCTAssertEqual(savedDraft.afterSave(saved: savedDraft, id: "e", e: storedConflict).body, storedConflict.body)
        var typingDraft = savedDraft
        typingDraft.body = "mine!"
        let typingRes = typingDraft.afterSave(saved: savedDraft, id: "e", e: storedConflict)
        XCTAssertEqual(typingRes.body, "mine!\n\n\u{2014}\u{2014}\u{2014}\n\ntheirs")
        XCTAssertTrue(typingRes.dirty)

        // Untouched text follows sync; both changed keeps ours & offers theirs
        let synced = openedDraft(storedEntry()).rebase(storedEntry(body: "new"))
        XCTAssertEqual(synced.body, "new")
        XCTAssertFalse(synced.dirty)
        XCTAssertNil(synced.conflictBody)

        var bothChanged = openedDraft(storedEntry())
        bothChanged.body = "mine"
        let clash = bothChanged.rebase(storedEntry(body: "theirs"))
        XCTAssertEqual(clash.body, "mine")
        XCTAssertEqual(clash.conflictBody, "theirs")
        var dismissed = clash
        dismissed.conflictBody = nil
        XCTAssertNil(dismissed.rebase(storedEntry(body: "theirs")).conflictBody)
    }

    // MARK: - UnsavedDraftTest

    func testUnsavedDraftCodecRoundTrip() {
        var d = Draft(
            entryId: "abcdef0123456789abcdef0123456789",
            kind: .todo,
            title: "Buy milk",
            body: "- [ ] milk",
            savedTitle: "Buy milk",
            savedBody: "- [ ] milk",
            done: true,
            diaryDate: 20_000,
            folderId: "11111111111111111111111111111111",
            color: 3,
            pinned: true,
            tags: ["home", "errands"],
            conflictBody: "other body",
            dueDate: 20_001,
            repeatRule: Repeat(unit: .week, every: 2, weekdays: 0b101, day: 0),
            readOnly: true,
            burnAtMs: 1_700_000_000_000,
            burnOnRead: true
        )
        let encoded = UnsavedDraftCodec.encode(d)
        let decoded = UnsavedDraftCodec.decode(encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.entryId, d.entryId)
        XCTAssertEqual(decoded?.kind, d.kind)
        XCTAssertEqual(decoded?.title, d.title)
        XCTAssertEqual(decoded?.body, d.body)
        XCTAssertEqual(decoded?.done, d.done)
        XCTAssertEqual(decoded?.diaryDate, d.diaryDate)
        XCTAssertEqual(decoded?.folderId, d.folderId)
        XCTAssertEqual(decoded?.color, d.color)
        XCTAssertEqual(decoded?.pinned, d.pinned)
        XCTAssertEqual(decoded?.tags, d.tags)
        XCTAssertEqual(decoded?.conflictBody, d.conflictBody)
        XCTAssertEqual(decoded?.dueDate, d.dueDate)
        XCTAssertEqual(decoded?.repeatRule, d.repeatRule)
        XCTAssertEqual(decoded?.readOnly, d.readOnly)
        XCTAssertEqual(decoded?.burnAtMs, d.burnAtMs)
        XCTAssertEqual(decoded?.burnOnRead, d.burnOnRead)

        // Damaged or wrong version returns nil
        XCTAssertNil(UnsavedDraftCodec.decode([]))
        XCTAssertNil(UnsavedDraftCodec.decode([99] + encoded.dropFirst()))
        d.entryId = nil
        d.repeatRule = nil
        d.burnAtMs = nil
        let decoded2 = UnsavedDraftCodec.decode(UnsavedDraftCodec.encode(d))
        XCTAssertNil(decoded2?.entryId)
        XCTAssertNil(decoded2?.repeatRule)
        XCTAssertNil(decoded2?.burnAtMs)
    }
}

private extension Draft {
    func withDue(_ day: Int) -> Draft {
        var c = self
        c.dueDate = day
        if let r = c.repeatRule {
            c.repeatRule = reanchorRepeat(r, old: savedTitle.isEmpty ? nil : self.dueDate)
        }
        return c
    }
}
