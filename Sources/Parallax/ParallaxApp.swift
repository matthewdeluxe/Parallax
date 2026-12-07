import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        _ = ServerStore.shared
        Pref.register()
        Pref.value(Pref.appearance, AppearanceMode.system).apply()
        DebugHooks.run()
        MainActor.assumeIsolated { Updates.shared.start() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = MainActor.assumeIsolated { TransferQueue.shared.activeJobs.count }
        guard active > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit with \(active) transfer\(active == 1 ? "" : "s") in progress?"
        alert.informativeText = "Unfinished transfers stop when Parallax quits. You can start them again later."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main
struct ParallaxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    var body: some Scene {
        Window("Parallax", id: "main") {
            MainView()
                .environment(app)
                .frame(minWidth: 960, minHeight: 580)
        }
        .defaultSize(width: 1380, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(app: app)
            UpdateAndHelpCommands()
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

struct AppCommands: Commands {
    let app: AppModel

    /// A menu item for a bindable command, using its current shortcut from the keymap.
    private func item(_ a: ShortcutAction, _ title: String? = nil) -> some View {
        Button(title ?? a.title) { app.perform(a) }
            .keyboardShortcut(app.keymap.menuShortcut(a))
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newTab)
            item(.newFolder)
            item(.newFile)
            Divider()
            item(.open)
            item(.edit)
            item(.quickLook)
            item(.inspector, "Get Info")
            Divider()
            item(.duplicate)
            item(.compress)
            item(.rename, "Rename")
            item(.batchRename, "Batch Rename…")
            Divider()
            item(.trash)
            item(.deleteImmediately, "Delete Immediately…")
        }
        CommandGroup(replacing: .saveItem) {
            item(.closeTab)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(app.undoMenuTitle) { app.undo() }.keyboardShortcut("z")
            Button(app.redoMenuTitle) { app.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("Undo History…") { app.showUndoHistory.toggle() }.keyboardShortcut("z", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { app.copy(cut: true) }.keyboardShortcut("x")
            Button("Copy") { app.copy() }.keyboardShortcut("c")
            Button("Paste") { app.paste() }.keyboardShortcut("v")
            Button("Select All") { app.selectAll() }.keyboardShortcut("a")
            Button("Invert Selection") { app.activeTab.invertSelection() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            item(.copyPath)
            Button("Copy Name") { app.copyPath(nameOnly: true) }
        }
        CommandGroup(before: .toolbar) {
            item(.palette, "Command Palette…")
            Divider()
            item(.listView, "as List")
            item(.iconView, "as Icons")
            item(.flatView, app.activeTab.flatView ? "Exit Flat View" : "Flat View")
            Divider()
            ForEach(Array(AppModel.Layout.allCases.enumerated()), id: \.element) { idx, l in
                Button(l.title) { withAnimation { app.layout = l } }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: [.command, .option])
            }
            Divider()
            Button(app.showTerminal ? "Hide Terminal" : "Show Terminal") { app.toggleTerminal() }
                .keyboardShortcut("`", modifiers: .control)
            item(.toggleHidden, app.showHidden ? "Hide Hidden Files" : "Show Hidden Files")
            item(.filter)
            item(.calcSizes)
            item(.refresh)
            Divider()
        }
        CommandMenu("Go") {
            item(.back)
            item(.forward)
            item(.up)
            Divider()
            let home = FileManager.default.homeDirectoryForCurrentUser
            item(.home)
            Button("Desktop") { app.go(to: home.appendingPathComponent("Desktop")) }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Documents") { app.go(to: home.appendingPathComponent("Documents")) }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Downloads") { app.go(to: home.appendingPathComponent("Downloads")) }.keyboardShortcut("l", modifiers: [.command, .option])
            Button("Applications") { app.go(to: URL(fileURLWithPath: "/Applications")) }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Computer") { app.go(to: URL(fileURLWithPath: "/")) }.keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Menu("Servers") {
                ForEach(ServerStore.shared.servers) { srv in
                    Button(srv.displayName) { app.connect(srv) }
                }
                if !ServerStore.shared.servers.isEmpty { Divider() }
                Button("Add Server…") { app.addServer() }
                Button("Connect Dropbox…") { app.addServer(.dropbox) }
                Button("Connect OneDrive…") { app.addServer(.onedrive) }
            }
            Button("Add Server…") { app.addServer() }.keyboardShortcut("k", modifiers: [.command, .control])
            Button("Show Transfers") { TransferQueue.shared.showPanel = true }
            Divider()
            item(.goToFolder, "Go to Folder…")
            Divider()
            item(.nextTab)
            item(.previousTab)
        }
        CommandMenu("Workspaces") {
            let saved = WorkspaceStore.shared.all
            ForEach(Array(saved.enumerated()), id: \.element.id) { i, w in
                if i < 9 {
                    Button(w.name) { app.apply(w) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .control])
                } else {
                    Button(w.name) { app.apply(w) }
                }
            }
            if !saved.isEmpty { Divider() }
            Button("Save Workspace…") { app.showSaveWorkspace = true }.keyboardShortcut("s", modifiers: [.command, .control])
            Button("Manage Workspaces…") {
                UserDefaults.standard.set(SettingsTab.workspaces.rawValue, forKey: "settingsTab")
                AppModel.openSettings()
            }
        }
        CommandMenu("Tools") {
            item(.search, "Search…")
            item(.diskUsage, "Disk Usage…")
            item(.findDuplicates, "Find Duplicates…")
            Divider()
            item(.linkPanes, app.linkedPanes ? "Unlink Panes" : "Link Panes")
            Divider()
            let commands = CommandStore.shared.enabled
            ForEach(commands) { c in Button(c.name) { app.run(c) } }
            if !commands.isEmpty { Divider() }
            Button("Edit Commands…") {
                UserDefaults.standard.set(SettingsTab.commands.rawValue, forKey: "settingsTab")
                AppModel.openSettings()
            }
        }
        CommandMenu("Pane") {
            item(.switchPane)
            item(.swapPanes)
            item(.sameFolder)
            item(.compare)
            Divider()
            item(.copyToOther)
            item(.moveToOther)
            Button("Synchronize Folders…") { app.startSync() }
            Divider()
            item(.terminal)
            Button("Add Current Folder to Favorites") { app.addFavorite(app.activeTab.url) }.keyboardShortcut("b", modifiers: [.command, .control])
            Button("Reveal in Finder") { app.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift, .option])
        }
    }
}

/// Check for Updates, and the Help menu.
struct UpdateAndHelpCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton()
        }
        CommandGroup(replacing: .help) {
            Button("Parallax on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/matthewdeluxe/Parallax")!) }
            Button("Release Notes") { NSWorkspace.shared.open(URL(string: "https://github.com/matthewdeluxe/Parallax/releases")!) }
            Button("Report a Problem…") { NSWorkspace.shared.open(URL(string: "https://github.com/matthewdeluxe/Parallax/issues/new")!) }
            Divider()
            Button("Acknowledgements") {
                if let u = Bundle.main.url(forResource: "Acknowledgements", withExtension: "md") { NSWorkspace.shared.open(u) }
            }
            .disabled(Bundle.main.url(forResource: "Acknowledgements", withExtension: "md") == nil)
        }
    }
}
