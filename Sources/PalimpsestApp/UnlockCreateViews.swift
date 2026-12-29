// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore

/// Unlock screen matching Screens.kt UnlockScreen.
struct UnlockScreen: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var password = ""
    @State private var keyfile: Keyfile?
    @State private var readingKeyfile = false

    private func submit() {
        guard !viewModel.ui.busy, !readingKeyfile, !password.isEmpty else { return }
        let pw = password
        password = ""
        viewModel.unlock(password: pw, keyfile: keyfile?.digest)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView {
                VStack(spacing: 12) {
                    Spacer(minLength: 48)
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 84, height: 84)
                        Image(systemName: "lock.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text("Palimpsest")
                        .font(.system(size: 34, weight: .regular, design: .serif))
                        .accessibilityIdentifier("app_title")
                    Text("Enter the password of a vault")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Spacer().frame(height: 12)

                    PasswordFieldBox(
                        placeholder: "Password",
                        text: $password,
                        identifier: "unlock_password_field",
                        onDone: submit
                    )

                    KeyfileRowView(
                        keyfile: $keyfile,
                        canCreate: false,
                        enabled: !viewModel.ui.busy,
                        onBusy: { readingKeyfile = $0 }
                    )

                    if let error = viewModel.ui.error {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("unlock_error_label")
                    }

                    if viewModel.ui.busy {
                        ProgressView("Opening...")
                            .frame(height: 52)
                            .accessibilityIdentifier("unlock_progress")
                    } else {
                        Button(action: submit) {
                            Text("Open")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(password.isEmpty || readingKeyfile)
                        .accessibilityIdentifier("unlock_open_button")
                    }

                    Button("New vault") {
                        viewModel.showCreate()
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(viewModel.ui.busy)
                    .accessibilityIdentifier("new_vault_button")

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
            }

            Button {
                viewModel.openAppSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(16)
            }
            .disabled(viewModel.ui.busy)
            .accessibilityLabel("App settings")
            .accessibilityIdentifier("unlock_app_settings_button")
        }
        .accessibilityIdentifier("unlock_screen")
    }
}

/// Create a new deniable vault screen matching Screens.kt CreateVaultScreen.
struct CreateVaultScreen: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var keyfile: Keyfile?
    @State private var readingKeyfile = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView {
                VStack(spacing: 12) {
                    Spacer(minLength: 36)
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 84, height: 84)
                        Image(systemName: "lock.badge.plus")
                            .font(.system(size: 34))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text("New vault")
                        .font(.title2.weight(.medium))
                        .accessibilityIdentifier("create_vault_title")
                    Text("Use a phrase of 5\u{2013}6 random words. Nobody, including this app, can recover a forgotten password.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    PasswordFieldBox(
                        placeholder: "Password",
                        text: $password,
                        identifier: "create_password_field"
                    )

                    PasswordStrengthView(password: password)

                    PasswordFieldBox(
                        placeholder: "Repeat password",
                        text: $repeatPassword,
                        identifier: "create_repeat_password_field"
                    )

                    if !password.isEmpty {
                        Text("The estimate assumes an attacker with about 100 GPUs and a copy of the file. It knows English words only, so phrases in other languages look stronger than they are. A weak password is fine for a decoy.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    KeyfileRowView(
                        keyfile: $keyfile,
                        canCreate: true,
                        enabled: !viewModel.ui.busy,
                        onBusy: { readingKeyfile = $0 }
                    )

                    if keyfile != nil {
                        Text("The vault will open only with this password and this file. Any file works; only its first megabyte counts. Keep it unchanged and keep a copy somewhere else: if it is lost or edited, nobody can open the vault, you included.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let error = viewModel.ui.error {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("create_error_label")
                    }

                    if viewModel.ui.busy {
                        ProgressView("Opening...")
                            .frame(height: 52)
                    } else {
                        Button {
                            guard !readingKeyfile else { return }
                            viewModel.createVault(password: password, repeatPassword: repeatPassword, keyfile: keyfile?.digest)
                        } label: {
                            Text("Create")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(password.isEmpty || repeatPassword.isEmpty || readingKeyfile)
                        .accessibilityIdentifier("create_vault_confirm_button")
                    }
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }

            Button {
                viewModel.showUnlock()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3)
                    .padding(16)
            }
            .accessibilityLabel("Back")
            .accessibilityIdentifier("create_back_button")
        }
        .accessibilityIdentifier("create_vault_screen")
    }
}
