// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import PalimpsestCore

/// Reusable key file picker/creator row matching Keyfile.kt.
struct KeyfileRowView: View {
    @Binding var keyfile: Keyfile?
    var canCreate: Bool = false
    var enabled: Bool = true
    var onBusy: (Bool) -> Void = { _ in }

    @State private var busy = false
    @State private var failed = false
    @State private var showPicker = false
    @State private var showCreate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if busy {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Reading key file...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if let kf = keyfile {
                HStack {
                    Image(systemName: "key")
                        .font(.subheadline)
                    Text("Key file: \(kf.name)")
                        .font(.subheadline)
                        .lineLimit(1)
                        .accessibilityIdentifier("keyfile_chosen_label")
                    Spacer()
                    Button {
                        keyfile = nil
                        failed = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .disabled(!enabled)
                    .accessibilityLabel("Remove key file")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            } else {
                HStack(spacing: 4) {
                    Button {
                        showPicker = true
                    } label: {
                        Label("Key file", systemImage: "key")
                            .font(.subheadline)
                    }
                    .disabled(!enabled)
                    .accessibilityIdentifier("keyfile_pick_button")

                    if canCreate {
                        Button("Create a key file") {
                            showCreate = true
                        }
                        .font(.subheadline)
                        .disabled(!enabled)
                        .accessibilityIdentifier("keyfile_create_button")
                    }
                }
            }
            if failed {
                Text("This file cannot be read, or it is empty.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            handlePick(result, createNew: false)
        }
        .fileExporter(
            isPresented: $showCreate,
            document: EmptyBinaryDocument(),
            contentType: .data,
            defaultFilename: "palimpsest-keyfile"
        ) { result in
            if case .success(let url) = result {
                loadKeyfile {
                    try Keyfiles.create(url: url)
                }
            }
        }
    }

    private func handlePick(_ result: Result<[URL], Error>, createNew: Bool) {
        guard case .success(let urls) = result, let url = urls.first else {
            failed = true
            keyfile = nil
            return
        }
        loadKeyfile {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try Keyfiles.read(url: url)
        }
    }

    private func loadKeyfile(_ block: @escaping () throws -> Keyfile) {
        busy = true
        onBusy(true)
        failed = false
        DispatchQueue.global(qos: .userInitiated).async {
            let k = try? block()
            DispatchQueue.main.async {
                busy = false
                if let k = k {
                    keyfile = k
                } else {
                    failed = true
                    keyfile = nil
                }
                onBusy(false)
            }
        }
    }
}

/// Minimal binary document container for fileExporter.
struct EmptyBinaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    init() {}
    init(configuration: ReadConfiguration) throws {}
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data())
    }
}

/// Password strength meter matching PasswordStrength.kt.
struct PasswordStrengthView: View {
    let password: String

    var body: some View {
        if !password.isEmpty {
            let est = PasswordStrength.estimate(password)
            let color: Color
            switch est.score {
            case 0, 1: color = .red
            case 2: color = .orange
            default: color = .blue
            }
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(est.score + 1) / 5.0)
                    .tint(color)
                Text("\(PasswordStrength.scoreLabel(est.score)) · guessed from a stolen file in \(PasswordStrength.durationText(seconds: est.seconds))")
                    .font(.caption)
                    .foregroundStyle(color)
                    .accessibilityIdentifier("password_strength_label")
            }
        }
    }
}

/// Secure password entry box with reveal toggle and optional keyboard submit.
struct PasswordFieldBox: View {
    let placeholder: String
    @Binding var text: String
    var identifier: String = "password_field"
    var onDone: (() -> Void)? = nil

    @State private var revealed = false

