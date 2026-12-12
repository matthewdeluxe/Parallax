import AppKit
import SwiftUI

/// Wraps a server being added or edited, for `.sheet(item:)`.
struct ServerEditRequest: Identifiable {
    let id = UUID()
    let server: RemoteServer
    let isNew: Bool
}

extension AppModel {
    // MARK: Lookup

    /// The listing entry for a URL, from any open tab.
    func knownItem(_ url: URL) -> FileItem? {
        for pane in [left, right] {
            for t in pane.tabs { if let i = t.items.first(where: { $0.url == url }) { return i } }
        }
        return nil
    }

    func transferSource(_ url: URL) -> TransferSource {
        if let i = knownItem(url) ?? (url.isRemote ? nil : FileItem(url: url)) {
            return TransferSource(url: url, isDirectory: i.isDirectory || i.isPackage, size: i.size)
        }
        return TransferSource(url: url, isDirectory: nil)
    }

    /// Reloads every tab showing one of these folders.
    func reloadTabs(showing folders: [URL]) {
        let set = Set(folders.map(\.canonical))
        for pane in [left, right] {
            for t in pane.tabs where set.contains(t.url) { t.reload() }
        }
    }

    func copyString(_ s: String, toast: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        showToast(toast, symbol: "link")
    }

    func notInSearch(_ what: String) {
        showToast("\(what) isn’t available in search results", symbol: "magnifyingglass")
    }

    func notOnServers(_ what: String) {
        if activeTab.url.isInArchive {
            showToast("\(what) isn’t available inside archives", symbol: "doc.zipper")
        } else {
            showToast("\(what) isn’t available on servers", symbol: "network.slash")
        }
    }

    // MARK: Transfers

    /// Copy or move where the source or destination is on a server. Runs in the transfer queue.
    func remoteTransfer(_ urls: [URL], to dest: URL, kind: TransferKind) {
        let dest = dest.canonical
        let urls = urls.map(\.canonical).filter { u in
            guard u.remoteServerID == dest.remoteServerID else { return true }
            let a = u.isRemote ? u.remotePath : u.path, b = dest.isRemote ? dest.remotePath : dest.path
            return !(b + "/").hasPrefix(a + "/") && u.parentURL != dest
        }
        guard !urls.isEmpty else { return }

        // A move within one server is a rename.
        if kind == .move, let sid = dest.remoteServerID, urls.allSatisfy({ $0.remoteServerID == sid }) {
            let destPath = dest.remotePath
            let pairs = urls.map { ($0.remotePath, destPath + "/" + $0.lastPathComponent) }
            TransferQueue.shared.add("Moving \(Self.count(urls.count)) to \(dest.displayName)", symbol: "arrow.right.doc.on.clipboard") { control, progress in
                progress.setTotals(bytes: 0, files: pairs.count)
                for (from, to) in pairs {
                    try await control.checkpoint()
                    progress.begin((from as NSString).lastPathComponent)
                    try await RemoteManager.shared.run(sid) { try await $0.rename(from, to: to) }
                    progress.finish(to)
                }
            } onComplete: { [weak self] _ in
                self?.reloadTabs(showing: [dest] + urls.map(\.parentURL))
            }
            return
        }

        Task {
            let taken = (try? await RemoteTransfer.names(in: dest)) ?? []
            let conflicts = urls.filter { taken.contains($0.lastPathComponent) }
            if conflicts.isEmpty {
                enqueueTransfer(urls, to: dest, kind: kind, policy: .keepBoth)
            } else if let policy = Pref.value(Pref.conflictDefault, ConflictDefault.ask).policy {
                enqueueTransfer(urls, to: dest, kind: kind, policy: policy)
            } else {
                conflict = ConflictPrompt(names: conflicts.map(\.lastPathComponent), destination: dest) { [weak self] policy in
                    self?.enqueueTransfer(urls, to: dest, kind: kind, policy: policy)
                }
            }
        }
    }

