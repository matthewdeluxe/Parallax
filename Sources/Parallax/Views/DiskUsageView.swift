import SwiftUI
import AppKit

struct DiskUsageRequest: Identifiable {
    let id = UUID()
    let root: URL
}

extension AppModel {
    func showDiskUsage(_ url: URL? = nil) {
        let target = url ?? (activeTab.selectedItems.count == 1 && activeTab.selectedItems[0].isDirectory && !activeTab.isRemote
                             ? activeTab.selectedItems[0].url : activeTab.url.localFolder)
        guard let target, target.isFileURL else { notOnServers("Disk Usage"); return }
        diskUsageRoot = DiskUsageRequest(root: target)
    }

    /// Shows an item in the active pane, selected.
    func reveal(_ url: URL) {
        activeTab.navigate(to: url.deletingLastPathComponent(), select: url.standardizedFileURL)
    }
}

/// A treemap of what takes up space in a folder.
struct DiskUsageView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: DiskUsageRequest
    @State private var scan = UsageScan()
    @State private var focus: UsageNode?
    @State private var hovered: UsageNode?
    @State private var selected: UsageNode?
    @State private var confirmTrash: UsageNode?
    @State private var version = 0

    private var current: UsageNode? { focus ?? scan.root }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let node = current, scan.finished {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TreemapView(root: node, hovered: $hovered, selected: $selected, version: version) { n in
                            if n.isDirectory && !n.children.isEmpty { withAnimation(.snappy(duration: 0.25)) { focus = n; selected = nil } }
                            else { selected = n }
                        }
                        .padding(10)
                        legend
                    }
                    Divider()
                    sideList(node)
                        .frame(width: 300)
                }
            } else {
                progress
            }
            Divider()
            footer
        }
        .frame(width: 1040, height: 700)
        .onAppear { scan.start(request.root) }
        .onDisappear { scan.cancel() }
        .confirmationDialog("Move “\(confirmTrash?.name ?? "")” to the Trash?", isPresented: Binding(get: { confirmTrash != nil }, set: { if !$0 { confirmTrash = nil } }),
                            presenting: confirmTrash) { n in
            Button("Move to Trash (\(Fmt.size(n.size)))", role: .destructive) { trash(n) }
        } message: { _ in Text("You can put it back from the Trash, or with ⌘Z in Parallax.") }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.grid.3x3.square").font(.title3).foregroundStyle(.tint)
            if let node = current {
                ForEach(Array(node.lineage.enumerated()), id: \.element.id) { i, n in
                    if i > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                    Button(i == 0 ? FileManager.default.displayName(atPath: n.url.path) : n.name) {
                        withAnimation(.snappy(duration: 0.25)) { focus = n.parent == nil ? nil : n; selected = nil }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: n === node ? .semibold : .regular))
                    .foregroundStyle(n === node ? .primary : .secondary)
                }
                Spacer()
                Text("\(Fmt.size(node.size)) · \(node.fileCount.formatted()) files").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Disk Usage — \(FileManager.default.displayName(atPath: request.root.path))").font(.headline)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var progress: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("Measuring \(FileManager.default.displayName(atPath: request.root.path))…").font(.headline)
            Text("\(scan.scanned.formatted()) files · \(Fmt.size(scan.bytes))").monospacedDigit().foregroundStyle(.secondary)
            Text((scan.current as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 600)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(UsageCategory.allCases, id: \.self) { c in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(c.color).frame(width: 10, height: 10)
                    Text(c.title).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func sideList(_ node: UsageNode) -> some View {
        let item = selected ?? hovered
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if let item {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().frame(width: 32, height: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name).font(.headline).lineLimit(2)
                                Text(item.isDirectory ? "\(Fmt.size(item.size)) · \(item.fileCount.formatted()) files" : Fmt.size(item.size))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if let p = item.parent, p.size > 0 {
                            ProgressView(value: Double(item.size), total: Double(p.size)).tint(item.category.color)
                            Text("\(Int((Double(item.size) / Double(p.size) * 100).rounded()))% of \(p.parent == nil ? FileManager.default.displayName(atPath: p.url.path) : p.name)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Show in Pane") { app.reveal(item.url); dismiss() }
                            if item.isDirectory, !item.children.isEmpty, item !== node {
                                Button("Zoom In") { withAnimation(.snappy(duration: 0.25)) { focus = item; selected = nil } }
                            }
                            Button("Trash…", role: .destructive) { confirmTrash = item }
                        }
                        .controlSize(.small)
                    }
                } else {
                    Text("Point at a tile to see what it is. Click a folder to zoom in.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            Divider()
            Text("Largest in \(node.parent == nil ? FileManager.default.displayName(atPath: node.url.path) : node.name)")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            List(node.children.prefix(200), selection: Binding(get: { selected?.url }, set: { u in selected = node.children.first { $0.url == u } })) { c in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(c.category.color).frame(width: 4, height: 22)
                    Image(nsImage: IconCache.shared.icon(for: c.url)).resizable().frame(width: 16, height: 16)
                    Text(c.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.size(c.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                .tag(c.url)
                .contextMenu {
                    Button("Show in Pane") { app.reveal(c.url); dismiss() }
                    Button("Move to Trash…") { confirmTrash = c }
                }
            }
            .listStyle(.plain)
            .id(version)
        }
    }

    private var footer: some View {
        HStack {
            if scan.skipped > 0 {
                Label("\(scan.skipped) folder\(scan.skipped == 1 ? "" : "s") couldn’t be read", systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Give Parallax Full Disk Access in System Settings to measure protected folders.")
            }
            Spacer()
            Button("Rescan") { focus = nil; selected = nil; scan.start(request.root) }.disabled(!scan.finished)
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private func trash(_ n: UsageNode) {
        guard app.trash([n.url]) == [n.url] else { return }
        n.parent?.remove(n)
        if selected === n { selected = nil }
        if hovered === n { hovered = nil }
        version += 1
    }
}

/// Draws the tiles and reports hover and clicks.
struct TreemapView: View {
    let root: UsageNode
    @Binding var hovered: UsageNode?
    @Binding var selected: UsageNode?
    let version: Int
    let open: (UsageNode) -> Void

    var body: some View {
        GeometryReader { geo in
            let tiles = Treemap.tiles(root, in: CGRect(origin: .zero, size: geo.size))
            Canvas { ctx, _ in
                for t in tiles {
                    let r = t.rect.insetBy(dx: t.depth == 0 ? 1 : 0.5, dy: t.depth == 0 ? 1 : 0.5)
                    guard r.width > 0, r.height > 0 else { continue }
                    let path = Path(roundedRect: r, cornerRadius: t.depth == 0 ? 5 : 2.5)
                    let base = t.node.category.color
                    let isHot = t.node === hovered || t.node === selected
                    let shade = t.depth == 0 ? (t.node.isDirectory ? 0.22 : 0.85) : 0.80
                    ctx.fill(path, with: .color(base.opacity(isHot ? 1 : shade)))
                    if t.depth == 0 { ctx.stroke(path, with: .color(.black.opacity(0.25)), lineWidth: 1) }
                    if isHot { ctx.stroke(path, with: .color(.white), lineWidth: 2) }
                    // Labels where they fit.
                    if t.depth == 0, r.width > 70, r.height > 18 {
                        let label = Text("\(t.node.name)  \(Fmt.size(t.node.size))")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(t.node.isDirectory ? .primary : .white)
                        ctx.draw(label, in: CGRect(x: r.minX + 6, y: r.minY + 3, width: r.width - 12, height: 14))
                    } else if t.depth == 1, r.width > 80, r.height > 30 {
                        let label = Text(t.node.name).font(.system(size: 10, weight: .medium)).foregroundColor(.white)
                        ctx.draw(label, in: CGRect(x: r.minX + 4, y: r.minY + 3, width: r.width - 8, height: 13))
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hovered = hit(tiles, p)
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { v in
                if let n = hit(tiles, v.location) {
                    // A click on a folder's header opens it; inside it, the deeper tile wins.
                    open(n)
                }
            })
            .id(version)
        }
    }

    /// The deepest tile under a point.
    private func hit(_ tiles: [Treemap.Tile], _ p: CGPoint) -> UsageNode? {
        tiles.last { $0.rect.contains(p) }?.node
    }
}
