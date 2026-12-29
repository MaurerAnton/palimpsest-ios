# SPDX-License-Identifier: GPL-3.0-only

# Palimpsest for iOS

A 100% complete, zero-stub native iOS port of [Palimpsest](https://github.com/tetogon/Palimpsest)
(`tetogon/Palimpsest` @ `1c6728c7d5471de17f2361e324b5ed32859d7497`), the encrypted diary, notes,
and to-do app with **deniable vaults**, built entirely in Swift and SwiftUI.

> **Experimental. Not audited.** Palimpsest protects against casual inspection, a curious partner,
> a thief, or a quick border check. It does not defend against a forensic lab, spyware on the
> device, or coercion. See upstream `docs/threat-model.md` and `docs/t5-simulation.md` for the
> complete threat analysis.

## Features

### Encrypted, deniable vaults
- Every password opens its own vault; the container file is a flat 4,096-byte block heap with no
  header, signature, or version in the clear.
- Multi-vault deniability with random chaff blocks on creation, during sessions, and in the background.
- Pure Swift BLAKE2b, Argon2id (64 MiB, t=3, p=1), XChaCha20-Poly1305 AEAD, and keyed BLAKE2b locators
  matching upstream `test-vectors/primitives.json` byte-for-byte, with zero non-system dynamic libraries.
- Optional keyfiles (first 1 MiB hashed), password change across keywraps, armed wipe passwords,
  manual/timed space purge, space reclamation, and backup/restore/import/export/merge/sync.

### Writing & organization
- Notes grid, Diary timeline/calendar ("on this day"), and To-do views (list, today, calendar, board)
  with swipe/tab switching and section-scoped search.
- Outliner-style indentation, Markdown editor with live styling, formatting bar, slash-command insert
  menu, headings, lists, checklists, collapsible `<details>` toggles, GitHub tables, fenced code blocks
  with 17-language syntax highlighting, and `$...$` / `$$...$$` LaTeX formulas rendered natively.
- In-memory camera and voice recorder (never written to the gallery), EXIF/GPS stripping, interactive
  crop/rotate, image thumbnails, video playback, and arbitrary file attachments (8 MiB cap).
- Folders with nesting, move/rename/delete/reorder, tags with rename/delete, wiki-style links,
  backlinks, unlinked mentions, and an interactive force-directed graph with local graph mode.
- Repeating to-dos (daily, weekdays, weekly on chosen days, every N weeks, monthly, yearly) with
  automatic rescheduling and overdue prioritization.
- Trash with restore/empty, per-entry read-only and time/read-triggered burn-after-reading, revision
  history with restore, and conflict preservation/merge.
- Encrypted unsaved-draft sealing and restoration across lock/app termination.
- App & vault settings: theme, auto-lock timers, background lock, screenshot/incognito keyboard/privacy
  options, clipboard guard, backup/restore, vault import/export, raw/Markdown ZIP export, sync, crash
  log, vault deletion, and keyfile creation.

## Architecture

- `Sources/PalimpsestCore` (`PalimpsestCore` static library):
  - `Crypto.swift`, `Format.swift`, `Keys.swift`, `Tlv.swift`, `Frame.swift`, `Op.swift`, `Chaff.swift`,
    `State.swift`, `HeapFile.swift`, `Container.swift`, `Session.swift`
  - `MarkdownEngine.swift`, `CodeHighlighter.swift`, `DocModel.swift`, `Links.swift`, `TasksModel.swift`,
    `RepeatModel.swift`, `AttachmentModel.swift`, `MarkdownExport.swift`, `DraftModel.swift`,
    `UnsavedDraftModel.swift`, `PasswordStrength.swift`, `MediaPrep.swift`
  - `AppSettings.swift`, `VaultRepository.swift`, `UiModels.swift`, `AppViewModel.swift`, `CoreTypes.swift`
- `Sources/PalimpsestApp` (`Palimpsest` iOS app):
  - SwiftUI views for Unlock/Create, Home (Notes/Diary/To-do), Entry Editor/Reader, Markdown/LaTeX
    renderer, Crop, Links panel, Graph, Trash, Settings, and all dialogs.
- `Tests/PalimpsestTests`: XCTest unit, cryptographic vector, codec, container/session, parser,
  persistence round-trip, and ViewModel integration tests linking only `PalimpsestCore`.
- `UITests/PalimpsestUITests`: XCUITest end-to-end flows.

## Building & Testing

All builds and tests run on GitHub Actions macOS (`macos-15`) via XcodeGen:

```bash
# Local repository hygiene check (Linux/macOS)
python3 tools/tidy.py --spdx GPL-3.0-only --upstream-loc 16082 --min-ratio 0.65

# On macOS with XcodeGen installed:
xcodegen generate
xcodebuild test -project Palimpsest.xcodeproj -scheme Palimpsest \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

The CI workflow runs:
1. `tidy`: SPDX headers, English-only check, stub detection, and LOC parity against upstream.
2. `ios-build-and-test`: Generates the Xcode project, runs unit/integration + UI tests with code
   coverage (`xccov`), builds an unsigned Release `arm64` iOS binary, verifies `lipo`/`otool`
   (system dylibs only, `LC_BUILD_VERSION`), and packages/uploads the unsigned `.ipa` artifact.

## License & Attribution

Licensed under the GNU General Public License v3.0 (`GPL-3.0-only`). See `LICENSE` and `NOTICE`
for upstream attribution to `tetogon/Palimpsest` and contributors.