    private func enqueueTransfer(_ urls: [URL], to dest: URL, kind: TransferKind, policy: ConflictPolicy) {
        let sources = urls.map(transferSource)
        let up = dest.isRemote && urls.allSatisfy { !$0.isRemote }
        let down = !dest.isRemote && urls.allSatisfy(\.isRemote)
        let intoZip = dest.isInArchive && !urls.contains(where: \.isInArchive)
        let outOfZip = !dest.isInArchive && urls.allSatisfy(\.isInArchive)
        let verb = kind == .move ? "Moving"
            : intoZip ? "Adding" : outOfZip ? "Extracting" : up ? "Uploading" : down ? "Downloading" : "Copying"
        let symbol = up ? "arrow.up.circle" : down ? "arrow.down.circle" : "arrow.left.arrow.right.circle"
        let title = "\(verb) \(Self.count(urls.count)) to \(dest.displayName)"
        TransferQueue.shared.add(title, symbol: symbol) { control, progress in
            try await RemoteTransfer.run(sources, to: dest, kind: kind, policy: policy, control: control, progress: progress)
        } onComplete: { [weak self] ok in
            guard let self else { return }
            self.reloadTabs(showing: [dest] + urls.map(\.parentURL))
            if ok { self.playSound("Glass") }
        }
        if !TransferQueue.shared.showPanel && urls.count + sources.filter({ $0.isDirectory == true }).count > 0 {
            showToast("\(verb) \(Self.count(urls.count))…", symbol: symbol)
        }
    }

    static func count(_ n: Int) -> String { "\(n) item\(n == 1 ? "" : "s")" }

    // MARK: Deleting

    func deleteRemote(_ urls: [URL]) {
        let sources = urls.map(transferSource)
        TransferQueue.shared.add("Deleting \(Self.count(urls.count))", symbol: "xmark.bin") { control, progress in
            try await RemoteTransfer.delete(sources, progress: progress, control: control)
        } onComplete: { [weak self] ok in
            self?.reloadTabs(showing: urls.map(\.parentURL))
            if ok { self?.playSound("Pop"); self?.showToast("Deleted \(Self.count(urls.count)) from the \(urls.contains(where: \.isInArchive) ? "archive" : "server")", symbol: "xmark.bin.fill") }
        }
    }

    // MARK: Creating and renaming

