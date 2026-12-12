import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct VolumeInfo: Identifiable, Hashable {
    let url: URL
    let name: String
    let total: Int64
    let free: Int64
    let ejectable: Bool
    var id: URL { url }

    static func all() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsRemovableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return VolumeInfo(
                url: u,
                name: v.volumeName ?? u.lastPathComponent,
                total: Int64(v.volumeTotalCapacity ?? 0),
                free: v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0),
                ejectable: (v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false))
        }
    }
}

/// Lazily-loaded folder tree node for the sidebar.
@Observable @MainActor
final class TreeNode: Identifiable {
    let url: URL
    var children: [TreeNode]?
    var isExpanded = false { didSet { if isExpanded && children == nil { loadChildren() } } }
    var id: URL { url }

    init(url: URL) { self.url = url }

    func loadChildren() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        let urls = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        children = urls.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        .map(TreeNode.init)
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var volumes: [VolumeInfo] = VolumeInfo.all()
    @State private var roots: [TreeNode] = (DebugHooks.hideHome ? [] : [TreeNode(url: FileManager.default.homeDirectoryForCurrentUser)])
        + [TreeNode(url: URL(fileURLWithPath: "/"))]

    var body: some View {
        @Bindable var app = app
        List(selection: Binding<URL?>(
            get: { app.activeTab.url },
            set: { if let u = $0 { app.go(to: u) } })
        ) {
            Section("Favorites") {
                ForEach(app.favorites, id: \.self) { url in
                    SidebarRow(url: url, symbol: symbol(for: url))
                        .tag(url)
                        .contextMenu {
                            Button("Open in New Tab") { app.activePane.newTab(url: url) }
                            if app.isDual { Button("Open in Other Pane") { app.otherTab.navigate(to: url) } }
                            Button("Reveal in Finder") { app.revealInFinder([url]) }
                            Divider()
                            Button("Remove from Favorites") { app.removeFavorite(url) }
                        }
                        .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: url) }
                }
                .onMove { app.favorites.move(fromOffsets: $0, toOffset: $1) }
                .onInsert(of: [.fileURL]) { idx, providers in
                    for p in providers {
                        _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                            guard let u = obj as? URL else { return }
                            DispatchQueue.main.async {
                                var isDir: ObjCBool = false
                                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue, !app.favorites.contains(u) {
                                    app.favorites.insert(u, at: min(idx, app.favorites.count))
                                }
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(ServerStore.shared.servers) { server in
                    ServerSidebarRow(server: server).tag(server.startURL)
                }
                .onMove { ServerStore.shared.move(from: $0, to: $1) }
                Menu {
                    Button("SFTP, WebDAV or S3 Server…") { app.addServer() }
                    Divider()
                    Button("Dropbox…") { app.addServer(.dropbox) }
                    Button("OneDrive…") { app.addServer(.onedrive) }
                } label: {
                    Label("Add Server…", systemImage: "plus.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            } header: {
                Text("Servers")
            }

            Section("Locations") {
                ForEach(volumes) { v in
                    VolumeRow(volume: v) {
                        DispatchQueue.global().async {
                            try? NSWorkspace.shared.unmountAndEjectDevice(at: v.url)
                            DispatchQueue.main.async { volumes = VolumeInfo.all() }
                        }
                    }
                    .tag(v.url)
                    .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: v.url) }
                }
                let icloud = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
                if FileManager.default.fileExists(atPath: icloud.path) {
                    SidebarRow(url: icloud, symbol: "icloud", title: "iCloud Drive").tag(icloud)
                }
                let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                SidebarRow(url: trash, symbol: "trash", title: "Trash").tag(trash)
            }

            if !app.recents.isEmpty {
                Section("Recent") {
                    ForEach(app.recents.prefix(6), id: \.self) { url in
                        SidebarRow(url: url, symbol: "clock").tag(url)
                    }
                }
            }

            Section("Folders") {
                ForEach(roots) { node in
                    TreeRow(node: node)
                }
            }
        }
        .listStyle(.sidebar)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumes = VolumeInfo.all() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumes = VolumeInfo.all() }
    }

    private func symbol(for url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch url.standardizedFileURL.path {
        case home.path: return "house"
        case home.appendingPathComponent("Desktop").path: return "menubar.dock.rectangle"
        case home.appendingPathComponent("Documents").path: return "doc"
        case home.appendingPathComponent("Downloads").path: return "arrow.down.circle"
        case home.appendingPathComponent("Pictures").path: return "photo"
        case home.appendingPathComponent("Music").path: return "music.note"
        case home.appendingPathComponent("Movies").path: return "film"
        case "/Applications": return "app.badge"
        default: return "folder"
        }
    }
}

struct SidebarRow: View {
    let url: URL
    let symbol: String
    var title: String? = nil

    var body: some View {
        Label {
            Text(title ?? url.displayName).lineLimit(1)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
        .help(url.abbreviatedPath)
    }
}

struct VolumeRow: View {
    let volume: VolumeInfo
    let eject: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: volume.url)).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(volume.name).lineLimit(1)
                if volume.total > 0 {
                    CapacityBar(free: volume.free, total: volume.total, width: 110)
                }
            }
            Spacer(minLength: 0)
            if volume.ejectable {
                Button(action: eject) { Image(systemName: "eject.fill").font(.system(size: 10)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Eject")
            }
        }
        .help("\(Fmt.size(volume.free)) available of \(Fmt.size(volume.total))")
    }
}

struct TreeRow: View {
    @Environment(AppModel.self) private var app
    @Bindable var node: TreeNode

    var body: some View {
        DisclosureGroup(isExpanded: $node.isExpanded) {
            if let kids = node.children {
                ForEach(kids) { TreeRow(node: $0) }
            }
        } label: {
            Label {
                Text(node.url.displayName).lineLimit(1)
            } icon: {
                Image(nsImage: IconCache.shared.icon(for: node.url)).resizable().frame(width: 16, height: 16)
            }
            .tag(node.url)
            .dropDestination(for: URL.self) { urls, _ in app.handleDrop(urls, into: node.url) }
        }
    }
}
