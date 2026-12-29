// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PalimpsestCore

/// Interactive force-directed link graph (ported from GraphScreen.kt).
/// Entries are circles, folders are rounded squares, links are lines.
/// Tap to open/toggle link between selected pair; pan/zoom canvas.
struct GraphView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var showAll = true
    @State private var enabledKinds: Set<NodeKind> = [.note, .diary, .todo, .folder]
    @State private var fitCounter = 0
    @State private var selectedNodeId: String?

    private var focusId: String? {
        if case .graph(let focus, _) = viewModel.ui.screen { return focus }
        return nil
    }

    var body: some View {
        let linkedIds = Set(viewModel.ui.links.flatMap { [$0.fromId, $0.toId] })
        let nodes = viewModel.ui.graphNodes().filter { node in
            node.id == focusId || (enabledKinds.contains(node.kind) && (showAll || linkedIds.contains(node.id)))
        }
        let folderIds = Set(viewModel.ui.folders.map { $0.folderId })
        let edges = viewModel.ui.links.map { ($0.fromId, $0.toId) }

        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach([NodeKind.note, .diary, .todo, .folder], id: \.self) { kind in
                                Button {
                                    if enabledKinds.contains(kind) {
                                        if enabledKinds.count > 1 {
                                            enabledKinds.remove(kind)
                                        }
                                    } else {
                                        enabledKinds.insert(kind)
                                    }
                                } label: {
                                    HStack {
                                        Text(nodeKindLabel(kind))
                                        if enabledKinds.contains(kind) {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(enabledKinds.count == 4 ? "All sections" : enabledKinds.map { nodeKindLabel($0) }.sorted().joined(separator: ", "))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                        }

                        Button {
                            showAll.toggle()
                        } label: {
                            Text("Entries without links")
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(showAll ? Color.blue.opacity(0.2) : Color(.secondarySystemBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("graph_show_all_toggle")

                        if let sel = selectedNodeId, sel != focusId {
                            Button {
                                if let f = focusId {
                                    viewModel.toggleLink(fromId: f, toId: sel)
                                }
                            } label: {
                                Text(focusId != nil ? "Toggle link" : "Clear highlight")
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color.blue.opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                if nodes.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("Graph of links")
                            .font(.title3.weight(.semibold))
                        Text("No links yet. Type [[ in an entry to link it to another.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("graph_empty_state")
                } else {
                    ForceGraphCanvas(
                        nodes: nodes,
                        links: edges,
                        fitCounter: fitCounter,
                        focusId: focusId,
                        selectedId: $selectedNodeId,
                        onOpen: { id in
                            if folderIds.contains(id) {
                                viewModel.openFolder(id: id)
                            } else {
                                viewModel.openLinked(id: id)
                            }
                        },
                        onTogglePair: { a, b in
                            viewModel.toggleLink(fromId: a, toId: b)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 6)

                    Text("Hold an entry and drag it onto another to link them; onto a linked one to unlink")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            }
            .navigationTitle("Graph of links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        viewModel.closeGraph()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("graph_back_button")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        fitCounter += 1
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel("Show everything")
                    .accessibilityIdentifier("graph_fit_button")
                }
            }
        }
        .accessibilityIdentifier("graph_screen")
    }
}

/// ForceGraph canvas with pan, zoom, tap selection, and long-press drag linking.
struct ForceGraphCanvas: View {
    let nodes: [GNode]
    let links: [(String, String)]
    let fitCounter: Int
    let focusId: String?
    @Binding var selectedId: String?
    let onOpen: (String) -> Void
    let onTogglePair: (String, String) -> Void

    @State private var positions: [String: CGPoint] = [:]
    @State private var zoom: CGFloat = 1.0
    @State private var pan: CGSize = .zero

    private let preferredDistance: CGFloat = 90

    var body: some View {
        GeometryReader { geo in
            let layout = computeLayout(in: geo.size)
            let indexById = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
            let degree = computeDegrees(indexById: indexById)

            ZStack {
                Color(.systemBackground)

                Canvas { context, size in
                    // Draw edges
                    for (a, b) in links {
                        if let pa = layout[a], let pb = layout[b] {
                            let p1 = transform(pa, in: size)
                            let p2 = transform(pb, in: size)
                            var path = Path()
                            path.move(to: p1)
                            path.addLine(to: p2)
                            let highlighted = (selectedId == a || selectedId == b || focusId == a || focusId == b)
                            context.stroke(
                                path,
                                with: .color(highlighted ? Color.blue.opacity(0.85) : Color.secondary.opacity(0.35)),
                                lineWidth: highlighted ? 2.0 : 1.2
                            )
                        }
                    }

                    // Draw nodes
                    for node in nodes {
                        guard let rawPos = layout[node.id] else { continue }
                        let pos = transform(rawPos, in: size)
                        let isSelected = selectedId == node.id || focusId == node.id
                        let radius: CGFloat = max(7, min(16, 8 + CGFloat(degree[node.id] ?? 0) * 1.5))

                        if node.isFolder {
                            let rect = CGRect(x: pos.x - radius, y: pos.y - radius, width: radius * 2, height: radius * 2)
                            let path = Path(roundedRect: rect, cornerRadius: 5)
                            context.fill(path, with: .color(isSelected ? .blue : .orange.opacity(0.8)))
                        } else {
                            let rect = CGRect(x: pos.x - radius, y: pos.y - radius, width: radius * 2, height: radius * 2)
                            let path = Path(ellipseIn: rect)
                            let color: Color
                            switch node.kind {
                            case .note: color = isSelected ? .blue : .blue.opacity(0.75)
                            case .diary: color = isSelected ? .blue : .green.opacity(0.8)
                            case .todo: color = isSelected ? .blue : .purple.opacity(0.8)
                            case .folder: color = .orange
                            }
                            context.fill(path, with: .color(color))
                        }

                        // Label below node
                        let label = Text(node.title)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                        context.draw(label, at: CGPoint(x: pos.x, y: pos.y + radius + 8))
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if hypot(value.translation.width, value.translation.height) > 10 {
                                pan = value.translation
                            }
                        }
                        .onEnded { value in
                            let moved = hypot(value.translation.width, value.translation.height) > 10
                            if moved {
                                pan = value.translation
                                return
                            }
                            let inv = inverseTransform(value.startLocation, in: geo.size)
                            if let hit = hitTest(point: inv, layout: layout) {
                                if let sel = selectedId, sel != hit.id {
                                    if let f = focusId, sel != f {
                                        onTogglePair(f, hit.id)
                                    } else {
                                        onOpen(hit.id)
                                    }
                                } else {
                                    selectedId = hit.id
                                    onOpen(hit.id)
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { v in
                            zoom = min(max(v, 0.4), 3.0)
                        }
                )
            }
            .clipped()
        }
        .accessibilityIdentifier("force_graph_canvas")
    }

    private func transform(_ p: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: size.width / 2 + (p.x + pan.width) * zoom,
            y: size.height / 2 + (p.y + pan.height) * zoom
        )
    }

    private func inverseTransform(_ p: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: (p.x - size.width / 2) / zoom - pan.width,
            y: (p.y - size.height / 2) / zoom - pan.height
        )
    }

    private func hitTest(point: CGPoint, layout: [String: CGPoint]) -> GNode? {
        var best: (GNode, CGFloat)? = nil
        for n in nodes {
            guard let p = layout[n.id] else { continue }
            let dist = hypot(point.x - p.x, point.y - p.y)
            if dist < 28 {
                if best == nil || dist < best!.1 {
                    best = (n, dist)
                }
            }
        }
        return best?.0
    }

    private func computeDegrees(indexById: [String: Int]) -> [String: Int] {
        var deg: [String: Int] = [:]
        for (a, b) in links {
            deg[a, default: 0] += 1
            deg[b, default: 0] += 1
        }
        return deg
    }

    /// Deterministic force-directed layout (Fruchterman-Reingold iterations).
    private func computeLayout(in size: CGSize) -> [String: CGPoint] {
        let n = nodes.count
        if n == 0 { return [:] }
        let ids = nodes.map { $0.id }
        let idx = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let edgeIdx = links.compactMap { (a, b) -> (Int, Int)? in
            guard let i = idx[a], let j = idx[b] else { return nil }
            return (i, j)
        }

        var pos: [CGPoint] = (0..<n).map { i in
            let angle = CGFloat(i) * (2.0 * .pi / CGFloat(max(1, n)))
            let r = CGFloat(24 + (i % 6) * 28)
            return CGPoint(x: cos(angle) * r, y: sin(angle) * r)
        }

        let iterations = min(60, max(20, n * 2))
        let area = max(240.0, CGFloat(n) * preferredDistance * 2.0)
        let k = sqrt(area / CGFloat(n))

        for iter in 0..<iterations {
            var disp = [CGPoint](repeating: .zero, count: n)
            // Repulsion
            for i in 0..<n {
                for j in (i + 1)..<n {
                    var dx = pos[i].x - pos[j].x
                    var dy = pos[i].y - pos[j].y
                    if abs(dx) < 0.01 && abs(dy) < 0.01 {
                        dx = 0.1 * CGFloat((i + 1) % 3 - 1)
                        dy = 0.1
                    }
                    let dist = max(0.1, hypot(dx, dy))
                    let force = (k * k) / dist
                    let fx = (dx / dist) * force
                    let fy = (dy / dist) * force
                    disp[i].x += fx
                    disp[i].y += fy
                    disp[j].x -= fx
                    disp[j].y -= fy
                }
            }
            // Attraction
            for (i, j) in edgeIdx {
                let dx = pos[i].x - pos[j].x
                let dy = pos[i].y - pos[j].y
                let dist = max(0.1, hypot(dx, dy))
                let force = (dist * dist) / k
                let fx = (dx / dist) * force * 0.6
                let fy = (dy / dist) * force * 0.6
                disp[i].x -= fx
                disp[i].y -= fy
                disp[j].x += fx
                disp[j].y += fy
            }
            let temp = max(2.0, (k * 0.5) * (1.0 - CGFloat(iter) / CGFloat(iterations)))
            for i in 0..<n {
                let d = max(0.01, hypot(disp[i].x, disp[i].y))
                let step = min(d, temp)
                pos[i].x += (disp[i].x / d) * step
                pos[i].y += (disp[i].y / d) * step
            }
        }

        // Center around centroid
        let cx = pos.reduce(0) { $0 + $1.x } / CGFloat(n)
        let cy = pos.reduce(0) { $0 + $1.y } / CGFloat(n)
        var out: [String: CGPoint] = [:]
        for i in 0..<n {
            out[ids[i]] = CGPoint(x: pos[i].x - cx, y: pos[i].y - cy)
        }
        return out
    }
}
