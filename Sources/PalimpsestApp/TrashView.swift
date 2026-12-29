// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore

/// Trash screen matching TrashScreen.kt.
struct TrashView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var confirmState: ConfirmKind? = nil

    private enum ConfirmKind: Identifiable {
        case selected
        case empty
        var id: Int { self == .selected ? 1 : 2 }
    }

    var body: some View {
        let items = viewModel.ui.trashed()
        let selecting = !viewModel.ui.selection.isEmpty

        NavigationStack {
            Group {
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "trash")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("The trash is empty")
                            .font(.title3.weight(.semibold))
                        Text("Entries in the trash are deleted for good after 30 days.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("trash_empty_state")
                } else {
                    List {
                        Section {
                            Text("Entries in the trash are deleted for good after 30 days.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(items) { entry in
                            let picked = viewModel.ui.selection.contains(entry.entryId)
                            Button {
                                viewModel.toggleSelect(id: entry.entryId)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entry.displayTitle)
                                            .font(.headline)
                                            .lineLimit(1)
                                            .foregroundStyle(.primary)
                                        Text("\(sectionLabel(entry.kind)) \u{00B7} \(daysLeftText(entry.trashedMs))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if picked {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .accessibilityIdentifier("trash_row_\(entry.entryId)")
                        }
                    }
                }
            }
            .navigationTitle(selecting ? "\(viewModel.ui.selection.count) selected" : "Trash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if selecting {
                        Button("Cancel") { viewModel.clearSelection() }
                    } else {
                        Button {
                            viewModel.closeTrash()
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .accessibilityIdentifier("trash_back_button")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if selecting {
                        HStack(spacing: 8) {
                            Button {
                                viewModel.selectAll()
                            } label: {
                                Image(systemName: "checklist")
                            }
                            Button {
                                viewModel.restoreSelected()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .accessibilityIdentifier("trash_restore_selected")
                            Button {
                                confirmState = .selected
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                            }
                            .accessibilityIdentifier("trash_delete_selected")
                        }
                    } else if !items.isEmpty {
                        Button("Empty") {
                            confirmState = .empty
                        }
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("trash_empty_button")
                    }
                }
            }
            .sheet(item: $confirmState) { mode in
                let n = mode == .selected ? viewModel.ui.selection.count : items.count
                ConfirmDialogView(
                    message: n == 1 ? "Delete 1 entry for good?" : "Delete \(n) entries for good?",
                    confirmTitle: "Delete forever",
                    danger: true,
                    onConfirm: {
                        confirmState = nil
                        if mode == .selected {
                            viewModel.deleteSelected()
                        } else {
                            viewModel.emptyTrash()
                        }
                    },
                    onDismiss: { confirmState = nil }
                )
                .presentationDetents([.medium])
            }
        }
        .accessibilityIdentifier("trash_screen")
    }

    private func daysLeftText(_ trashedMs: Int64?) -> String {
        let now = Int64(Date().timeIntervalSince1970 * 1000.0)
        let elapsed = trashedMs.map { max(0, now - $0) } ?? 0
        let days = max(0, 30 - Int(elapsed / 86_400_000))
        return days == 1 ? "1 day left" : "\(days) days left"
    }
}
