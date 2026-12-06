import SwiftUI
import UniformTypeIdentifiers

struct PaneView: View {
    @Environment(AppModel.self) private var app
    let pane: Pane
    var focus: FocusState<Pane.Side?>.Binding
    @AppStorage(Pref.hideSingleTabBar) private var hideSingleTabBar = false
    @AppStorage(Pref.dimInactivePane) private var dimInactive = true
    @AppStorage(Pref.showStatusBar) private var showStatusBar = true

    private var isActive: Bool { app.activeSide == pane.side }
    private var dimmed: Bool { dimInactive && app.isDual && !isActive }

    var body: some View {
        let tab = pane.tab
        VStack(spacing: 0) {
            if !(hideSingleTabBar && pane.tabs.count == 1) {
                TabStrip(pane: pane, isActive: isActive)
            }
            NavBar(tab: tab, isActive: isActive)
            Divider()
            if let spec = tab.url.searchSpec {
                SearchBar(tab: tab, spec: spec)
                Divider()
            }
            ZStack {
                switch tab.viewMode {
                case .list: FileTableView(tab: tab, side: pane.side, focus: focus)
                case .icons: FileGridView(tab: tab, side: pane.side, focus: focus)
                }
                if let err = tab.error {
                    ContentUnavailableView {
                        Label("Can’t open folder", systemImage: "lock.trianglebadge.exclamationmark")
                    } description: {
                        Text(err)
                    } actions: {
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                    }
                } else if tab.isSearch && !tab.searching && !tab.isLoading && tab.visible.isEmpty {
                    ContentUnavailableView(tab.filter.isEmpty ? "No Results" : "No Matches", systemImage: "magnifyingglass",
                        description: Text(tab.filter.isEmpty ? "Nothing found for \(tab.url.searchSpec?.title ?? "")." : "No results match “\(tab.filter)”."))
                    .allowsHitTesting(false)
                } else if !tab.isSearch && !tab.isLoading && tab.visible.isEmpty {
                    ContentUnavailableView(
                        tab.filter.isEmpty ? "Empty Folder" : "No Matches",
                        systemImage: tab.filter.isEmpty ? "folder" : "line.3.horizontal.decrease.circle",
                        description: Text(tab.filter.isEmpty ? "Drop files here to copy them in." : "Nothing matches “\(tab.filter)”."))
                    .allowsHitTesting(false)
                }
                if tab.isLoading && tab.items.isEmpty {
                    ProgressView().controlSize(.small)
                }
            }
            .id(tab.id)
            if showStatusBar {
                Divider()
                StatusBar(tab: tab)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isActive && app.isDual ? Color.accentColor : .clear)
                .frame(height: 2)
                .animation(.easeOut(duration: 0.2), value: isActive)
        }
        .saturation(dimmed ? 0.55 : 1)
        .brightness(dimmed ? -0.03 : 0)
        .animation(.easeOut(duration: 0.15), value: dimmed)
        .simultaneousGesture(TapGesture().onEnded { app.activate(pane.side) })
    }
}

// MARK: - Tabs

struct TabStrip: View {
    @Environment(AppModel.self) private var app
    let pane: Pane
    let isActive: Bool

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(pane.tabs) { t in
                        TabChip(tab: t, pane: pane, selected: t.id == pane.activeTabID)
                    }
                }
                .padding(.vertical, 3)
            }
            Button { pane.newTab(url: pane.tab.url); app.activate(pane.side); app.saveSession() } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("New tab (⌘T)")
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(.bar)
    }
}

struct TabChip: View {
    @Environment(AppModel.self) private var app
    let tab: BrowserTab
    let pane: Pane
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: IconCache.shared.icon(for: tab.url))
                .resizable().frame(width: 14, height: 14)
            Text(tab.title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .lineLimit(1)
            if pane.tabs.count > 1 && (hover || selected) {
                Button { pane.closeTab(tab.id); app.saveSession() } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(hover ? Color.primary.opacity(0.1) : .clear))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, pane.tabs.count > 1 ? 5 : 9)
        .frame(height: 24)
        .frame(maxWidth: 190)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(selected ? Color(nsColor: .controlBackgroundColor) : (hover ? Color.primary.opacity(0.06) : .clear))
                .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1.5, y: 0.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.15)) { pane.activeTabID = tab.id }; app.activate(pane.side) }
        .onHover { hover = $0 }
        .help(tab.url.abbreviatedPath)
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: tab.url) }
        .contextMenu {
            Button("Duplicate Tab") { pane.newTab(url: tab.url) }
            Button("Open in Other Pane") { app.pane(pane.side == .left ? .right : .left).newTab(url: tab.url) }.disabled(!app.isDual)
            Divider()
            Button("Close Tab") { pane.closeTab(tab.id) }.disabled(pane.tabs.count < 2)
            Button("Close Other Tabs") { pane.closeOthers(tab.id) }.disabled(pane.tabs.count < 2)
        }
    }
}

// MARK: - Navigation bar (back/forward/up, breadcrumbs, filter)

struct NavBar: View {
    @Environment(AppModel.self) private var app
    let tab: BrowserTab
    let isActive: Bool
    @FocusState private var filterFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Group {
                Button { tab.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!tab.canGoBack).help("Back")
                Button { tab.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!tab.canGoForward).help("Forward")
                Button { tab.goUp() } label: { Image(systemName: "arrow.up") }.disabled(!tab.canGoUp).help("Enclosing folder (⌫)")
            }
            .font(.system(size: 12, weight: .medium))
            .frame(width: 22, height: 22)

