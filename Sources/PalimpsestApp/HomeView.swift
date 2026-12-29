// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore

/// Home screen matching HomeScreen.kt: three swipeable sections (Notes grid, Diary timeline/calendar,
/// To-dos list/today/calendar/board), folder tree, tag panel, search, selection toolbar, trash undo.
struct HomeView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var selectedSectionTab: Int = 0
    @State private var tagsOpen = false
    @State private var selectedCalendarDay: Int = todayEpochDay()
    @State private var selectedTaskDay: Int = todayEpochDay()
    @State private var showNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var newFolderForMove = false
    @State private var showSortSheet = false
    @State private var showTagEdit: TagCount? = nil
    @State private var editTagForSelection = false
    @State private var showColorPicker = false
    @State private var showMoveFolderSheet = false
    @State private var showRenameFolder: Folder? = nil
    @State private var renameFolderText = ""
    @State private var showDeleteFolderConfirm: Folder? = nil
    @State private var quickTaskText = ""
    @State private var showQuickTaskBar = false

    private struct ConfirmDeleteFolder: Identifiable {
        let folder: Folder
        var id: String { folder.folderId }
    }

    private struct ColorPickerItem: Identifiable {
        let id = UUID()
    }

    private struct SortSheetItem: Identifiable {
        let id = UUID()
    }

    private var sectionIndex: Int {
        switch viewModel.ui.section {
        case .note: return 0
        case .diary: return 1
        case .todo: return 2
        }
    }

    var body: some View {
        let ui = viewModel.ui
        let items = ui.visible()
        let selecting = !ui.selection.isEmpty
        let currentFolder = ui.folders.first(where: { $0.folderId == ui.folderFilter })

        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    if selecting {
                        SelectionToolbar(
                            count: ui.selection.count,
                            section: ui.section,
                            onCancel: { viewModel.clearSelection() },
                            onSelectAll: { viewModel.selectAll() },
                            onMoveFolder: { showMoveFolderSheet = true },
                            onPin: { viewModel.togglePinSelected() },
                            onColor: { showColorPicker = true },
                            onTag: { editTagForSelection = true },
                            onTrash: { viewModel.trashSelected() }
                        )
                    } else {
                        SearchHeaderBar(
                            query: ui.query,
                            tagsOpen: tagsOpen,
                            activeTagCount: activeTags(ui.query).count,
                            selectedSection: ui.section,
                            folderFilter: ui.folderFilter,
                            folders: ui.folders,
                            onQueryChange: { viewModel.setQuery($0) },
                            onToggleTags: { tagsOpen.toggle() },
                            onPickSection: { kind in
                                if kind == nil {
                                    viewModel.setSearchKind(nil)
                                } else {
                                    viewModel.setSearchKind(kind)
                                }
                            },
                            onPickSearchFolder: { fid in viewModel.setSearchFolder(fid) },
                            onSort: { showSortSheet = true },
                            onTrash: { viewModel.openTrash() },
                            onGraph: { viewModel.openGraph() },
                            onSettings: { viewModel.openSettings() },
                            onLock: { viewModel.lock() }
                        )
                    }

                    if tagsOpen && !selecting {
                        TagPanelView(
                            tags: ui.tags,
                            query: ui.query,
                            onToggle: { viewModel.toggleTagFilter(tag: $0) },
                            onEdit: { showTagEdit = $0 }
                        )
                    }

                    if !ui.query.trimmingCharacters(in: .whitespaces).isEmpty && !selecting {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Text("\(ui.searchResults().count) results")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("Everywhere") { viewModel.setSearchKind(nil) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                ForEach([EntryKind.note, .diary, .todo], id: \.self) { k in
                                    Button(sectionLabel(k)) { viewModel.setSearchKind(k) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .tint(ui.searchKind == k ? .blue : .secondary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                    }

                    // Diary calendar / timeline toggle
                    if !selecting && ui.section == .diary && ui.query.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                viewModel.setDiaryCalendar(on: false)
                            } label: {
                                Text("Timeline")
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(!ui.appSettings.diaryCalendar ? Color.blue.opacity(0.18) : Color(.secondarySystemBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("diary_timeline_button")

                            Button {
                                viewModel.setDiaryCalendar(on: true)
                            } label: {
                                Text("Calendar")
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(ui.appSettings.diaryCalendar ? Color.blue.opacity(0.18) : Color(.secondarySystemBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("diary_calendar_button")
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                    }

                    // Todo view chips
                    if !selecting && ui.section == .todo && ui.query.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(AppSettings.TodoView.allCases, id: \.self) { tv in
                                    let sel = ui.appSettings.todoView == tv
                                    Button {
                                        viewModel.setTodoView(tv)
                                    } label: {
                                        Text(todoViewLabel(tv))
                                            .font(.subheadline)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(sel ? Color.blue.opacity(0.18) : Color(.secondarySystemBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("todo_view_\(tv.rawValue)")
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                    }

                    // Main content area
                    contentArea(items: items, ui: ui, selecting: selecting, currentFolder: currentFolder)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .gesture(
                            DragGesture(minimumDistance: 40)
                                .onEnded { value in
                                    guard !selecting, ui.query.isEmpty, ui.appSettings.swipeSections else { return }
                                    let dx = value.translation.width
                                    guard abs(dx) > 70, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                                    if dx < 0 {
                                        switch ui.section {
                                        case .note: viewModel.setSection(.diary)
                                        case .diary: viewModel.setSection(.todo)
                                        case .todo: break
                                        }
                                    } else {
                                        switch ui.section {
                                        case .todo: viewModel.setSection(.diary)
                                        case .diary: viewModel.setSection(.note)
                                        case .note: break
                                        }
                                    }
                                }
                        )

                    // Bottom section bar matching Compose NavigationBar (Notes / Diary / To-do)
                    HomeSectionBar(
                        selected: ui.section,
                        onPick: { viewModel.setSection($0) }
                    )
                }

                // Floating Action Button for creating new entries
                if !selecting && !showQuickTaskBar {
                    plusButtons(ui: ui)
                        .padding(.bottom, 58)
                }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showNewFolderSheet) {
                NewFolderSheet(title: "New folder", defaultName: "") { name in
                    showNewFolderSheet = false
                    if newFolderForMove {
                        viewModel.moveSelectedToNewFolder(name: name)
                    } else {
                        viewModel.createFolder(name: name)
                    }
                } onDismiss: {
                    showNewFolderSheet = false
                }
            }
            .sheet(item: $showTagEdit) { tag in
                TagEditDialogView(
                    tag: tag,
                    onRename: { newName in
                        showTagEdit = nil
                        viewModel.renameTag(old: tag.name, new: newName)
                    },
                    onDelete: {
                        showTagEdit = nil
                        viewModel.deleteTag(tag.name)
                    },
                    onDismiss: { showTagEdit = nil }
                )
            }
            .sheet(isPresented: $editTagForSelection) {
                TagDialogView(
                    existing: ui.tags,
                    onAdd: { tag in
                        editTagForSelection = false
                        viewModel.tagSelected(tag: tag)
                    },
                    onDismiss: { editTagForSelection = false }
                )
            }
            .sheet(isPresented: $showColorPicker) {
                ColorPickerSheet { color in
                    showColorPicker = false
                    viewModel.colorSelected(color: color)
                } onDismiss: {
                    showColorPicker = false
                }
            }
            .sheet(isPresented: $showSortSheet) {
                ChoiceDialog(
                    title: "Sort",
                    options: [
                        (AppSettings.SortOrder.updated, "Last edited"),
                        (AppSettings.SortOrder.created, "Date created"),
                        (AppSettings.SortOrder.title, "Title")
                    ],
                    current: ui.appSettings.sort,
                    onPick: { sort in
                        viewModel.setSort(sort)
                        showSortSheet = false
                    },
                    onDismiss: { showSortSheet = false }
                )
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showMoveFolderSheet) {
                FolderPickerSheet(
                    title: "Move to folder",
                    folders: ui.folders,
                    currentFolderId: nil,
                    allowsNone: true,
                    noneLabel: "No folder",
                    onPick: { fid in
                        showMoveFolderSheet = false
                        viewModel.moveSelected(folderId: fid)
                    },
                    onDismiss: { showMoveFolderSheet = false }
                )
            }
            .sheet(item: Binding(
                get: { showRenameFolder.map { ConfirmDeleteFolder(folder: $0) } },
                set: { if $0 == nil { showRenameFolder = nil } }
            )) { wrapper in
                NewFolderSheet(title: "Rename folder", defaultName: wrapper.folder.name) { newName in
                    let fid = wrapper.folder.folderId
                    showRenameFolder = nil
                    viewModel.renameFolder(id: fid, name: newName)
                } onDismiss: {
                    showRenameFolder = nil
                }
            }
            .sheet(item: Binding(
                get: { showDeleteFolderConfirm.map { ConfirmDeleteFolder(folder: $0) } },
                set: { if $0 == nil { showDeleteFolderConfirm = nil } }
            )) { wrapper in
                ConfirmDialogView(
                    message: "Delete the folder \u{201C}\(wrapper.folder.name)\u{201D}? Its notes and subfolders stay, one level up.",
                    confirmTitle: "Delete folder",
                    danger: true,
                    onConfirm: {
                        let fid = wrapper.folder.folderId
                        showDeleteFolderConfirm = nil
                        viewModel.deleteFolder(id: fid)
                    },
                    onDismiss: { showDeleteFolderConfirm = nil }
                )
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showQuickTaskBar) {
                QuickTaskSheet { text in
                    let due: Int?
                    switch ui.appSettings.todoView {
                    case .today: due = todayEpochDay()
                    case .calendar: due = selectedTaskDay
                    default: due = nil
                    }
                    viewModel.quickAddTodo(text: text, due: due)
                    showQuickTaskBar = false
                } onDismiss: {
                    showQuickTaskBar = false
                }
            }
        }
        .accessibilityIdentifier("home_screen")
        .onChange(of: ui.section) { newSection in
            if newSection == .note { selectedSectionTab = 0 }
            else if newSection == .diary { selectedSectionTab = 1 }
            else { selectedSectionTab = 2 }
            showQuickTaskBar = false
        }
        .onChange(of: ui.nextDue) { next in
            if let n = next {
                // Handled via toast or dedicated banner
                _ = n
            }
        }
    }

    private func todoViewLabel(_ view: AppSettings.TodoView) -> String {
        switch view {
        case .list: return "List"
        case .today: return "Today"
        case .calendar: return "Calendar"
        case .board: return "Board"
        }
    }

    @ViewBuilder
    private func plusButtons(ui: UiState) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if ui.section == .note {
                Menu {
                    Button {
                        viewModel.newEntry(kind: .note)
                    } label: {
                        Label("Note", systemImage: "square.and.pencil")
                    }
                    Button {
                        newFolderForMove = false
                        showNewFolderSheet = true
                    } label: {
                        Label("Folder", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Color.blue, in: Circle())
                        .shadow(radius: 4, y: 2)
                }
                .accessibilityLabel("New")
                .accessibilityIdentifier("home_fab")
            } else if ui.section == .todo {
                Menu {
                    Button {
                        showQuickTaskBar = true
                    } label: {
                        Label("Quick add task", systemImage: "plus.circle")
                    }
                    Button {
                        let due: Int? = ui.appSettings.todoView == .calendar ? selectedTaskDay : (ui.appSettings.todoView == .today ? todayEpochDay() : nil)
                        viewModel.newTask(due: due)
                    } label: {
                        Label("New entry", systemImage: "square.and.pencil")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Color.blue, in: Circle())
                        .shadow(radius: 4, y: 2)
                }
                .accessibilityLabel("New task")
                .accessibilityIdentifier("home_fab")
            } else {
                Button {
                    let day = ui.appSettings.diaryCalendar ? selectedCalendarDay : nil
                    viewModel.newEntry(kind: .diary, day: day)
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Color.blue, in: Circle())
                        .shadow(radius: 4, y: 2)
                }
                .accessibilityLabel("New entry")
                .accessibilityIdentifier("home_fab")
            }
        }
        .padding(.trailing, 20)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func contentArea(items: [EntrySummary], ui: UiState, selecting: Bool, currentFolder: Folder?) -> some View {
        let searching = !ui.query.trimmingCharacters(in: .whitespaces).isEmpty
        if searching {
            SearchResultsList(
                items: items,
                selection: ui.selection,
                onTap: { id in
                    if selecting { viewModel.toggleSelect(id: id) } else { viewModel.openEntry(id: id) }
                },
                onLongPress: { id in viewModel.toggleSelect(id: id) }
            )
        } else if ui.section == .note {
            NotesSectionView(
                items: items,
                allFolders: ui.folders,
                currentFolder: currentFolder,
                selection: ui.selection,
                onOpenEntry: { viewModel.openEntry(id: $0) },
                onToggleSelect: { viewModel.toggleSelect(id: $0) },
                onOpenFolder: { viewModel.setFolderFilter($0) },
                onBackFolder: { viewModel.setFolderFilter(currentFolder?.parentId) },
                onNewFolder: {
                    newFolderForMove = false
                    showNewFolderSheet = true
                },
                onRenameFolder: { showRenameFolder = $0 },
                onDeleteFolder: { showDeleteFolderConfirm = $0 },
                onMoveFolder: { folder, parent in viewModel.moveFolder(id: folder.folderId, parentId: parent) }
            )
        } else if ui.section == .diary {
            if ui.appSettings.diaryCalendar {
                DiaryCalendarSectionView(
                    items: items,
                    selection: ui.selection,
                    chosenDay: $selectedCalendarDay,
                    onOpenEntry: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) },
                    onWriteDay: { day in viewModel.newEntry(kind: .diary, day: day) }
                )
            } else {
                DiaryTimelineSectionView(
                    items: items,
                    selection: ui.selection,
                    onOpenEntry: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) }
                )
            }
        } else {
            switch ui.appSettings.todoView {
            case .list:
                TodoListView(
                    items: items,
                    selection: ui.selection,
                    onOpen: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) },
                    onSetDone: { id, done in viewModel.setDone(id: id, done: done) }
                )
            case .today:
                TodoTodayView(
                    items: items,
                    selection: ui.selection,
                    onOpen: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) },
                    onSetDone: { id, done in viewModel.setDone(id: id, done: done) }
                )
            case .calendar:
                TodoCalendarSectionView(
                    items: items,
                    selection: ui.selection,
                    chosenDay: $selectedTaskDay,
                    onOpen: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) },
                    onSetDone: { id, done in viewModel.setDone(id: id, done: done) },
                    onAddDay: { day in viewModel.newTask(due: day) }
                )
            case .board:
                TodoBoardView(
                    items: items,
                    selection: ui.selection,
                    onOpen: { viewModel.openEntry(id: $0) },
                    onToggleSelect: { viewModel.toggleSelect(id: $0) },
                    onMoveTask: { id, col in viewModel.moveTask(id: id, to: col) },
                    onQuickAdd: { text in
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            viewModel.quickAddTodo(text: text, due: nil)
                        }
                    }
                )
            }
        }
    }
}

