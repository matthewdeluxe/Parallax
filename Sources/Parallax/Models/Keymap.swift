import AppKit
import SwiftUI

/// Every command that can be bound to a keyboard shortcut.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    // Files
    case open, edit, quickLook, rename, batchRename, newFolder, newFile, duplicate, compress, trash, deleteImmediately, copyPath, calcSizes
    // Transfers
    case copyToOther, moveToOther
    // Navigation
    case back, forward, up, goToFolder, home, refresh, newTab, closeTab, nextTab, previousTab
    // Panes
    case switchPane, swapPanes, sameFolder, compare
    // View
    case palette, filter, toggleHidden, flatView, listView, iconView, inspector, terminal
    // Tools
    case search, diskUsage, findDuplicates, linkPanes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: "Open"
        case .edit: "Edit in Text Editor"
        case .quickLook: "Quick Look"
        case .rename: "Rename"
        case .batchRename: "Batch Rename"
        case .newFolder: "New Folder"
        case .newFile: "New Empty File"
        case .duplicate: "Duplicate"
        case .compress: "Compress"
        case .trash: "Move to Trash"
        case .deleteImmediately: "Delete Immediately"
        case .copyPath: "Copy Path"
        case .calcSizes: "Calculate Folder Sizes"
        case .copyToOther: "Copy to Other Pane"
        case .moveToOther: "Move to Other Pane"
        case .back: "Back"
        case .forward: "Forward"
        case .up: "Enclosing Folder"
        case .goToFolder: "Go to Folder"
        case .home: "Home"
        case .refresh: "Refresh"
        case .newTab: "New Tab"
        case .closeTab: "Close Tab"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .switchPane: "Switch Active Pane"
        case .swapPanes: "Swap Panes"
        case .sameFolder: "Same Folder in Other Pane"
        case .compare: "Compare Folders"
        case .palette: "Command Palette"
        case .filter: "Filter Items"
        case .toggleHidden: "Show/Hide Hidden Files"
        case .flatView: "Flat View"
        case .listView: "View as List"
        case .iconView: "View as Icons"
        case .inspector: "Inspector"
        case .terminal: "Open Terminal Here"
        case .search: "Search"
        case .diskUsage: "Disk Usage"
        case .findDuplicates: "Find Duplicates"
        case .linkPanes: "Link Panes"
        }
    }

    var symbol: String {
        switch self {
        case .open: "arrow.up.forward.app"
        case .edit: "pencil.line"
        case .quickLook: "eye"
        case .rename: "character.cursor.ibeam"
        case .batchRename: "textformat.abc"
        case .newFolder: "folder.badge.plus"
        case .newFile: "doc.badge.plus"
        case .duplicate: "plus.square.on.square"
        case .compress: "doc.zipper"
        case .trash: "trash"
        case .deleteImmediately: "xmark.bin"
        case .copyPath: "link"
        case .calcSizes: "chart.pie"
        case .copyToOther: "doc.on.doc"
        case .moveToOther: "arrow.right.doc.on.clipboard"
        case .back: "chevron.left"
        case .forward: "chevron.right"
        case .up: "arrow.up"
        case .goToFolder: "arrow.right.circle"
        case .home: "house"
        case .refresh: "arrow.clockwise"
        case .newTab: "plus.square.on.square"
        case .closeTab: "xmark.square"
        case .nextTab: "arrow.right.square"
        case .previousTab: "arrow.left.square"
        case .switchPane: "rectangle.2.swap"
        case .swapPanes: "arrow.left.arrow.right.square"
        case .sameFolder: "equal.square"
        case .compare: "arrow.left.arrow.right"
        case .palette: "command"
        case .filter: "line.3.horizontal.decrease"
        case .toggleHidden: "eye.slash"
        case .flatView: "list.bullet.indent"
        case .listView: "list.bullet"
        case .iconView: "square.grid.2x2"
        case .inspector: "sidebar.right"
        case .terminal: "terminal"
        case .search: "magnifyingglass"
        case .diskUsage: "square.grid.3x3.square"
        case .findDuplicates: "square.on.square.dashed"
        case .linkPanes: "link"
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case files = "Files", transfers = "Transfers", navigation = "Navigation", panes = "Panes", view = "View", tools = "Tools"
        var id: String { rawValue }
    }

    var group: Group {
        switch self {
        case .open, .edit, .quickLook, .rename, .batchRename, .newFolder, .newFile, .duplicate, .compress, .trash, .deleteImmediately, .copyPath, .calcSizes: .files
        case .copyToOther, .moveToOther: .transfers
        case .back, .forward, .up, .goToFolder, .home, .refresh, .newTab, .closeTab, .nextTab, .previousTab: .navigation
        case .switchPane, .swapPanes, .sameFolder, .compare: .panes
        case .palette, .filter, .toggleHidden, .flatView, .listView, .iconView, .inspector, .terminal: .view
        case .search, .diskUsage, .findDuplicates, .linkPanes: .tools
        }
    }
}

