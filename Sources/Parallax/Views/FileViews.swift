import UniformTypeIdentifiers
import SwiftUI
import AppKit

// MARK: - List (table) view

struct FileTableView: View {
    @Environment(AppModel.self) private var app
    @Bindable var tab: BrowserTab
    let side: Pane.Side
    var focus: FocusState<Pane.Side?>.Binding
    @State private var columns = TableColumnCustomization<FileItem>()
    @State private var dropTargeted = false
    @AppStorage(Pref.density) private var densityRaw = RowDensity.regular.rawValue
    @AppStorage(Pref.dateStyle) private var dateStyleRaw = DateStyle.relative.rawValue
    @AppStorage(Pref.colSize) private var colSize = true
    @AppStorage(Pref.colKind) private var colKind = true
    @AppStorage(Pref.colModified) private var colModified = true
    @AppStorage(Pref.colCreated) private var colCreated = false
    @AppStorage(Pref.colExt) private var colExt = false
    @AppStorage(Pref.colGit) private var colGit = true

    private var density: RowDensity { RowDensity(rawValue: densityRaw) ?? .regular }
    private var dateStyle: DateStyle { DateStyle(rawValue: dateStyleRaw) ?? .relative }
    private func vis(_ on: Bool) -> Visibility { on ? .visible : .hidden }
    private var columnKey: String { "\(colSize)\(colKind)\(colModified)\(colCreated)\(colExt)\(colGit && tab.git != nil)" }

    var body: some View {
        Table(of: FileItem.self, selection: $tab.selection, sortOrder: Binding(get: { tab.sortOrder }, set: { tab.setSort($0) }), columnCustomization: $columns) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                if app.renaming == item.url {
                    InlineRenameField(item: item, fontSize: density.fontSize).padding(.leading, density.iconSize + 6)
                } else {
                    NameCell(item: item, flat: tab.showsPaths, sizing: tab.sizing.contains(item.url), density: density,
                             ignored: tab.gitMark(item)?.state == .ignored)
                }
            }
            .width(min: 140, ideal: 210)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Size", value: \.sortSize) { item in
                Group {
                    if tab.sizing.contains(item.url) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(item.displaySize)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .monospacedDigit()
                .foregroundStyle(item.isDirectory && item.folderSize == nil ? .tertiary : .secondary)
            }
            .width(min: 54, ideal: 70, max: 110)
            .customizationID("size")
            .defaultVisibility(vis(colSize))

            TableColumn("Kind", value: \.kind) { item in
                Text(item.kind).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 50, ideal: 80)
            .customizationID("kind")
            .defaultVisibility(vis(colKind))

