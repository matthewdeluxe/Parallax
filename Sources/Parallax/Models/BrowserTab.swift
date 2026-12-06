import Foundation
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case list, icons
    var id: String { rawValue }
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
    var title: String { self == .list ? "List" : "Icons" }
}

/// Watches a directory for changes using a kqueue-backed dispatch source.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib, .link], queue: .main)
        src.setEventHandler(handler: onChange)
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    deinit { source?.cancel() }
}

/// One browsing location (a tab inside a pane), with its own history, filter, sort and view mode.
@Observable @MainActor
final class BrowserTab: Identifiable {
    let id = UUID()
    private(set) var url: URL
    private(set) var items: [FileItem] = []
    private(set) var visible: [FileItem] = []
    var selection: Set<URL> = []
    private(set) var sortOrder: [KeyPathComparator<FileItem>] = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
    private(set) var filter: String = ""
    private(set) var showHidden: Bool
    private(set) var flatView = false
    var foldersFirst = true
    var viewMode: ViewMode = .list { didSet { if oldValue != viewMode { autoIconsReset() } } }
    var iconSize: Double = 64
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var sizing: Set<URL> = []
    private(set) var volumeFree: Int64?
    private(set) var volumeTotal: Int64?
    /// A search is still gathering results.
    private(set) var searching = false
    var isSearch: Bool { url.isSearch }
    /// Show each item's path from the browsed folder instead of just its name.
    var showsPaths: Bool { flatView || url.isSearch }
    @ObservationIgnored private var searchRun: SearchRun?
    /// `git status` when this folder is inside a repository.
    private(set) var git: GitSnapshot?
    @ObservationIgnored private var gitWatcher: DirectoryWatcher?
    @ObservationIgnored private var gitWatched: URL?
    @ObservationIgnored private var gitToken = UUID()
    @ObservationIgnored private var gitTask: Task<Void, Never>?

    private var back: [URL] = []
    private var fwd: [URL] = []

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored var onNavigate: ((URL) -> Void)?
    /// Where the tab was before its latest move (for linked browsing).
    @ObservationIgnored private(set) var previousURL: URL?

    @ObservationIgnored private var autoIcons = false

    init(url: URL, showHidden: Bool) {
        self.url = url.canonical
        self.showHidden = showHidden
        self.foldersFirst = Pref.bool(Pref.foldersFirst)
        self.viewMode = Pref.value(Pref.defaultViewMode, ViewMode.list)
        applyMediaViewMode()
        load(selecting: nil, preserve: false)
    }

