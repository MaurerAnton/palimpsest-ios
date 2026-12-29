# SPDX-License-Identifier: GPL-3.0-only

# Palimpsest iOS Port Parity Matrix

Upstream: `tetogon/Palimpsest` @ `1c6728c7d5471de17f2361e324b5ed32859d7497`
Upstream Kotlin LOC: `16,082` (`core/`, `app/`, including tests; plus `core-rs/` Rust core).
Target license: `GPL-3.0-only`.

All functionality is ported natively in Swift + SwiftUI with zero stubs and zero external
non-system dynamic libraries.

## 1. File-by-File Mapping (Upstream -> Swift)

| Upstream file | Swift counterpart | Coverage |
| --- | --- | --- |
| `core-rs/src/crypto.rs`, `core/src/main/kotlin/app/palimpsest/core/Crypto.kt`, `SodiumCrypto.kt` | `Sources/PalimpsestCore/Crypto.swift` | Pure Swift BLAKE2b (arbitrary length/key/salt/personal), Argon2id v0x13 (t=3, m=64MiB, p=1, 64-bit U128 blocks), XChaCha20-Poly1305 AEAD + Poly1305, random bytes, constant-time equality, zeroization. |
| `core-rs/src/format.rs`, `core/src/main/kotlin/app/palimpsest/core/Format.kt`, `Bytes.kt` | `Sources/PalimpsestCore/Format.swift` | Format v1 constants, hex encoding/decoding, entry/wrap locators, little-endian helpers. |
| `core-rs/src/keys.rs`, `core/src/main/kotlin/app/palimpsest/core/Keys.kt` | `Sources/PalimpsestCore/Keys.swift` | Password normalization (NFC), Argon2id master/KDF, keyfile digest mixing, locator derivation, block sealing/opening, chaff, erased/shredded blocks, padding. |
| `core-rs/src/tlv.rs`, `core/src/main/kotlin/app/palimpsest/core/Tlv.kt` | `Sources/PalimpsestCore/Tlv.swift` | Canonical LEB128 TLV codec with strict bounds (4-byte varint, max 2^20). |
| `core-rs/src/frame.rs`, `core/src/main/kotlin/app/palimpsest/core/Frame.kt` | `Sources/PalimpsestCore/Frame.swift` | Frame kinds, encode/decode, block splitting, `FrameAssembler`. |
| `core-rs/src/op.rs`, `core/src/main/kotlin/app/palimpsest/core/Op.kt` | `Sources/PalimpsestCore/Op.swift` | `PutOp`, `DeleteOp`, `RevokeOp`, unknown TLV preservation, canonical supersedes comparison, entry ID ordering. |
| `core-rs/src/attachment.rs` | `Sources/PalimpsestCore/AttachmentModel.swift` | Attachment nested TLV metadata, blob ranges, per-part nonces, part count calculation. |
| `core-rs/src/repeat.rs` | `Sources/PalimpsestCore/RepeatModel.swift` | `RepeatUnit`, `Repeat` codec, calendar math (weekday, ISO-like week, leap year, civil/days), occurrence stepping/anchoring. |
| `core-rs/src/chaff.rs`, `core/src/main/kotlin/app/palimpsest/core/Chaff.kt` | `Sources/PalimpsestCore/Chaff.swift` | Chaff RNG, system and deterministic LCG RNG, chaff policy on create/commit/session-end/background bursts. |
| `core-rs/src/state.rs`, `core/src/main/kotlin/app/palimpsest/core/VaultState.kt`, `VaultStateTest.kt` | `Sources/PalimpsestCore/State.swift` | Entry head resolution, superseding ops, conflict detection, resurrection prevention. |
| `core-rs/src/heap.rs`, `core/src/main/kotlin/app/palimpsest/core/HeapFile.kt` | `Sources/PalimpsestCore/HeapFile.swift` | 4096-byte block heap, `.nonces` cache, tail validation, torn-tail repair/rollback, overwrite/compaction, copy/replace, copy counting, fault injection hook. |
| `core-rs/src/container.rs`, `core/src/main/kotlin/app/palimpsest/core/Container.kt` | `Sources/PalimpsestCore/Container.swift` | Container open/create/unlock, multi-vault merge, revoked keywrap erasure, armed wipe execution, expired trash purge, backup/restore, export/import, change password, arm/disarm wipe, delete vault, reclaim space, merge, sync patch, background chaff, block count. |
| `core-rs/src/session.rs`, `core/src/main/kotlin/app/palimpsest/core/VaultSession.kt` | `Sources/PalimpsestCore/Session.swift` | Vault session: load, heal erased attachments, purge dead, deferred purge mode, save with blobs/revoke, attachments, reorder, diary date, done/doing, repeating completion, repeat rules, conflict revision/carry merge, bulk attrs/delete, folders tree/move/rename/delete/reorder, expired trash purge, trash/restore/empty, delete/burn/burnDue, history/restore, reload, settings, lock/wipe, remap, import, copy blob, summaries/search/snippets, note links, tags rename/delete, seal/open drafts. |
| `core-rs/src/tests.rs`, `core-rs/tests/vectors.rs` | `Tests/PalimpsestTests/CryptoAndVectorTests.swift` | Exact vectors from upstream `test-vectors/primitives.json` (master, KDF, keyed_hash16, locator nonce, AEAD, Argon2id) and RFC BLAKE2b tests. |
| `core/src/test/kotlin/app/palimpsest/core/CodecTest.kt` | `Tests/PalimpsestTests/CodecAndFrameTests.swift` | TLV, Frame, FrameAssembler, Op, RevokeOp, AttachmentRef, Repeat, ChaffPolicy, VaultState tests. |
| `core/src/test/kotlin/app/palimpsest/core/ContainerTest.kt`, `HeapFileTest.kt`, `IndistinguishabilityTest.kt` | `Tests/PalimpsestTests/ContainerAndSessionTests.swift` | HeapFile, two-vault deniability, keyfile/change password, armed wipe, backup/restore/export/import/merge, session folders/attachments/tags/trash/burn/sealed drafts, delete vault. |
| `app/src/main/kotlin/app/palimpsest/ui/Markdown.kt`, `Highlight.kt`, `Math.kt`, `Find.kt` | `Sources/PalimpsestCore/MarkdownEngine.swift`, `CodeHighlighter.swift` | Full Markdown parser (blocks, alignment, embeds, tasks, quotes, rules, code fences, tables, math, inline tokens), task toggling, word count, find terms/ranges, formula/plain previews, 17-language syntax highlighter. |
| `app/src/main/kotlin/app/palimpsest/ui/Doc.kt`, `DocumentEditor.kt`, `Insert.kt`, `TableEditor.kt` | `Sources/PalimpsestCore/DocModel.swift`, `Sources/PalimpsestApp/EntryEditorView.swift` | Document block model (text, photo, toggle, table), parse/serialize, insert/remove/move/update/unwrap, side alignment, embedded attachment IDs, full block editor UI + slash insert menu + formatting toolbar + photo/toggle/table editors. |
| `app/src/main/kotlin/app/palimpsest/ui/Links.kt`, `GraphScreen.kt` | `Sources/PalimpsestCore/Links.swift`, `Sources/PalimpsestApp/GraphView.swift`, `LinksPanelView.swift` | Note target parsing, link append/remove, folder unlink cleanup, node kinds, incoming/outgoing/unlinked graph queries, force-directed Fruchterman-Reingold canvas graph with local mode and filters. |
| `app/src/main/kotlin/app/palimpsest/ui/Tasks.kt`, `TaskViews.kt`, `Dates.kt`, `DiaryCalendar.kt` | `Sources/PalimpsestCore/TasksModel.swift`, `UiModels.swift`, `Sources/PalimpsestApp/HomeView.swift` | Workdays, epoch-day conversions, overdue logic, repeat re-anchoring/presets/upcoming occurrences, due/repeat labels, task columns, month and diary calendar grids, Notes/Diary/Timeline/Calendar/Todo List/Today/Calendar/Board views. |
| `app/src/main/kotlin/app/palimpsest/ui/UnsavedDraft.kt`, `DraftTest.kt`, `UnsavedDraftTest.kt` | `Sources/PalimpsestCore/UnsavedDraftModel.swift`, `DraftModel.swift` | Unsaved draft v2 binary codec, `Draft` dirty/empty/meta/metaDirty/rebase/afterSave/withConflict. |
| `app/src/main/kotlin/app/palimpsest/ui/MarkdownExport.kt` | `Sources/PalimpsestCore/MarkdownExport.swift` | Pure Swift ZIP writer (CRC32) and Markdown export with YAML frontmatter, repeats, folder paths, attachments. |
| `app/src/main/kotlin/app/palimpsest/ui/PasswordStrength.kt` | `Sources/PalimpsestCore/PasswordStrength.swift` | Password entropy estimation, strength label, crack-time estimate. |
| `app/src/main/kotlin/app/palimpsest/Media.kt`, `InMemoryCamera.kt`, `Files.kt`, `Keyfile.kt`, `ClipboardGuard.kt`, `CrashLog.kt`, `CropDialog.kt` | `Sources/PalimpsestCore/MediaPrep.swift`, `Sources/PalimpsestApp/CropView.swift`, `EntryEditorView.swift` | Image decode/EXIF orientation/rotate/crop/JPEG+thumbnail metadata stripping, 8 MiB file picker prep, video probe, injectable clipboard guard, crash log, keyfile digest/create. |
| `app/src/main/kotlin/app/palimpsest/AppSettings.kt`, `ChaffWorker.kt`, `VaultRepository.kt` | `Sources/PalimpsestCore/AppSettings.swift`, `VaultRepository.swift` | App settings persistence, lazy container repo, background chaff, backup/restore/merge, sealed draft queue, delta sync transport, export/import. |
| `app/src/main/kotlin/app/palimpsest/ui/AppViewModel.kt` | `Sources/PalimpsestCore/AppViewModel.swift`, `UiModels.swift` | Complete ViewModel state machine for unlock/create/lock, editor drafts, sections, selection, trash/undo, folders, search, tasks, read-only/burn/history, tags, attachments, conflict handling, settings, backup/export/import/wipe/change password/purge/reclaim, sync, unsaved draft sealing/restoration. |
| `app/src/main/kotlin/app/palimpsest/ui/HomeScreen.kt`, `TrashScreen.kt`, `EditorScreen.kt`, `Screens.kt`, `EntryExtras.kt`, `Attachments.kt`, `SecureTextField.kt`, `Tags.kt`, `Theme.kt`, `Glyphs.kt`, `DragMove.kt`, `MainActivity.kt`, `PalimpsestApp.kt` | `Sources/PalimpsestApp/*.swift` | Complete SwiftUI screens/dialogs: Unlock, Create Vault, Home (Notes/Diary/To-do with bottom section bar and swipe), Selection toolbar, Tag panel/dialogs, Folder sheets, Color picker, Quick task bar, Entry Editor/Reader, Markdown/LaTeX native renderer, Crop, Links panel, Graph, Trash, Settings (all app + vault sections and 15 dialogs). |
| `app/src/test/kotlin/app/palimpsest/ui/DocTest.kt`, `LinksTest.kt`, `FoldersTest.kt`, `MarkdownExportTest.kt`, `DraftTest.kt`, `UnsavedDraftTest.kt` | `Tests/PalimpsestTests/DocumentAndDraftTests.swift` | Full port of all UI-layer unit tests. |
| `app/src/test/kotlin/app/palimpsest/ui/MdTest.kt` | `Tests/PalimpsestTests/MarkdownAndHighlightTests.swift` | Full port of Markdown parser/preview tests plus highlighter tests. |
| Additional iOS integration & UI verification | `Tests/PalimpsestTests/ViewModelAndSyncTests.swift`, `UITests/PalimpsestUITests/PalimpsestUITests.swift` | End-to-end ViewModel, two-repo sync, clipboard, ZIP, password strength, crash log integration tests plus XCUITest flows for vault creation, note CRUD, search, trash, lock, app settings, wrong password, diary/todo/board, and graph. |