            TableColumn("Date Modified", value: \.modified) { item in
                Text(Fmt.date(item.modified, style: dateStyle)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            .width(min: 80, ideal: 120)
            .customizationID("modified")
            .defaultVisibility(vis(colModified))

            TableColumn("Date Created", value: \.created) { item in
                Text(Fmt.date(item.created, style: dateStyle)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            .width(min: 80, ideal: 120)
            .customizationID("created")
            .defaultVisibility(vis(colCreated))

            TableColumn("Extension", value: \.ext) { item in
                Text(item.ext.uppercased()).foregroundStyle(.secondary).font(.system(size: 11, design: .monospaced))
            }
            .width(min: 40, ideal: 60, max: 90)
            .customizationID("ext")
            .defaultVisibility(vis(colExt))

            TableColumn("Git") { item in
                if let m = tab.gitMark(item) { GitBadge(mark: m) }
            }
            .width(min: 26, ideal: 30, max: 40)
            .customizationID("git")
            .defaultVisibility(vis(colGit && tab.git != nil))
        } rows: {
            ForEach(tab.visible) { item in
                TableRow(item)
                    .itemProvider { DragItems.provider(for: item.url) }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .font(.system(size: density.fontSize))
        // Column defaults only apply to a fresh layout, so rebuild the table when they (or row density) change.
        .id(columnKey + densityRaw)
        .onChange(of: columnKey) { _, _ in
            columns = TableColumnCustomization()
            // The Git column comes and goes with the repository, so set it outright.
            columns[visibility: "git"] = vis(colGit && tab.git != nil)
        }
        .onAppear { columns[visibility: "git"] = vis(colGit && tab.git != nil) }
        .focused(focus, equals: side)
        .onChange(of: app.refocusToken) { _, _ in
            guard app.activeSide == side else { return }
            focus.wrappedValue = nil
            DispatchQueue.main.async { focus.wrappedValue = side }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            FileContextMenu(urls: Array(urls), tab: tab)
        } primaryAction: { urls in
            app.open(urls, in: tab)
        }
        .itemDrop(targeted: $dropTargeted) { urls in
            app.handleDrop(urls, into: tab.url)
        }
        .background(DragSelectTracker(tab: tab, mode: .list(density: density),
                                      activate: { app.activate(side); focus.wrappedValue = side },
                                      enabled: { app.renaming == nil && !app.showPalette }))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .background(Color.accentColor.opacity(0.06))
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct NameCell: View {
    let item: FileItem
    let flat: Bool
    let sizing: Bool
    var density: RowDensity = .regular
    /// Ignored by git: drawn dimmer.
    var ignored = false

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: item))
                .resizable()
                .frame(width: density.iconSize, height: density.iconSize)
            Text(flat ? item.relativePath : item.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if item.isSymlink {
                Image(systemName: "arrow.turn.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if !item.tags.isEmpty {
                HStack(spacing: -3) {
                    ForEach(item.tags.prefix(3), id: \.self) { t in
                        Circle()
                            .fill(FinderTag.color(for: t))
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(Color(nsColor: .textBackgroundColor), lineWidth: 1))
                    }
                }
            }
        }
        .padding(.vertical, density.padding)
        .opacity(item.isHidden || ignored ? 0.5 : 1)
    }
}

// MARK: - Icon (grid) view

struct FileGridView: View {
    @Environment(AppModel.self) private var app
    let tab: BrowserTab
    let side: Pane.Side
    var focus: FocusState<Pane.Side?>.Binding
    @State private var anchor: URL?
    @State private var dropTargeted = false
    @State private var frames = CellFrames()

    var body: some View {
        let size = tab.iconSize
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 34, maximum: size + 60), spacing: 6)], spacing: 8) {
                ForEach(tab.visible) { item in
                    GridCell(item: item, size: size, selected: tab.selection.contains(item.url), editing: app.renaming == item.url)
                        .onTapGesture(count: 2) { app.open([item.url], in: tab) }
                        .simultaneousGesture(TapGesture().onEnded { select(item) })
                        .onDrag { DragItems.provider(for: item.url) }
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("grid")) }) { frames.set(item.url, $0) }
                        .onDisappear { frames.remove(item.url) }
                        .contextMenu {
                            let urls = tab.selection.contains(item.url) ? Array(tab.selection) : [item.url]
                            FileContextMenu(urls: urls, tab: tab)
                        }
                        .itemDrop(enabled: item.isDirectory) { urls in
                            app.handleDrop(urls, into: item.navigationURL)
                        }
                }
            }
            .padding(12)
            .background(DragSelectTracker(tab: tab, mode: .grid(frames),
                                          activate: { app.activate(side); focus.wrappedValue = side },
                                          enabled: { app.renaming == nil && !app.showPalette }))
            .coordinateSpace(.named("grid"))
        }
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .onTapGesture { tab.setSelection([]); app.activate(side) }
        .focusable()
        .focusEffectDisabled()
        .focused(focus, equals: side)
        .onChange(of: app.refocusToken) { _, _ in
            guard app.activeSide == side else { return }
            focus.wrappedValue = nil
            DispatchQueue.main.async { focus.wrappedValue = side }
        }
        .contextMenu { FileContextMenu(urls: [], tab: tab) }
        .itemDrop(targeted: $dropTargeted) { urls in app.handleDrop(urls, into: tab.url) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(2).allowsHitTesting(false)
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            move(press.key)
            return .handled
        }
    }

    private func select(_ item: FileItem) {
        app.activate(side)
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            var s = tab.selection
            if s.contains(item.url) { s.remove(item.url) } else { s.insert(item.url) }
            tab.setSelection(s)
        } else if flags.contains(.shift), let a = anchor,
                  let i = tab.visible.firstIndex(where: { $0.url == a }),
                  let j = tab.visible.firstIndex(where: { $0.url == item.url }) {
            tab.setSelection(Set(tab.visible[min(i, j)...max(i, j)].map(\.url)))
            return
        } else {
            tab.setSelection([item.url])
        }
        anchor = item.url
    }

    private func move(_ key: KeyEquivalent) {
        let items = tab.visible
        guard !items.isEmpty else { return }
        let cols = max(1, Int(((app.mainWindow?.frame.width ?? 900) / (app.isDual ? 2 : 1) - 240) / (tab.iconSize + 40)))
        let current = items.firstIndex { tab.selection.contains($0.url) } ?? -1
        var next = current
        switch key {
        case .leftArrow: next = current - 1
        case .rightArrow: next = current + 1
        case .upArrow: next = current - cols
        case .downArrow: next = current < 0 ? 0 : current + cols
        default: break
        }
        next = min(max(next, 0), items.count - 1)
        tab.setSelection([items[next].url])
        anchor = items[next].url
    }
}