    var body: some View {
        HStack {
            Group {
                if revealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .privacySensitive()
            .submitLabel(onDone != nil ? .go : .done)
            .onSubmit { onDone?() }
            .accessibilityIdentifier(identifier)

            Button {
                revealed.toggle()
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(revealed ? "Hide password" : "Show password")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Dialog for choosing one value from a list (idle lock, background lock, etc.).
struct ChoiceDialog<T: Hashable>: View {
    let title: String
    let options: [(value: T, label: String)]
    let current: T
    let onPick: (T) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(options.enumerated()), id: \.offset) { _, item in
                    Button {
                        onPick(item.value)
                    } label: {
                        HStack {
                            Text(item.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if item.value == current {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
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

/// Confirmation alert dialog matching ConfirmDialog in Screens.kt.
struct ConfirmDialogView: View {
    let message: String
    let confirmTitle: String
    let danger: Bool
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: danger ? "exclamationmark.triangle" : "questionmark.circle")
                .font(.system(size: 34))
                .foregroundStyle(danger ? .red : .blue)
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Cancel", action: onDismiss)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(danger ? .red : .blue)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(24)
    }
}

/// Full-screen confirm sheet helper.
extension View {
    func confirmSheet(
        isPresented: Binding<Bool>,
        message: String,
        confirmTitle: String,
        danger: Bool = false,
        onConfirm: @escaping () -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            ConfirmDialogView(
                message: message,
                confirmTitle: confirmTitle,
                danger: danger,
                onConfirm: {
                    isPresented.wrappedValue = false
                    onConfirm()
                },
                onDismiss: { isPresented.wrappedValue = false }
            )
            .presentationDetents([.medium])
        }
    }
}

/// Self-destruct configuration dialog (ported from EntryExtras.kt BurnDialog).
enum BurnChoice: String, CaseIterable, Identifiable {
    case never = "Never"
    case hour = "In an hour"
    case day = "In a day"
    case week = "In a week"
    case date = "At the end of a day"

    var id: String { rawValue }

    var hours: Int64? {
        switch self {
        case .hour: return 1
        case .day: return 24
        case .week: return 24 * 7
        default: return nil
        }
    }
}

struct BurnDialogView: View {
    let atMs: Int64?
    let onRead: Bool
    let onPick: (Int64?, Bool) -> Void
    let onDismiss: () -> Void

    @State private var choice: BurnChoice
    @State private var selectedDate: Date
    @State private var keepAt: Int64?
    @State private var burnOnRead: Bool

    init(atMs: Int64?, onRead: Bool, onPick: @escaping (Int64?, Bool) -> Void, onDismiss: @escaping () -> Void) {
        self.atMs = atMs
        self.onRead = onRead
        self.onPick = onPick
        self.onDismiss = onDismiss
        _choice = State(initialValue: atMs == nil ? .never : .date)
        _selectedDate = State(initialValue: atMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) } ?? Date().addingTimeInterval(86_400))
        _keepAt = State(initialValue: atMs)
        _burnOnRead = State(initialValue: onRead)
    }

    private func computedAt() -> Int64? {
        switch choice {
        case .never:
            return nil
        case .date:
            if let k = keepAt { return k }
            let cal = Calendar.current
            let startOfDay = cal.startOfDay(for: selectedDate)
            let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay
            return Int64(endOfDay.timeIntervalSince1970 * 1000.0)
        case .hour, .day, .week:
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            return nowMs + (choice.hours ?? 0) * 3_600_000
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("The entry is deleted for good and its blocks are overwritten in the file, whatever the purge mode. A copy of the file made earlier (a backup, the sync file before it syncs) still has it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Self-destruct") {
                    ForEach(BurnChoice.allCases) { c in
                        Button {
                            choice = c
                            if c != .date { keepAt = nil }
                        } label: {
                            HStack {
                                Image(systemName: choice == c ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(choice == c ? .red : .secondary)
                                Text(c.rawValue)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                        .accessibilityIdentifier("burn_choice_\(c.rawValue)")
                    }
                    if choice == .date {
                        DatePicker(
                            "Burns after this day",
                            selection: $selectedDate,
                            in: Date()...,
                            displayedComponents: [.date]
                        )
                        .onChange(of: selectedDate) { _ in
                            keepAt = nil
                        }
                    }
                }
                Section {
                    Toggle(isOn: $burnOnRead) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("When next opened")
                            Text("It can be opened once more: it burns when you close it")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("burn_on_read_toggle")
                }
            }
            .navigationTitle("Self-destruct")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onPick(computedAt(), burnOnRead)
                    }
                    .disabled(choice == .date && computedAt() == nil)
                    .accessibilityIdentifier("burn_save_button")
                }
            }
        }
    }
}

/// Version history dialog (ported from EntryExtras.kt HistoryDialog).
struct HistoryDialogView: View {
    let revisions: [Revision]
    let purgeManual: Bool
    let onRestore: ((Revision) -> Void)?
    let onDismiss: () -> Void

    @State private var openRevision: Revision?

    var body: some View {
        NavigationStack {
            Group {
                if revisions.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text(purgeManual
                             ? "No earlier versions yet. With manual purge, the version an entry had when the vault was last opened stays until you purge; edits within one session replace each other."
                             : "No earlier versions. Replaced versions are erased at once in this vault. Turn on manual purge in the vault settings to keep the versions from earlier sessions until you purge.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Text("Earlier versions of the text. Bringing one back keeps the current text in this list.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(revisions, id: \.revisionId) { rev in
                            Button {
                                openRevision = rev
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(DateFormatUtil.dateTime(rev.updatedMs))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.blue)
                                    let previewText = [rev.title, rev.body].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
                                    Text(previewText.isEmpty ? "Empty. Tap to write." : previewText)
                                        .font(.subheadline)
                                        .foregroundStyle(previewText.isEmpty ? .secondary : .primary)
                                        .lineLimit(3)
                                }
                                .padding(.vertical, 4)
                            }
                            .accessibilityIdentifier("history_row_\(rev.revisionId)")
                        }
                    }
                }
            }
            .navigationTitle("Version history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close", action: onDismiss)
                }
            }
            .sheet(item: $openRevision) { rev in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(DateFormatUtil.dateTime(rev.updatedMs))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !rev.title.isEmpty {
                                Text(rev.title)
                                    .font(.headline)
                            }
                            Text(rev.body.isEmpty ? "Empty. Tap to write." : rev.body)
                                .font(.body)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    .navigationTitle(DateFormatUtil.dateTime(rev.updatedMs))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Back") { openRevision = nil }
                        }
                        if let restore = onRestore {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Bring back") {
                                    restore(rev)
                                    openRevision = nil
                                    onDismiss()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension Revision: Identifiable {
    public var id: String { revisionId }
}

/// Due date picker dialog (ported from Tasks.kt DueDialog).
struct DueDialogView: View {
    let current: Int?
    let onPick: (Int?) -> Void
    let onDismiss: () -> Void

    @State private var selectedDay: Int

    init(current: Int?, onPick: @escaping (Int?) -> Void, onDismiss: @escaping () -> Void) {
        self.current = current
        self.onPick = onPick
        self.onDismiss = onDismiss
        _selectedDay = State(initialValue: current ?? todayEpochDay())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Due date") {
                    DatePicker(
                        "Choose date",
                        selection: Binding(
                            get: { dateFromEpochDay(selectedDay) },
                            set: { selectedDay = epochDayFromDate($0) }
                        ),
                        displayedComponents: [.date]
                    )
                    .datePickerStyle(.graphical)
                }
                if current != nil {
                    Section {
                        Button("Remove due date", role: .destructive) {
                            onPick(nil)
                        }
                        .accessibilityIdentifier("due_remove_button")
                    }
                }
            }
            .navigationTitle("Due date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onPick(selectedDay)
                    }
                    .accessibilityIdentifier("due_save_button")
                }
            }
        }
    }
}