/// A key plus modifiers, stored in a layout-independent way.
struct KeyCombo: Codable, Hashable {
    static let cmd = 1, shift = 2, opt = 4, ctrl = 8

    /// Lowercased unshifted character, or a named key: space, return, tab, delete, fwddelete, up, down, left, right, escape, f1…f12.
    var key: String
    var mods: Int = 0

    init(_ key: String, _ mods: Int = 0) { self.key = key; self.mods = mods }

    var isFunctionKey: Bool { key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil }

    /// Plain keys (Space, Return, ⌫…) are handled by Parallax's key handler only, so they never steal typing in text fields.
    var isMenuEligible: Bool { mods != 0 || isFunctionKey }

    var display: String {
        var s = ""
        if mods & Self.ctrl != 0 { s += "⌃" }
        if mods & Self.opt != 0 { s += "⌥" }
        if mods & Self.shift != 0 { s += "⇧" }
        if mods & Self.cmd != 0 { s += "⌘" }
        switch key {
        case "space": s += mods == 0 ? "Space" : "Space"
        case "return": s += "↩"
        case "tab": s += "⇥"
        case "delete": s += "⌫"
        case "fwddelete": s += "⌦"
        case "up": s += "↑"
        case "down": s += "↓"
        case "left": s += "←"
        case "right": s += "→"
        case "escape": s += "⎋"
        default: s += isFunctionKey ? key.uppercased() : key.uppercased()
        }
        return s
    }

    var keyEquivalent: KeyEquivalent? {
        switch key {
        case "space": return .space
        case "return": return .return
        case "tab": return .tab
        case "delete": return .delete
        case "fwddelete": return .deleteForward
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "escape": return .escape
        default:
            if isFunctionKey, let n = Int(key.dropFirst()), let scalar = UnicodeScalar(UInt32(NSF1FunctionKey + n - 1)) {
                return KeyEquivalent(Character(scalar))
            }
            return key.count == 1 ? KeyEquivalent(Character(key)) : nil
        }
    }

    var eventModifiers: EventModifiers {
        var m: EventModifiers = []
        if mods & Self.cmd != 0 { m.insert(.command) }
        if mods & Self.shift != 0 { m.insert(.shift) }
        if mods & Self.opt != 0 { m.insert(.option) }
        if mods & Self.ctrl != 0 { m.insert(.control) }
        return m
    }

    var shortcut: KeyboardShortcut? {
        guard isMenuEligible, let k = keyEquivalent else { return nil }
        return KeyboardShortcut(k, modifiers: eventModifiers)
    }

    private static let named: [UInt16: String] = [
        49: "space", 36: "return", 76: "return", 48: "tab", 51: "delete", 117: "fwddelete",
        126: "up", 125: "down", 123: "left", 124: "right", 53: "escape",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]

    init?(event e: NSEvent) {
        let f = e.modifierFlags
        var m = 0
        if f.contains(.command) { m |= Self.cmd }
        if f.contains(.shift) { m |= Self.shift }
        if f.contains(.option) { m |= Self.opt }
        if f.contains(.control) { m |= Self.ctrl }
        mods = m
        if let n = Self.named[e.keyCode] {
            key = n
        } else if let c = e.characters(byApplyingModifiers: [])?.lowercased(), c.count == 1, let scalar = c.unicodeScalars.first, scalar.value >= 32 {
            key = c
        } else {
            return nil
        }
    }

