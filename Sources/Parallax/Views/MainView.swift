import SwiftUI
import QuickLook

struct MainView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Pref.showFunctionBar) private var showFunctionBar = true
    @AppStorage(Pref.accent) private var accent = AccentChoice.system.rawValue

    private var accentColor: Color? {
        let a = AccentChoice(rawValue: accent) ?? .system
        return a == .system ? nil : a.color
    }
    @FocusState private var focus: Pane.Side?

    // Split up so older Swift compilers can type-check it in reasonable time.
    private var shell: some View {
        @Bindable var app = app
        return NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 232, max: 340)
        } detail: {
            detail
            .inspector(isPresented: $app.showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 250, ideal: 300, max: 460)
            }
        }
        .navigationTitle(app.activeTab.title)
        .navigationSubtitle(app.activeTab.url.abbreviatedPath)
        .toolbar { toolbarContent }
        .overlay { if app.showPalette { CommandPaletteOverlay() } }
        .overlay(alignment: .bottomTrailing) { OperationsHUD().padding(.trailing, 16).padding(.bottom, showFunctionBar ? 52 : 16) }
        .overlay(alignment: .top) { ToastView().padding(.top, 10) }
        .sheet(item: $app.renameTarget) { RenameSheet(item: $0) }
        .sheet(isPresented: $app.showBatchRename) { BatchRenameView() }
        .sheet(isPresented: $app.showSaveWorkspace) { SaveWorkspaceSheet() }
        .modifier(ServerSheets())
        .modifier(ToolSheets())
    }

    var body: some View {
        @Bindable var app = app
        shell
        .modifier(MainDialogs())
        .quickLookPreview($app.quickLookURL, in: app.quickLookItems)
        .onChange(of: app.quickLookURL) { _, u in
            if let u, app.activeTab.visible.contains(where: { $0.url == u }), app.activeTab.selection.count <= 1 {
                app.activeTab.setSelection([u])
            }
        }
        .background(WindowAccessor { w in
            app.mainWindow = w
            w.titlebarSeparatorStyle = .automatic
        })
        .onAppear {
            app.installKeyMonitor()
            focus = app.activeSide
        }
        .onChange(of: app.activeSide) { _, s in if focus != s { focus = s } }
        .onChange(of: focus) { _, f in if let f { app.activate(f) } }
        .onChange(of: app.layout) { _, _ in focus = app.activeSide }
        .tint(accentColor)
        .accentColor(accentColor)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            panes
            if app.showTerminal {
                TerminalDrawer()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if showFunctionBar {
                FunctionBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder private var panes: some View {
        switch app.layout {
        case .single:
            PaneView(pane: app.left, focus: $focus)
        case .dual:
            HSplitView {
                PaneView(pane: app.left, focus: $focus).frame(minWidth: 320)
                PaneView(pane: app.right, focus: $focus).frame(minWidth: 320)
            }
        case .vertical:
            VSplitView {
                PaneView(pane: app.left, focus: $focus).frame(minHeight: 200)
                PaneView(pane: app.right, focus: $focus).frame(minHeight: 200)
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        @Bindable var app = app
        ToolbarItemGroup(placement: .navigation) {
            Button { app.activeTab.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!app.activeTab.canGoBack)
                .help("Back (⌘[)")
            Button { app.activeTab.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!app.activeTab.canGoForward)
                .help("Forward (⌘])")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Layout", selection: Binding(get: { app.layout }, set: { l in withAnimation(.snappy) { app.layout = l } })) {
                ForEach(AppModel.Layout.allCases) { l in
                    Label(l.title, systemImage: l.symbol).tag(l)
                }
            }
            .pickerStyle(.segmented)
            .help("Pane layout (⌥⌘1–3)")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: Binding(get: { app.activeTab.viewMode }, set: { app.activeTab.viewMode = $0 })) {
                ForEach(ViewMode.allCases) { m in Label(m.title, systemImage: m.symbol).tag(m) }
            }
            .pickerStyle(.segmented)
            .help("View mode (⌘1 / ⌘2)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { app.toggleHidden() } label: {
                Label("Hidden Files", systemImage: app.showHidden ? "eye" : "eye.slash")
            }
            .help("Show/Hide hidden files (⇧⌘.)")
            Menu {
                Button("Calculate Folder Sizes") { app.calculateSizes() }
                Button(app.activeTab.flatView ? "Exit Flat View" : "Flat View") { app.activeTab.setFlatView(!app.activeTab.flatView) }
                Button("Compare Folders") { app.compareFolders() }.disabled(!app.isDual)
                Divider()
                Button("Swap Panes") { app.swapPanes() }.disabled(!app.isDual)
                Button("Same Folder in Other Pane") { app.sameFolderInOtherPane() }.disabled(!app.isDual)
                Divider()
                Button("Search…") { app.startSearch() }
                Button("Disk Usage…") { app.showDiskUsage() }
                Button("Find Duplicates…") { app.findDuplicates() }
                if !CommandStore.shared.enabled.isEmpty {
                    Divider()
                    ForEach(CommandStore.shared.enabled) { c in
                        Button { app.run(c) } label: { Label(c.name, systemImage: c.symbol) }
                    }
                }
                Divider()
                Button("Batch Rename…") { app.showBatchRename = true }
                Button("Compress Selection") { app.compress() }
                Button(app.showTerminal ? "Hide Terminal Drawer" : "Show Terminal Drawer") { app.toggleTerminal() }
                Button("Open Terminal Here") { app.openTerminal() }
            } label: {
                Label("Actions", systemImage: "bolt.circle")
            }
            .help("Actions")
            if app.isDual {
                Button { app.toggleLinkedPanes() } label: {
                    Label("Link Panes", systemImage: app.linkedPanes ? "link.circle.fill" : "link")
                }
                .foregroundStyle(app.linkedPanes ? Color.accentColor : .primary)
                .help(app.linkedPanes ? "Panes are linked: moving into or out of a folder in one pane does the same in the other" : "Link panes (⇧⌘L)")
            }
            Button { app.showUndoHistory.toggle() } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                .help("Undo history (⌥⌘Z)")
                .popover(isPresented: Binding(get: { app.showUndoHistory }, set: { app.showUndoHistory = $0 }), arrowEdge: .bottom) { UndoHistoryView() }
            TransfersButton()
            Button { app.showPalette = true } label: { Label("Command Palette", systemImage: "command") }
                .help("Command Palette (⌘K)")
            Button { withAnimation { app.showInspector.toggle() } } label: { Label("Inspector", systemImage: "sidebar.right") }
                .help("Inspector (⌘I)")
        }
    }
}

// MARK: - Toast

struct ToastView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let t = app.toast {
            HStack(spacing: 8) {
                Image(systemName: t.symbol).foregroundStyle(.tint)
                Text(t.text).font(.callout.weight(.medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(t.id)
        }
    }
}

// MARK: - Function bar (Opus / Commander style)

struct FunctionBar: View {
    @Environment(AppModel.self) private var app

    private static let slots: [(ShortcutAction, String)] = [
        (.rename, "Rename"), (.quickLook, "View"), (.edit, "Edit"), (.copyToOther, "Copy"),
        (.moveToOther, "Move"), (.newFolder, "New Folder"), (.trash, "Trash"), (.terminal, "Terminal"),
    ]

    var body: some View {
        HStack(spacing: 6) {
            // Full labels when there's room; keycaps and icons only when the window is narrow.
            ViewThatFits(in: .horizontal) {
                keys(titles: true)
                keys(titles: false)
            }
            Spacer(minLength: 4)
            Button { app.perform(.calcSizes) } label: { Image(systemName: "chart.pie") }.help(help(.calcSizes))
            Button { app.perform(.compare) } label: { Image(systemName: "arrow.left.arrow.right") }.help(help(.compare)).disabled(!app.isDual)
            Button { app.perform(.swapPanes) } label: { Image(systemName: "arrow.triangle.swap") }.help(help(.swapPanes)).disabled(!app.isDual)
            Button { app.perform(.sameFolder) } label: { Image(systemName: "equal.square") }.help(help(.sameFolder)).disabled(!app.isDual)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func keys(titles: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(Self.slots, id: \.0) { action, title in
                // Servers have no Trash: F8 deletes there.
                let t = action == .trash && app.activeTab.isRemote ? "Delete" : title
                key(label(for: action), titles ? t : nil, action.symbol) { app.perform(action) }
                    .help(help(action))
            }
        }
        .fixedSize()
    }

    /// Prefer a function key for the keycap; otherwise the first shortcut; otherwise nothing.
    private func label(for a: ShortcutAction) -> String? {
        let combos = app.keymap.combos(a)
        return (combos.first(where: { $0.isFunctionKey }) ?? combos.first)?.display
    }

    private func help(_ a: ShortcutAction) -> String {
        label(for: a).map { "\(a.title) (\($0))" } ?? a.title
    }

    private func key(_ k: String?, _ title: String?, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let k {
                    Text(k)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.18)))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: symbol).font(.system(size: 11))
                if let title { Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(KeycapButtonStyle())
    }
}

struct KeycapButtonStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(configuration.isPressed ? Color.accentColor.opacity(0.25) : (hover ? Color.primary.opacity(0.08) : Color.clear))
            )
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// The main window's confirmation alerts.
private struct MainDialogs: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .alert("Replace existing items?", isPresented: Binding(get: { app.conflict != nil }, set: { if !$0 { app.conflict = nil } }), presenting: app.conflict) { c in
                Button("Keep Both") { c.resolve(.keepBoth) }
                Button("Replace", role: .destructive) { c.resolve(.replace) }
                Button("Skip") { c.resolve(.skip) }
                Button("Cancel", role: .cancel) {}
            } message: { c in
                Text(c.message + " Replaced items go to the Trash.")
            }
            .confirmationDialog(
                "Delete permanently?",
                isPresented: Binding(get: { app.deletePrompt != nil }, set: { if !$0 { app.deletePrompt = nil } }),
                presenting: app.deletePrompt
            ) { p in
                Button("Delete \(p.urls.count) Item\(p.urls.count == 1 ? "" : "s")", role: .destructive) { app.deleteImmediately(p.urls) }
            } message: { p in
                let place = p.urls.contains(where: \.isInArchive) ? "from the archive"
                    : p.urls.contains(where: \.isRemote) ? "from the server" : "immediately"
                Text("\(p.urls.prefix(3).map(\.lastPathComponent).joined(separator: ", "))\(p.urls.count > 3 ? "…" : "") will be deleted \(place). This can’t be undone.")
            }
            .confirmationDialog(
                "Move to Trash?",
                isPresented: Binding(get: { app.trashPrompt != nil }, set: { if !$0 { app.trashPrompt = nil } }),
                presenting: app.trashPrompt
            ) { p in
                Button("Move \(p.urls.count) Item\(p.urls.count == 1 ? "" : "s") to Trash") { app.trash(p.urls) }
            } message: { p in
                Text("\(p.urls.prefix(3).map(\.lastPathComponent).joined(separator: ", "))\(p.urls.count > 3 ? "…" : "") will be moved to the Trash. You can undo this with ⌘Z.")
            }
    }
}
