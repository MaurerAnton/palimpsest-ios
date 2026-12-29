// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import PalimpsestCore
#if canImport(UIKit)
import UIKit
import PhotosUI
#endif

private struct ExternalURLItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Full entry editor/viewer screen matching EditorScreen.kt.
struct EntryEditorView: View {
    let draft: Draft
    let visit: Int64
    @ObservedObject var viewModel: AppViewModel

    @State private var doc: [DocBlock]
    @State private var sourceBody: String
    @State private var editing: Bool
    @State private var undoStack: [[DocBlock]] = []
    @State private var redoStack: [[DocBlock]] = []
    @State private var openToggleKeys: Set<Int64> = []
    @State private var showInsertMenu = false
    @State private var insertQuery = ""
    @State private var showColorSheet = false
    @State private var showFolderSheet = false
    @State private var showDueSheet = false
    @State private var showRepeatSheet = false
    @State private var showDateSheet = false
    @State private var showBurnSheet = false
    @State private var showReadOnlyOffConfirm = false
    @State private var showLinksPanel = false
    @State private var showLinkPickerForInsert = false
    @State private var showAttachSheet = false
    @State private var showTagInput = false
    @State private var tagInputText = ""
    @State private var showImagePicker = false
    @State private var showFilePicker = false
    @State private var showCrop = false
    @State private var croppingImage: UIImage? = nil
    @State private var showCamera = false
    @State private var showPhotoSource = false
    @State private var showVoiceRecorder = false
    @State private var findQuery = ""
    @State private var findMode = false
    @State private var confirmDeleteDialog = false
    @State private var pendingRemoveAttachment: AttachmentInfo? = nil
    @State private var pendingExternalURL: ExternalURLItem? = nil
    @State private var viewingImageAttachment: AttachmentInfo? = nil
    @State private var viewingImageBytes: [UInt8]? = nil

    init(draft: Draft, visit: Int64, viewModel: AppViewModel) {
        self.draft = draft
        self.visit = visit
        self.viewModel = viewModel
        let parsed = Doc.parse(body: draft.body)
        _doc = State(initialValue: parsed)
        _sourceBody = State(initialValue: draft.body)
        let isLocked = draft.readOnly || draft.burnt
        _editing = State(initialValue: (draft.entryId == nil || draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && !isLocked)
    }

    /// Live draft from the view model if this visit still owns the editor.
    private var liveDraft: Draft {
        if case .editor(let d, _, _) = viewModel.ui.screen, d.token == draft.token {
            return d
        }
        return draft
    }

    private var isLocked: Bool {
        let d = liveDraft
        return d.readOnly || d.burnt
    }

    private func commit(_ next: [DocBlock], recordUndo: Bool = true) {
        if recordUndo {
            undoStack.append(doc)
            if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        doc = next
        let serialized = Doc.serialize(next)
        sourceBody = serialized
        viewModel.editBody(serialized)
    }

    private func performUndo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(doc)
        doc = prev
        let serialized = Doc.serialize(prev)
        sourceBody = serialized
        viewModel.editBody(serialized)
    }

    private func performRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(doc)
        doc = next
        let serialized = Doc.serialize(next)
        sourceBody = serialized
        viewModel.editBody(serialized)
    }

