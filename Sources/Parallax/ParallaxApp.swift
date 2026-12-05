import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Debug: PARALLAX_SNAPSHOT=/path.png writes a snapshot of the main window after launch.
        if let path = ProcessInfo.processInfo.environment["PARALLAX_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                      let view = w.contentView?.superview ?? w.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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
        .commands { AppCommands(app: app) }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

private func fkey(_ n: Int) -> KeyEquivalent {
    KeyEquivalent(Character(UnicodeScalar(UInt32(NSF1FunctionKey + n - 1))!))
}

struct AppCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { app.newTab() }.keyboardShortcut("t")
            Button("New Folder") { app.newFolder() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Empty File") { app.newFile() }.keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Open") { app.openSelection() }.keyboardShortcut(.downArrow)
            Button("Quick Look") { app.toggleQuickLook() }.keyboardShortcut("y")
            Button("Get Info") { app.getInfo() }.keyboardShortcut("i")
            Divider()
            Button("Duplicate") { app.duplicate() }.keyboardShortcut("d")
            Button("Compress") { app.compress() }
            Button("Rename…") { if let i = app.activeTab.selectedItems.first { app.renameTarget = i } }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Batch Rename…") { app.showBatchRename = true }.keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Move to Trash") { app.trash() }.keyboardShortcut(.delete)
            Button("Delete Immediately…") { app.requestDeleteImmediately() }.keyboardShortcut(.delete, modifiers: [.command, .option])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { app.closeTab() }.keyboardShortcut("w")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { app.undo() }.keyboardShortcut("z")
            Button("Redo") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { app.copy(cut: true) }.keyboardShortcut("x")
            Button("Copy") { app.copy() }.keyboardShortcut("c")
            Button("Paste") { app.paste() }.keyboardShortcut("v")
            Button("Select All") { app.selectAll() }.keyboardShortcut("a")
            Button("Invert Selection") { app.activeTab.invertSelection() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Button("Copy Path") { app.copyPath() }.keyboardShortcut("p", modifiers: [.command, .option])
            Button("Copy Name") { app.copyPath(nameOnly: true) }
        }
        CommandGroup(before: .toolbar) {
            Button("Command Palette…") { app.showPalette = true }.keyboardShortcut("k")
            Divider()
            Button("as List") { app.activeTab.viewMode = .list }.keyboardShortcut("1")
            Button("as Icons") { app.activeTab.viewMode = .icons }.keyboardShortcut("2")
            Button(app.activeTab.flatView ? "Exit Flat View" : "Flat View") { app.activeTab.setFlatView(!app.activeTab.flatView) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
            ForEach(Array(AppModel.Layout.allCases.enumerated()), id: \.element) { idx, l in
                Button(l.title) { withAnimation { app.layout = l } }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: [.command, .option])
            }
            Divider()
            Button(app.showHidden ? "Hide Hidden Files" : "Show Hidden Files") { app.toggleHidden() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("Filter Items") { app.focusFilterToken += 1 }.keyboardShortcut("f")
            Button("Calculate Folder Sizes") { app.calculateSizes() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("Refresh") { app.refreshAll() }.keyboardShortcut("r")
            Divider()
        }
        CommandMenu("Go") {
            Button("Back") { app.activeTab.goBack() }.keyboardShortcut("[")
            Button("Forward") { app.activeTab.goForward() }.keyboardShortcut("]")
            Button("Enclosing Folder") { app.activeTab.goUp() }.keyboardShortcut(.upArrow)
            Divider()
            let home = FileManager.default.homeDirectoryForCurrentUser
            Button("Home") { app.go(to: home) }.keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Desktop") { app.go(to: home.appendingPathComponent("Desktop")) }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Documents") { app.go(to: home.appendingPathComponent("Documents")) }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Downloads") { app.go(to: home.appendingPathComponent("Downloads")) }.keyboardShortcut("l", modifiers: [.command, .option])
            Button("Applications") { app.go(to: URL(fileURLWithPath: "/Applications")) }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Computer") { app.go(to: URL(fileURLWithPath: "/")) }.keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Go to Folder…") { app.editPathToken += 1 }.keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Next Tab") { app.activePane.selectTab(offset: 1) }.keyboardShortcut("}", modifiers: [.command, .shift])
            Button("Previous Tab") { app.activePane.selectTab(offset: -1) }.keyboardShortcut("{", modifiers: [.command, .shift])
        }
        CommandMenu("Pane") {
            Button("Switch Active Pane  (Tab)") { app.switchPane() }
            Button("Swap Panes") { app.swapPanes() }.keyboardShortcut("u")
            Button("Same Folder in Other Pane") { app.sameFolderInOtherPane() }.keyboardShortcut("=")
            Button("Compare Folders") { app.compareFolders() }.keyboardShortcut("c", modifiers: [.command, .option])
            Divider()
            Button("Rename") { if let i = app.activeTab.selectedItems.first { app.renameTarget = i } }.keyboardShortcut(fkey(2), modifiers: [])
            Button("Quick Look") { app.toggleQuickLook() }.keyboardShortcut(fkey(3), modifiers: [])
            Button("Open") { app.openSelection() }.keyboardShortcut(fkey(4), modifiers: [])
            Button("Copy to Other Pane") { app.copyToOther() }.keyboardShortcut(fkey(5), modifiers: [])
            Button("Move to Other Pane") { app.moveToOther() }.keyboardShortcut(fkey(6), modifiers: [])
            Button("New Folder") { app.newFolder() }.keyboardShortcut(fkey(7), modifiers: [])
            Button("Move to Trash") { app.trash() }.keyboardShortcut(fkey(8), modifiers: [])
            Button("Open Terminal Here") { app.openTerminal() }.keyboardShortcut(fkey(9), modifiers: [])
            Divider()
            Button("Add Current Folder to Favorites") { app.addFavorite(app.activeTab.url) }.keyboardShortcut("b", modifiers: [.command, .control])
            Button("Reveal in Finder") { app.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift, .option])
        }
    }
}