    /// Pictures and Movies (and folders inside them) open as icons when that preference is on.
    private func applyMediaViewMode() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let media = ["Pictures", "Movies"].map { home.appendingPathComponent($0).path }
        let inMedia = media.contains { url.path == $0 || url.path.hasPrefix($0 + "/") }
        applyingAuto = true
        defer { applyingAuto = false }
        if inMedia && Pref.bool(Pref.mediaFoldersAsIcons) && viewMode == .list {
            viewMode = .icons
            autoIcons = true
        } else if !inMedia && autoIcons {
            viewMode = Pref.value(Pref.defaultViewMode, ViewMode.list)
            autoIcons = false
        }
    }

    var title: String { url.displayName }
    var isRemote: Bool { url.isRemote }
    /// The saved server this tab is browsing, if any.
    var server: RemoteServer? { ServerDirectory.server(url.remoteServerID) }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !fwd.isEmpty }
    var canGoUp: Bool { !url.isRoot }

    var selectedItems: [FileItem] { visible.filter { selection.contains($0.url) } }
    var selectedURLs: [URL] { selectedItems.map(\.url) }

    // MARK: Navigation

    func navigate(to target: URL, select: URL? = nil) {
        let u = target.canonical
        guard u != url else { if let select { selection = [select] }; return }
        back.append(url)
        fwd.removeAll()
        go(to: u, selecting: select)
    }

    func goBack() {
        guard let u = back.popLast() else { return }
        fwd.append(url)
        go(to: u, selecting: url)
    }

    func goForward() {
        guard let u = fwd.popLast() else { return }
        back.append(url)
        go(to: u, selecting: nil)
    }

    func goUp() {
        guard canGoUp else { return }
        // Leaving an archive selects the archive file.
        let from = url.remotePath == "/" ? url.archiveFile ?? url : url
        navigate(to: url.parentURL, select: from)
    }

    private func go(to u: URL, selecting: URL?) {
        previousURL = url
        url = u
        applyMediaViewMode()
        selection = []
        filter = ""
        flatView = false
        items = []
        visible = []
        load(selecting: selecting, preserve: false)
        onNavigate?(u)
    }

    // MARK: Loading

    func reload() { load(selecting: nil, preserve: true) }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    private func load(selecting: URL?, preserve: Bool) {
        let target = url
        let token = UUID()
        loadToken = token
        isLoading = true
        error = nil
        searchRun?.stop()
        searchRun = nil
        searching = false
        if let spec = target.searchSpec {
            loadSearch(spec, token: token)
            return
        }
        if let sid = target.remoteServerID {
            loadRemote(sid, target: target, token: token, selecting: selecting, preserve: preserve)
            return
        }
        if !preserve || watcher == nil {
            watcher = DirectoryWatcher(url: target) { [weak self] in self?.scheduleReload() }
        }
        let flat = flatView
        let vals = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        volumeFree = vals?.volumeAvailableCapacityForImportantUsage ?? vals?.volumeAvailableCapacity.map(Int64.init)
        volumeTotal = vals?.volumeTotalCapacity.map(Int64.init)

        Task.detached(priority: .userInitiated) {
            let result = BrowserTab.read(target, flat: flat)
            await MainActor.run { [weak self] in
                guard let self, self.loadToken == token else { return }
                self.isLoading = false
                switch result {
                case .success(var newItems):
                    if preserve {
                        let sizes = Dictionary(self.items.compactMap { i in i.folderSize.map { (i.url, $0) } }, uniquingKeysWith: { a, _ in a })
                        for i in newItems.indices { newItems[i].folderSize = sizes[newItems[i].url] }
                        let urls = Set(newItems.map(\.url))
                        self.selection = self.selection.intersection(urls)
                    }
                    self.items = newItems
                    if let selecting, urls(newItems).contains(selecting) { self.selection = [selecting] }
                case .failure(let err):
                    self.items = []
                    self.error = err.localizedDescription
                }
                self.recompute()
                self.refreshGit()
            }
        }
    }

    private func urls(_ items: [FileItem]) -> Set<URL> { Set(items.map(\.url)) }

    // MARK: Git

    func gitMark(_ item: FileItem) -> GitMark? {
        guard let g = git, let rel = g.relative(item.url) else { return nil }
        return g.mark(rel, isDirectory: item.isDirectory)
    }

    /// Re-reads `git status` in the background. Also called when the repository's .git folder changes,
    /// so staging or committing in a terminal shows up.
    func refreshGit() {
        guard Pref.bool(Pref.gitStatus), url.isFileURL, !isSearch else {
            git = nil; gitWatcher = nil; gitWatched = nil
            return
        }
        let target = url
        let token = UUID()
        gitToken = token
        Task.detached(priority: .utility) {
            let snap = GitStatus.snapshot(for: target)
            await MainActor.run { [weak self] in
                guard let self, self.gitToken == token else { return }
                if self.git != snap { self.git = snap }
                let dotGit = snap?.root.appendingPathComponent(".git")
                if dotGit != self.gitWatched {
                    self.gitWatched = dotGit
                    self.gitWatcher = dotGit.flatMap { DirectoryWatcher(url: $0) { [weak self] in self?.scheduleGitRefresh() } }
                }
            }
        }
    }

    private func scheduleGitRefresh() {
        gitTask?.cancel()
        gitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.refreshGit()
        }
    }

    private func loadSearch(_ spec: SearchSpec, token: UUID) {
        watcher = nil
        volumeFree = nil
        volumeTotal = nil
        searching = true
        let base = spec.scope ?? FileManager.default.homeDirectoryForCurrentUser
        var generation = 0
        searchRun = SearchRun(spec) { [weak self] urls, running in
            generation += 1
            let mine = generation
            Task.detached(priority: .userInitiated) {
                let found = urls.compactMap { FileItem(url: $0, relativeTo: base) }
                await MainActor.run {
                    guard let self, self.loadToken == token, mine == generation else { return }
                    self.items = found
                    self.searching = running
                    self.isLoading = running && found.isEmpty
                    self.selection = self.selection.intersection(self.urls(found))
                    self.recompute()
                }
            }
        }
    }

    private func loadRemote(_ sid: UUID, target: URL, token: UUID, selecting: URL?, preserve: Bool) {
        watcher = nil
        volumeFree = nil
        volumeTotal = nil
        let flat = flatView
        let path = target.remotePath
        Task { [weak self] in
            let result: Result<[FileItem], Error>
            do {
                let items: [FileItem] = try await RemoteManager.shared.run(sid) { fs in
                    if flat {
                        return try await fs.walk(path).filter { !$0.entry.isDirectory }.prefix(50_000).map { rel, e in
                            FileItem(remote: RemoteURL.make(sid, path + "/" + rel), entry: e, relativePath: rel)
                        }
                    }
                    return try await fs.list(path).map { e in FileItem(remote: RemoteURL.make(sid, path + "/" + e.name), entry: e) }
                }
                result = .success(items)
            } catch {
                result = .failure(error)
            }
            guard let self, self.loadToken == token else { return }
            self.isLoading = false
            switch result {
            case .success(var newItems):
                if preserve {
                    let sizes = Dictionary(self.items.compactMap { i in i.folderSize.map { (i.url, $0) } }, uniquingKeysWith: { a, _ in a })
                    for i in newItems.indices { newItems[i].folderSize = sizes[newItems[i].url] }
                    self.selection = self.selection.intersection(self.urls(newItems))
                }
                self.items = newItems
                if let selecting, self.urls(newItems).contains(selecting) { self.selection = [selecting] }
            case .failure(let err):
                self.items = []
                self.error = err.localizedDescription
            }
            self.recompute()
        }
    }

    nonisolated static func read(_ url: URL, flat: Bool) -> Result<[FileItem], Error> {
        let fm = FileManager.default
        do {
            if flat {
                var out: [FileItem] = []
                guard let e = fm.enumerator(at: url, includingPropertiesForKeys: FileItem.keys, options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) else { return .success([]) }
                while let obj = e.nextObject() {
                    guard let f = obj as? URL, let item = FileItem(url: f, relativeTo: url) else { continue }
                    if item.isHidden && item.isDirectory { e.skipDescendants() }
                    if !item.isDirectory { out.append(item) }
                    if out.count >= 50_000 { break }
                }
                return .success(out)
            }
            let contents = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: FileItem.keys, options: [])
            return .success(contents.compactMap { FileItem(url: $0) })
        } catch {
            return .failure(error)
        }
    }

    // MARK: View state

    func setSort(_ order: [KeyPathComparator<FileItem>]) { sortOrder = order; recompute() }
    func setFilter(_ f: String) { filter = f; recompute() }
    func setShowHidden(_ v: Bool) { showHidden = v; recompute() }
    func setFoldersFirst(_ v: Bool) { foldersFirst = v; recompute() }

    func setFlatView(_ v: Bool) {
        guard v != flatView else { return }
        flatView = v
        selection = []
        items = []
        visible = []
        load(selecting: nil, preserve: false)
    }

    func recompute() {
        var list = items
        if !showHidden { list = list.filter { !$0.isHidden } }
        if Pref.bool(Pref.hideClutter) { list = list.filter { !Clutter.isClutter($0.name) } }
        let f = filter.trimmingCharacters(in: .whitespaces)
        if !f.isEmpty {
            if f.contains("*") || f.contains("?") {
                let pred = NSPredicate(format: "SELF LIKE[cd] %@", f)
                list = list.filter { pred.evaluate(with: $0.name) }
            } else {
                list = list.filter { $0.relativePath.localizedCaseInsensitiveContains(f) }
            }
        }
        list.sort(using: sortOrder)
        if foldersFirst {
            list = list.filter(\.isDirectory) + list.filter { !$0.isDirectory }
        }
        visible = list
    }

    // MARK: Folder sizes

    func calculateFolderSizes(only subset: Set<URL>? = nil) {
        let targets = items.filter { $0.isDirectory && (subset == nil || subset!.contains($0.url)) }.map(\.url)
        guard !targets.isEmpty else { return }
        sizing.formUnion(targets)
        if let sid = url.remoteServerID {
            Task { [weak self] in
                for t in targets {
                    let path = t.remotePath
                    let s = (try? await RemoteManager.shared.run(sid) { fs in
                        try await fs.walk(path).reduce(Int64(0)) { $0 + ($1.entry.isDirectory ? 0 : $1.entry.size) }
                    }) ?? 0
                    self?.setFolderSize(t, s)
                }
            }
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            for t in targets {
                let s = FolderSizer.size(of: t)
                await MainActor.run { self?.setFolderSize(t, s) }
            }
        }
    }

    private func setFolderSize(_ u: URL, _ s: Int64) {
        sizing.remove(u)
        if let i = items.firstIndex(where: { $0.url == u }) {
            items[i].folderSize = s
            recompute()
        }
    }

    /// A view mode the user picks by hand sticks, even in media folders.
    private func autoIconsReset() { if !applyingAuto { autoIcons = false } }
    @ObservationIgnored private var applyingAuto = false

    func selectAll() { selection = Set(visible.map(\.url)) }
    func invertSelection() { selection = Set(visible.map(\.url)).subtracting(selection) }

    func selectMatching(_ pattern: String) {
        let pred = NSPredicate(format: "SELF LIKE[cd] %@", pattern)
        selection = Set(visible.filter { pred.evaluate(with: $0.name) }.map(\.url))
    }

    func setSelection(_ urls: Set<URL>) { selection = urls }
}

