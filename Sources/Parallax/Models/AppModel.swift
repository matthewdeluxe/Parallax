import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Quartz

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let symbol: String
}

struct DeletePrompt: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    var shortcut: String? = nil
    var category: String = "Command"
    let action: () -> Void
}

@Observable @MainActor
final class AppModel {
    /// The running app's model (one main window), for debug hooks.
    nonisolated(unsafe) static weak var current: AppModel?
    enum Layout: String, CaseIterable, Identifiable {
        case single, dual, vertical
        var id: String { rawValue }
        var title: String {
            switch self {
            case .single: "Single Pane"
            case .dual: "Dual Pane (Side by Side)"
            case .vertical: "Dual Pane (Stacked)"
            }
        }
        var symbol: String {
            switch self {
            case .single: "rectangle"
            case .dual: "rectangle.split.2x1"
            case .vertical: "rectangle.split.1x2"
            }
        }
    }

    var left: Pane
    var right: Pane
    var activeSide: Pane.Side = .left
    var layout: Layout { didSet { UserDefaults.standard.set(layout.rawValue, forKey: "layout"); if layout == .single { activeSide = .left } } }
    var showInspector = false
    var showPalette = false
    var showBatchRename = false
    var renameTarget: FileItem?
    var quickLookURL: URL?
    var conflict: ConflictPrompt?
    var deletePrompt: DeletePrompt?
    var trashPrompt: DeletePrompt?
    let keymap = Keymap()
    var ops: [FileOperation] = []
    var favorites: [URL] { didSet { UserDefaults.standard.set(favorites.map(\.path), forKey: "favorites") } }
    var recents: [URL] = []
    var toast: Toast?
    var editPathToken = 0
    var focusFilterToken = 0
    var showHidden: Bool

    @ObservationIgnored private var undoStack: [UndoRecord] = []
    @ObservationIgnored weak var mainWindow: NSWindow?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var cutState: (urls: [URL], changeCount: Int)?

    init() {
        Pref.register()
        let d = UserDefaults.standard
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hidden = d.bool(forKey: Pref.showHiddenDefault)
        showHidden = hidden
        layout = Layout(rawValue: d.string(forKey: "layout") ?? "") ?? .dual
        let favs = d.stringArray(forKey: "favorites")?.map { URL(fileURLWithPath: $0) }
        favorites = favs ?? ["", "Desktop", "Documents", "Downloads"].map { $0.isEmpty ? home : home.appendingPathComponent($0) }
            + [URL(fileURLWithPath: "/Applications")]
        recents = (d.stringArray(forKey: "recents") ?? []).map { URL(fileURLWithPath: $0) }

        let mode = Pref.value(Pref.startupMode, StartupMode.restore)
        func existing(_ path: String, _ fallback: URL) -> URL {
            FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : fallback
        }
        func startURLs(_ sessionKey: String, _ folderKey: String, fallback: URL) -> [URL] {
            switch mode {
            case .home: return [fallback]
            case .folders: return [existing(Pref.string(folderKey), fallback)]
            case .restore:
                let urls = (d.stringArray(forKey: sessionKey) ?? []).map { URL(fileURLWithPath: $0) }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                return urls.isEmpty ? [fallback] : urls
            }
        }
        let factory: (URL) -> BrowserTab = { BrowserTab(url: $0, showHidden: hidden) }
        left = Pane(side: .left, urls: startURLs("session.left", Pref.startLeft, fallback: home), makeTab: factory)
        right = Pane(side: .right, urls: startURLs("session.right", Pref.startRight, fallback: home.appendingPathComponent("Downloads")), makeTab: factory)

        for pane in [left, right] {
            pane.makeTab = { [weak self] url in
                let t = BrowserTab(url: url, showHidden: self?.showHidden ?? false)
                t.onNavigate = { [weak self] u in self?.didNavigate(to: u) }
                return t
            }
            for t in pane.tabs { t.onNavigate = { [weak self] u in self?.didNavigate(to: u) } }
        }
        AppModel.current = self
    }

    // MARK: Accessors

    func pane(_ side: Pane.Side) -> Pane { side == .left ? left : right }
    var activePane: Pane { pane(activeSide) }
    var otherPane: Pane { pane(activeSide == .left ? .right : .left) }
    var activeTab: BrowserTab { activePane.tab }
    var otherTab: BrowserTab { otherPane.tab }
    var isDual: Bool { layout != .single }