/// Repeat rule builder dialog (ported from Tasks.kt RepeatDialog).
struct RepeatDialogView: View {
    let current: Repeat?
    let due: Int?
    let onPick: (Repeat?, Int?) -> Void
    let onDismiss: () -> Void

    @State private var preset: RepeatPreset
    @State private var unit: RepeatUnit
    @State private var every: Int
    @State private var startDay: Int
    @State private var weekdays: Int
    @State private var calendarYear: Int
    @State private var calendarMonth: UInt32

    init(current: Repeat?, due: Int?, onPick: @escaping (Repeat?, Int?) -> Void, onDismiss: @escaping () -> Void) {
        self.current = current
        self.due = due
        self.onPick = onPick
        self.onDismiss = onDismiss
        let today = todayEpochDay()
        let start = due ?? today
        _preset = State(initialValue: RepeatPreset.of(current))
        _unit = State(initialValue: current?.unit ?? .week)
        _every = State(initialValue: Int(current?.every ?? 1))
        _startDay = State(initialValue: start)
        let existingWd = Int(current?.weekdays ?? 0)
        let wdSource: Int
        if current != nil && existingWd != 0 {
            wdSource = existingWd
        } else {
            wdSource = 1 << Int(CalendarMath.weekday(UInt32(max(0, start))))
        }
        _weekdays = State(initialValue: wdSource)
        let c = CalendarMath.civil(UInt32(max(0, start)))
        _calendarYear = State(initialValue: c.year)
        _calendarMonth = State(initialValue: c.month)
    }