## 2. Feature Parity Checklist

- [x] Container format v1 (4096-byte blocks, keywrap, locators, nonce cache, chaff, erasure, shredding)
- [x] Pure Swift BLAKE2b + Argon2id + XChaCha20-Poly1305 (no external dylibs)
- [x] Multi-vault deniability, unlock, create, merge, revoke, armed wipe, delete vault
- [x] Keyfiles, password change, backup/restore, vault import/export, delta sync, raw/Markdown ZIP export
- [x] Notes/Diary/To-do sections, swiping/tabs, search scope, sorting, selection actions
- [x] Markdown blocks, alignment, embeds, tasks, quotes, rules, code fences, tables, math, inline styling
- [x] Native LaTeX math rendering and 17-language code highlighting
- [x] Outliner indentation, collapsible toggles, table editing, slash insert menu, undo/redo
- [x] Photos (camera/gallery, crop/rotate, EXIF strip, thumbnails, resize alignment), videos, voice notes, files
- [x] Folders (tree, cycle prevention, move/rename/delete/reorder), tags (rename/delete), wiki links, backlinks, unlinked mentions, graph
- [x] Tasks: due dates, repeat presets/rules, re-anchoring, overdue ordering, list/today/calendar/board views
- [x] Trash, revisions/history, read-only, burn-after-reading (delay or unread), conflicts
- [x] Sealed unsaved drafts across lock and crash recovery
- [x] Clipboard guard, crash log, password strength, app settings, auto-lock & privacy options
- [x] Unit, vector, integration, and XCUITest coverage; Linux hygiene + macOS CI + unsigned arm64 IPA packaging

