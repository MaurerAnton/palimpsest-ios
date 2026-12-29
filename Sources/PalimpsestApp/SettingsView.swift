// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import PalimpsestCore

/// Full settings screen matching Screens.kt SettingsScreen (withVault: true/false).
struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    let withVault: Bool
    let onBack: () -> Void

    enum SettingsDialog: Identifiable {
        case idleLock
        case backgroundLock
        case changePassword
        case wipe
        case reclaim
        case deleteVault
        case restore
        case restorePassword
        case importVault
        case exportVault
        case merge
        case sync
        case mdExport
        case crashReport
        case incognitoOff

        var id: String {
            switch self {
            case .idleLock: return "idle"
            case .backgroundLock: return "bg"
            case .changePassword: return "chpw"
            case .wipe: return "wipe"
            case .reclaim: return "reclaim"
            case .deleteVault: return "delvault"
            case .restore: return "restore"
            case .restorePassword: return "restorepw"
            case .importVault: return "import"
            case .exportVault: return "export"
            case .merge: return "merge"
            case .sync: return "sync"
            case .mdExport: return "md"
            case .crashReport: return "crash"
            case .incognitoOff: return "incognito"
            }
        }
    }

    @State private var dialog: SettingsDialog? = nil
    @State private var pendingBackupBytes: Data = Data()
    @State private var showBackupExporter = false
    @State private var showRestoreImporter = false
    @State private var pendingRestoreBytes: [UInt8]? = nil
    @State private var showVaultImporter = false
    @State private var pendingImportBytes: [UInt8]? = nil
    @State private var showExportExporter = false
    @State private var showMergeImporter = false
    @State private var showSyncImporter = false
    @State private var showSyncExporter = false
    @State private var showMarkdownExporter = false
    @State private var localCrashReport: String? = nil

    private func update(_ values: AppSettings.Values) {
        viewModel.updateAppSettings(values)
    }

    private func idleLabel(_ minutes: Int) -> String {
        minutes == 0 ? "Never" : "\(minutes) min"
    }

    private func backgroundLabel(_ seconds: Int) -> String {
        if seconds == AppSettings.never { return "Never" }
        if seconds == 0 { return "Immediately" }
        if seconds >= 3600 { return "\(seconds / 3600) h" }
        return "\(seconds / 60) min"
    }

    private var todayStamp: String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        return df.string(from: Date())
    }

    var body: some View {
        let values = viewModel.ui.appSettings

        NavigationStack {
            List {
                if viewModel.ui.busy {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }

                Section {
                    Picker("Appearance", selection: Binding(
                        get: { values.theme },
                        set: { newVal in
                            var v = values
                            v.theme = newVal
                            update(v)
                        }
                    )) {
                        Text("Follow system").tag(AppSettings.ThemeMode.system)
                        Text("Light").tag(AppSettings.ThemeMode.light)
                        Text("Dark").tag(AppSettings.ThemeMode.dark)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings_theme_picker")
                } header: {
                    Text("Appearance")
                }

                Section("Auto-lock") {
                    Toggle(isOn: Binding(
                        get: { values.lockOnScreenOff },
                        set: { var v = values; v.lockOnScreenOff = $0; update(v) }
                    )) {
                        Label("Lock when the screen turns off", systemImage: "lock")
                    }
                    Button {
                        dialog = .idleLock
                    } label: {
                        HStack {
                            Text("Lock after inactivity")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(idleLabel(values.idleLockMinutes))
                                .foregroundStyle(.blue)
                        }
                    }
                    .accessibilityIdentifier("settings_idle_lock_row")

                    Button {
                        dialog = .backgroundLock
                    } label: {
                        HStack {
                            Text("Lock after leaving the app")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(backgroundLabel(values.backgroundLockSeconds))
                                .foregroundStyle(.blue)
                        }
                    }
                    .accessibilityIdentifier("settings_background_lock_row")

                    Toggle(isOn: Binding(
                        get: { values.shakeLock },
                        set: { var v = values; v.shakeLock = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Shake to lock")
                            Text("A hard shake of the phone locks the vault at once while the app is open")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Editor") {
                    Toggle(isOn: Binding(
                        get: { values.hideMarkdown },
                        set: { var v = values; v.hideMarkdown = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Markdown symbols")
                            Text("** # > and the like show only on the line you are editing")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_hide_markdown_toggle")

                    Toggle(isOn: Binding(
                        get: { values.swipeSections },
                        set: { var v = values; v.swipeSections = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Swipe between sections")
                            Text("Swipe left or right on the list to switch notes, diary and to-do")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Privacy") {
                    Toggle(isOn: Binding(
                        get: { values.allowScreenshots },
                        set: { var v = values; v.allowScreenshots = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Allow screenshots")
                            Text("Screenshots and screen recording of the app. They end up in the gallery unencrypted.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { values.incognitoKeyboard },
                        set: { newVal in
                            if newVal {
                                var v = values
                                v.incognitoKeyboard = true
                                update(v)
                            } else {
                                dialog = .incognitoOff
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Incognito keyboard")
                            Text("Asks the keyboard not to learn from what you type. Password fields always stay incognito.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Clipboard") {
                    Toggle(isOn: Binding(
                        get: { values.clearClipboard },
                        set: { var v = values; v.clearClipboard = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Clear clipboard after 1 minute")
                            Text("Anything copied elsewhere within that minute is cleared too.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: Binding(
                        get: { values.blockCopy },
                        set: { var v = values; v.blockCopy = $0; update(v) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Block copying from entries")
                            Text("Disables copy and cut inside entries")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Backup and transfer") {
                    Button {
                        pendingBackupBytes = viewModel.backupData()
                        showBackupExporter = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Back up everything")
                                    .foregroundStyle(.primary)
                                Text("One encrypted file with every vault. Nothing in it opens without a password, and it does not show how many vaults it holds.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .accessibilityIdentifier("settings_backup_row")

                    Button {
                        showVaultImporter = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Import a vault")
                                    .foregroundStyle(.primary)
                                Text("From a backup or an exported vault; asks for its password")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "square.and.arrow.down")
                        }
                    }
                    .accessibilityIdentifier("settings_import_row")

                    Button {
                        dialog = .restore
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Restore from a backup")
                                    .foregroundStyle(.primary)
                                Text("Replaces everything in the app")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                    }
                    .accessibilityIdentifier("settings_restore_row")

                    Button {
                        dialog = .merge
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Merge with a copy")
                                    .foregroundStyle(.primary)
                                Text("Takes in what a copy of this container from another phone or an older backup has, for every vault")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "arrow.triangle.merge")
                        }
                    }
                    .accessibilityIdentifier("settings_merge_row")

                    Button {
                        dialog = .sync
                    } label: {
                        HStack {
                            Label("Sync with a cloud file", systemImage: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(viewModel.ui.syncName ?? "Off")
                                .foregroundStyle(.blue)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityIdentifier("settings_sync_row")
                }

                if withVault {
                    Section("This vault") {
                        Button {
                            dialog = .changePassword
                        } label: {
                            Label("Change password", systemImage: "person.badge.key")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("settings_change_password_row")

                        Button {
                            dialog = .exportVault
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Export this vault")
                                        .foregroundStyle(.primary)
                                    Text("A separate file with only this vault, under a password of its own")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "square.and.arrow.up.on.square")
                            }
                        }
                        .accessibilityIdentifier("settings_export_row")

                        Button {
                            dialog = .mdExport
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Export as Markdown")
                                        .foregroundStyle(.primary)
                                    Text("Unencrypted, to read elsewhere or leave the app")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "doc.plaintext")
                            }
                        }
                        .accessibilityIdentifier("settings_md_export_row")

                        Toggle(isOn: Binding(
                            get: { viewModel.ui.purgeManual },
                            set: { viewModel.setPurgeManual($0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Erase old versions manually")
                                Text("Old versions stay encrypted until you erase them; safer against someone comparing two copies of the file")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("settings_purge_manual_toggle")

                        if viewModel.ui.purgeManual {
                            Button {
                                if viewModel.ui.pendingPurgeBlocks > 0 {
                                    viewModel.purgeNow()
                                }
                            } label: {
                                HStack {
                                    Text("Erase now")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(viewModel.ui.pendingPurgeBlocks * 4) KB")
                                        .foregroundStyle(.blue)
                                }
                            }
                            .accessibilityIdentifier("settings_purge_now_row")
                        }

                        Button {
                            dialog = .wipe
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Destroy another vault on open")
                                        .foregroundStyle(.primary)
                                    Text(viewModel.ui.wipeArmed ? "Armed: fires on the next open of this vault." : "One-shot rule against coercion")
                                        .font(.caption)
                                        .foregroundStyle(viewModel.ui.wipeArmed ? .red : .secondary)
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                        }
                        .accessibilityIdentifier("settings_wipe_row")

                        Button {
                            if viewModel.ui.reclaimableBlocks > 0 {
                                dialog = .reclaim
                            }
                        } label: {
                            HStack {
                                Label("Free up space", systemImage: "hammer")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(viewModel.ui.reclaimableBlocks * 4) KB")
                                    .foregroundStyle(.blue)
                            }
                        }
                        .accessibilityIdentifier("settings_reclaim_row")

                        Button(role: .destructive) {
                            dialog = .deleteVault
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Delete vault")
                                    Text("Destroys every entry of this vault. Cannot be undone.")
                                        .font(.caption)
                                }
                            } icon: {
                                Image(systemName: "trash")
                            }
                        }
                        .accessibilityIdentifier("settings_delete_vault_row")
                    }
                }

                Section("Support") {
                    Link(destination: URL(string: "https://github.com/tetogon/Palimpsest")!) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Star on GitHub")
                                Text("Free, and it helps others find Palimpsest")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "star")
                        }
                    }
                    Link(destination: URL(string: "https://github.com/tetogon/Palimpsest/issues")!) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Report a problem or an idea")
                                Text("Issues on GitHub; opens in the browser")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                    }
                    if localCrashReport != nil {
                        Button {
                            dialog = .crashReport
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Crash report")
                                        .foregroundStyle(.primary)
                                    Text("The app crashed last time. Copy the report into an issue")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                        }
                    }
                }

                if let err = viewModel.ui.error {
                    Section {
                        Text(err)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("settings_message_label")
                    }
                } else if let info = viewModel.ui.info {
                    Section {
                        Text(info)
                            .foregroundStyle(.blue)
                            .accessibilityIdentifier("settings_message_label")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        onBack()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("settings_back_button")
                }
            }
            .onAppear {
                localCrashReport = viewModel.crashLog?.read()
            }
            .onChange(of: viewModel.ui.exportReady) { ready in
                if ready {
                    showExportExporter = true
                }
            }
            .fileExporter(
                isPresented: $showBackupExporter,
                document: DataFileDocument(data: pendingBackupBytes),
                contentType: .data,
                defaultFilename: "backup-\(todayStamp).bin"
            ) { _ in }
            .fileExporter(
                isPresented: $showExportExporter,
                document: DataFileDocument(data: pendingExportData()),
                contentType: .data,
                defaultFilename: "vault-\(todayStamp).bin"
            ) { result in
                if case .success(let url) = result {
                    viewModel.finishExport(saveURL: url)
                } else {
                    viewModel.finishExport(saveURL: nil)
                }
            }
            .fileImporter(
                isPresented: $showRestoreImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    pendingRestoreBytes = Array(data)
                    dialog = .restorePassword
                }
            }
            .fileImporter(
                isPresented: $showVaultImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    pendingImportBytes = Array(data)
                    dialog = .importVault
                }
            }
            .fileImporter(
                isPresented: $showMergeImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    viewModel.merge(bytes: Array(data))
                }
            }
            .fileExporter(
                isPresented: $showMarkdownExporter,
                document: DataFileDocument(data: pendingMarkdownData()),
                contentType: .zip,
                defaultFilename: "notes-\(todayStamp).zip"
            ) { _ in
                viewModel.exportMarkdown()
            }
            .sheet(item: $dialog) { d in
                dialogView(d, values: values)
            }
        }
        .accessibilityIdentifier(withVault ? "settings_screen" : "app_prefs_screen")
    }

    private func pendingExportData() -> Data {
        guard let url = viewModel.pendingExportFileURL() else { return Data() }
        return (try? Data(contentsOf: url)) ?? Data()
    }

    private func pendingMarkdownData() -> Data {
        guard let session = viewModel.repo.session, let bytes = try? MarkdownExport.write(session: session) else {
            return Data()
        }
        return Data(bytes)
    }

    @ViewBuilder
    private func dialogView(_ d: SettingsDialog, values: AppSettings.Values) -> some View {
        switch d {
        case .idleLock:
            ChoiceDialog(
                title: "Lock after inactivity",
                options: AppSettings.idleOptions.map { ($0, idleLabel($0)) },
                current: values.idleLockMinutes,
                onPick: { v in
                    var copy = values; copy.idleLockMinutes = v; update(copy)
                    dialog = nil
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .backgroundLock:
            ChoiceDialog(
                title: "Lock after leaving the app",
                options: AppSettings.backgroundOptions.map { ($0, backgroundLabel($0)) },
                current: values.backgroundLockSeconds,
                onPick: { v in
                    var copy = values; copy.backgroundLockSeconds = v; update(copy)
                    dialog = nil
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .incognitoOff:
            ConfirmDialogView(
                message: "The keyboard will be able to learn words from your entries and suggest them in other apps and vaults, which can give away what you write. Password fields stay incognito.",
                confirmTitle: "Turn off",
                danger: true,
                onConfirm: {
                    var copy = values
                    copy.incognitoKeyboard = false
                    update(copy)
                    dialog = nil
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .reclaim:
            ConfirmDialogView(
                message: "Shrink the file now? Someone who kept an earlier copy of it could see that blocks disappeared. Erased revisions can also come back from earlier copies: backups, the sync file, other phones.",
                confirmTitle: "Free up space",
                danger: false,
                onConfirm: {
                    dialog = nil
                    viewModel.reclaimSpace()
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .deleteVault:
            ConfirmDialogView(
                message: "Destroy this vault and all its entries for good? On this phone a sync cannot bring it back, but earlier copies and other phones you sync with still hold it.",
                confirmTitle: "Delete vault",
                danger: true,
                onConfirm: {
                    dialog = nil
                    viewModel.deleteVault()
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .restore:
            ConfirmDialogView(
                message: "Everything in the app will be replaced by the backup. Vaults and entries that are not in the backup will be lost. An open vault is locked.",
                confirmTitle: "Choose the backup",
                danger: true,
                onConfirm: {
                    dialog = nil
                    showRestoreImporter = true
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .merge:
            ConfirmDialogView(
                message: "Choose a copy of this container: another phone's or an older backup. Entries from it are added here, in every vault at once, and no password is needed. Vaults deleted here since that copy was made come back.",
                confirmTitle: "Choose a copy",
                danger: false,
                onConfirm: {
                    dialog = nil
                    showMergeImporter = true
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .mdExport:
            ConfirmDialogView(
                message: "This vault's entries and attachments will be saved as plain Markdown files in a ZIP. Anyone and any app that gets the file can read them. Only this vault goes in; other vaults stay hidden.",
                confirmTitle: "Export unencrypted",
                danger: true,
                onConfirm: {
                    dialog = nil
                    showMarkdownExporter = true
                },
                onDismiss: { dialog = nil }
            )
            .presentationDetents([.medium])

        case .restorePassword:
            ImportPasswordSheet(
                title: "Password of a vault in the backup",
                hint: "Any vault's password will do. It proves the file is your backup before everything here is replaced; nothing changes if it opens nothing.",
                buttonTitle: "Restore",
                onSubmit: { pw, kf in
                    dialog = nil
                    if let bytes = pendingRestoreBytes {
                        viewModel.restore(bytes: bytes, password: pw, keyfile: kf)
                        pendingRestoreBytes = nil
                    }
                },
                onDismiss: {
                    pendingRestoreBytes = nil
                    dialog = nil
                }
            )

        case .importVault:
            ImportPasswordSheet(
                title: "Password of the vault in the file",
                hint: "If this password already opens a vault here, newer entries from the file are added to it. Otherwise a new vault with this password appears.",
                buttonTitle: "Import",
                onSubmit: { pw, kf in
                    dialog = nil
                    if let bytes = pendingImportBytes {
                        viewModel.importVault(bytes: bytes, password: pw, keyfile: kf)
                        pendingImportBytes = nil
                    }
                },
                onDismiss: {
                    pendingImportBytes = nil
                    dialog = nil
                }
            )

        case .changePassword:
            ChangePasswordSheet { old, oldKf, new, rep, newKf in
                dialog = nil
                viewModel.changePassword(old: old, oldKeyfile: oldKf, new: new, repeatPassword: rep, newKeyfile: newKf)
            } onDismiss: {
                dialog = nil
            }

        case .exportVault:
            ExportPasswordSheet { pw, rep in
                dialog = nil
                viewModel.prepareExport(password: pw, repeatPassword: rep)
            } onDismiss: {
                dialog = nil
            }

        case .wipe:
            WipeSheet(
                armed: viewModel.ui.wipeArmed,
                onArm: { pw, kf in
                    dialog = nil
                    viewModel.armWipe(targetPassword: pw, keyfile: kf)
                },
                onDisarm: {
                    dialog = nil
                    viewModel.disarmWipe()
                },
                onDismiss: { dialog = nil }
            )

        case .sync:
            SyncSheet(
                current: viewModel.ui.syncName,
                onCreate: {
                    dialog = nil
                    showSyncExporter = true
                },
                onPick: {
                    dialog = nil
                    showSyncImporter = true
                },
                onSyncNow: {
                    dialog = nil
                    viewModel.syncNow()
                },
                onStop: {
                    dialog = nil
                    viewModel.stopSync()
                },
                onDismiss: { dialog = nil }
            )
            .fileImporter(isPresented: $showSyncImporter, allowedContentTypes: [.item]) { result in
                if case .success(let urls) = result, let url = urls.first {
                    viewModel.startSync(syncName: url.lastPathComponent, fresh: false)
                }
            }
            .fileExporter(
                isPresented: $showSyncExporter,
                document: DataFileDocument(data: Data()),
                contentType: .data,
                defaultFilename: "sync-file.bin"
            ) { result in
                if case .success(let url) = result {
                    viewModel.startSync(syncName: url.lastPathComponent, fresh: true)
                }
            }

        case .crashReport:
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Only the error and the places in the code where it happened: no entries, no passwords, no device name. Kept on this phone until you delete it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ScrollView([.horizontal, .vertical]) {
                        Text(localCrashReport ?? "")
                            .font(.system(size: 12, design: .monospaced))
                            .padding(10)
                    }
                    .frame(maxHeight: 280)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .padding()
                .navigationTitle("Crash report")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Delete", role: .destructive) {
                            viewModel.crashLog?.delete()
                            localCrashReport = nil
                            dialog = nil
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Copy") {
                            viewModel.clipboard.copy(localCrashReport ?? "")
                            dialog = nil
                        }
                    }
                }
            }
        }
    }
}

/// Minimal Data FileDocument for exporting binary zip/backup payloads.
struct DataFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data, .zip] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Import password + optional keyfile sheet.
struct ImportPasswordSheet: View {
    let title: String
    let hint: String
    let buttonTitle: String
    let onSubmit: (String, [UInt8]?) -> Void
    let onDismiss: () -> Void

    @State private var password = ""
    @State private var keyfile: Keyfile? = nil
    @State private var reading = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PasswordFieldBox(placeholder: "Password", text: $password, identifier: "import_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    KeyfileRowView(keyfile: $keyfile, canCreate: false, onBusy: { reading = $0 })
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(buttonTitle) {
                        onSubmit(password, keyfile?.digest)
                    }
                    .disabled(password.isEmpty || reading)
                    .accessibilityIdentifier("import_submit_button")
                }
            }
        }
    }
}

/// Change password + keyfile change sheet.
struct ChangePasswordSheet: View {
    let onSubmit: (String, [UInt8]?, String, String, [UInt8]?) -> Void
    let onDismiss: () -> Void

    @State private var oldPw = ""
    @State private var oldKey: Keyfile? = nil
    @State private var newPw = ""
    @State private var repeatPw = ""
    @State private var newKey: Keyfile? = nil
    @State private var readingOld = false
    @State private var readingNew = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Current") {
                    PasswordFieldBox(placeholder: "Current password", text: $oldPw, identifier: "change_old_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    KeyfileRowView(keyfile: $oldKey, canCreate: false, onBusy: { readingOld = $0 })
                }
                Section("New") {
                    PasswordFieldBox(placeholder: "New password", text: $newPw, identifier: "change_new_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    PasswordStrengthView(password: newPw)
                    PasswordFieldBox(placeholder: "Repeat password", text: $repeatPw, identifier: "change_repeat_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    KeyfileRowView(keyfile: $newKey, canCreate: true, onBusy: { readingNew = $0 })
                    Text("A key file is added, replaced or removed here too: the first one is the file that opens the vault now (none if it has none), the second the file that will.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Copies of the file made earlier still open with the old password.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Change password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change password") {
                        onSubmit(oldPw, oldKey?.digest, newPw, repeatPw, newKey?.digest)
                    }
                    .disabled(oldPw.isEmpty || newPw.isEmpty || readingOld || readingNew)
                    .accessibilityIdentifier("change_password_submit_button")
                }
            }
        }
    }
}

/// Export password sheet.
struct ExportPasswordSheet: View {
    let onSubmit: (String, String) -> Void
    let onDismiss: () -> Void

    @State private var password = ""
    @State private var repeatPw = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PasswordFieldBox(placeholder: "Password", text: $password, identifier: "export_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    PasswordStrengthView(password: password)
                    PasswordFieldBox(placeholder: "Repeat password", text: $repeatPw, identifier: "export_repeat_password_field")
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    Text("The file opens only with this password; this vault's password works too. It holds the current version of every entry, without history and without this vault's settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Export this vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        onSubmit(password, repeatPw)
                    }
                    .disabled(password.isEmpty)
                    .accessibilityIdentifier("export_submit_button")
                }
            }
        }
    }
}

/// One-shot duress wipe rule sheet.
struct WipeSheet: View {
    let armed: Bool
    let onArm: (String, [UInt8]?) -> Void
    let onDisarm: () -> Void
    let onDismiss: () -> Void

    @State private var targetPw = ""
    @State private var keyfile: Keyfile? = nil
    @State private var reading = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Enter the password of another vault. The next time anyone opens this vault, that one is silently destroyed for good and this rule disappears. On this phone a sync cannot bring it back; copies of the file made earlier and other phones you sync with still hold it.")
                        .font(.subheadline)
                    if armed {
                        Text("Armed: fires on the next open of this vault.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }
                if !armed {
                    Section("Target vault") {
                        PasswordFieldBox(placeholder: "Vault password", text: $targetPw, identifier: "wipe_target_password_field")
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        KeyfileRowView(keyfile: $keyfile, canCreate: false, onBusy: { reading = $0 })
                    }
                }
            }
            .navigationTitle("Destroy another vault on open")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if armed {
                        Button("Disarm", role: .destructive, action: onDisarm)
                    } else {
                        Button("Arm", role: .destructive) {
                            onArm(targetPw, keyfile?.digest)
                        }
                        .disabled(targetPw.isEmpty || reading)
                        .accessibilityIdentifier("wipe_arm_button")
                    }
                }
            }
        }
    }
}

/// Cloud file sync configuration sheet.
struct SyncSheet: View {
    let current: String?
    let onCreate: () -> Void
    let onPick: () -> Void
    let onSyncNow: () -> Void
    let onStop: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let cur = current {
                        Text(cur)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    Text("The whole container, every vault, is kept in step with one file in Google Drive, Proton Drive, a Cryptomator vault, a Syncthing folder or anything else the file picker offers. The app itself still has no internet access: the drive's app moves the file. Sync needs no password and runs when the app starts, when a vault is opened, when you leave the app and on demand.")
                        .font(.subheadline)
                    Text("Every upload is one more copy of the file, and drives keep old versions. Someone with those copies and the password of one vault can tell from the growth that another, hidden vault exists. Keep a hidden vault less active than the others. A vault destroyed on one phone stays on the other phones you sync with.")
                        .font(.caption)
                        .foregroundStyle(.red)
                    if current == nil {
                        Button("New file", action: onCreate)
                            .buttonStyle(.borderedProminent)
                        Button("Existing file", action: onPick)
                            .buttonStyle(.bordered)
                    } else {
                        Button("Sync now", action: onSyncNow)
                            .buttonStyle(.borderedProminent)
                        Button("Stop syncing", role: .destructive, action: onStop)
                            .buttonStyle(.bordered)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Sync with a cloud file")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(current == nil ? "Cancel" : "Close", action: onDismiss)
                }
            }
        }
    }
}