    /// Shortcuts Parallax keeps for standard macOS commands.
    static let reserved: [KeyCombo: String] = [
        KeyCombo("c", cmd): "Copy", KeyCombo("x", cmd): "Cut", KeyCombo("v", cmd): "Paste",
        KeyCombo("a", cmd): "Select All", KeyCombo("z", cmd): "Undo", KeyCombo("z", cmd | shift): "Redo",
        KeyCombo("q", cmd): "Quit", KeyCombo("h", cmd): "Hide", KeyCombo("m", cmd): "Minimize", KeyCombo(",", cmd): "Settings",
    ]
}

enum KeymapPreset: String, CaseIterable, Identifiable {
    case opus, commander, finder
    var id: String { rawValue }
    var title: String {
        switch self {
        case .opus: "Directory Opus"
        case .commander: "Commander"
        case .finder: "Finder"
        }
    }
    var summary: String {
        switch self {
        case .opus: "Function keys for file operations, Tab switches panes, ⌫ goes up, Return opens, Space previews."
        case .commander: "Classic two-panel keys: F3 view, F4 edit, F5 copy, F6 move, ⇧F6 rename, Space sizes folders."
        case .finder: "Finder habits: Return renames, ⌘↓ opens, Space previews, ⌃⇥ cycles tabs, ⌥⇥ switches panes."
        }
    }

    var bindings: [ShortcutAction: [KeyCombo]] {
        typealias K = KeyCombo
        let c = K.cmd, s = K.shift, o = K.opt, ct = K.ctrl
        var b: [ShortcutAction: [KeyCombo]] = [
            .palette: [K("k", c)], .filter: [K("f", c)], .toggleHidden: [K(".", c | s)], .inspector: [K("i", c)],
            .listView: [K("1", c)], .iconView: [K("2", c)], .flatView: [K("f", c | o)],
            .newTab: [K("t", c)], .closeTab: [K("w", c)], .nextTab: [K("]", c | s)], .previousTab: [K("[", c | s)],
            .back: [K("[", c)], .forward: [K("]", c)], .up: [K("up", c)], .goToFolder: [K("g", c | s)], .home: [K("h", c | s)],
            .refresh: [K("r", c)], .newFolder: [K("n", c | s)], .newFile: [K("n", c | o)], .duplicate: [K("d", c)],
            .trash: [K("delete", c)], .deleteImmediately: [K("delete", c | o)], .quickLook: [K("y", c)],
            .copyPath: [K("p", c | o)], .batchRename: [K("r", c | s)], .calcSizes: [K("s", c | o)],
            .compare: [K("c", c | o)], .swapPanes: [K("u", c)], .sameFolder: [K("=", c)], .edit: [K("e", c)],
            .open: [K("down", c)], .rename: [K("r", c | o)], .compress: [], .terminal: [],
            .copyToOther: [], .moveToOther: [], .switchPane: [],
            .search: [K("f", c | s)], .diskUsage: [K("u", c | o)], .findDuplicates: [], .linkPanes: [K("l", c | s)],
        ]
        switch self {
        case .opus:
            b[.switchPane] = [K("tab")]
            b[.open] = [K("return"), K("down", c)]
            b[.up] = [K("delete"), K("up", c)]
            b[.rename] = [K("f2")]
            b[.quickLook] = [K("space"), K("f3")]
            b[.edit] = [K("f4"), K("e", c)]
            b[.copyToOther] = [K("f5")]
            b[.moveToOther] = [K("f6")]
            b[.newFolder] = [K("f7"), K("n", c | s)]
            b[.trash] = [K("f8"), K("delete", c)]
            b[.terminal] = [K("f9")]
        case .commander:
            b[.switchPane] = [K("tab")]
            b[.open] = [K("return"), K("down", c)]
            b[.up] = [K("delete"), K("up", c)]
            b[.quickLook] = [K("f3"), K("y", c)]
            b[.edit] = [K("f4")]
            b[.copyToOther] = [K("f5")]
            b[.moveToOther] = [K("f6")]
            b[.rename] = [K("f6", s)]
            b[.newFolder] = [K("f7")]
            b[.trash] = [K("f8"), K("delete", c)]
            b[.terminal] = [K("f9")]
            b[.calcSizes] = [K("space"), K("s", c | o)]
            b[.compare] = [K("f2", s), K("c", c | o)]
            b[.refresh] = [K("r", c), K("r", ct)]
        case .finder:
            b[.switchPane] = [K("tab", o)]
            b[.open] = [K("down", c), K("o", c)]
            b[.rename] = [K("return")]
            b[.quickLook] = [K("space"), K("y", c)]
            b[.nextTab] = [K("tab", ct), K("]", c | s)]
            b[.previousTab] = [K("tab", ct | s), K("[", c | s)]
            b[.copyToOther] = [K("c", c | ct)]
            b[.moveToOther] = [K("m", c | ct)]
            b[.terminal] = [K("t", c | ct)]
        }
        return b
    }
}