## 3. Test Mapping Summary

| Upstream test file | Ported Swift test class |
| --- | --- |
| `core/src/test/.../CryptoTest.kt` + `test-vectors/primitives.json` | `CryptoAndVectorTests` |
| `core/src/test/.../CodecTest.kt` | `CodecAndFrameTests` |
| `core/src/test/.../VaultStateTest.kt` | `CodecAndFrameTests` |
| `core/src/test/.../HeapFileTest.kt` | `ContainerAndSessionTests` |
| `core/src/test/.../ContainerTest.kt` | `ContainerAndSessionTests` |
| `core/src/test/.../IndistinguishabilityTest.kt` | `ContainerAndSessionTests` |
| `app/src/test/.../MdTest.kt` | `MarkdownAndHighlightTests` |
| `app/src/test/.../DocTest.kt` | `DocumentAndDraftTests` |
| `app/src/test/.../LinksTest.kt` | `DocumentAndDraftTests` |
| `app/src/test/.../FoldersTest.kt` | `DocumentAndDraftTests` |
| `app/src/test/.../MarkdownExportTest.kt` | `DocumentAndDraftTests` |
| `app/src/test/.../DraftTest.kt` | `DocumentAndDraftTests` |
| `app/src/test/.../UnsavedDraftTest.kt` | `DocumentAndDraftTests` |
| New iOS integration coverage | `ViewModelAndSyncTests` |
| New iOS UI coverage | `PalimpsestUITests` |
