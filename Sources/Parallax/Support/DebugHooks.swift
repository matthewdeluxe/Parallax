import AppKit

/// Developer-only hooks, driven by environment variables. They do nothing in normal use.
///
/// - `PARALLAX_SNAPSHOT=/path.png` — writes a snapshot of the main window after launch.
/// - `PARALLAX_SETTINGS_SNAPSHOT=/dir` — opens Settings and writes `settings-<tab>.png` for every tab.
/// - `PARALLAX_PRESET=opus|commander|finder` — applies a keyboard preset at launch.
/// - `PARALLAX_MENUDUMP=1` — prints every menu item's shortcut to stdout.
/// - `PARALLAX_HIDE_HOME=1` — leaves the home folder out of the sidebar tree (for screenshots).
/// - `PARALLAX_TERMINAL="command"` — opens the terminal drawer and runs a command in it.
/// - `PARALLAX_TOOL=disk|dupes|search:words` — opens Disk Usage, Find Duplicates (and runs it) or a search, for the active pane.
/// - `PARALLAX_TOOL=rename:name|edit:name|sync2|history` — inline rename, the text editor with an unsaved change,
///   two-way sync between the panes, or a few file operations followed by the undo history.
/// - `PARALLAX_LEFT=/path`, `PARALLAX_RIGHT=/path` — point a pane somewhere; `/a/b.zip/inner` opens inside the archive.
@MainActor
enum DebugHooks {
    nonisolated static var hideHome: Bool { ProcessInfo.processInfo.environment["PARALLAX_HIDE_HOME"] != nil }