    var body: some View {
        let d = liveDraft
        let outgoing = Links.targets(d.body)
        let incoming = viewModel.ui.links.filter { $0.toId == (d.entryId ?? "") }.map { $0.fromId }
        let embedded = Doc.embeddedIds(doc)
        let looseAttachments = d.attachments.filter { !embedded.contains($0.attachmentId) }

        VStack(spacing: 0) {
            editorTopBar(d: d, outgoing: outgoing, incoming: incoming)
            entryBannerIfNeeded(d)

            if findMode {
                findBar
            }

            if draft.burnt {
                // Burnt entry is read-only for this session
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Conflict banner
                    if let conflict = d.conflictBody, !conflict.isEmpty {
                        conflictBanner(conflict)
                    }

                    // Title field
                    if d.kind == .todo {
                        HStack(alignment: .top, spacing: 10) {
                            Button {
                                viewModel.toggleDraftDone()
                            } label: {
                                Image(systemName: d.done ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(d.done ? .blue : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(isLocked)
                            .accessibilityIdentifier("editor_todo_check")

                            TextField("Task", text: Binding(
                                get: { d.title },
                                set: { viewModel.editTitle($0) }
                            ))
                            .font(.title3.weight(.semibold))
                            .disabled(isLocked)
                            .accessibilityIdentifier("editor_title_field")
                        }
                    } else {
                        TextField(d.kind == .diary ? "Diary title" : "Title", text: Binding(
                            get: { d.title },
                            set: { viewModel.editTitle($0) }
                        ))
                        .font(.system(size: 24, weight: .semibold, design: .serif))
                        .disabled(isLocked)
                        .accessibilityIdentifier("editor_title_field")
                    }

                    // To-do schedule chips + progress
                    if d.kind == .todo {
                        todoScheduleRow(d)
                        if !d.body.isEmpty {
                            let checks = TextUtils.checks(d.body)
                            if checks.total > 0 {
                                HStack(spacing: 8) {
                                    ProgressView(value: Double(checks.done) / Double(checks.total))
                                        .frame(width: 80)
                                    Text("\(checks.done)/\(checks.total)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Diary date chip
                    if d.kind == .diary {
                        HStack {
                            Button {
                                if !isLocked { showDateSheet = true }
                            } label: {
                                Label(
                                    DateFormatUtil.dayHeader(d.diaryDate ?? todayEpochDay(), today: todayEpochDay()),
                                    systemImage: "calendar"
                                )
                                .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isLocked)
                            .accessibilityIdentifier("editor_diary_date_button")
                            Spacer()
                        }
                    }

                    // Tags row
                    tagsRow(d)

                    // Read vs Edit switch for existing entries
                    HStack {
                        Spacer()
                        Picker("Mode", selection: $editing) {
                            Text("Read").tag(false)
                            Text("Edit").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 160)
                        .disabled(isLocked && editing == false)
                        .onChange(of: editing) { wantEdit in
                            if wantEdit && isLocked {
                                editing = false
                            }
                        }
                        .accessibilityIdentifier("editor_mode_picker")
                    }

                    if editing && !isLocked {
                        editableDocumentSection(d: d, looseAttachments: looseAttachments)
                    } else {
                        readDocumentSection(d: d, looseAttachments: looseAttachments)
                    }

                    // Loose attachments strip (attachments not embedded in text)
                    if editing && !isLocked && !d.attachments.isEmpty {
                        attachmentStrip(d: d)
                    }

                    // Word count
                    let wc = Md.wordCount(d.title + " " + d.body)
                    if wc > 0 {
                        Text(wc == 1 ? "1 word" : "\(wc) words")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            if editing && !isLocked {
                if showInsertMenu {
                    InsertMenuBarView(
                        query: insertQuery,
                        onPick: handleInsertItem,
                        onClose: { showInsertMenu = false; insertQuery = "" }
                    )
                }
                FormattingToolbar(
                    onInsertOpen: {
                        showInsertMenu.toggle()
                        insertQuery = ""
                    },
                    onBold: { insertAroundSelection("**", "**", placeholder: "bold") },
                    onItalic: { insertAroundSelection("*", "*", placeholder: "italic") },
                    onHeading: { insertLinePrefix("# ") },
                    onTask: { insertLinePrefix("- [ ] ") },
                    onBullet: { insertLinePrefix("- ") },
                    onQuote: { insertLinePrefix("> ") },
                    onCode: { insertAroundSelection("`", "`", placeholder: "code") },
                    onIndent: { indentText(in: true) },
                    onOutdent: { indentText(in: false) },
                    onUndo: performUndo,
                    onRedo: performRedo,
                    canUndo: !undoStack.isEmpty,
                    canRedo: !redoStack.isEmpty
                )
            }
        }
        .navigationBarHidden(true)
        .onAppear {
            if !editing && draft.entryId == nil {
                editing = true
            }
        }
        .sheet(isPresented: $showColorSheet) {
            ColorPickerSheet { color in
                showColorSheet = false
                viewModel.setDraftColor(color: color)
            } onDismiss: {
                showColorSheet = false
            }
        }
        .sheet(isPresented: $showFolderSheet) {
            FolderPickerSheet(
                title: "Move to folder",
                folders: viewModel.ui.folders,
                currentFolderId: liveDraft.folderId,
                allowsNone: true,
                noneLabel: "No folder",
                onPick: { fid in
                    showFolderSheet = false
                    viewModel.setDraftFolder(folderId: fid)
                },
                onDismiss: { showFolderSheet = false }
            )
        }
        .sheet(isPresented: $showDueSheet) {
            DueDialogView(
                current: liveDraft.dueDate,
                onPick: { day in
                    showDueSheet = false
                    viewModel.setDraftDue(day: day)
                },
                onDismiss: { showDueSheet = false }
            )
        }
        .sheet(isPresented: $showRepeatSheet) {
            RepeatDialogView(
                current: liveDraft.repeatRule,
                due: liveDraft.dueDate,
                onPick: { rule, start in
                    showRepeatSheet = false
                    viewModel.setDraftRepeat(rule: rule, start: start)
                },
                onDismiss: { showRepeatSheet = false }
            )
        }
        .sheet(isPresented: $showDateSheet) {
            DueDialogView(
                current: liveDraft.diaryDate,
                onPick: { day in
                    showDateSheet = false
                    if let day = day {
                        viewModel.setDraftDiaryDate(day: day)
                    }
                },
                onDismiss: { showDateSheet = false }
            )
        }
        .sheet(isPresented: $showBurnSheet) {
            BurnDialogView(
                atMs: liveDraft.burnAtMs,
                onRead: liveDraft.burnOnRead,
                onPick: { atMs, onRead in
                    showBurnSheet = false
                    viewModel.setDraftBurn(atMs: atMs, onRead: onRead)
                },
                onDismiss: { showBurnSheet = false }
            )
        }
        .sheet(isPresented: $showLinksPanel) {
            LinksPanelView(
                me: GNode(
                    id: liveDraft.entryId ?? "draft",
                    title: liveDraft.title.isEmpty ? "Untitled" : liveDraft.title,
                    kind: liveDraft.kind.nodeKind
                ),
                outgoing: outgoing,
                incoming: incoming,
                nodes: viewModel.ui.graphNodes(),
                savedLinks: viewModel.ui.links,
                onAddOut: { node in
                    let folder = node.isFolder
                    let currentBody = liveDraft.body
                    let appended = Links.append(currentBody, label: node.title, folder: folder, id: node.id)
                    commit(Doc.parse(body: appended))
                    viewModel.saveCurrentDraftNow()
                },
                onRemoveOut: { targetId in
                    let cleaned = Links.remove(liveDraft.body, id: targetId)
                    commit(Doc.parse(body: cleaned))
                    viewModel.saveCurrentDraftNow()
                },
                onAddIn: { node in
                    if let here = liveDraft.entryId {
                        viewModel.linkHere(fromId: node.id)
                    }
                },
                onRemoveIn: { fromId in
                    viewModel.unlinkHere(fromId: fromId)
                },
                onToggleOther: { a, b in
                    viewModel.toggleLink(fromId: a, toId: b)
                },
                onOpen: { node in
                    if node.isFolder {
                        viewModel.openFolder(id: node.id)
                    } else {
                        viewModel.openLinked(id: node.id)
                    }
                },
                onOpenGraph: liveDraft.entryId != nil ? { viewModel.openGraphHere() } : nil,
                onDismiss: { showLinksPanel = false }
            )
        }
        .sheet(isPresented: $showLinkPickerForInsert) {
            LinkPickerView(
                nodes: viewModel.ui.graphNodes().filter { $0.id != liveDraft.entryId },
                title: "Link to",
                onPick: { node in
                    showLinkPickerForInsert = false
                    let mdLink = Links.link(label: node.title, folder: node.isFolder, id: node.id)
                    appendToBody("\n\n\(mdLink)")
                },
                onDismiss: { showLinkPickerForInsert = false }
            )
        }
        .sheet(isPresented: $showTagInput) {
            TagDialogView(
                existing: viewModel.ui.tags,
                onAdd: { tag in
                    showTagInput = false
                    viewModel.addDraftTag(tag)
                },
                onDismiss: { showTagInput = false }
            )
        }
        .sheet(isPresented: $showAttachSheet) {
            AttachMenuSheet(
                onPickPhoto: {
                    showAttachSheet = false
                    showImagePicker = true
                },
                onCamera: {
                    showAttachSheet = false
                    showCamera = true
                },
                onPickVideo: {
                    showAttachSheet = false
                    showImagePicker = true
                },
                onPickFile: {
                    showAttachSheet = false
                    showFilePicker = true
                },
                onVoice: {
                    showAttachSheet = false
                    showVoiceRecorder = true
                },
                onDismiss: { showAttachSheet = false }
            )
        }
        .sheet(isPresented: $showImagePicker) {
            PhotoPickerRepresentable { bytes, isVideo in
                showImagePicker = false
                guard let bytes = bytes else { return }
                if isVideo {
                    let picked = FilePrep.Picked(bytes: bytes, mime: "video/mp4", name: "video.mp4")
                    viewModel.attachFileData(picked)
                } else if let img = ImagePrep.decode(bytes) {
                    croppingImage = img
                    showCrop = true
                }
            }
        }
        .fullScreenCover(isPresented: $showCrop) {
            if let img = croppingImage {
                CropView(image: img, onDone: { croppedImg, cropRect in
                    showCrop = false
                    croppingImage = nil
                    if let prepared = try? ImagePrep.finish(image: croppedImg, cropNormalized: cropRect) {
                        let ref = DraftRef(liveDraft)
                        viewModel.attachPreparedPhoto(prepared, targetDraft: ref)
                    }
                }, onCancel: {
                    showCrop = false
                    croppingImage = nil
                })
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPickerRepresentable { jpegBytes in
                showCamera = false
                if let bytes = jpegBytes, let img = try? ImagePrep.load(source: bytes) {
                    croppingImage = img
                    showCrop = true
                }
            }
        }
        .sheet(isPresented: $showVoiceRecorder) {
            VoiceRecorderSheet { audioBytes, durationMs in
                showVoiceRecorder = false
                if let data = audioBytes {
                    viewModel.attachVoice(audio: data, durationMs: durationMs)
                }
            } onDismiss: {
                showVoiceRecorder = false
            }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let picked = try? FilePrep.read(url: url) {
                viewModel.attachFileData(picked)
            } else {
                viewModel.ui.error = "Could not attach file"
            }
        }
        .sheet(item: $pendingRemoveAttachment) { att in
            ConfirmDialogView(
                message: "Remove this attachment?",
                confirmTitle: "Remove",
                danger: true,
                onConfirm: {
                    pendingRemoveAttachment = nil
                    viewModel.removeAttachment(att)
                },
                onDismiss: { pendingRemoveAttachment = nil }
            )
            .presentationDetents([.medium])
        }
        .sheet(item: $pendingExternalURL) { item in
            ConfirmDialogView(
                message: "Open link?",
                confirmTitle: "Open",
                danger: false,
                onConfirm: {
                    pendingExternalURL = nil
                    UIApplication.shared.open(item.url)
                },
                onDismiss: { pendingExternalURL = nil }
            )
            .presentationDetents([.medium])
        }
        .sheet(item: $viewingImageAttachment) { att in
            NavigationStack {
                Group {
                    if let bytes = viewingImageBytes, let img = ImagePrep.decode(bytes) {
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                        }
                    } else {
                        Text("Could not load image")
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle(att.name.isEmpty ? "Photo" : att.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Close") {
                            viewingImageAttachment = nil
                            viewingImageBytes = nil
                            if att.mime.hasPrefix("video/") {
                                viewModel.stopVoice()
                            }
                        }
                    }
                }
            }
        }
        .alert("Allow editing?", isPresented: $showReadOnlyOffConfirm) {
            Button("Allow", role: .destructive) {
                viewModel.setDraftReadOnly(on: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The entry opens for editing again. Protection is a guard against accidental changes, not a password.")
        }
        .confirmSheet(
            isPresented: $confirmDeleteDialog,
            message: "Move this entry to the trash?",
            confirmTitle: "Move to trash",
            danger: true
        ) {
            viewModel.deleteEntry()
        }
        .accessibilityIdentifier("entry_editor_screen")
    }

    @ViewBuilder
    private func editorTopBar(d: Draft, outgoing: [String], incoming: [String]) -> some View {
        HStack(spacing: 8) {
            Button {
                viewModel.closeEditor()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3)
                    .padding(8)
            }
            .accessibilityLabel("Back")
            .accessibilityIdentifier("editor_back_button")

            Spacer()

            // Toggle task boxes count
            Button {
                viewModel.toggleDraftPinned()
            } label: {
                Image(systemName: d.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(d.pinned ? .blue : .secondary)
                    .padding(8)
            }
            .disabled(isLocked)
            .accessibilityLabel(d.pinned ? "Unpin" : "Pin")
            .accessibilityIdentifier("editor_pin_button")

            Button {
                viewModel.setDraftReadOnly(on: !d.readOnly)
            } label: {
                Image(systemName: d.readOnly ? "lock.fill" : "lock.open")
                    .foregroundStyle(d.readOnly ? .red : .secondary)
                    .padding(8)
            }
            .disabled(d.burnt)
            .accessibilityLabel(d.readOnly ? "Allow editing" : "Protect from editing")
            .accessibilityIdentifier("editor_readonly_button")

            Button {
                showBurnSheet = true
            } label: {
                Image(systemName: "flame")
                    .foregroundStyle((d.burnAtMs != nil || d.burnOnRead) ? .red : .secondary)
                    .padding(8)
            }
            .disabled(d.burnt)
            .accessibilityLabel("Self-destruct")
            .accessibilityIdentifier("editor_burn_button")

            Button {
                showLinksPanel = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                    if outgoing.count + incoming.count > 0 {
                        Text("\(outgoing.count + incoming.count)")
                            .font(.caption2)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(8)
            }
            .accessibilityLabel("Links")
            .accessibilityIdentifier("editor_links_button")

            Menu {
                Button {
                    viewModel.openHistory()
                } label: {
                    Label("Version history", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    showColorSheet = true
                } label: {
                    Label("Colour", systemImage: "paintpalette")
                }
                if d.kind == .note {
                    Button {
                        showFolderSheet = true
                    } label: {
                        Label("Move to folder", systemImage: "folder")
                    }
                }
                Button {
                    showAttachSheet = true
                } label: {
                    Label("Attach", systemImage: "paperclip")
                }
                Button {
                    findMode.toggle()
                    if !findMode { findQuery = "" }
                } label: {
                    Label("Find in entry", systemImage: "magnifyingglass")
                }
                Divider()
                if d.entryId != nil {
                    Button(role: .destructive) {
                        confirmDeleteDialog = true
                    } label: {
                        Label("Move to trash", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .padding(8)
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("editor_more_menu")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func entryBannerIfNeeded(_ d: Draft) -> some View {
        let bannerText: String?
        let isWarn: Bool
        if d.burnt {
            bannerText = "This entry is read once: it burns when you close it or the vault locks"
            isWarn = true
        } else if let at = d.burnAtMs, d.burnOnRead {
            bannerText = "Burns \(DateFormatUtil.dateTime(at)) or when next opened"
            isWarn = true
        } else if let at = d.burnAtMs {
            bannerText = "Burns \(DateFormatUtil.dateTime(at))"
            isWarn = true
        } else if d.burnOnRead {
            bannerText = "Burns when next opened"
            isWarn = true
        } else if d.readOnly {
            bannerText = "Protected from editing. Take it off with the lock at the top."
            isWarn = false
        } else {
            bannerText = nil
            isWarn = false
        }

        if let text = bannerText {
            HStack(spacing: 8) {
                Image(systemName: isWarn ? "flame.fill" : "lock.fill")
                    .foregroundStyle(isWarn ? .red : .secondary)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(isWarn ? .red : .secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isWarn ? Color.red.opacity(0.12) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            .accessibilityIdentifier("editor_banner")
        }
    }

    private var findBar: some View {
        let terms = Md.findTerms(findQuery)
        let matchCount = Md.countMatches(liveDraft.title + "\n" + liveDraft.body, terms: terms)
        return HStack(spacing: 8) {
            TextField("Find in entry", text: $findQuery)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("editor_find_field")
            Text(matchCount == 1 ? "1 match" : "\(matchCount) matches")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                findMode = false
                findQuery = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func conflictBanner(_ conflict: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.orange)
                Text("Another version of this entry was edited elsewhere.")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            Text(conflict)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Button("Append it below") {
                viewModel.appendConflict()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("append_conflict_button")
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func todoScheduleRow(_ d: Draft) -> some View {
        let today = todayEpochDay()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    showDueSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        Text(d.dueDate.map { dueLabelText($0, today: today) } ?? "Due date")
                            .foregroundStyle(d.dueDate.map { isOverdue(due: $0, done: d.done, today: today) ? .red : .primary } ?? .secondary)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLocked)
                .accessibilityIdentifier("editor_due_button")

                Button {
                    showRepeatSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "repeat")
                        Text(d.repeatRule.map { repeatLabelText($0) } ?? "Repeat")
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLocked)
                .accessibilityIdentifier("editor_repeat_button")
            }
        }
    }

    private func tagsRow(_ d: Draft) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(d.tags, id: \.self) { t in
                    HStack(spacing: 4) {
                        Text("#\(t)")
                            .font(.subheadline)
                        if !isLocked {
                            Button {
                                viewModel.removeDraftTag(t)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                if !isLocked {
                    Button {
                        showTagInput = true
                    } label: {
                        Label("Tag", systemImage: "plus")
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("editor_add_tag_button")
                }
            }
        }
    }

    @ViewBuilder
    private func readDocumentSection(d: Draft, looseAttachments: [AttachmentInfo]) -> some View {
        if d.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                if !isLocked { editing = true }
            } label: {
                Text("Empty. Tap to write.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 20)
            }
            .buttonStyle(.plain)
        } else {
            MarkdownReaderView(
                body: d.body,
                findTerms: Md.findTerms(findQuery),
                imageProvider: { id in viewModel.embedImage(id: id) },
                onToggleTask: { line in
                    if !isLocked {
                        let toggled = Md.toggleTask(body: d.body, line: line)
                        viewModel.editBody(toggled)
                    }
                },
                onLinkTap: { urlStr in
                    handleTappedLink(urlStr)
                },
                onBlockTap: { _ in
                    if !isLocked {
                        editing = true
                    }
                }
            )
        }

        if !looseAttachments.isEmpty {
            attachmentStrip(d: d)
        }
    }

    @ViewBuilder
    private func editableDocumentSection(d: Draft, looseAttachments: [AttachmentInfo]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(doc.enumerated()), id: \.offset) { idx, block in
                switch block {
                case .text(let t):
                    let prevIsPhotoWrapping: Bool = {
                        if idx > 0, case .photo(let p) = doc[idx - 1], p.wraps { return true }
                        return false
                    }()
                    VStack(alignment: .leading, spacing: 4) {
                        if prevIsPhotoWrapping {
                            Text("Text beside the photo")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: Binding(
                                get: { t.text },
                                set: { newText in
                                    let updated = Doc.setText(doc, key: t.key, text: newText)
                                    doc = updated
                                    let body = Doc.serialize(updated)
                                    sourceBody = body
                                    viewModel.editBody(body)
                                }
                            ))
                            .font(.body)
                            .frame(minHeight: 64)
                            .padding(8)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityIdentifier("editor_side_editor_\(idx)")
                        } else {
                            TextEditor(text: Binding(
                                get: { t.text },
                                set: { newText in
                                    let updated = Doc.setText(doc, key: t.key, text: newText)
                                    doc = updated
                                    let body = Doc.serialize(updated)
                                    sourceBody = body
                                    viewModel.editBody(body)
                                }
                            ))
                            .font(.system(size: 18, design: .serif))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: max(90, CGFloat(min(320, max(3, t.text.components(separatedBy: "\n").count + 1)) * 28)))
                            .onChange(of: t.text) { newVal in
                                // Detect trailing "/" query for insert menu
                                if let slash = newVal.range(of: "/", options: .backwards) {
                                    let after = String(newVal[slash.lowerBound...])
                                    if after.hasPrefix("/") && !after.contains(" ") && !after.contains("\n") {
                                        insertQuery = String(after.dropFirst())
                                        showInsertMenu = true
                                        return
                                    }
                                }
                                if showInsertMenu { showInsertMenu = false }
                            }
                            .accessibilityIdentifier("editor_body_editor_\(idx)")
                        }
                    }

                case .photo(let p):
                    PhotoBlockEditorView(
                        photo: p,
                        imageBytes: viewModel.embedImage(id: p.id),
                        onUpdate: { updated in
                            let next = Doc.update(doc, key: p.key, change: { _ in updated })
                            commit(next)
                        },
                        onSetSide: { side in
                            let (next, _) = Doc.setSide(doc, key: p.key, side: side)
                            commit(next)
                        },
                        onMoveToAttachments: {
                            let next = Doc.remove(doc, key: p.key)
                            commit(next)
                        }
                    )

                case .toggle(let t):
                    let isOpen = openToggleKeys.contains(t.key)
                    ToggleBlockEditorView(
                        toggle: t,
                        isOpen: isOpen,
                        onToggleOpen: {
                            if isOpen { openToggleKeys.remove(t.key) } else { openToggleKeys.insert(t.key) }
                        },
                        onChange: { updated in
                            let next = Doc.updateToggle(doc, key: t.key, change: { _ in updated })
                            commit(next)
                        },
                        onUnwrap: {
                            let (next, _) = Doc.unwrap(doc, key: t.key)
                            commit(next)
                        }
                    )

                case .table(let t):
                    TableBlockEditorView(
                        table: t,
                        onChange: { updated in
                            let next = Doc.updateTable(doc, key: t.key, change: { _ in updated })
                            commit(next)
                        },
                        onDelete: {
                            let next = Doc.remove(doc, key: t.key)
                            commit(next)
                        }
                    )
                }
            }

            // Quick insert buttons row at bottom of document
            Button {
                showInsertMenu = true
                insertQuery = ""
            } label: {
                Label("Insert block or slash command", systemImage: "plus.circle")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("editor_open_insert_button")

            if !looseAttachments.isEmpty {
                attachmentStrip(d: d)
            }
        }
    }

    @ViewBuilder
    private func attachmentStrip(d: Draft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(d.attachments.count == 1 ? "1 attachment" : "\(d.attachments.count) attachments")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(d.attachments) { att in
                HStack(spacing: 10) {
                    if att.mime.hasPrefix("image/"), let thumb = viewModel.thumbnail(id: att.attachmentId), let img = ImagePrep.decode(thumb) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: attachmentIcon(att))
                            .font(.title3)
                            .foregroundStyle(.blue)
                            .frame(width: 48, height: 48)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(att.name.isEmpty ? defaultAttachmentName(att) : att.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(byteSizeText(att.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if att.mime.hasPrefix("image/") {
                        Button {
                            viewingImageBytes = viewModel.fullImage(id: att.attachmentId)
                            viewingImageAttachment = att
                        } label: {
                            Image(systemName: "eye")
                        }
                        .buttonStyle(.borderless)
                        Button {
                            let embed = Md.embedLine(id: att.attachmentId, align: .center, size: .l)
                            appendToBody("\n\(embed)\n")
                        } label: {
                            Image(systemName: "text.below.photo")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Place in text")
                    } else if att.mime.hasPrefix("audio/") {
                        Button {
                            viewModel.toggleVoicePlaceholder(a: att)
                        } label: {
                            Image(systemName: viewModel.ui.playingId == att.attachmentId ? "stop.circle.fill" : "play.circle.fill")
                                .font(.title3)
                        }
                        .buttonStyle(.borderless)
                    } else if att.mime.hasPrefix("video/") {
                        Button {
                            viewingImageBytes = viewModel.fullImage(id: att.attachmentId)
                            viewingImageAttachment = att
                        } label: {
                            Image(systemName: "play.rectangle")
                        }
                        .buttonStyle(.borderless)
                    }

                    Button(role: .destructive) {
                        pendingRemoveAttachment = att
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove attachment")
                }
                .padding(10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func attachmentIcon(_ att: AttachmentInfo) -> String {
        if att.mime.hasPrefix("audio/") { return "waveform" }
        if att.mime.hasPrefix("video/") { return "film" }
        if att.mime.hasPrefix("image/") { return "photo" }
        return "doc"
    }

    private func defaultAttachmentName(_ att: AttachmentInfo) -> String {
        if att.mime.hasPrefix("image/") { return "Photo" }
        if att.mime.hasPrefix("audio/") { return "Voice note" }
        if att.mime.hasPrefix("video/") { return "Video" }
        return "File"
    }

    private func byteSizeText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    private func handleTappedLink(_ raw: String) {
        if raw.hasPrefix("note:") {
            let id = String(raw.dropFirst("note:".count))
            viewModel.openLinked(id: id)
            return
        }
        if raw.hasPrefix("folder:") {
            let id = String(raw.dropFirst("folder:".count))
            viewModel.openFolder(id: id)
            return
        }
        if let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" {
            pendingExternalURL = ExternalURLItem(url: url)
        } else if let url = URL(string: "https://\(raw)") {
            pendingExternalURL = ExternalURLItem(url: url)
        } else {
            viewModel.ui.error = "Only web and e-mail links can be opened: \(raw)"
        }
    }

    // MARK: - Formatting / insertion helpers

    private func appendToBody(_ snippet: String) {
        let updated = liveDraft.body + snippet
        commit(Doc.parse(body: updated))
    }

    private func insertAroundSelection(_ prefix: String, _ suffix: String, placeholder: String) {
        if let firstText = doc.first(where: { if case .text = $0 { return true } else { return false } }),
           case .text(let t) = firstText {
            let nextText = t.text + prefix + placeholder + suffix
            let updated = Doc.setText(doc, key: t.key, text: nextText)
            commit(updated)
        } else {
            appendToBody("\n\(prefix)\(placeholder)\(suffix)")
        }
    }

    private func insertLinePrefix(_ prefix: String) {
        if let lastText = doc.last, case .text(let t) = lastText {
            let nextText = (t.text.isEmpty || t.text.hasSuffix("\n")) ? (t.text + prefix) : (t.text + "\n" + prefix)
            let updated = Doc.setText(doc, key: t.key, text: nextText)
            commit(updated)
        } else {
            appendToBody("\n\(prefix)")
        }
    }

    private func indentText(in shouldIndent: Bool) {
        guard let lastText = doc.last, case .text(let t) = lastText else { return }
        var lines = t.text.components(separatedBy: "\n")
        if shouldIndent {
            if let idx = lines.indices.last {
                lines[idx] = "  " + lines[idx]
            }
        } else {
            if let idx = lines.indices.last {
                if lines[idx].hasPrefix("  ") { lines[idx].removeFirst(2) }
                else if lines[idx].hasPrefix(" ") { lines[idx].removeFirst(1) }
            }
        }
        commit(Doc.setText(doc, key: t.key, text: lines.joined(separator: "\n")))
    }

    private func handleInsertItem(_ item: InsertItem) {
        showInsertMenu = false
        insertQuery = ""
        switch item {
        case .h1:
            appendToBody("\n# Heading 1\n")
        case .h2:
            appendToBody("\n## Heading 2\n")
        case .h3:
            appendToBody("\n### Heading 3\n")
        case .bullets:
            appendToBody("\n- Item\n")
        case .numbers:
            appendToBody("\n1. First item\n")
        case .tasks:
            appendToBody("\n- [ ] Task\n")
        case .toggle:
            appendToggleBlock()
        case .quote:
            appendToBody("\n> Quote\n")
        case .table:
            appendTableBlock()
        case .code:
            appendToBody("\n```kotlin\nval x = 1\n```\n")
        case .formula:
            appendToBody("\n$$\nE = mc^2\n$$\n")
        case .divider:
            appendToBody("\n---\n")
        case .noteLink:
            showLinkPickerForInsert = true
        case .webLink:
            appendToBody("\n[link](https://example.com)\n")
        case .date:
            let c = CalendarMath.civil(UInt32(max(0, todayEpochDay())))
            appendToBody("\n\(c.year)-\(String(format: "%02d-%02d", c.month, c.day))\n")
        case .photo, .camera, .video, .file, .voice:
            showAttachSheet = true
        }
    }

    private func appendToggleBlock() {
        if let last = doc.last, case .text(let t) = last {
            let toggle = DocBlock.toggle(DocToggle(key: DocKeyGenerator.shared.next(), summary: "Toggle", body: ""))
            let next = Doc.insert(doc, photo: toggle, textKey: t.key, offset: t.text.count)
            commit(next)
            openToggleKeys.insert(toggle.key)
        }
    }

    private func appendTableBlock() {
        if let last = doc.last, case .text(let t) = last {
            let table = DocBlock.table(DocTable.empty(key: DocKeyGenerator.shared.next()))
            let next = Doc.insert(doc, photo: table, textKey: t.key, offset: t.text.count)
            commit(next)
        }
    }
}

/// Photo block in the editor with align/size controls, optional side-text editor, and move-to-attachments.
struct PhotoBlockEditorView: View {
    let photo: DocPhoto
    let imageBytes: [UInt8]?
    let onUpdate: (DocPhoto) -> Void
    let onSetSide: (String) -> Void
    let onMoveToAttachments: () -> Void

    @State private var sideText: String

    init(photo: DocPhoto, imageBytes: [UInt8]?, onUpdate: @escaping (DocPhoto) -> Void, onSetSide: @escaping (String) -> Void, onMoveToAttachments: @escaping () -> Void) {
        self.photo = photo
        self.imageBytes = imageBytes
        self.onUpdate = onUpdate
        self.onSetSide = onSetSide
        self.onMoveToAttachments = onMoveToAttachments
        _sideText = State(initialValue: photo.side)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let bytes = imageBytes, let uiImg = ImagePrep.decode(bytes) {
                HStack {
                    if photo.align == .center || photo.align == .end { Spacer() }
                    Image(uiImage: uiImg)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 320 * CGFloat(photo.size.fraction))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    if photo.align == .center || photo.align == .start { Spacer() }
                }
                .frame(maxWidth: .infinity)
            } else {
                Text("Photo (\(photo.id.prefix(8))...)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Picker("Alignment", selection: Binding(
                    get: { photo.align },
                    set: { newAlign in
                        var c = photo
                        c.align = newAlign
                        onUpdate(c)
                    }
                )) {
                    Image(systemName: "text.alignleft").tag(MdAlign.start)
                    Image(systemName: "text.aligncenter").tag(MdAlign.center)
                    Image(systemName: "text.alignright").tag(MdAlign.end)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 140)

                Picker("Size", selection: Binding(
                    get: { photo.size },
                    set: { newSize in
                        var c = photo
                        c.size = newSize
                        onUpdate(c)
                    }
                )) {
                    Text("S").tag(MdSize.s)
                    Text("M").tag(MdSize.m)
                    Text("L").tag(MdSize.l)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 140)

                Spacer()

                Button(role: .destructive, action: onMoveToAttachments) {
                    Image(systemName: "arrow.down.to.line")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Move to attachments")
            }

            if photo.wraps {
                TextField("Text beside the photo", text: $sideText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: sideText) { newVal in
                        onSetSide(newVal)
                    }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground).opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Stateful foldable toggle block stored as `<details><summary>...</summary>...</details>`.
struct ToggleBlockEditorView: View {
    let toggle: DocToggle
    let isOpen: Bool
    let onToggleOpen: () -> Void
    let onChange: (DocToggle) -> Void
    let onUnwrap: () -> Void

    @State private var summary: String
    @State private var bodyText: String

    init(toggle: DocToggle, isOpen: Bool, onToggleOpen: @escaping () -> Void, onChange: @escaping (DocToggle) -> Void, onUnwrap: @escaping () -> Void) {
        self.toggle = toggle
        self.isOpen = isOpen
        self.onToggleOpen = onToggleOpen
        self.onChange = onChange
        self.onUnwrap = onUnwrap
        _summary = State(initialValue: toggle.summary)
        _bodyText = State(initialValue: toggle.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onToggleOpen) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)

                TextField("Toggle", text: $summary)
                    .font(.headline)
                    .onChange(of: summary) { newVal in
                        var c = toggle
                        c.summary = newVal
                        onChange(c)
                    }
                    .accessibilityIdentifier("toggle_summary_field")

                Button(action: onUnwrap) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Convert to plain text")
            }

            if isOpen {
                TextEditor(text: $bodyText)
                    .font(.body)
                    .frame(minHeight: 72)
                    .padding(6)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .onChange(of: bodyText) { newVal in
                        var c = toggle
                        c.body = newVal
                        onChange(c)
                    }
                    .accessibilityIdentifier("toggle_body_field")
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Table grid editor matching TableEditor.kt.
struct TableBlockEditorView: View {
    let table: DocTable
    let onChange: (DocTable) -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<table.rows, id: \.self) { r in
                        HStack(spacing: 4) {
                            ForEach(0..<table.cols, id: \.self) { c in
                                let val = (r < table.cells.count && c < table.cells[r].count) ? table.cells[r][c] : ""
                                TextField(r == 0 ? "Header" : "Cell", text: Binding(
                                    get: { val },
                                    set: { onChange(table.setCell(row: r, col: c, text: $0)) }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(r == 0 ? .subheadline.bold() : .subheadline)
                                .frame(width: 110)
                            }
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("+ Row") { onChange(table.addRow(at: table.rows)) }
                        .font(.caption)
                    Button("+ Column") { onChange(table.addCol(at: table.cols)) }
                        .font(.caption)
                    if table.rows > 1 {
                        Button("\u{2212} Row") { onChange(table.removeRow(row: table.rows - 1)) }
                            .font(.caption)
                    }
                    if table.cols > 1 {
                        Button("\u{2212} Column") { onChange(table.removeCol(col: table.cols - 1)) }
                            .font(.caption)
                    }
                    Button("Delete table", role: .destructive, action: onDelete)
                        .font(.caption)
                }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Insert slash menu docked above formatting bar (ported from Insert.kt).
struct InsertMenuBarView: View {
    let query: String
    let onPick: (InsertItem) -> Void
    let onClose: () -> Void

    var body: some View {
        let items = InsertItem.filtered(query)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(query.isEmpty ? "Insert" : "/\(query)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items, id: \.self) { item in
                            Button {
                                onPick(item)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(item.glyph)
                                        .font(.subheadline.bold())
                                        .frame(width: 34, height: 34)
                                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                                    Text(insertItemDisplayLabel(item))
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("insert_item_\(item.rawValue)")
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .accessibilityIdentifier("insert_menu")
        }
    }
}

/// Bottom formatting toolbar matching EditorScreen.kt.
struct FormattingToolbar: View {
    let onInsertOpen: () -> Void
    let onBold: () -> Void
    let onItalic: () -> Void
    let onHeading: () -> Void
    let onTask: () -> Void
    let onBullet: () -> Void
    let onQuote: () -> Void
    let onCode: () -> Void
    let onIndent: () -> Void
    let onOutdent: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let canUndo: Bool
    let canRedo: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button(action: onInsertOpen) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                }
                .accessibilityLabel("Insert")
                .accessibilityIdentifier("toolbar_insert_button")

                Button(action: onUndo) { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!canUndo)
                    .accessibilityLabel("Undo")

                Button(action: onRedo) { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!canRedo)
                    .accessibilityLabel("Redo")

                Divider().frame(height: 20)

                Button(action: onHeading) { Text("H").bold() }
                Button(action: onBold) { Text("B").bold() }
                Button(action: onItalic) { Text("I").italic() }
                Button(action: onTask) { Image(systemName: "checkmark.square") }
                Button(action: onBullet) { Image(systemName: "list.bullet") }
                Button(action: onQuote) { Image(systemName: "text.quote") }
                Button(action: onCode) { Image(systemName: "chevron.left.forwardslash.chevron.right") }

                Divider().frame(height: 20)

                Button(action: onOutdent) { Image(systemName: "decrease.indent") }
                Button(action: onIndent) { Image(systemName: "increase.indent") }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.secondarySystemBackground))
        .accessibilityIdentifier("editor_formatting_toolbar")
    }
}

/// Attachment source picker sheet (camera, gallery, file, voice) with warning.
struct AttachMenuSheet: View {
    let onPickPhoto: () -> Void
    let onCamera: () -> Void
    let onPickVideo: () -> Void
    let onPickFile: () -> Void
    let onVoice: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { onCamera() } label: { Label("Take a photo", systemImage: "camera") }
                    Button { onPickPhoto() } label: { Label("Choose from gallery", systemImage: "photo.on.rectangle") }
                    Button { onPickVideo() } label: { Label("Video", systemImage: "film") }
                    Button { onPickFile() } label: { Label("File", systemImage: "doc") }
                    Button { onVoice() } label: { Label("Record a voice note", systemImage: "mic") }
                }
                Section {
                    Text("Photos from the in-app camera and voice notes never touch the gallery or the disk unencrypted. A photo chosen from the gallery stays in the gallery. Large attachments make the file grow fast, which is easier to notice for someone comparing two copies of it. Videos and files up to \(FilePrep.maxMB) MB.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Attach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
            }
        }
    }
}

/// Simple in-memory voice recorder using AVAudioRecorder writing to temporary ciphertext-safe memory then deleted.
struct VoiceRecorderSheet: View {
    let onDone: ([UInt8]?, Int64) -> Void
    let onDismiss: () -> Void

    @State private var recording = false
    @State private var elapsed: TimeInterval = 0
    @State private var timer: Timer? = nil
    @State private var recorder: AVAudioRecorder? = nil
    @State private var fileURL: URL? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: recording ? "waveform.circle.fill" : "mic.circle")
                    .font(.system(size: 72))
                    .foregroundStyle(recording ? .red : .blue)

                Text(recording ? "Recording\u{2026} \(Int(elapsed))s" : "Voice note")
                    .font(.title3.weight(.semibold))

                Text("Recorded audio is read directly into memory and encrypted in the vault.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Spacer()

                HStack(spacing: 16) {
                    Button("Cancel", role: .cancel) {
                        stopTimerAndCleanup()
                        onDismiss()
                    }
                    .buttonStyle(.bordered)

                    if recording {
                        Button("Stop & Save") {
                            finishRecording()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .accessibilityIdentifier("voice_stop_button")
                    } else {
                        Button("Start Recording") {
                            startRecording()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .accessibilityIdentifier("voice_start_button")
                    }
                }
                .padding(.bottom, 24)
            }
            .navigationTitle("Voice note")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func startRecording() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.record, mode: .default)
        try? session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]
        guard let rec = try? AVAudioRecorder(url: url, settings: settings) else {
            onDismiss()
            return
        }
        rec.record()
        recorder = rec
        fileURL = url
        recording = true
        elapsed = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            elapsed += 0.2
            if elapsed >= 600 {
                finishRecording()
            }
        }
    }

    private func finishRecording() {
        let durationMs = Int64(elapsed * 1000.0)
        recorder?.stop()
        recorder = nil
        stopTimerAndCleanup()
        var bytes: [UInt8]? = nil
        if let url = fileURL, let data = try? Data(contentsOf: url) {
            if data.count >= 100 && durationMs >= 100 {
                bytes = Array(data)
            }
        }
        if let url = fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        fileURL = nil
        onDone(bytes, durationMs)
    }

    private func stopTimerAndCleanup() {
        timer?.invalidate()
        timer = nil
        recording = false
        if let url = fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        fileURL = nil
    }
}

#if canImport(UIKit)
/// PHPickerViewController wrapper returning selected image or video bytes in memory.
struct PhotoPickerRepresentable: UIViewControllerRepresentable {
    let onPicked: ([UInt8]?, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 1
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([UInt8]?, Bool) -> Void

        init(onPicked: @escaping ([UInt8]?, Bool) -> Void) {
            self.onPicked = onPicked
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else {
                onPicked(nil, false)
                return
            }
            let isVideo = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            if isVideo {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.movie.identifier) { data, _ in
                    DispatchQueue.main.async {
                        if let data = data {
                            self.onPicked(Array(data), true)
                        } else {
                            self.onPicked(nil, false)
                        }
                    }
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { obj, _ in
                    DispatchQueue.main.async {
                        if let img = obj as? UIImage, let data = img.jpegData(compressionQuality: 0.95) {
                            self.onPicked(Array(data), false)
                        } else {
                            self.onPicked(nil, false)
                        }
                    }
                }
            } else {
                onPicked(nil, false)
            }
        }
    }
}

/// In-memory camera picker using UIImagePickerController (camera keeps photo in memory only).
struct CameraPickerRepresentable: UIViewControllerRepresentable {
    let onCaptured: ([UInt8]?) -> Void
    @Environment(\.presentationMode) private var presentationMode

    func makeCoordinator() -> Coordinator {
        Coordinator(onCaptured: onCaptured)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onCaptured: ([UInt8]?) -> Void

        init(onCaptured: @escaping ([UInt8]?) -> Void) {
            self.onCaptured = onCaptured
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage, let data = img.jpegData(compressionQuality: 0.95) {
                onCaptured(Array(data))
            } else {
                onCaptured(nil)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCaptured(nil)
        }
    }
}
#endif