    func activate(_ side: Pane.Side) {
        guard side != activeSide else { return }
        if layout == .single && side == .right { return }
        activeSide = side
    }

    func switchPane() {
        guard isDual else { return }
        activeSide = activeSide == .left ? .right : .left
    }

    // MARK: Session

    private func didNavigate(to url: URL) {
        recents.removeAll { $0 == url }
        recents.insert(url, at: 0)
        if recents.count > 15 { recents.removeLast(recents.count - 15) }
        UserDefaults.standard.set(recents.map(\.path), forKey: "recents")
        saveSession()
    }

    func saveSession() {
        UserDefaults.standard.set(left.tabs.map(\.url.path), forKey: "session.left")
        UserDefaults.standard.set(right.tabs.map(\.url.path), forKey: "session.right")
    }

    // MARK: Toast

    func showToast(_ text: String, symbol: String = "checkmark.circle.fill") {
        let t = Toast(text: text, symbol: symbol)
        withAnimation(.spring(duration: 0.35)) { toast = t }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard let self, self.toast?.id == t.id else { return }
            withAnimation(.easeOut(duration: 0.3)) { self.toast = nil }
        }
    }

    // MARK: Navigation

    func go(to url: URL) {
        var isDir: ObjCBool = false
        let u = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else {
            showToast("“\(u.abbreviatedPath)” doesn’t exist", symbol: "exclamationmark.triangle.fill")
            return
        }
        if isDir.boolValue && !(NSWorkspace.shared.isFilePackage(atPath: u.path)) {
            activeTab.navigate(to: u)
        } else {
            activeTab.navigate(to: u.deletingLastPathComponent(), select: u)
        }
    }

    func goPath(_ text: String) {
        let expanded = (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return }
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : activeTab.url.appendingPathComponent(expanded)
        go(to: url)
    }

    func newTab() { activePane.newTab(url: activeTab.url); saveSession() }
    func closeTab() { activePane.closeTab(activePane.activeTabID); saveSession() }

    func open(_ urls: Set<URL>, in tab: BrowserTab) {
        let items = tab.visible.filter { urls.contains($0.url) }
        guard !items.isEmpty else { return }
        let folders = items.filter(\.isDirectory)
        let files = items.filter { !$0.isDirectory }
        if let first = folders.first {
            let pane = left.tabs.contains { $0 === tab } ? left : right
            if Pref.value(Pref.folderOpenMode, FolderOpenMode.sameTab) == .newTab {
                var last: BrowserTab?
                for f in folders { last = pane.newTab(url: f.navigationURL) }
                if let last { pane.activeTabID = last.id }
            } else {
                tab.navigate(to: first.navigationURL)
                // Additional folders open in new tabs, Opus-style.
                for f in folders.dropFirst() { pane.newTab(url: f.navigationURL) }
                pane.activeTabID = tab.id
            }
            saveSession()
        }
        for f in files { NSWorkspace.shared.open(f.url) }
    }

    func openSelection() { open(activeTab.selection, in: activeTab) }

    func open(_ url: URL, withApp app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func showPackageContents(_ url: URL) { activeTab.navigate(to: url) }

    func sameFolderInOtherPane() {
        guard isDual else { return }
        otherTab.navigate(to: activeTab.url)
    }

    func swapPanes() {
        guard isDual else { return }
        let l = left.tabs, la = left.activeTabID
        left.tabs = right.tabs; left.activeTabID = right.activeTabID
        right.tabs = l; right.activeTabID = la
        saveSession()
    }

    /// Selects items that are unique or newer on each side (Commander-style “Compare Folders”).
    func compareFolders() {
        guard isDual else { return }
        let a = left.tab, b = right.tab
        let mapA = Dictionary(a.visible.map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
        let mapB = Dictionary(b.visible.map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
        func diff(_ items: [FileItem], _ other: [String: FileItem]) -> Set<URL> {
            Set(items.filter { i in
                guard let o = other[i.name] else { return true }
                if i.isDirectory { return false }
                return i.size != o.size || i.modified > o.modified.addingTimeInterval(2)
            }.map(\.url))
        }
        a.setSelection(diff(a.visible, mapB))
        b.setSelection(diff(b.visible, mapA))
        showToast("Compared: \(a.selection.count) differ on the left, \(b.selection.count) on the right", symbol: "arrow.left.arrow.right")
    }

    // MARK: View toggles

    func toggleHidden() {
        showHidden.toggle()
        for t in left.tabs + right.tabs { t.setShowHidden(showHidden) }
        showToast(showHidden ? "Showing hidden files" : "Hiding hidden files", symbol: showHidden ? "eye" : "eye.slash")
    }

    func setFoldersFirst(_ v: Bool) {
        for t in left.tabs + right.tabs { t.setFoldersFirst(v) }
    }

    /// Opens the Settings window through the app menu's own Settings… item (⌘,).
    static func openSettings() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let i = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return }
        appMenu.performActionForItem(at: i)
    }

    func recomputeAll() {
        for t in left.tabs + right.tabs { t.recompute() }
    }

    /// Re-reads every preference after Settings are imported or reset.
    func reloadPreferences() {
        Pref.register()
        let d = UserDefaults.standard
        keymap.reloadFromDefaults()
        Pref.value(Pref.appearance, AppearanceMode.system).apply()
        layout = Layout(rawValue: d.string(forKey: Pref.layout) ?? "") ?? .dual
        if let favs = d.stringArray(forKey: "favorites") { favorites = favs.map { URL(fileURLWithPath: $0) } }
        setFoldersFirst(Pref.bool(Pref.foldersFirst))
        recomputeAll()
    }

    func toggleQuickLook() {
        if quickLookURL != nil { quickLookURL = nil; return }
        quickLookURL = activeTab.selectedURLs.first
    }

    var quickLookItems: [URL] {
        let sel = activeTab.selectedURLs
        return sel.count > 1 ? sel : activeTab.visible.map(\.url)
    }

    // MARK: Favorites

    func addFavorite(_ url: URL) {
        guard !favorites.contains(url) else { return }
        favorites.append(url)
        showToast("Added “\(url.displayName)” to Favorites", symbol: "star.fill")
    }

    func removeFavorite(_ url: URL) { favorites.removeAll { $0 == url } }

    // MARK: File operations

    private func target(_ urls: [URL]?) -> [URL] { urls ?? activeTab.selectedURLs }

    func copyToOther(_ urls: [URL]? = nil) {
        guard isDual else { showToast("Switch to dual pane to copy across", symbol: "rectangle.split.2x1"); return }
        transfer(target(urls), to: otherTab.url, kind: .copy)
    }

    func moveToOther(_ urls: [URL]? = nil) {
        guard isDual else { showToast("Switch to dual pane to move across", symbol: "rectangle.split.2x1"); return }
        transfer(target(urls), to: otherTab.url, kind: .move)
    }

    func transfer(_ urls: [URL], to dest: URL, kind: TransferKind) {
        let urls = urls.filter { u in
            // Never copy/move a folder into itself.
            !(dest.standardizedFileURL.path + "/").hasPrefix(u.standardizedFileURL.path + "/")
        }
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        let conflicts = urls.filter {
            $0.deletingLastPathComponent().standardizedFileURL != dest.standardizedFileURL
                && fm.fileExists(atPath: dest.appendingPathComponent($0.lastPathComponent).path)
        }
        if conflicts.isEmpty {
            runTransfer(urls, to: dest, kind: kind, policy: .keepBoth)
        } else if let policy = Pref.value(Pref.conflictDefault, ConflictDefault.ask).policy {
            runTransfer(urls, to: dest, kind: kind, policy: policy)
        } else {
            conflict = ConflictPrompt(names: conflicts.map(\.lastPathComponent), destination: dest) { [weak self] policy in
                self?.runTransfer(urls, to: dest, kind: kind, policy: policy)
            }
        }
    }

    private func runTransfer(_ urls: [URL], to dest: URL, kind: TransferKind, policy: ConflictPolicy) {
        let verb = kind == .copy ? "Copying" : "Moving"
        let op = FileOperation(
            title: "\(verb) \(urls.count) item\(urls.count == 1 ? "" : "s") to \(dest.displayName)",
            symbol: kind == .copy ? "doc.on.doc" : "arrow.right.doc.on.clipboard")
        withAnimation(.spring) { ops.append(op) }
        let flag = op.cancelFlag
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileWorker.transfer(urls, to: dest, kind: kind, policy: policy, cancel: flag) { p, name in
                Task { @MainActor in op.progress = p; op.detail = name }
            }
            await MainActor.run {
                guard let self else { return }
                if !result.done.isEmpty {
                    switch kind {
                    case .copy: self.undoStack.append(.created(result.done.map(\.1)))
                    case .move: self.undoStack.append(.moved(result.done.map { (from: $0.0, to: $0.1) }))
                    }
                }
                if let err = result.error {
                    op.state = .failed(err)
                } else if op.state != .cancelled {
                    op.progress = 1
                    op.state = .finished
                    self.playSound("Glass")
                }
                self.refreshAll()
                self.retire(op)
            }
        }
    }

    private func retire(_ op: FileOperation) {
        let delay: Double = op.state == .finished ? 1.6 : 6
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            withAnimation(.spring) { self?.ops.removeAll { $0.id == op.id } }
        }
    }

    func dismiss(_ op: FileOperation) { withAnimation(.spring) { ops.removeAll { $0.id == op.id } } }

    func refreshAll() {
        left.tab.reload()
        right.tab.reload()
    }

    func playSound(_ name: String) {
        if Pref.bool(Pref.playSounds) { NSSound(named: name)?.play() }
    }

    /// Trash, asking first when the "Confirm before moving to Trash" preference is on.
    func requestTrash(_ urls: [URL]? = nil) {
        let urls = target(urls)
        guard !urls.isEmpty else { return }
        if Pref.bool(Pref.confirmTrash) { trashPrompt = DeletePrompt(urls: urls) } else { trash(urls) }
    }

    func trash(_ urls: [URL]? = nil) {
        let urls = target(urls)
        guard !urls.isEmpty else { return }
        var moved: [(original: URL, trash: URL)] = []
        var failed: [String] = []
        for u in urls {
            var res: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &res)
                if let r = res as URL? { moved.append((u, r)) }
            } catch {
                failed.append(u.lastPathComponent)
            }
        }
        if !moved.isEmpty {
            undoStack.append(.trashed(moved))
            playSound("Pop")
            showToast("Moved \(moved.count) item\(moved.count == 1 ? "" : "s") to Trash — ⌘Z to undo", symbol: "trash.fill")
        }
        if !failed.isEmpty { showToast("Couldn’t trash \(failed.joined(separator: ", "))", symbol: "exclamationmark.triangle.fill") }
        refreshAll()
    }

    func requestDeleteImmediately(_ urls: [URL]? = nil) {
        let urls = target(urls)
        guard !urls.isEmpty else { return }
        deletePrompt = DeletePrompt(urls: urls)
    }

    func deleteImmediately(_ urls: [URL]) {
        var n = 0
        for u in urls where (try? FileManager.default.removeItem(at: u)) != nil { n += 1 }
        showToast("Permanently deleted \(n) item\(n == 1 ? "" : "s")", symbol: "xmark.bin.fill")
        refreshAll()
    }

    func newFolder() {
        let dest = Naming.uniqueURL(for: activeTab.url.appendingPathComponent("untitled folder"))
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
            undoStack.append(.created([dest]))
            afterCreate(dest)
        } catch { showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill") }
    }

    func newFile() {
        let dest = Naming.uniqueURL(for: activeTab.url.appendingPathComponent("untitled.txt"))
        if FileManager.default.createFile(atPath: dest.path, contents: Data()) {
            undoStack.append(.created([dest]))
            afterCreate(dest)
        } else {
            showToast("Couldn’t create a file here", symbol: "exclamationmark.triangle.fill")
        }
    }

    private func afterCreate(_ url: URL) {
        let tab = activeTab
        tab.reload()
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            tab.setSelection([url])
            if let item = FileItem(url: url) { self?.renameTarget = item }
        }
    }

    func duplicate(_ urls: [URL]? = nil) {
        let urls = target(urls)
        guard let dir = urls.first?.deletingLastPathComponent() else { return }
        runTransfer(urls, to: dir, kind: .copy, policy: .keepBoth)
    }

    func compress(_ urls: [URL]? = nil) {
        let urls = target(urls)
        guard let dir = urls.first?.deletingLastPathComponent() else { return }
        let op = FileOperation(title: "Compressing \(urls.count) item\(urls.count == 1 ? "" : "s")", symbol: "doc.zipper")
        op.detail = urls.count == 1 ? urls[0].lastPathComponent : "Archive.zip"
        op.progress = 0.5
        withAnimation(.spring) { ops.append(op) }
        Task.detached { [weak self] in
            let (out, err) = FileWorker.compress(urls, in: dir)
            await MainActor.run {
                if let out { self?.undoStack.append(.created([out])); op.state = .finished; op.progress = 1 }
                if let err { op.state = .failed(err) }
                self?.refreshAll()
                self?.retire(op)
            }
        }
    }

    func rename(_ item: FileItem, to newName: String) -> String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Name can’t be empty." }
        guard !name.contains("/") else { return "Names can’t contain “/”." }
        guard name != item.name else { return nil }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) && name.lowercased() != item.name.lowercased() {
            return "“\(name)” already exists."
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: dest)
            undoStack.append(.moved([(from: item.url, to: dest)]))
            activeTab.reload()
            Task { try? await Task.sleep(for: .milliseconds(250)); self.activeTab.setSelection([dest]) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func batchRename(_ pairs: [(URL, String)]) {
        var done: [(from: URL, to: URL)] = []
        // Two-phase rename so swaps like a→b, b→a work.
        var temps: [(URL, URL, URL)] = []
        for (src, name) in pairs where src.lastPathComponent != name {
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".parallax-\(UUID().uuidString)")
            if (try? FileManager.default.moveItem(at: src, to: tmp)) != nil {
                temps.append((src, tmp, src.deletingLastPathComponent().appendingPathComponent(name)))
            }
        }
        for (src, tmp, dest) in temps {
            if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil {
                done.append((from: src, to: dest))
            } else {
                try? FileManager.default.moveItem(at: tmp, to: src)
            }
        }
        if !done.isEmpty { undoStack.append(.moved(done)) }
        showToast("Renamed \(done.count) item\(done.count == 1 ? "" : "s")", symbol: "character.cursor.ibeam")
        refreshAll()
    }

    func setTag(_ tag: FinderTag, on urls: [URL]) {
        guard !urls.isEmpty else { return }
        let all = urls.allSatisfy { ((try? $0.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []).contains(tag.rawValue) }
        for u in urls {
            var tags = (try? u.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            if all { tags.removeAll { $0 == tag.rawValue } } else if !tags.contains(tag.rawValue) { tags.append(tag.rawValue) }
            try? (u as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
        refreshAll()
    }

    // MARK: Undo

    var canUndo: Bool { !undoStack.isEmpty }

    func undo() {
        if let r = NSApp.keyWindow?.firstResponder, r is NSText {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        guard let rec = undoStack.popLast() else { NSSound.beep(); return }
        let fm = FileManager.default
        switch rec {
        case .moved(let moves):
            for m in moves.reversed() { try? fm.moveItem(at: m.to, to: m.from) }
        case .created(let urls):
            for u in urls { try? fm.trashItem(at: u, resultingItemURL: nil) }
        case .trashed(let items):
            for i in items { try? fm.moveItem(at: i.trash, to: i.original) }
        }
        showToast("Undid \(rec.label.lowercased())", symbol: "arrow.uturn.backward.circle.fill")
        refreshAll()
    }

    // MARK: Clipboard

    private var editingText: Bool { (NSApp.keyWindow?.firstResponder as? NSText) != nil }

    func copy(_ urls: [URL]? = nil, cut: Bool = false) {
        if urls == nil && editingText { NSApp.sendAction(cut ? #selector(NSText.cut(_:)) : #selector(NSText.copy(_:)), to: nil, from: nil); return }
        let urls = target(urls)
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        cutState = cut ? (urls, pb.changeCount) : nil
        showToast("\(cut ? "Cut" : "Copied") \(urls.count) item\(urls.count == 1 ? "" : "s")", symbol: cut ? "scissors" : "doc.on.doc.fill")
    }

    func paste() {
        if editingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil); return }
        let pb = NSPasteboard.general
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return }
        let isCut = cutState.map { $0.changeCount == pb.changeCount } ?? false
        transfer(urls, to: activeTab.url, kind: isCut ? .move : .copy)
        if isCut { cutState = nil }
    }

    func selectAll() {
        if editingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil); return }
        activeTab.selectAll()
    }

    func copyPath(_ urls: [URL]? = nil, nameOnly: Bool = false) {
        let urls = urls ?? (activeTab.selectedURLs.isEmpty ? [activeTab.url] : activeTab.selectedURLs)
        let s = urls.map { nameOnly ? $0.lastPathComponent : $0.path }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        showToast(nameOnly ? "Copied name" : "Copied path", symbol: "link")
    }

    // MARK: Drops

    func handleDrop(_ urls: [URL], into dest: URL) -> Bool {
        let urls = urls.filter { $0.isFileURL }
        guard !urls.isEmpty else { return false }
        let flags = NSEvent.modifierFlags
        let kind: TransferKind
        let drag = Pref.value(Pref.dragDefault, DragDefault.automatic)
        if flags.contains(.option) {
            kind = .copy
        } else if flags.contains(.command) {
            kind = .move
        } else if drag != .automatic {
            kind = drag == .copy ? .copy : .move
        } else {
            let dv = (try? dest.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
            let sv = (try? urls[0].resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
            kind = (dv != nil && dv == sv) ? .move : .copy
        }
        transfer(urls, to: dest, kind: kind)
        return true
    }

    // MARK: System integration

    func revealInFinder(_ urls: [URL]? = nil) {
        let urls = urls ?? (activeTab.selectedURLs.isEmpty ? [activeTab.url] : activeTab.selectedURLs)
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openTerminal(at url: URL? = nil) {
        var dir = url ?? activeTab.url
        if let u = url, !(FileItem(url: u)?.isDirectory ?? true) { dir = u.deletingLastPathComponent() }
        let chosen = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Pref.string(Pref.terminalApp))
        guard let term = chosen ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([dir], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Opens the selected files in the text editor chosen in Settings › Advanced.
    func edit(_ urls: [URL]? = nil) {
        let files = (urls.map { u in u.compactMap { FileItem(url: $0) } } ?? activeTab.selectedItems).filter { !$0.isDirectory }
        guard !files.isEmpty else { NSSound.beep(); return }
        let chosen = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Pref.string(Pref.editorApp))
        guard let editor = chosen ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
        NSWorkspace.shared.open(files.map(\.url), withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func getInfo() {
        withAnimation { showInspector.toggle() }
    }

    func calculateSizes() {
        let tab = activeTab
        let sel = Set(tab.selectedItems.filter(\.isDirectory).map(\.url))
        tab.calculateFolderSizes(only: sel.isEmpty ? nil : sel)
        showToast("Calculating folder sizes…", symbol: "chart.pie.fill")
    }

    // MARK: Keyboard

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard let w = NSApp.keyWindow else { return false }
        let isQL = w is QLPreviewPanel
        guard w === mainWindow || isQL, w.attachedSheet == nil, !showPalette, renameTarget == nil, !showBatchRename else { return false }
        // While typing in a text field, plain keys belong to the field; menu shortcuts still work through the menu bar.
        if !isQL, w.firstResponder is NSText { return false }
        guard let combo = KeyCombo(event: e), let action = keymap.action(for: combo) else { return false }
        if isQL && action != .quickLook { return false }
        perform(action)
        return true
    }

    /// Runs a bindable command. Used by menus, the key handler, the function bar and the palette.
    func perform(_ a: ShortcutAction) {
        switch a {
        case .open: openSelection()
        case .edit: edit()
        case .quickLook: toggleQuickLook()
        case .rename: if let i = activeTab.selectedItems.first { renameTarget = i }
        case .batchRename: showBatchRename = true
        case .newFolder: newFolder()
        case .newFile: newFile()
        case .duplicate: duplicate()
        case .compress: compress()
        case .trash: requestTrash()
        case .deleteImmediately: requestDeleteImmediately()
        case .copyPath: copyPath()
        case .calcSizes: calculateSizes()
        case .copyToOther: copyToOther()
        case .moveToOther: moveToOther()
        case .back: activeTab.goBack()
        case .forward: activeTab.goForward()
        case .up: activeTab.goUp()
        case .goToFolder: editPathToken += 1
        case .home: go(to: FileManager.default.homeDirectoryForCurrentUser)
        case .refresh: refreshAll()
        case .newTab: newTab()
        case .closeTab:
            // ⌘W in another window (Settings, Quick Look) closes that window, not a tab.
            if let w = NSApp.keyWindow, w !== mainWindow { w.performClose(nil) } else { closeTab() }
        case .nextTab: activePane.selectTab(offset: 1)
        case .previousTab: activePane.selectTab(offset: -1)
        case .switchPane: switchPane()
        case .swapPanes: swapPanes()
        case .sameFolder: sameFolderInOtherPane()
        case .compare: compareFolders()
        case .palette: showPalette = true
        case .filter: focusFilterToken += 1
        case .toggleHidden: toggleHidden()
        case .flatView: activeTab.setFlatView(!activeTab.flatView)
        case .listView: activeTab.viewMode = .list
        case .iconView: activeTab.viewMode = .icons
        case .inspector: getInfo()
        case .terminal: openTerminal()
        }
    }

    /// Display string for an action's first shortcut (for the palette and function bar).
    func shortcutLabel(_ a: ShortcutAction) -> String? { keymap.combos(a).first?.display }

    // MARK: Command palette

    func paletteCommands() -> [PaletteCommand] {
        var c: [PaletteCommand] = ShortcutAction.allCases.map { a in
            let title: String = switch a {
            case .flatView: activeTab.flatView ? "Exit Flat View" : "Flat View (show all files in subfolders)"
            case .toggleHidden: showHidden ? "Hide Hidden Files" : "Show Hidden Files"
            case .compare: "Compare Folders (select differences)"
            case .rename, .batchRename, .goToFolder, .deleteImmediately: a.title + "…"
            default: a.title
            }
            return PaletteCommand(id: a.rawValue, title: title, symbol: a.symbol, shortcut: shortcutLabel(a)) { [unowned self] in perform(a) }
        }
        .filter { $0.id != ShortcutAction.palette.rawValue }
        c += [
            .init(id: "selectall", title: "Select All", symbol: "checkmark.circle", shortcut: "⌘A") { [unowned self] in activeTab.selectAll() },
            .init(id: "invert", title: "Invert Selection", symbol: "circle.lefthalf.filled", shortcut: "⇧⌘I") { [unowned self] in activeTab.invertSelection() },
            .init(id: "undo", title: "Undo Last File Operation", symbol: "arrow.uturn.backward", shortcut: "⌘Z") { [unowned self] in undo() },
            .init(id: "finder", title: "Reveal in Finder", symbol: "macwindow") { [unowned self] in revealInFinder() },
            .init(id: "fav", title: "Add Current Folder to Favorites", symbol: "star") { [unowned self] in addFavorite(activeTab.url) },
            .init(id: "settings", title: "Settings…", symbol: "gearshape", shortcut: "⌘,") { AppModel.openSettings() },
        ]
        for l in Layout.allCases {
            c.append(.init(id: "layout.\(l.rawValue)", title: "Layout: \(l.title)", symbol: l.symbol) { [unowned self] in withAnimation { layout = l } })
        }
        for m in ViewMode.allCases {
            c.append(.init(id: "view.\(m.rawValue)", title: "View as \(m.title)", symbol: m.symbol) { [unowned self] in activeTab.viewMode = m })
        }
        for f in favorites {
            c.append(.init(id: "fav.\(f.path)", title: f.displayName, subtitle: f.abbreviatedPath, symbol: "star.fill", category: "Favorite") { [unowned self] in go(to: f) })
        }
        for r in recents where !favorites.contains(r) {
            c.append(.init(id: "recent.\(r.path)", title: r.displayName, subtitle: r.abbreviatedPath, symbol: "clock", category: "Recent") { [unowned self] in go(to: r) })
        }
        for i in activeTab.visible where i.isDirectory {
            c.append(.init(id: "sub.\(i.url.path)", title: i.name, subtitle: i.url.abbreviatedPath, symbol: "folder", category: "Folder") { [unowned self] in go(to: i.navigationURL) })
        }
        return c
    }
}