struct GridCell: View {
    let item: FileItem
    let size: CGFloat
    let selected: Bool
    var editing = false
    @State private var hover = false

    var body: some View {
        VStack(spacing: 5) {
            ThumbnailView(item: item, size: size)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(selected ? Color.primary.opacity(0.12) : (hover ? Color.primary.opacity(0.05) : .clear))
                )
            if editing {
                InlineRenameField(item: item, fontSize: 11.5, centered: true)
            } else {
            HStack(spacing: 3) {
                if let t = item.tags.first {
                    Circle().fill(FinderTag.color(for: t)).frame(width: 7, height: 7)
                }
                Text(item.name)
                    .font(.system(size: 11.5))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : .clear))
            .foregroundStyle(selected ? Color.white : Color.primary)
            }
        }
        .frame(width: size + 34)
        .opacity(item.isHidden ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(item.name)
    }
}

// MARK: - Context menu

struct FileContextMenu: View {
    @Environment(AppModel.self) private var app
    let urls: [URL]
    let tab: BrowserTab

    var body: some View {
        if urls.isEmpty {
            Button("New Folder") { app.newFolder() }
            Button("New Empty File") { app.newFile() }
            Button("Paste") { app.paste() }
            Divider()
            Button("Calculate Folder Sizes") { tab.calculateFolderSizes() }
            Button(tab.flatView ? "Exit Flat View" : "Flat View") { tab.setFlatView(!tab.flatView) }
            Button("Select All") { tab.selectAll() }
            Divider()
            if let archive = tab.url.archiveFile {
                Button("Open in Terminal") { app.openTerminal(at: archive.deletingLastPathComponent()) }
                Button("Reveal Archive in Finder") { app.revealInFinder([archive]) }
                Button("Copy Path") { app.copyPath([tab.url]) }
                Button("Refresh") { tab.reload() }
            } else if let server = tab.server {
                if server.kind == .sftp { Button("Open SSH Session") { app.openTerminal() } }
                Button("Copy Address") { app.copyPath([tab.url]) }
                Button("Refresh") { tab.reload() }
                Divider()
                Button("Edit Server…") { app.editServer(server) }
                Button("Disconnect") { Task { await app.disconnect(server) } }
            } else {
                Button("Open in Terminal") { app.openTerminal(at: tab.url) }
                Button("Reveal in Finder") { app.revealInFinder([tab.url]) }
                Button("Copy Path") { app.copyPath([tab.url]) }
                Button("Add to Favorites") { app.addFavorite(tab.url) }
            }
        } else {
            let items = tab.visible.filter { urls.contains($0.url) }
            let single = items.count == 1 ? items.first : nil
            let remote = tab.isRemote
            Button("Open") { app.open(Set(urls), in: tab) }
            if remote, items.contains(where: { !$0.isDirectory }) {
                Button("Edit in \(HelperApp.editors.first { $0.bundleID == Pref.string(Pref.editorApp) }?.name ?? "Text Editor")") { app.edit(urls) }
            }
            if let s = single, !s.isDirectory {
                Menu("Open With") {
                    let apps = (s.isRemote
                        ? NSWorkspace.shared.urlsForApplications(toOpen: UTType(filenameExtension: s.ext) ?? .data)
                        : NSWorkspace.shared.urlsForApplications(toOpen: s.url)).prefix(15)
                    ForEach(Array(apps), id: \.self) { a in
                        Button { app.open(s.url, withApp: a) } label: {
                            Label { Text(a.deletingPathExtension().lastPathComponent) } icon: { Image(nsImage: IconCache.shared.icon(for: a)) }
                        }
                    }
                }
            }
            if let s = single, !remote, !s.isDirectory, ArchiveRegistry.isArchive(s.url) {
                Button("Browse Archive") { tab.navigate(to: ArchiveRegistry.rootURL(s.url)) }
            }
            if let s = single, s.isPackage {
                Button("Show Package Contents") { tab.navigate(to: s.url) }
            }
            if let s = single, s.isDirectory {
                Button("Open in New Tab") { app.activePane.newTab(url: s.navigationURL) }
                if app.isDual {
                    Button("Open in Other Pane") { app.otherTab.navigate(to: s.navigationURL) }
                }
            }
            Divider()
            Button("Quick Look") {
                tab.setSelection(Set(urls))
                if remote { if let s = single { app.quickLookRemote(s) } } else { app.quickLookURL = urls.first }
            }
            Button("Get Info") { tab.setSelection(Set(urls)); app.showInspector = true }
            if !remote, !CommandStore.shared.enabled.isEmpty {
                Menu("Run Command") {
                    ForEach(CommandStore.shared.enabled) { c in
                        Button { tab.setSelection(Set(urls)); app.run(c) } label: { Label(c.name, systemImage: c.symbol) }
                    }
                }
            }
            Divider()
            if app.isDual {
                Button("Copy to Other Pane") { app.copyToOther(urls) }
                Button("Move to Other Pane") { app.moveToOther(urls) }
            }
            Button("Copy") { app.copy(urls) }
            Button("Cut") { app.copy(urls, cut: true) }
            if !remote {
                Button("Duplicate") { app.duplicate(urls) }
                Button("Compress") { app.compress(urls) }
            }
            Divider()
            if let s = single {
                Button("Rename") { app.beginRename(s) }
            }
            Button("Batch Rename…") { tab.setSelection(Set(urls)); app.showBatchRename = true }
            if !remote { Menu("Tags") {
                ForEach(FinderTag.allCases) { t in
                    Button { app.setTag(t, on: urls) } label: {
                        Label(t.rawValue, systemImage: "circle.fill")
                    }
                    .tint(t.color)
                }
            } }
            Divider()
            if let archive = tab.url.archiveFile {
                Button("Copy Path") { app.copyPath(urls) }
                Button("Copy Name") { app.copyPath(urls, nameOnly: true) }
                let folder = archive.deletingLastPathComponent()
                Button("Extract to “\(folder.displayName)”") { app.transfer(urls, to: folder, kind: .copy) }
                Button("Extract to Downloads") {
                    app.transfer(urls, to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"), kind: .copy)
                }
            } else if remote {
                if tab.server?.kind == .s3, items.contains(where: { !$0.isDirectory }) {
                    Button("Copy Link") { app.copyRemoteLink(urls) }
                }
                Button("Copy Address") { app.copyPath(urls) }
                Button("Copy Name") { app.copyPath(urls, nameOnly: true) }
                Button("Download to Downloads") {
                    app.transfer(urls, to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"), kind: .copy)
                }
            } else {
                Button("Copy Path") { app.copyPath(urls) }
                Button("Copy Name") { app.copyPath(urls, nameOnly: true) }
                Button("Reveal in Finder") { app.revealInFinder(urls) }
                Button("Open in Terminal") { app.openTerminal(at: urls[0]) }
            }
            if let s = single, s.isDirectory {
                Button("Add to Favorites") { app.addFavorite(s.navigationURL) }
                Button("Calculate Size") { tab.calculateFolderSizes(only: [s.url]) }
            }
            Divider()
            if remote {
                Button("Delete…") { app.requestDeleteImmediately(urls) }
            } else {
                Button("Move to Trash") { app.requestTrash(urls) }
                Button("Delete Immediately…") { app.requestDeleteImmediately(urls) }
            }
        }
    }
}