    static func run() {
        let env = ProcessInfo.processInfo.environment
        RemoteSelfTest.runIfRequested()
        ArchiveSelfTest.runIfRequested()
        WorkspaceSelfTest.runIfRequested()
        TerminalSelfTest.runIfRequested()
        ToolsSelfTest.runIfRequested()
        PolishSelfTest.runIfRequested()
        DragSelectSelfTest.runIfRequested()
        if let p = env["PARALLAX_PRESET"], let preset = KeymapPreset(rawValue: p) {
            AppModel.current?.keymap.apply(preset)
        }
        for (key, side) in [("PARALLAX_LEFT", Pane.Side.left), ("PARALLAX_RIGHT", .right)] {
            guard let path = env[key], let app = AppModel.current else { continue }
            app.pane(side).tab.navigate(to: location(path))
            if let v = env[key + "_VIEW"].flatMap(ViewMode.init(rawValue:)) { app.pane(side).tab.viewMode = v }
        }
        if let cmd = env["PARALLAX_TERMINAL"], let app = AppModel.current {
            after(0.8) {
                app.toggleTerminal()
                after(1.2) { if !cmd.isEmpty { TerminalSession.shared.send(cmd + "\r") } }
            }
        }
        if let tool = env["PARALLAX_TOOL"], let app = AppModel.current {
            after(1.2) {
                if tool == "disk" { app.showDiskUsage() }
                else if tool == "dupes" { app.findDuplicates() }
                else if tool.hasPrefix("rename:") {
                    if let i = app.activeTab.items.first(where: { $0.name == String(tool.dropFirst(7)) }) { app.beginRename(i) }
                }
                else if tool.hasPrefix("edit:") {
                    // Opens the Inspector's editor on a file with an unsaved line added.
                    if let i = app.activeTab.items.first(where: { $0.name == String(tool.dropFirst(5)) }) {
                        app.activeTab.setSelection([i.url])
                        let text = (try? String(contentsOf: i.url, encoding: .utf8)) ?? ""
                        app.textDrafts[i.url] = text + "\n## Next steps\n- Ship the new landing page\n"
                        app.showInspector = true
                    }
                }
                else if tool == "sync2" {
                    UserDefaults.standard.set(SyncMode.twoWay.rawValue, forKey: "syncMode")
                    app.startSync()
                }
                else if tool == "history" { demoHistory(app) }
                else if tool.hasPrefix("search:"), let scope = app.activeTab.url.localFolder {
                    app.runSearch(SearchSpec(query: String(tool.dropFirst(7)), scope: scope, direct: true), in: app.activeTab)
                }
            }
        }
        if env["PARALLAX_DEMO_SERVERS"] != nil { demoServers(show: env["PARALLAX_SHOW"]) }
        if let dir = env["PARALLAX_SNAPSHOT_ALL"] {
            after(Double(env["PARALLAX_SNAPSHOT_DELAY"] ?? "") ?? 6) {
                for (i, w) in NSApp.windows.filter({ $0.isVisible }).enumerated() {
                    snapshot(w, to: "\(dir)/window-\(i)-\(type(of: w)).png")
                }
            }
        }
        if let path = env["PARALLAX_SNAPSHOT"] {
            after(3.5) {
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.title != "" && !($0 is NSPanel) }) { snapshot(w, to: path) }
            }
        }
        if env["PARALLAX_MENUDUMP"] != nil {
            after(2.5) {
                dumpMenu(NSApp.mainMenu, depth: 0); fflush(stdout)
            }
        }
        if let dir = env["PARALLAX_SETTINGS_SNAPSHOT"] {
            after(2) {
                AppModel.openSettings()
                let tabs = SettingsTab.allCases
                for (i, tab) in tabs.enumerated() {
                    after(1.0 + Double(i) * 1.4) {
                        UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
                    }
                    after(1.9 + Double(i) * 1.4) {
                        if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== AppModel.current?.mainWindow && !($0 is NSPanel) && $0.frame.width < 1000 }) {
                            snapshot(w, to: "\(dir)/settings-\(tab.rawValue).png")
                        }
                    }
                }
            }
        }
    }

    /// A path, where a component ending in .zip continues inside that archive.
    static func location(_ path: String) -> URL {
        if let r = path.range(of: ".zip", options: .caseInsensitive), r.upperBound == path.endIndex || path[r.upperBound] == "/" {
            let archive = URL(fileURLWithPath: String(path[..<r.upperBound]))
            return RemoteURL.make(ArchiveRegistry.id(for: archive), String(path[r.upperBound...]))
        }
        return URL(fileURLWithPath: path)
    }

    /// Seeds the local test servers (see the Phase 2 notes) and opens one in the right pane.
    /// `PARALLAX_SHOW=transfers|editor|sync|inspector` opens that UI afterwards.
    private static func demoServers(show: String?) {
        guard let app = AppModel.current else { return }
        let store = ServerStore.shared
        func add(_ name: String, _ kind: RemoteKind, _ port: Int, _ user: String, _ pass: String, _ path: String) -> RemoteServer {
            if let s = store.servers.first(where: { $0.name == name }) { return s }
            var s = RemoteServer()
            s.name = name; s.kind = kind; s.host = "127.0.0.1"; s.port = port; s.user = user
            s.useTLS = false; s.initialPath = path
            store.save(s, password: pass)
            return s
        }
        let sftp = add("Studio Web Server", .sftp, 2222, "px", "secret", "/")
        _ = add("Team NAS (WebDAV)", .webdav, 8081, "px", "secret", "/")
        _ = add("Media Bucket", .s3, 5001, "testing", "testing", "/")
        after(0.8) {
            app.layout = .dual
            app.left.tab.navigate(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
            app.right.tab.navigate(to: sftp.startURL)
            app.activeSide = .right
        }
        guard let show else { return }
        after(3) {
            switch show {
            case "transfers":
                let big = FileManager.default.temporaryDirectory.appendingPathComponent("Final Cut Export.mov")
                FileManager.default.createFile(atPath: big.path, contents: nil)
                if let h = try? FileHandle(forWritingTo: big) { try? h.truncate(atOffset: 400_000_000); try? h.close() }
                app.transfer([big], to: sftp.url("/Backups"), kind: .copy)
                after(1.2) { if let j = TransferQueue.shared.jobs.first { TransferQueue.shared.pause(j) } }
                app.transfer([URL(fileURLWithPath: "/etc/hosts")], to: sftp.url("/Website"), kind: .copy)
                app.transfer([URL(fileURLWithPath: "/etc/shells")], to: sftp.url("/missing/folder"), kind: .copy)
                after(1.5) { TransferQueue.shared.showPanel = true }
            case "editor":
                app.editServer(sftp)
            case "sync":
                app.left.tab.navigate(to: FileManager.default.temporaryDirectory)
                app.activeSide = .left
                after(1) { app.startSync() }
            case "inspector":
                app.showInspector = true
                after(0.6) {
                    if let i = app.right.tab.items.first(where: { $0.name == "Photos" }) { app.right.tab.setSelection([i.url]) }
                }
            default: break
            }
        }
    }

    /// Renames, copies, trashes and undoes a few things in the active pane, then shows the history.
    static func demoHistory(_ app: AppModel) {
        let tab = app.activeTab
        func item(_ n: String) -> FileItem? { tab.items.first { $0.name == n } }
        if let i = item("notes.txt") { _ = app.rename(i, to: "meeting notes.txt") }
        after(0.5) {
            if let i = item("styles.css") { app.duplicate([i.url]) }
            after(0.8) {
                if let i = item("old-banner.png") { app.trash([i.url]) }
                after(0.5) {
                    if let i = item("draft.md") { _ = app.rename(i, to: "launch-plan.md") }
                    after(0.5) {
                        app.undo()
                        after(0.8) { app.showUndoHistory = true }
                    }
                }
            }
        }
    }

    private static func after(_ s: Double, _ f: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
    }

    static func snapshot(_ w: NSWindow, to path: String) {
        guard let view = w.contentView?.superview ?? w.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func dumpMenu(_ menu: NSMenu?, depth: Int) {
        guard let menu else { return }
        for item in menu.items where !item.isSeparatorItem {
            var key = item.keyEquivalent
            if let scalar = key.unicodeScalars.first, scalar.value >= 0xF704, scalar.value <= 0xF70F {
                key = "F\(scalar.value - 0xF704 + 1)"
            }
            let m = item.keyEquivalentModifierMask
            let mods = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
            print(String(repeating: "  ", count: depth) + item.title + (key.isEmpty ? "" : "\t[\(mods)\(key)]"))
            if depth == 0 { dumpMenu(item.submenu, depth: 1) }
        }
    }
}