/// The active key bindings: a preset, optionally customized, persisted in UserDefaults.
@Observable @MainActor
final class Keymap {
    private(set) var preset: KeymapPreset
    private(set) var customized: Bool
    private(set) var bindings: [ShortcutAction: [KeyCombo]]

    init() {
        let d = UserDefaults.standard
        let p = KeymapPreset(rawValue: d.string(forKey: "keymapPreset") ?? "") ?? .opus
        preset = p
        if let data = d.data(forKey: "keymap"),
           let saved = try? JSONDecoder().decode([String: [KeyCombo]].self, from: data) {
            var b: [ShortcutAction: [KeyCombo]] = [:]
            for (k, v) in saved { if let a = ShortcutAction(rawValue: k) { b[a] = v } }
            bindings = b
            customized = true
        } else {
            bindings = p.bindings
            customized = false
        }
    }

    func combos(_ a: ShortcutAction) -> [KeyCombo] { bindings[a] ?? [] }

    func menuShortcut(_ a: ShortcutAction) -> KeyboardShortcut? {
        combos(a).first(where: \.isMenuEligible)?.shortcut
    }

    func action(for combo: KeyCombo) -> ShortcutAction? {
        bindings.first { $0.value.contains(combo) }?.key
    }

    /// Another action already using this combo (or a reserved macOS command name).
    func conflict(for combo: KeyCombo, excluding a: ShortcutAction) -> String? {
        if let r = KeyCombo.reserved[combo] { return r }
        return bindings.first { $0.key != a && $0.value.contains(combo) }?.key.title
    }

    func apply(_ p: KeymapPreset) {
        preset = p
        bindings = p.bindings
        customized = false
        UserDefaults.standard.set(p.rawValue, forKey: "keymapPreset")
        UserDefaults.standard.removeObject(forKey: "keymap")
        Self.refreshMenus()
    }

    /// SwiftUI rebuilds menu shortcuts lazily; nudge every menu so new bindings show (and match) right away.
    static func refreshMenus() {
        DispatchQueue.main.async {
            for item in NSApp.mainMenu?.items ?? [] {
                if let m = item.submenu { m.delegate?.menuNeedsUpdate?(m); m.update() }
            }
        }
    }

    func set(_ a: ShortcutAction, _ combos: [KeyCombo]) {
        // A combo can only belong to one action.
        for c in combos { for (k, v) in bindings where k != a && v.contains(c) { bindings[k] = v.filter { $0 != c } } }
        bindings[a] = combos
        customized = true
        save()
        Self.refreshMenus()
    }

    func reloadFromDefaults() {
        let fresh = Keymap()
        preset = fresh.preset
        bindings = fresh.bindings
        customized = fresh.customized
        Self.refreshMenus()
    }

    private func save() {
        let dict = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(dict) { UserDefaults.standard.set(data, forKey: "keymap") }
    }
}
