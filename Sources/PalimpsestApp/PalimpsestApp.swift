// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import PalimpsestCore

@main
struct PalimpsestApp: App {
    @StateObject private var viewModel: AppViewModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let fileManager = FileManager.default
        let baseDir: URL
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            baseDir = appSupport.appendingPathComponent("Palimpsest", isDirectory: true)
        } else {
            baseDir = fileManager.temporaryDirectory.appendingPathComponent("Palimpsest", isDirectory: true)
        }
        try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let containerURL = baseDir.appendingPathComponent("container.bin")
        let transfersURL = baseDir.appendingPathComponent("transfers", isDirectory: true)
        let crashLog = CrashLog(directory: baseDir)

        let defaults: UserDefaults
        if ProcessInfo.processInfo.arguments.contains("--uitest-reset") {
            defaults = UserDefaults(suiteName: "palimpsest.uitest") ?? .standard
            defaults.removePersistentDomain(forName: "palimpsest.uitest")
            try? fileManager.removeItem(at: containerURL)
            try? fileManager.removeItem(at: URL(fileURLWithPath: containerURL.path + ".nonces"))
        } else {
            defaults = UserDefaults.standard
        }

        let settings = AppSettings(defaults: defaults)
        let repo = VaultRepository(fileURL: containerURL, transfersURL: transfersURL)
        let clipboard = ClipboardGuard(settings: settings)
        let vm = AppViewModel(
            repo: repo,
            settings: settings,
            clipboard: clipboard,
            crashLog: crashLog
        )
        vm.setWrongPasswordDelayOverride(0.0)
        _viewModel = StateObject(wrappedValue: vm)
    }

    var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
                .onChange(of: scenePhase) { phase in
                    if phase == .background {
                        viewModel.repo.flush()
                    }
                }
        }
    }
}