/// Bottom navigation bar switching between Notes, Diary, and To-do matching Compose NavigationBar.
struct HomeSectionBar: View {
    let selected: EntryKind
    let onPick: (EntryKind) -> Void

    private let sections: [EntryKind] = [.note, .diary, .todo]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(sections, id: \.self) { kind in
                let isSel = selected == kind
                Button {
                    onPick(kind)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: sectionIcon(kind))
                            .font(.system(size: 19, weight: isSel ? .semibold : .regular))
                        Text(sectionLabel(kind))
                            .font(.caption2.weight(isSel ? .semibold : .regular))
                    }
                    .foregroundStyle(isSel ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sectionLabel(kind))
                .accessibilityIdentifier("section_tab_\(kind.rawValue)")
            }
        }
        .background(Color(.secondarySystemBackground).opacity(0.94))
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

/// Search header with section scope, sort, trash, graph, settings, lock.
struct SearchHeaderBar: View {
    let query: String
    let tagsOpen: Bool
    let activeTagCount: Int
    let selectedSection: EntryKind
    let folderFilter: String?
    let folders: [Folder]
    let onQueryChange: (String) -> Void
    let onToggleTags: () -> Void
    let onPickSection: (EntryKind?) -> Void
    let onPickSearchFolder: (String?) -> Void
    let onSort: () -> Void
    let onTrash: () -> Void
    let onGraph: () -> Void
    let onSettings: () -> Void
    let onLock: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search", text: Binding(
                        get: { query },
                        set: { onQueryChange($0) }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .accessibilityIdentifier("home_search_field")
                    if !query.isEmpty {
                        Button {
                            onQueryChange("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                Button {
                    onToggleTags()
                } label: {
                    Image(systemName: "number")
                        .font(.subheadline.weight(.semibold))
                        .padding(8)
                        .background((tagsOpen || activeTagCount > 0) ? Color.blue.opacity(0.2) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityLabel("Tags")
                .accessibilityIdentifier("home_tags_button")

                Menu {
                    Button { onSort() } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    Button { onGraph() } label: { Label("Graph of links", systemImage: "point.3.connected.trianglepath.dotted") }
                    Button { onTrash() } label: { Label("Trash", systemImage: "trash") }
                    Divider()
                    Button { onSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    Button(role: .destructive) { onLock() } label: { Label("Lock", systemImage: "lock") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .padding(6)
                }
                .accessibilityLabel("More")
                .accessibilityIdentifier("home_more_menu")
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if selectedSection == .note || !query.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !query.isEmpty {
                            Button("Everywhere") { onPickSection(nil) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                        ForEach([EntryKind.note, .diary, .todo], id: \.self) { kind in
                            let selected = selectedSection == kind
                            Button(sectionLabel(kind)) { onPickSection(kind) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(selected ? .blue : .secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 2)
                }
            }
        }
    }
}

/// Selection toolbar when entries are picked.
struct SelectionToolbar: View {
    let count: Int
    let section: EntryKind
    let onCancel: () -> Void
    let onSelectAll: () -> Void
    let onMoveFolder: () -> Void
    let onPin: () -> Void
    let onColor: () -> Void
    let onTag: () -> Void
    let onTrash: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button("Cancel", action: onCancel)
                .accessibilityIdentifier("selection_cancel_button")
            Text("\(count) selected")
                .font(.headline)
                .accessibilityIdentifier("selection_count_label")
            Spacer()
            Button("Select all", action: onSelectAll)
                .font(.caption)
            Menu {
                if section == .note {
                    Button { onMoveFolder() } label: { Label("Move to folder", systemImage: "folder") }
                    Button { onPin() } label: { Label("Pin / Unpin", systemImage: "pin") }
                    Button { onColor() } label: { Label("Colour", systemImage: "paintpalette") }
                }
                Button { onTag() } label: { Label("Add tag", systemImage: "tag") }
                Divider()
                Button(role: .destructive) { onTrash() } label: { Label("Move to trash", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .accessibilityIdentifier("selection_more_menu")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }
}

/// Notes section: folder tree cards + pinned/unpinned notes grid.
struct NotesSectionView: View {
    let items: [EntrySummary]
    let allFolders: [Folder]
    let currentFolder: Folder?
    let selection: Set<String>
    let onOpenEntry: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onOpenFolder: (String) -> Void
    let onBackFolder: () -> Void
    let onNewFolder: () -> Void
    let onRenameFolder: (Folder) -> Void
    let onDeleteFolder: (Folder) -> Void
    let onMoveFolder: (Folder, String?) -> Void

    @State private var folderToMove: Folder? = nil

    private var childFolders: [Folder] {
        allFolders.filter { $0.parentId == currentFolder?.folderId }
    }

    var body: some View {
        let pinned = items.filter { $0.pinned }
        let others = items.filter { !$0.pinned }
        let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let cur = currentFolder {
                    HStack {
                        Button {
                            onBackFolder()
                        } label: {
                            Label(cur.parentId == nil ? "All notes" : "Up", systemImage: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityIdentifier("folder_back_button")
                        Spacer()
                        Menu {
                            Button { onRenameFolder(cur) } label: { Label("Rename", systemImage: "pencil") }
                            Button { folderToMove = cur } label: { Label("Move folder", systemImage: "folder") }
                            Button(role: .destructive) { onDeleteFolder(cur) } label: { Label("Delete folder", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                        }
                        .accessibilityIdentifier("folder_menu_button")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                    Text(cur.name)
                        .font(.title2.bold())
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("current_folder_title")
                }

                if !childFolders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(childFolders) { f in
                                Button {
                                    onOpenFolder(f.folderId)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(.orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(f.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(f.noteCount == 1 ? "1 note" : "\(f.noteCount) notes")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button { onRenameFolder(f) } label: { Label("Rename", systemImage: "pencil") }
                                    Button { folderToMove = f } label: { Label("Move folder", systemImage: "folder") }
                                    Button(role: .destructive) { onDeleteFolder(f) } label: { Label("Delete folder", systemImage: "trash") }
                                }
                                .accessibilityIdentifier("folder_card_\(f.folderId)")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if pinned.isEmpty && others.isEmpty && childFolders.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "note.text")
                            .font(.system(size: 42))
                            .foregroundStyle(.secondary)
                        Text("No notes yet")
                            .font(.title3.weight(.semibold))
                        Text("Tap + to write the first one.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                    .accessibilityIdentifier("notes_empty_state")
                } else {
                    if !pinned.isEmpty {
                        Text("Pinned")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 16)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(pinned) { e in
                                EntryCardView(entry: e, selected: selection.contains(e.entryId), onTap: {
                                    selection.isEmpty ? onOpenEntry(e.entryId) : onToggleSelect(e.entryId)
                                }, onLongPress: { onToggleSelect(e.entryId) })
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if !others.isEmpty {
                        if !pinned.isEmpty {
                            Text("Others")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                        }
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(others) { e in
                                EntryCardView(entry: e, selected: selection.contains(e.entryId), onTap: {
                                    selection.isEmpty ? onOpenEntry(e.entryId) : onToggleSelect(e.entryId)
                                }, onLongPress: { onToggleSelect(e.entryId) })
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 96)
        }
        .sheet(item: Binding(
            get: { folderToMove.map { FolderWrapper(folder: $0) } },
            set: { if $0 == nil { folderToMove = nil } }
        )) { wrapped in
            FolderPickerSheet(
                title: "Move folder",
                folders: allFolders.filter { !allFolders.subtree(wrapped.folder.folderId).contains($0.folderId) },
                currentFolderId: wrapped.folder.parentId,
                allowsNone: true,
                noneLabel: "Top level",
                onPick: { parent in
                    let f = wrapped.folder
                    folderToMove = nil
                    onMoveFolder(f, parent)
                },
                onDismiss: { folderToMove = nil }
            )
        }
    }
}

private struct FolderWrapper: Identifiable {
    let folder: Folder
    var id: String { folder.folderId }
}

/// Card for a grid item entry.
struct EntryCardView: View {
    let entry: EntrySummary
    let selected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text(entry.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : entry.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.blue)
                    } else if entry.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }
                if !entry.preview.isEmpty {
                    Text(entry.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
                if !entry.tags.isEmpty {
                    Text(entry.tags.prefix(3).map { "#\($0)" }.joined(separator: " "))
                        .font(.caption2)
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if !entry.attachments.isEmpty {
                        Image(systemName: "paperclip")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if entry.readOnly {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if entry.burnAtMs != nil || entry.burnOnRead {
                        Image(systemName: "flame.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    if entry.hasConflict {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Text(DateFormatUtil.shortWhen(entry.updatedMs))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(selected ? Color.blue : Color.secondary.opacity(0.18), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in onLongPress() }
        )
        .accessibilityIdentifier("note_card_\(entry.entryId)")
    }

    private var cardBackground: Color {
        if entry.color != 0 {
            return noteColor(Int(entry.color)).opacity(0.85)
        }
        return Color(.secondarySystemBackground)
    }
}

/// Search results list with snippets and highlights.
struct SearchResultsList: View {
    let items: [EntrySummary]
    let selection: Set<String>
    let onTap: (String) -> Void
    let onLongPress: (String) -> Void

    var body: some View {
        if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("Nothing found")
                    .font(.title3.weight(.semibold))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .accessibilityIdentifier("search_empty_state")
        } else {
            List {
                ForEach(items) { e in
                    Button {
                        onTap(e.entryId)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(sectionLabel(e.kind))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                                Text(e.displayTitle)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selection.contains(e.entryId) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.blue)
                                }
                            }
                            if let snippet = e.snippet {
                                Text(snippet.text)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            } else if !e.preview.isEmpty {
                                Text(e.preview)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in onLongPress(e.entryId) })
                    .accessibilityIdentifier("search_row_\(e.entryId)")
                }
            }
            .listStyle(.plain)
        }
    }
}

/// Diary timeline section (grouped by date descending).
struct DiaryTimelineSectionView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    let onOpenEntry: (String) -> Void
    let onToggleSelect: (String) -> Void

    var body: some View {
        if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "calendar")
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text("The diary is empty")
                    .font(.title3.weight(.semibold))
                Text("Tap + to write about today.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .accessibilityIdentifier("diary_empty_state")
        } else {
            let grouped = Dictionary(grouping: items) { DiaryCalendarHelper.entryEpochDay($0) }
            let sortedDays = grouped.keys.sorted(by: >)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sortedDays, id: \.self) { day in
                        let list = (grouped[day] ?? []).sorted { $0.createdMs > $1.createdMs }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(DateFormatUtil.dayHeader(day, today: todayEpochDay()))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 16)
                            ForEach(list) { entry in
                                DiaryRowCard(entry: entry, selected: selection.contains(entry.entryId), onTap: {
                                    selection.isEmpty ? onOpenEntry(entry.entryId) : onToggleSelect(entry.entryId)
                                }, onLongPress: { onToggleSelect(entry.entryId) })
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
        }
    }
}

struct DiaryRowCard: View {
    let entry: EntrySummary
    let selected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(entry.displayTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.blue)
                    }
                    Text(DateFormatUtil.shortWhen(entry.createdMs))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !entry.preview.isEmpty {
                    Text(entry.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
                if !entry.attachments.isEmpty || entry.readOnly || entry.burnAtMs != nil || entry.burnOnRead {
                    HStack(spacing: 6) {
                        if !entry.attachments.isEmpty { Image(systemName: "paperclip").font(.caption2).foregroundStyle(.secondary) }
                        if entry.readOnly { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                        if entry.burnAtMs != nil || entry.burnOnRead { Image(systemName: "flame.fill").font(.caption2).foregroundStyle(.red) }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(entry.color != 0 ? noteColor(Int(entry.color)).opacity(0.85) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.blue : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in onLongPress() })
        .accessibilityIdentifier("diary_card_\(entry.entryId)")
    }
}

/// Diary calendar view with month grid and "on this day in earlier years".
struct DiaryCalendarSectionView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    @Binding var chosenDay: Int
    let onOpenEntry: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onWriteDay: (Int) -> Void

    @State private var displayYear: Int
    @State private var displayMonth: UInt32

    init(items: [EntrySummary], selection: Set<String>, chosenDay: Binding<Int>, onOpenEntry: @escaping (String) -> Void, onToggleSelect: @escaping (String) -> Void, onWriteDay: @escaping (Int) -> Void) {
        self.items = items
        self.selection = selection
        self._chosenDay = chosenDay
        self.onOpenEntry = onOpenEntry
        self.onToggleSelect = onToggleSelect
        self.onWriteDay = onWriteDay
        let c = CalendarMath.civil(UInt32(max(0, chosenDay.wrappedValue)))
        _displayYear = State(initialValue: c.year)
        _displayMonth = State(initialValue: c.month)
    }

    var body: some View {
        let today = todayEpochDay()
        let byDay = DiaryCalendarHelper.entriesByDay(items)
        let markedDays = Set(byDay.keys)
        let chosen = DiaryCalendarHelper.chosenEntries(items: items, day: chosenDay)
        let earlier = DiaryCalendarHelper.onThisDay(items: items, day: chosenDay)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button {
                        let prev = MonthCalendarHelper.addMonths(year: displayYear, month: displayMonth, delta: -1)
                        displayYear = prev.year
                        displayMonth = prev.month
                    } label: {
                        Image(systemName: "chevron.left")
                            .padding(8)
                    }
                    Spacer()
                    Text(DateFormatUtil.monthYearTitle(year: displayYear, month: displayMonth))
                        .font(.headline)
                        .onTapGesture {
                            let c = CalendarMath.civil(UInt32(max(0, today)))
                            displayYear = c.year
                            displayMonth = c.month
                            chosenDay = today
                        }
                    Spacer()
                    Button {
                        let next = MonthCalendarHelper.addMonths(year: displayYear, month: displayMonth, delta: 1)
                        displayYear = next.year
                        displayMonth = next.month
                    } label: {
                        Image(systemName: "chevron.right")
                            .padding(8)
                    }
                }
                .padding(.horizontal, 12)

                MonthGridView(
                    year: displayYear,
                    month: displayMonth,
                    todayEpochDay: today,
                    markedDays: markedDays,
                    chosenDay: chosenDay,
                    onPick: { chosenDay = $0 }
                )
                .padding(.horizontal, 16)

                HStack {
                    Text(DateFormatUtil.dayHeader(chosenDay, today: today))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                    Spacer()
                    if !chosen.isEmpty {
                        Button("Add entry") { onWriteDay(chosenDay) }
                            .font(.subheadline)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)

                if chosen.isEmpty {
                    VStack(spacing: 10) {
                        Text("Nothing written that day")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            onWriteDay(chosenDay)
                        } label: {
                            Label("Write for this day", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("diary_write_that_day_button")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(chosen) { entry in
                        DiaryRowCard(entry: entry, selected: selection.contains(entry.entryId), onTap: {
                            selection.isEmpty ? onOpenEntry(entry.entryId) : onToggleSelect(entry.entryId)
                        }, onLongPress: { onToggleSelect(entry.entryId) })
                        .padding(.horizontal, 16)
                    }
                }

                if !earlier.isEmpty {
                    Text("On this day in earlier years")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    ForEach(Array(earlier.enumerated()), id: \.offset) { _, pair in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(pair.year)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                            DiaryRowCard(entry: pair.entry, selected: selection.contains(pair.entry.entryId), onTap: {
                                selection.isEmpty ? onOpenEntry(pair.entry.entryId) : onToggleSelect(pair.entry.entryId)
                            }, onLongPress: { onToggleSelect(pair.entry.entryId) })
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 96)
        }
        .accessibilityIdentifier("diary_calendar_view")
    }
}

/// Reusable 7-column month grid.
struct MonthGridView: View {
    let year: Int
    let month: UInt32
    let todayEpochDay: Int
    let markedDays: Set<Int>
    let chosenDay: Int
    let onPick: (Int) -> Void

    var body: some View {
        let cells = MonthCalendarHelper.monthWeeks(year: year, month: month, todayEpochDay: todayEpochDay)
        let cols = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(["M", "T", "W", "T", "F", "S", "S"], id: \.self) { label in
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: cols, spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                    if let n = cell.dayOfMonth, let epoch = cell.epochDay {
                        let isChosen = epoch == chosenDay
                        let has = markedDays.contains(epoch)
                        let isToday = cell.isToday
                        Button {
                            onPick(epoch)
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(n)")
                                    .font(.subheadline.weight(has || isToday ? .semibold : .regular))
                                    .foregroundStyle(isChosen ? .white : .primary)
                                Circle()
                                    .fill(has ? (isChosen ? Color.white : Color.blue) : Color.clear)
                                    .frame(width: 4, height: 4)
                            }
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(
                                isChosen ? Color.blue : (has ? Color.blue.opacity(0.16) : Color.clear),
                                in: Circle()
                            )
                            .overlay(
                                Circle().stroke(isToday && !isChosen ? Color.blue : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("calendar_day_\(n)")
                    } else {
                        Color.clear.frame(height: 36)
                    }
                }
            }
        }
    }
}

/// To-do list view (overdue first, then open, then done).
struct TodoListView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    let onOpen: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onSetDone: (String, Bool) -> Void

    var body: some View {
        let today = todayEpochDay()
        if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text("Nothing to do")
                    .font(.title3.weight(.semibold))
                Text("Add a task with the + button.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            .accessibilityIdentifier("todo_empty_state")
        } else {
            let open = items.filter { !$0.done }.sorted { a, b in
                let da = a.dueDate ?? Int32.max
                let db = b.dueDate ?? Int32.max
                if da != db { return da < db }
                return a.createdMs > b.createdMs
            }
            let done = items.filter { $0.done }.sorted { $0.updatedMs > $1.updatedMs }

            List {
                if !open.isEmpty {
                    Section("Open") {
                        ForEach(open) { e in
                            TodoRowView(
                                entry: e,
                                today: today,
                                selected: selection.contains(e.entryId),
                                onTap: { selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId) },
                                onLongPress: { onToggleSelect(e.entryId) },
                                onToggleDone: { onSetDone(e.entryId, !e.done) }
                            )
                        }
                    }
                }
                if !done.isEmpty {
                    Section("Done \u{00B7} \(done.count)") {
                        ForEach(done) { e in
                            TodoRowView(
                                entry: e,
                                today: today,
                                selected: selection.contains(e.entryId),
                                onTap: { selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId) },
                                onLongPress: { onToggleSelect(e.entryId) },
                                onToggleDone: { onSetDone(e.entryId, !e.done) }
                            )
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("todo_list_view")
        }
    }
}

/// Single to-do row with checkbox, due label, repeat badge, and progress bar.
struct TodoRowView: View {
    let entry: EntrySummary
    let today: Int
    let selected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onToggleDone: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggleDone) {
                Image(systemName: entry.done ? "checkmark.circle.fill" : (entry.doing ? "circle.lefthalf.filled" : "circle"))
                    .font(.title3)
                    .foregroundStyle(entry.done ? .blue : (entry.doing ? .purple : .secondary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("todo_check_\(entry.entryId)")

            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.displayTitle)
                        .font(.body)
                        .strikethrough(entry.done)
                        .foregroundStyle(entry.done ? .secondary : .primary)
                    HStack(spacing: 8) {
                        if let due = entry.dueDate {
                            let d = Int(due)
                            Text(dueLabelText(d, today: today))
                                .font(.caption)
                                .foregroundStyle(isOverdue(due: d, done: entry.done, today: today) ? .red : .blue)
                        }
                        if let r = entry.repeatRule {
                            Label(repeatLabelText(r), systemImage: "repeat")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if entry.checksTotal > 0 {
                            Text("\(entry.checksDone)/\(entry.checksTotal)")
                                .font(.caption)
                                .foregroundStyle(entry.checksDone == entry.checksTotal ? .green : .secondary)
                        }
                        if entry.burnAtMs != nil || entry.burnOnRead {
                            Image(systemName: "flame.fill")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in onLongPress() })

            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.blue)
            }
        }
        .accessibilityIdentifier("todo_row_\(entry.entryId)")
    }
}

/// Today task view grouped into Overdue, Due today, In progress, Done today.
struct TodoTodayView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    let onOpen: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onSetDone: (String, Bool) -> Void

    var body: some View {
        let today = todayEpochDay()
        let open = items.filter { !$0.done }
        let overdue = open.filter { isOverdue(due: $0.dueDate.map(Int.init), done: false, today: today) }.sorted { ($0.dueDate ?? 0) < ($1.dueDate ?? 0) }
        let dueToday = open.filter { $0.dueDate.map(Int.init) == today }
        let doing = open.filter { e in
            guard e.doing else { return false }
            let d = e.dueDate.map(Int.init)
            return !overdue.contains(e) && d != today
        }
        let doneToday = items.filter { e in
            guard e.done else { return false }
            let d = todayEpochDay(date: Date(timeIntervalSince1970: Double(e.updatedMs) / 1000.0))
            return d == today
        }

        if overdue.isEmpty && dueToday.isEmpty && doing.isEmpty && doneToday.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(.green)
                Text("Nothing for today")
                    .font(.title3.weight(.semibold))
                Text("Tasks due today, overdue ones and those in progress show up here")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("todo_today_empty")
        } else {
            List {
                if !overdue.isEmpty {
                    Section("Overdue (\(overdue.count))") {
                        ForEach(overdue) { e in
                            TodoRowView(entry: e, today: today, selected: selection.contains(e.entryId), onTap: {
                                selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId)
                            }, onLongPress: { onToggleSelect(e.entryId) }, onToggleDone: { onSetDone(e.entryId, true) })
                        }
                    }
                }
                if !dueToday.isEmpty {
                    Section("Due today (\(dueToday.count))") {
                        ForEach(dueToday) { e in
                            TodoRowView(entry: e, today: today, selected: selection.contains(e.entryId), onTap: {
                                selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId)
                            }, onLongPress: { onToggleSelect(e.entryId) }, onToggleDone: { onSetDone(e.entryId, true) })
                        }
                    }
                }
                if !doing.isEmpty {
                    Section("In progress (\(doing.count))") {
                        ForEach(doing) { e in
                            TodoRowView(entry: e, today: today, selected: selection.contains(e.entryId), onTap: {
                                selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId)
                            }, onLongPress: { onToggleSelect(e.entryId) }, onToggleDone: { onSetDone(e.entryId, true) })
                        }
                    }
                }
                if !doneToday.isEmpty {
                    Section("Done today (\(doneToday.count))") {
                        ForEach(doneToday) { e in
                            TodoRowView(entry: e, today: today, selected: selection.contains(e.entryId), onTap: {
                                selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId)
                            }, onLongPress: { onToggleSelect(e.entryId) }, onToggleDone: { onSetDone(e.entryId, false) })
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("todo_today_view")
        }
    }
}

/// Calendar view of to-dos with month grid and day list.
struct TodoCalendarSectionView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    @Binding var chosenDay: Int
    let onOpen: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onSetDone: (String, Bool) -> Void
    let onAddDay: (Int) -> Void

    @State private var displayYear: Int
    @State private var displayMonth: UInt32

    init(items: [EntrySummary], selection: Set<String>, chosenDay: Binding<Int>, onOpen: @escaping (String) -> Void, onToggleSelect: @escaping (String) -> Void, onSetDone: @escaping (String, Bool) -> Void, onAddDay: @escaping (Int) -> Void) {
        self.items = items
        self.selection = selection
        self._chosenDay = chosenDay
        self.onOpen = onOpen
        self.onToggleSelect = onToggleSelect
        self.onSetDone = onSetDone
        self.onAddDay = onAddDay
        let c = CalendarMath.civil(UInt32(max(0, chosenDay.wrappedValue)))
        _displayYear = State(initialValue: c.year)
        _displayMonth = State(initialValue: c.month)
    }

    private func taskFalls(_ e: EntrySummary, day: Int) -> Bool {
        guard let due = e.dueDate else { return false }
        let d = Int(due)
        if d == day { return true }
        guard let r = e.repeatRule, !e.done else { return false }
        return repeatOccurs(rule: r, due: d, d: day)
    }

    var body: some View {
        let today = todayEpochDay()
        let monthCells = MonthCalendarHelper.monthWeeks(year: displayYear, month: displayMonth, todayEpochDay: today)
        let marked: Set<Int> = Set(monthCells.compactMap { cell -> Int? in
            guard let epoch = cell.epochDay else { return nil }
            return items.contains(where: { taskFalls($0, day: epoch) }) ? epoch : nil
        })
        let chosen = items.filter { taskFalls($0, day: chosenDay) }.sorted { !$0.done && $1.done }

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button {
                        let prev = MonthCalendarHelper.addMonths(year: displayYear, month: displayMonth, delta: -1)
                        displayYear = prev.year
                        displayMonth = prev.month
                    } label: {
                        Image(systemName: "chevron.left").padding(8)
                    }
                    Spacer()
                    Text(DateFormatUtil.monthYearTitle(year: displayYear, month: displayMonth))
                        .font(.headline)
                        .onTapGesture {
                            let c = CalendarMath.civil(UInt32(max(0, today)))
                            displayYear = c.year
                            displayMonth = c.month
                            chosenDay = today
                        }
                    Spacer()
                    Button {
                        let next = MonthCalendarHelper.addMonths(year: displayYear, month: displayMonth, delta: 1)
                        displayYear = next.year
                        displayMonth = next.month
                    } label: {
                        Image(systemName: "chevron.right").padding(8)
                    }
                }
                .padding(.horizontal, 12)

                MonthGridView(
                    year: displayYear,
                    month: displayMonth,
                    todayEpochDay: today,
                    markedDays: marked,
                    chosenDay: chosenDay,
                    onPick: { chosenDay = $0 }
                )
                .padding(.horizontal, 16)

                Text(DateFormatUtil.dayHeader(chosenDay, today: today))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                if chosen.isEmpty {
                    VStack(spacing: 10) {
                        Text("No tasks that day")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            onAddDay(chosenDay)
                        } label: {
                            Label("Add a task for that day", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(chosen) { e in
                            TodoRowView(entry: e, today: today, selected: selection.contains(e.entryId), onTap: {
                                selection.isEmpty ? onOpen(e.entryId) : onToggleSelect(e.entryId)
                            }, onLongPress: { onToggleSelect(e.entryId) }, onToggleDone: { onSetDone(e.entryId, !e.done) })
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 96)
        }
    }
}

/// Three-column Kanban board for to-dos.
struct TodoBoardView: View {
    let items: [EntrySummary]
    let selection: Set<String>
    let onOpen: (String) -> Void
    let onToggleSelect: (String) -> Void
    let onMoveTask: (String, TaskColumn) -> Void
    let onQuickAdd: (String) -> Void

    @State private var newTodoText = ""

    var body: some View {
        let today = todayEpochDay()
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("New task", text: $newTodoText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        onQuickAdd(newTodoText)
                        newTodoText = ""
                    }
                    .accessibilityIdentifier("board_quick_add_field")
                Button("Add") {
                    onQuickAdd(newTodoText)
                    newTodoText = ""
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("board_quick_add_button")
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(TaskColumn.allCases, id: \.self) { col in
                        let list = items.filter { TaskColumn.of($0) == col }.sorted { a, b in
                            if col == .done { return a.updatedMs > b.updatedMs }
                            return (a.dueDate ?? Int32.max) < (b.dueDate ?? Int32.max)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(col.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(list.count)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.top, 4)

                            ForEach(list) { e in
                                BoardCardView(
                                    entry: e,
                                    today: today,
                                    selected: selection.contains(e.entryId),
                                    onOpen: { onOpen(e.entryId) },
                                    onLongSelect: { onToggleSelect(e.entryId) },
                                    onMove: { target in onMoveTask(e.entryId, target) }
                                )
                            }
                        }
                        .padding(8)
                        .frame(width: 210, alignment: .topLeading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityIdentifier("board_column_\(col.rawValue)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
            }
        }
    }
}

struct BoardCardView: View {
    let entry: EntrySummary
    let today: Int
    let selected: Bool
    let onOpen: () -> Void
    let onLongSelect: () -> Void
    let onMove: (TaskColumn) -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.displayTitle)
                    .font(.subheadline)
                    .strikethrough(entry.done)
                    .foregroundStyle(entry.done ? .secondary : .primary)
                    .lineLimit(3)
                if entry.checksTotal > 0 {
                    HStack(spacing: 6) {
                        ProgressView(value: Double(entry.checksDone) / Double(max(1, entry.checksTotal)))
                            .frame(width: 48)
                        Text("\(entry.checksDone)/\(entry.checksTotal)")
                            .font(.caption2)
                    }
                }
                if let due = entry.dueDate, !entry.done {
                    let d = Int(due)
                    Text(dueLabelText(d, today: today))
                        .font(.caption2)
                        .foregroundStyle(isOverdue(due: d, done: false, today: today) ? .red : .blue)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.blue.opacity(0.18) : Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.blue : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(TaskColumn.allCases, id: \.self) { col in
                Button("Move to \(col.rawValue)") {
                    onMove(col)
                }
            }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in onLongSelect() }
        )
        .accessibilityIdentifier("board_card_\(entry.entryId)")
    }
}

/// Tag panel opened from search bar.
struct TagPanelView: View {
    let tags: [TagCount]
    let query: String
    let onToggle: (String) -> Void
    let onEdit: (TagCount) -> Void

    var body: some View {
        let active = activeTags(query)
        VStack(alignment: .leading, spacing: 8) {
            if tags.isEmpty {
                Text("No tags yet. Add them in an entry or to selected entries.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.name) { t in
                            let on = active.contains(t.name.lowercased())
                            Button {
                                onToggle(t.name)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("#\(t.name)")
                                        .font(.subheadline)
                                    Text("\(t.count)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(on ? Color.blue.opacity(0.22) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    onEdit(t)
                                } label: {
                                    Label("Rename or delete #\(t.name)", systemImage: "pencil")
                                }
                            }
                            .accessibilityIdentifier("tag_chip_\(t.name)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                Text("Tap to filter, hold to rename or delete")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground).opacity(0.5))
    }
}

/// Sheet for naming/renaming a folder.
struct NewFolderSheet: View {
    let title: String
    let defaultName: String
    let onSubmit: (String) -> Void
    let onDismiss: () -> Void

    @State private var name: String

    init(title: String, defaultName: String, onSubmit: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.title = title
        self.defaultName = defaultName
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        _name = State(initialValue: defaultName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Folder name", text: $name)
                        .accessibilityIdentifier("folder_name_field")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            onSubmit(name)
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("folder_save_button")
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Folder picker sheet for moving notes or folders.
struct FolderPickerSheet: View {
    let title: String
    let folders: [Folder]
    let currentFolderId: String?
    let allowsNone: Bool
    let noneLabel: String
    let onPick: (String?) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if allowsNone {
                    Button {
                        onPick(nil)
                    } label: {
                        HStack {
                            Label(noneLabel, systemImage: "tray")
                                .foregroundStyle(.primary)
                            Spacer()
                            if currentFolderId == nil {
                                Image(systemName: "checkmark").foregroundStyle(.blue)
                            }
                        }
                    }
                    .accessibilityIdentifier("folder_pick_none")
                }
                ForEach(folders) { f in
                    Button {
                        onPick(f.folderId)
                    } label: {
                        HStack(spacing: 10) {
                            if f.depth > 0 {
                                Spacer().frame(width: CGFloat(f.depth) * 16)
                            }
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.orange)
                            Text(f.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if f.folderId == currentFolderId {
                                Image(systemName: "checkmark").foregroundStyle(.blue)
                            }
                        }
                    }
                    .accessibilityIdentifier("folder_pick_\(f.folderId)")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
            }
        }
    }
}

/// Color palette picker sheet for notes.
struct ColorPickerSheet: View {
    let onPick: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onPick(0)
                } label: {
                    Label("No colour", systemImage: "nosign")
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("color_pick_0")
                ForEach(1...8, id: \.self) { idx in
                    Button {
                        onPick(idx)
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(noteColor(idx))
                                .frame(width: 28, height: 28)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                            Text("Colour \(idx)")
                                .foregroundStyle(.primary)
                        }
                    }
                    .accessibilityIdentifier("color_pick_\(idx)")
                }
            }
            .navigationTitle("Colour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Quick add todo dialog sheet.
struct QuickTaskSheet: View {
    let onAdd: (String) -> Void
    let onDismiss: () -> Void

    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("New task") {
                    TextField("Task", text: $text)
                        .accessibilityIdentifier("quick_task_field")
                }
            }
            .navigationTitle("New task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(text)
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("quick_task_add_button")
                }
            }
        }
        .presentationDetents([.medium])
    }
}