    func newRemoteItem(folder: Bool) {
        let tab = activeTab
        guard let sid = tab.url.remoteServerID else { return }
        let name = Naming.uniqueName(folder ? "untitled folder" : "untitled.txt", taken: Set(tab.items.map(\.name)))
        let url = tab.url.child(name)
        let path = url.remotePath
        Task {
            do {
                if folder {
                    try await RemoteManager.shared.run(sid) { try await $0.makeDirectory(path) }
                } else {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("parallax-empty-\(UUID().uuidString)")
                    FileManager.default.createFile(atPath: tmp.path, contents: Data())
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try await RemoteManager.shared.run(sid) { try await $0.upload(tmp, to: path, control: TransferControl(), progress: { _ in }) }
                }
                tab.reload()
                try? await Task.sleep(for: .milliseconds(350))
                tab.setSelection([url])
                beginRename(tab.items.first { $0.url == url }
                    ?? FileItem(remote: url, entry: RemoteEntry(name: name, isDirectory: folder, size: 0, modified: Date())))
            } catch {
                showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    func renameRemote(_ item: FileItem, to name: String) {
        guard let sid = item.url.remoteServerID else { return }
        let from = item.url.remotePath
        let dest = item.url.parentURL.child(name)
        let to = dest.remotePath
        let tab = activeTab
        Task {
            do {
                try await RemoteManager.shared.run(sid) { try await $0.rename(from, to: to) }
                tab.reload()
                try? await Task.sleep(for: .milliseconds(350))
                tab.setSelection([dest])
            } catch {
                showToast("Couldn’t rename: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill")
                tab.reload()
            }
        }
    }

    func batchRenameRemote(_ pairs: [(URL, String)]) {
        let work = pairs.filter { $0.0.lastPathComponent != $0.1 }
        guard let sid = work.first?.0.remoteServerID else { return }
        let moves = work.map { ($0.0.remotePath, $0.0.parentURL.child($0.1).remotePath) }
        let folders = Array(Set(work.map { $0.0.parentURL }))
        TransferQueue.shared.add("Renaming \(Self.count(moves.count))", symbol: "character.cursor.ibeam") { control, progress in
            progress.setTotals(bytes: 0, files: moves.count)
            // Two phases so swaps (a→b, b→a) work.
            var temps: [(String, String)] = []
            for (from, to) in moves {
                try await control.checkpoint()
                let tmp = (from as NSString).deletingLastPathComponent + "/.parallax-\(UUID().uuidString)"
                try await RemoteManager.shared.run(sid) { try await $0.rename(from, to: tmp) }
                temps.append((tmp, to))
            }
            for (tmp, to) in temps {
                progress.begin((to as NSString).lastPathComponent)
                try await RemoteManager.shared.run(sid) { try await $0.rename(tmp, to: to) }
                progress.finish(to)
            }
        } onComplete: { [weak self] _ in
            self?.reloadTabs(showing: folders)
        }
    }

    // MARK: Opening, editing, Quick Look

    /// Where working copies of remote files are kept.
    static var remoteCache: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Parallax").appendingPathComponent("Remote Files")
    }

    func localCopyURL(for remote: URL) -> URL {
        Self.remoteCache.appendingPathComponent(remote.remoteServerID?.uuidString ?? "unknown")
            .appendingPathComponent(String(remote.remotePath.dropFirst()))
    }

    /// Downloads a remote file into the cache (showing progress in the queue) and returns the local copy.
    func fetchWorkingCopy(_ item: FileItem) async -> URL? {
        guard let sid = item.url.remoteServerID else { return item.url }
        let local = localCopyURL(for: item.url)
        let path = item.url.remotePath
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        let job = TransferQueue.shared.add("Downloading \(item.name)", symbol: "arrow.down.circle") { control, progress in
            progress.setTotals(bytes: item.size, files: 1)
            progress.begin(item.name)
            let part = local.appendingPathExtension("parallax-part")
            try await RemoteManager.shared.run(sid) { try await $0.download(path, to: part, control: control, progress: { progress.add($0) }) }
            try? FileManager.default.removeItem(at: local)
            try FileManager.default.moveItem(at: part, to: local)
            // Remember the server's copy as it was, so later saves can tell if someone else changed it meanwhile.
            let state = await RemoteEditWatcher.remoteEntry(sid, path)
            await MainActor.run { RemoteEditWatcher.shared.noteRemote(local, state) }
            progress.finish(path)
        }
        while job.state.isActive { try? await Task.sleep(for: .milliseconds(120)) }
        if job.state == .done {
            TransferQueue.shared.remove(job)
            return local
        }
        if case .failed(let why) = job.state { showToast("Couldn’t download “\(item.name)”: \(why)", symbol: "exclamationmark.triangle.fill") }
        return nil
    }

    /// Open (with the default app, or a chosen one) and keep uploading saves back to the server.
    func openRemote(_ items: [FileItem], withApp app: URL? = nil) {
        for item in items where !item.isDirectory {
            Task {
                guard let local = await fetchWorkingCopy(item) else { return }
                RemoteEditWatcher.shared.watch(local: local, remote: item.url, model: self)
                if let app {
                    try? await NSWorkspace.shared.open([local], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                } else {
                    NSWorkspace.shared.open(local)
                }
            }
        }
    }

    func quickLookRemote(_ item: FileItem) {
        Task {
            guard let local = await fetchWorkingCopy(item) else { return }
            remoteQuickLookItems = [local]
            quickLookURL = local
        }
    }

    // MARK: Links

    func copyRemoteLink(_ urls: [URL]? = nil) {
        let urls = urls ?? (activeTab.selectedURLs.isEmpty ? [activeTab.url] : activeTab.selectedURLs)
        guard let server = ServerDirectory.server(urls.first?.remoteServerID) else { copyPath(urls); return }
        if server.kind == .s3 {
            let expiry = Pref.value(Pref.linkExpiry, LinkExpiry.day)
            Task {
                guard let fs = try? await RemoteManager.shared.fileSystem(server.id) as? S3FileSystem else { return }
                let links = urls.compactMap { fs.presignedURL($0.remotePath, expires: expiry.seconds)?.absoluteString }
                guard !links.isEmpty else { showToast("Choose a file to share", symbol: "link"); return }
                copyString(links.joined(separator: "\n"), toast: "Copied link — expires in \(expiry.title.components(separatedBy: " (").first ?? expiry.title)")
            }
        } else {
            copyString(urls.map { server.publicAddress($0.remotePath) }.joined(separator: "\n"), toast: "Copied address")
        }
    }

    // MARK: Servers

    func addServer() { serverEditor = ServerEditRequest(server: RemoteServer(), isNew: true) }
    func editServer(_ s: RemoteServer) { serverEditor = ServerEditRequest(server: s, isNew: false) }

    func connect(_ s: RemoteServer) { go(to: s.startURL) }

    func disconnect(_ s: RemoteServer) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for pane in [left, right] {
            for t in pane.tabs where t.url.remoteServerID == s.id { t.navigate(to: home) }
        }
        await RemoteManager.shared.disconnect(s.id)
        showToast("Disconnected from \(s.displayName)", symbol: "eject.fill")
    }

    func removeServer(_ s: RemoteServer) {
        Task {
            await disconnect(s)
            if s.kind == .sftp { HostKeyValidator.forget(host: s.host, port: s.port) }
            ServerStore.shared.remove(s.id)
        }
    }
}

// MARK: - Uploading saved edits

/// Watches working copies of remote files and uploads them again whenever they're saved.
/// If the server's copy changed since it was downloaded (or last uploaded), the edits go to a separate
/// "(my edits)" copy instead, so neither version is lost.
@MainActor
final class RemoteEditWatcher {
    static let shared = RemoteEditWatcher()

    private struct Watched { var remote: URL; var modified: Date; let since: Date }
    private var files: [URL: Watched] = [:]
    /// The server's copy of each working copy as last seen, by local URL.
    private var remoteState: [URL: RemoteEntry] = [:]
    private var loop: Task<Void, Never>?
    private weak var model: AppModel?

    func noteRemote(_ local: URL, _ entry: RemoteEntry?) { remoteState[local] = entry }

    func watch(local: URL, remote: URL, model: AppModel) {
        self.model = model
        let m = (try? local.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        files[local] = Watched(remote: remote, modified: m ?? Date(), since: Date())
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while let self, !self.files.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                self.check()
            }
            self?.loop = nil
        }
    }

    /// The listing entry for a remote file, or nil if it can't be listed.
    nonisolated static func remoteEntry(_ sid: UUID, _ path: String) async -> RemoteEntry? {
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        let list = try? await RemoteManager.shared.run(sid) { try await $0.list(parent.isEmpty ? "/" : parent) }
        return list?.first { $0.name == name && !$0.isDirectory }
    }

    /// Whether the server's copy is no longer the one the working copy came from.
    nonisolated static func changed(_ now: RemoteEntry, since then: RemoteEntry) -> Bool {
        if now.size != then.size { return true }
        guard let a = now.modified, let b = then.modified else { return false }
        return abs(a.timeIntervalSince(b)) > 2
    }

    /// "notes.txt" → "notes (my edits).txt", numbered if that's taken too.
    nonisolated static func editsName(_ name: String, taken: Set<String>) -> String {
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        return Naming.uniqueName(ext.isEmpty ? base + " (my edits)" : base + " (my edits)." + ext, taken: taken)
    }

    private func check() {
        for (local, w) in files {
            // Stop watching after a day.
            if Date().timeIntervalSince(w.since) > 86_400 { files[local] = nil; remoteState[local] = nil; continue }
            guard let m = (try? local.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  m > w.modified else { continue }
            files[local]?.modified = m
            guard Pref.bool(Pref.autoUploadEdits), let sid = w.remote.remoteServerID else { continue }
            let path = w.remote.remotePath, name = local.lastPathComponent, expected = remoteState[local]
            let parent = w.remote.parentURL
            TransferQueue.shared.add("Uploading changes to \(name)", symbol: "arrow.up.circle") { control, progress in
                let size = Int64((try? local.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0)
                progress.setTotals(bytes: size, files: 1)
                progress.begin(name)
                var target = path
                if let expected, let now = await Self.remoteEntry(sid, path), Self.changed(now, since: expected) {
                    let taken = Set((try? await RemoteManager.shared.run(sid) { try await $0.list(parent.remotePath) })?.map(\.name) ?? [])
                    target = parent.child(Self.editsName((path as NSString).lastPathComponent, taken: taken)).remotePath
                }
                let to = target
                try await RemoteManager.shared.run(sid) { try await $0.upload(local, to: to, control: control, progress: { progress.add($0) }) }
                let after = await Self.remoteEntry(sid, to)
                await MainActor.run {
                    let watcher = RemoteEditWatcher.shared
                    watcher.remoteState[local] = after
                    if to != path {
                        // Later saves keep going to the separate copy.
                        let copy = RemoteURL.make(sid, to)
                        watcher.files[local]?.remote = copy
                        watcher.model?.showToast("“\(name)” was changed on the server, so your edits were saved as “\(copy.lastPathComponent)”",
                                                 symbol: "exclamationmark.triangle.fill")
                    }
                }
                progress.finish(to)
            } onComplete: { [weak self] ok in
                guard let model = self?.model else { return }
                if ok {
                    model.showToast("Saved “\(name)” to \(parent.displayName)", symbol: "arrow.up.circle.fill")
                    model.reloadTabs(showing: [parent])
                }
            }
        }
    }
}

extension RemoteManager {
    /// Connects with unsaved details, for the editor's Test Connection button.
    static func test(_ s: RemoteServer, secret: String) async throws {
        let fs: any RemoteFileSystem
        switch s.kind {
        case .sftp: fs = try await SFTPFileSystem.connect(s, password: secret)
        case .webdav: fs = try await WebDAVFileSystem.connect(s, password: secret)
        case .s3: fs = try await S3FileSystem.connect(s, secret: secret)
        }
        if s.kind == .sftp { _ = try await fs.list(s.initialPath) }
        await fs.close()
    }
}