    private func currentRule() -> Repeat? {
        preset.makeRule(unit: unit, every: every, weekdays: weekdays)
    }

    var body: some View {
        let rule = currentRule()
        let first = rule.map { firstOccurrence(rule: $0, start: startDay) } ?? startDay
        let next = rule.map { upcomingOccurrences(rule: $0, due: first, count: 4) } ?? []
        let today = todayEpochDay()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "repeat")
                            .font(.title2)
                            .foregroundStyle(.blue)
                            .padding(10)
                            .background(Color.blue.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Repeat")
                                .font(.title2.bold())
                            Text(rule != nil ? repeatLabelText(rule!.anchored(due: UInt32(max(0, first)))) : "Does not repeat")
                                .font(.subheadline)
                                .foregroundStyle(rule != nil ? .blue : .secondary)
                        }
                    }
                    .padding(.horizontal, 20)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(RepeatPreset.allCases, id: \.self) { p in
                                let selected = preset == p
                                Button {
                                    preset = p
                                } label: {
                                    HStack(spacing: 4) {
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                        }
                                        Text(p.label)
                                    }
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(selected ? Color.blue.opacity(0.18) : Color(.secondarySystemBackground), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("repeat_preset_\(p.rawValue)")
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    if preset == .custom {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Every")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    every = max(1, every - 1)
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.title2)
                                }
                                .disabled(every <= 1)
                                Text("\(every)")
                                    .font(.title2.monospacedDigit())
                                    .frame(minWidth: 40)
                                Button {
                                    every = min(999, every + 1)
                                } label: {
                                    Image(systemName: "plus.circle")
                                        .font(.title2)
                                }
                            }
                            Picker("Unit", selection: $unit) {
                                Text("days").tag(RepeatUnit.day)
                                Text("weeks").tag(RepeatUnit.week)
                                Text("months").tag(RepeatUnit.month)
                                Text("years").tag(RepeatUnit.year)
                            }
                            .pickerStyle(.segmented)

                            if unit == .week {
                                HStack(spacing: 6) {
                                    ForEach(0..<7, id: \.self) { idx in
                                        let bit = 1 << idx
                                        let on = (weekdays & bit) != 0
                                        Button {
                                            let nextVal = weekdays ^ bit
                                            if nextVal != 0 { weekdays = nextVal }
                                        } label: {
                                            Text(["M", "T", "W", "T", "F", "S", "S"][idx])
                                                .font(.subheadline.bold())
                                                .frame(maxWidth: .infinity, minHeight: 36)
                                                .background(on ? Color.blue : Color.clear, in: Circle())
                                                .foregroundStyle(on ? .white : .primary)
                                                .overlay(Circle().stroke(Color.secondary.opacity(0.4), lineWidth: on ? 0 : 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(16)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
                        .padding(.horizontal, 20)
                    }

                    if let r = rule {
                        let firstC = CalendarMath.civil(UInt32(max(0, first)))
                        VStack(spacing: 8) {
                            HStack {
                                Button {
                                    let prev = MonthCalendarHelper.addMonths(year: calendarYear, month: calendarMonth, delta: -1)
                                    calendarYear = prev.year
                                    calendarMonth = prev.month
                                } label: {
                                    Image(systemName: "chevron.left")
                                }
                                Spacer()
                                Text(String(format: "%04d-%02d", calendarYear, calendarMonth))
                                    .font(.headline)
                                    .onTapGesture {
                                        let now = CalendarMath.civil(UInt32(max(0, today)))
                                        calendarYear = now.year
                                        calendarMonth = now.month
                                    }
                                Spacer()
                                Button {
                                    let nextM = MonthCalendarHelper.addMonths(year: calendarYear, month: calendarMonth, delta: 1)
                                    calendarYear = nextM.year
                                    calendarMonth = nextM.month
                                } label: {
                                    Image(systemName: "chevron.right")
                                }
                            }
                            .padding(.horizontal, 8)

                            let cells = MonthCalendarHelper.monthWeeks(year: calendarYear, month: calendarMonth, todayEpochDay: today)
                            let marked: Set<Int> = Set(cells.compactMap { cell -> Int? in
                                guard let d = cell.epochDay else { return nil }
                                return repeatOccurs(rule: r, due: first, d: d) ? d : nil
                            })
                            let cols = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
                            LazyVGrid(columns: cols, spacing: 6) {
                                ForEach(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], id: \.self) { name in
                                    Text(name)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                    if let n = cell.dayOfMonth, let epoch = cell.epochDay {
                                        let isFirst = epoch == first
                                        let isMarked = marked.contains(epoch)
                                        Button {
                                            startDay = epoch
                                        } label: {
                                            Text("\(n)")
                                                .font(.subheadline.weight(isMarked || isFirst ? .semibold : .regular))
                                                .frame(maxWidth: .infinity, minHeight: 34)
                                                .background(
                                                    isFirst ? Color.blue.opacity(0.22) : (isMarked ? Color.blue.opacity(0.35) : Color.clear),
                                                    in: Circle()
                                                )
                                                .foregroundStyle(.primary)
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Color.clear.frame(height: 34)
                                    }
                                }
                            }
                            Text("Tap a day to start from it")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !next.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(Array(next.enumerated()), id: \.offset) { idx, d in
                                            Text(dueLabelText(d, today: today))
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(idx == 0 ? Color.blue.opacity(0.18) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                                        }
                                    }
                                }
                            }
                            let _ = firstC
                        }
                        .padding(.horizontal, 16)
                    } else {
                        Text("Pick how often it comes back. Ticked off, it moves to its next day instead of being done.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("Repeat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onPick(rule, rule != nil ? first : due)
                    }
                    .accessibilityIdentifier("repeat_done_button")
                }
            }
        }
    }
}

