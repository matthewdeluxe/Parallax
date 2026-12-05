import AppKit

/// Developer-only hooks, driven by environment variables. They do nothing in normal use.
///
/// - `PARALLAX_SNAPSHOT=/path.png` — writes a snapshot of the main window after launch.
/// - `PARALLAX_SETTINGS_SNAPSHOT=/dir` — opens Settings and writes `settings-<tab>.png` for every tab.
/// - `PARALLAX_PRESET=opus|commander|finder` — applies a keyboard preset at launch.
/// - `PARALLAX_MENUDUMP=1` — prints every menu item's shortcut to stdout.
@MainActor
enum DebugHooks {
    static func run() {
        let env = ProcessInfo.processInfo.environment
        if let p = env["PARALLAX_PRESET"], let preset = KeymapPreset(rawValue: p) {
            AppModel.current?.keymap.apply(preset)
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