            PathBar(tab: tab, isActive: isActive)

            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 11))
                    .foregroundStyle(tab.filter.isEmpty ? Color.secondary : Color.accentColor)
                TextField("Filter  (*.jpg)", text: Binding(get: { tab.filter }, set: { tab.setFilter($0) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($filterFocused)
                    .onExitCommand { tab.setFilter(""); filterFocused = false }
                if !tab.filter.isEmpty {
                    Button { tab.setFilter("") } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 150, height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(filterFocused ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .onChange(of: app.focusFilterToken) { _, _ in if isActive { filterFocused = true } }
    }
}

struct PathBar: View {
    @Environment(AppModel.self) private var app
    let tab: BrowserTab
    let isActive: Bool
    @State private var editing = false
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if editing {
                TextField("Path", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .focused($fieldFocused)
                    .onSubmit {
                        editing = false
                        app.activate(app.left.tabs.contains { $0 === tab } ? .left : .right)
                        app.goPath(text)
                    }
                    .onExitCommand { editing = false }
                    .onChange(of: fieldFocused) { _, f in if !f { editing = false } }
                    .padding(.horizontal, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        let comps = tab.url.pathComponentsURLs
                        ForEach(Array(comps.enumerated()), id: \.offset) { idx, c in
                            Crumb(url: c, isLast: idx == comps.count - 1, tab: tab)
                            if idx < comps.count - 1 {
                                Image(systemName: "chevron.compact.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if tab.flatView {
                            Text("FLAT")
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.25)))
                                .foregroundStyle(.orange)
                                .padding(.leading, 6)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .defaultScrollAnchor(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(editing ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { beginEditing() }
        .contextMenu {
            Button("Edit Path…") { beginEditing() }
            Button("Copy Path") { app.copyPath([tab.url]) }
            Button("Open in Terminal") { app.openTerminal(at: tab.url) }
            Button("Reveal in Finder") { app.revealInFinder([tab.url]) }
            Button("Add to Favorites") { app.addFavorite(tab.url) }
        }
        .onChange(of: app.editPathToken) { _, _ in if isActive { beginEditing() } }
    }

    private func beginEditing() {
        text = tab.url.path == "/" ? "/" : tab.url.path + "/"
        editing = true
        DispatchQueue.main.async { fieldFocused = true }
    }
}

struct Crumb: View {
    @Environment(AppModel.self) private var app
    let url: URL
    let isLast: Bool
    let tab: BrowserTab
    @State private var hover = false
    @State private var dropTarget = false

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: IconCache.shared.icon(for: url)).resizable().frame(width: 14, height: 14)
            Text(url.displayName)
                .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(dropTarget ? Color.accentColor.opacity(0.3) : (hover ? Color.primary.opacity(0.08) : .clear)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { tab.navigate(to: url, select: nil) }
        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: url) } isTargeted: { dropTarget = $0 }
        .help(url.path)
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @Environment(AppModel.self) private var app
    @Bindable var tab: BrowserTab

    var body: some View {
        HStack(spacing: 6) {
            let sel = tab.selectedItems
            Text("\(tab.visible.count) item\(tab.visible.count == 1 ? "" : "s")")
            if tab.visible.count != tab.items.count {
                Text("(\(tab.items.count - tab.visible.count) hidden/filtered)").foregroundStyle(.tertiary)
            }
            if !sel.isEmpty {
                Text("·")
                let bytes = sel.reduce(Int64(0)) { $0 + ($1.isDirectory ? ($1.folderSize ?? 0) : $1.size) }
                Text("\(sel.count) selected, \(Fmt.size(bytes))").foregroundStyle(Color.accentColor)
            }
            if !tab.sizing.isEmpty {
                ProgressView().controlSize(.mini)
                Text("sizing \(tab.sizing.count)…")
            }
            Spacer()
            if let g = tab.git {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9.5, weight: .semibold))
                    Text(g.branch).lineLimit(1)
                    if g.ahead > 0 { Text("↑\(g.ahead)") }
                    if g.behind > 0 { Text("↓\(g.behind)") }
                    let n = g.changedCount
                    if n > 0 { Text("· \(n) changed").foregroundStyle(.orange) }
                }
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .help("Git repository at \(g.root.abbreviatedPath)")
            }
            if tab.viewMode == .icons {
                Image(systemName: "photo").font(.system(size: 9))
                Slider(value: $tab.iconSize, in: 40...180).frame(width: 90).controlSize(.mini)
                Image(systemName: "photo").font(.system(size: 13))
            }
            if let free = tab.volumeFree {
                CapacityBar(free: free, total: tab.volumeTotal ?? 0)
                Text("\(Fmt.size(free)) free")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.bar)
    }
}

struct CapacityBar: View {
    let free: Int64
    let total: Int64
    var width: CGFloat = 46

    var body: some View {
        let used = total > 0 ? Double(total - free) / Double(total) : 0
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.12))
            Capsule()
                .fill(used > 0.9 ? Color.red : (used > 0.75 ? Color.orange : Color.accentColor))
                .frame(width: max(2, width * used))
        }
        .frame(width: width, height: 5)
    }
}
