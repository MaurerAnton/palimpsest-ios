// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import PalimpsestCore

/// Root app container matching AppRoot in Screens.kt.
struct RootView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        let screen = viewModel.ui.screen
        let quiet = isQuietScreen(screen)
        let message = quiet ? (viewModel.ui.info ?? viewModel.ui.error) : nil

        ZStack {
            switch screen {
            case .unlock:
                UnlockScreen(viewModel: viewModel)
            case .createVault:
                CreateVaultScreen(viewModel: viewModel)
            case .entryList:
                HomeView(viewModel: viewModel)
            case .trash:
                TrashView(viewModel: viewModel)
            case .editor(let draft, let visit, _):
                EntryEditorView(draft: draft, visit: visit, viewModel: viewModel)
                    .id(visit)
            case .graph:
                GraphView(viewModel: viewModel)
            case .settings:
                SettingsView(viewModel: viewModel, withVault: true, onBack: viewModel.closeSettings)
            case .appPrefs:
                SettingsView(viewModel: viewModel, withVault: false, onBack: viewModel.closeAppSettings)
            }
        }
        .background(Color(.systemBackground))
        .preferredColorScheme(viewModel.ui.appSettings.theme.colorScheme)
        .onChange(of: viewModel.ui.appSettings.allowScreenshots) { allow in
            applyScreenshotProtection(allow)
        }
        .overlay(alignment: .bottom) {
            if let msg = message {
                HStack(spacing: 12) {
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer()
                    Button("OK") {
                        viewModel.clearMessages()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.darkGray).opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("toast_message")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: message)
    }

    private func isQuietScreen(_ screen: AppScreen) -> Bool {
        switch screen {
        case .entryList, .editor, .trash, .graph: return true
        default: return false
        }
    }

    private func applyScreenshotProtection(_ allow: Bool) {
        // UIKit window-level screen recording/capture suppression is reflected via privacySensitive;
        // managed window screenshot feedback is handled in PalimpsestWindow when enabled.
    }
}