/// A pane holds a set of tabs (left or right lister in dual mode).
@Observable @MainActor
final class Pane: Identifiable {
    enum Side: String { case left, right }
    let side: Side
    var tabs: [BrowserTab]
    var activeTabID: UUID
    @ObservationIgnored var makeTab: (URL) -> BrowserTab

    var id: String { side.rawValue }

    init(side: Side, urls: [URL], makeTab: @escaping (URL) -> BrowserTab) {
        self.side = side
        self.makeTab = makeTab
        let t = (urls.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : urls).map(makeTab)
        self.tabs = t
        self.activeTabID = t[0].id
    }

    var tab: BrowserTab { tabs.first { $0.id == activeTabID } ?? tabs[0] }

    @discardableResult
    func newTab(url: URL) -> BrowserTab {
        let t = makeTab(url)
        if let i = tabs.firstIndex(where: { $0.id == activeTabID }) {
            tabs.insert(t, at: i + 1)
        } else {
            tabs.append(t)
        }
        activeTabID = t.id
        return t
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if activeTabID == id { activeTabID = tabs[min(i, tabs.count - 1)].id }
    }

    func closeOthers(_ id: UUID) {
        tabs.removeAll { $0.id != id }
        activeTabID = id
    }

    func selectTab(offset: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        activeTabID = tabs[(i + offset + tabs.count) % tabs.count].id
    }
}
