// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore

/// Links panel for an entry or folder, showing outgoing/incoming links as lists or a local neighbourhood graph
/// (ported from Links.kt LinksPanel).
struct LinksPanelView: View {
    let me: GNode
    let outgoing: [String]
    let incoming: [String]
    let nodes: [GNode]
    let savedLinks: [NoteLink]
    let onAddOut: (GNode) -> Void
    let onRemoveOut: (String) -> Void
    let onAddIn: (GNode) -> Void
    let onRemoveIn: (String) -> Void
    let onToggleOther: (String, String) -> Void
    let onOpen: (GNode) -> Void
    let onOpenGraph: (() -> Void)?
    let onDismiss: () -> Void

    @State private var showGraph = false
    @State private var tab = 0
    @State private var pickingWay: Int? = nil

    private var byId: [String: GNode] {
        Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    }

    var body: some View {
        let outNodes = outgoing.compactMap { byId[$0] }
        let inNodes = incoming.compactMap { byId[$0] }

        NavigationStack {
            VStack(spacing: 8) {
                HStack {
                    Picker("Mode", selection: $showGraph) {
                        Text("List").tag(false)
                        Text("Graph").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                    Spacer()
                    if let openGraph = onOpenGraph {
                        Button("Open in graph", action: openGraph)
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("links_open_graph_button")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if showGraph {
                    let near = deduplicateNodes([me] + outNodes + inNodes)
                    let nearIds = Set(near.map { $0.id })
                    var edges: [(String, String)] = []
                    edges.append(contentsOf: outNodes.map { (me.id, $0.id) })
                    edges.append(contentsOf: inNodes.map { ($0.id, me.id) })
                    edges.append(contentsOf: savedLinks.filter { a, b in
                        a.fromId != me.id && b.toId != me.id && nearIds.contains(a.fromId) && nearIds.contains(b.toId)
                    }.map { ($0.fromId, $0.toId) })

                    ForceGraphCanvas(
                        nodes: near,
                        links: edges,
                        fitCounter: 0,
                        focusId: me.id,
                        selectedId: .constant(nil),
                        onOpen: { id in
                            if let n = byId[id] { onOpen(n) }
                        },
                        onTogglePair: { a, b in
                            if a == me.id {
                                if outgoing.contains(b) || incoming.contains(b) {
                                    if outgoing.contains(b) { onRemoveOut(b) }
                                    if incoming.contains(b) { onRemoveIn(b) }
                                } else if let nb = byId[b] {
                                    onAddOut(nb)
                                }
                            } else if b == me.id {
                                if outgoing.contains(a) || incoming.contains(a) {
                                    if outgoing.contains(a) { onRemoveOut(a) }
                                    if incoming.contains(a) { onRemoveIn(a) }
                                } else if let na = byId[a] {
                                    onAddIn(na)
                                }
                            } else {
                                onToggleOther(a, b)
                            }
                        }
                    )

                    HStack(spacing: 10) {
                        Button {
                            pickingWay = 0
                        } label: {
                            Text("Link to\u{2026}")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            pickingWay = 1
                        } label: {
                            Text("Link here from\u{2026}")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(16)
                } else {
                    Picker("Direction", selection: $tab) {
                        Text("Links to (\(outNodes.count))").tag(0)
                        Text("Linked from (\(inNodes.count))").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    let currentList = tab == 0 ? outNodes : inNodes
                    if currentList.isEmpty {
                        VStack {
                            Text(tab == 0 ? "This entry links nowhere yet." : "Nothing links here yet.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("links_empty_label")
                    } else {
                        List {
                            ForEach(currentList) { node in
                                HStack(spacing: 12) {
                                    Button {
                                        onOpen(node)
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
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        if tab == 0 {
                                            onRemoveOut(node.id)
                                        } else {
                                            onRemoveIn(node.id)
                                        }
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove link")
                                }
                            }
                        }
                        .listStyle(.plain)
                    }

                    Button {
                        pickingWay = tab
                    } label: {
                        Label(tab == 0 ? "Link to\u{2026}" : "Link here from\u{2026}", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(16)
                    .accessibilityIdentifier("links_add_button")
                }
            }
            .navigationTitle(me.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onDismiss)
                }
            }
            .sheet(item: Binding(
                get: { pickingWay.map { PickerWrapper(way: $0) } },
                set: { pickingWay = $0?.way }
            )) { wrapped in
                let way = wrapped.way
                let taken = Set(way == 0 ? outgoing : incoming)
                let eligible = nodes.filter { $0.id != me.id && !taken.contains($0.id) }
                LinkPickerView(
                    nodes: eligible,
                    title: way == 0 ? "Link to" : "Link here from",
                    onPick: { node in
                        pickingWay = nil
                        if way == 0 { onAddOut(node) } else { onAddIn(node) }
                    },
                    onDismiss: { pickingWay = nil }
                )
            }
        }
        .accessibilityIdentifier("links_panel")
    }

    private func deduplicateNodes(_ list: [GNode]) -> [GNode] {
        var seen: Set<String> = []
        var out: [GNode] = []
        for n in list where seen.insert(n.id).inserted {
            out.append(n)
        }
        return out
    }
}

private struct PickerWrapper: Identifiable {
    let way: Int
    var id: Int { way }
}