/// Rename/delete existing tag dialog (ported from Tags.kt TagEditDialog).
struct TagEditDialogView: View {
    let tag: TagCount
    let onRename: (String) -> Void
    let onDelete: () -> Void
    let onDismiss: () -> Void

    @State private var name: String
    @State private var confirmDelete = false

    init(tag: TagCount, onRename: @escaping (String) -> Void, onDelete: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.tag = tag
        self.onRename = onRename
        self.onDelete = onDelete
        self.onDismiss = onDismiss
        _name = State(initialValue: tag.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                if confirmDelete {
                    Section {
                        Text("Remove #\(tag.name) from \(tag.count) entries? The entries stay.")
                        Button("Delete", role: .destructive) {
                            onDelete()
                        }
                        .accessibilityIdentifier("tag_confirm_delete")
                        Button("Cancel") { confirmDelete = false }
                    }
                } else {
                    Section("#\(tag.name)") {
                        TextField("Tag", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .accessibilityIdentifier("tag_rename_field")
                        Text("Renamed in every entry. A name that already exists merges the two tags.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("#\(tag.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !confirmDelete {
                        Button("Delete", role: .destructive) { confirmDelete = true }
                    } else {
                        Button("Cancel") { confirmDelete = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !confirmDelete {
                        Button("Save") {
                            if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                onRename(name)
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

/// Add new tag or pick existing tag dialog (ported from Tags.kt TagDialog).
struct TagDialogView: View {
    let existing: [TagCount]
    let onAdd: (String) -> Void
    let onDismiss: () -> Void

    @State private var text = ""

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanQuery = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let matches = existing.filter { cleanQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(cleanQuery) }.prefix(12)

        NavigationStack {
            Form {
                Section("Add tag") {
                    TextField("Tag", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityIdentifier("tag_input_field")
                }
                if !matches.isEmpty {
                    Section("Existing tags") {
                        ForEach(Array(matches), id: \.name) { t in
                            Button("#\(t.name) (\(t.count))") {
                                onAdd(t.name)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(text)
                    }
                    .disabled(trimmed.isEmpty)
                    .accessibilityIdentifier("tag_confirm_add")
                }
            }
        }
    }
}

/// Entry/folder link picker dialog (ported from Links.kt LinkPickerDialog).
struct LinkPickerView: View {
    let nodes: [GNode]
    let title: String
    let onPick: (GNode) -> Void
    let onDismiss: () -> Void

    @State private var query = ""

    var body: some View {
        let terms = Md.findTerms(query)
        let shown = nodes.filter { n in
            terms.isEmpty || Md.countMatches(n.title, terms: terms) > 0
        }.prefix(80)

        NavigationStack {
            VStack(spacing: 8) {
                TextField("Find an entry", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)

                List {
                    ForEach(Array(shown)) { node in
                        Button {
                            onPick(node)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: node.isFolder ? "folder" : "link")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(node.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(nodeKindLabel(node.kind))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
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
