import AppKit
import SwiftUI

/// Every user preference key, in one place. Views bind with `@AppStorage(Pref.x)`; models read `Pref.value(...)`.
enum Pref {
    // General
    static let startupMode = "startupMode"
    static let startLeft = "startLeft"
    static let startRight = "startRight"
    static let layout = "layout"
    static let folderOpenMode = "folderOpenMode"
    static let restoreSession = "restoreSession" // legacy (pre-1.1), migrated into startupMode

    // Appearance
    static let appearance = "appearance"
    static let accent = "accent"
    static let density = "density"
    static let dateStyle = "dateStyle"
    static let showFunctionBar = "showFunctionBar"
    static let showStatusBar = "showStatusBar"
    static let dimInactivePane = "dimInactivePane"

    // Panes & Lists
    static let foldersFirst = "foldersFirst"
    static let showHiddenDefault = "showHiddenDefault"
    static let defaultViewMode = "defaultViewMode"
    static let mediaFoldersAsIcons = "mediaFoldersAsIcons"
    static let hideSingleTabBar = "hideSingleTabBar"
    static let archivesAsFolders = "archivesAsFolders"
    static let colSize = "col.size", colKind = "col.kind", colModified = "col.modified", colCreated = "col.created", colExt = "col.ext", colGit = "col.git"

    // File operations
    static let conflictDefault = "conflictDefault"
    static let dragDefault = "dragDefault"
    static let confirmTrash = "confirmTrash"
    static let inlineRename = "inlineRename"
    static let gitStatus = "gitStatus"
    static let hideClutter = "hideClutter"
    static let playSounds = "playSounds"

    // Connections
    static let transferConcurrency = "transferConcurrency"
    static let linkExpiry = "linkExpiry"
    static let autoUploadEdits = "autoUploadEdits"
    static let restoreRemoteTabs = "restoreRemoteTabs"

    // Advanced
    static let terminalApp = "terminalApp"
    static let editorApp = "editorApp"
    static let terminalFollow = "terminalFollow"
    static let terminalHeight = "terminalHeight"
    static let terminalFontSize = "terminalFontSize"

    static let defaults: [String: Any] = [
        startupMode: StartupMode.restore.rawValue,
        startLeft: FileManager.default.homeDirectoryForCurrentUser.path,
        startRight: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path,
        folderOpenMode: FolderOpenMode.sameTab.rawValue,
        appearance: AppearanceMode.system.rawValue,
        accent: AccentChoice.system.rawValue,
        density: RowDensity.regular.rawValue,
        dateStyle: DateStyle.relative.rawValue,
        showFunctionBar: true,
        showStatusBar: true,
        dimInactivePane: true,
        foldersFirst: true,
        showHiddenDefault: false,
        defaultViewMode: ViewMode.list.rawValue,
        mediaFoldersAsIcons: true,
        hideSingleTabBar: false,
        archivesAsFolders: true,
        colSize: true, colKind: true, colModified: true, colCreated: false, colExt: false, colGit: true,
        conflictDefault: ConflictDefault.ask.rawValue,
        dragDefault: DragDefault.automatic.rawValue,
        confirmTrash: false,
        inlineRename: true,
        gitStatus: true,
        hideClutter: true,
        playSounds: true,
        transferConcurrency: 3,
        linkExpiry: LinkExpiry.day.rawValue,
        autoUploadEdits: true,
        restoreRemoteTabs: false,
        terminalApp: "com.apple.Terminal",
        editorApp: "com.apple.TextEdit",
        terminalFollow: true,
        terminalHeight: 240.0,
        terminalFontSize: 12.0,
    ]

    /// Keys included in Export / Import / Reset.
    static var exportableKeys: [String] { Array(defaults.keys) + [layout, "keymap", "keymapPreset", "favorites", "remoteServers", WorkspaceStore.key, CommandStore.key] }

    static func register() {
        let d = UserDefaults.standard
        // Migrate the 1.0 "restore session" switch.
        if d.object(forKey: startupMode) == nil, d.object(forKey: restoreSession) != nil {
            d.set(d.bool(forKey: restoreSession) ? StartupMode.restore.rawValue : StartupMode.home.rawValue, forKey: startupMode)
        }
        d.register(defaults: defaults)
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        T(rawValue: string(key)) ?? fallback
    }
}

// MARK: - Option types

protocol PrefOption: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String {
    var title: String { get }
}
extension PrefOption { var id: String { rawValue } }

enum StartupMode: String, PrefOption {
    case restore, home, folders
    var title: String {
        switch self {
        case .restore: "Restore tabs from last time"
        case .home: "Open Home and Downloads"
        case .folders: "Open specific folders"
        }
    }
}

enum FolderOpenMode: String, PrefOption {
    case sameTab, newTab
    var title: String { self == .sameTab ? "In the same tab" : "In a new tab" }
}

enum AppearanceMode: String, PrefOption {
    case system, light, dark
    var title: String { rawValue.capitalized }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    func apply() { NSApp.appearance = nsAppearance }
}

enum AccentChoice: String, PrefOption {
    case system, blue, purple, pink, red, orange, yellow, green, teal, graphite
    var title: String { self == .system ? "System" : rawValue.capitalized }
    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: Color(red: 0.0, green: 0.48, blue: 1.0)
        case .purple: Color(red: 0.58, green: 0.33, blue: 0.94)
        case .pink: Color(red: 0.97, green: 0.31, blue: 0.62)
        case .red: Color(red: 0.95, green: 0.27, blue: 0.27)
        case .orange: Color(red: 0.98, green: 0.52, blue: 0.13)
        case .yellow: Color(red: 0.96, green: 0.74, blue: 0.0)
        case .green: Color(red: 0.24, green: 0.72, blue: 0.33)
        case .teal: Color(red: 0.12, green: 0.70, blue: 0.72)
        case .graphite: Color(white: 0.55)
        }
    }
}

enum RowDensity: String, PrefOption {
    case compact, regular, roomy
    var title: String { rawValue.capitalized }
    var iconSize: CGFloat { switch self { case .compact: 15; case .regular: 17; case .roomy: 22 } }
    var padding: CGFloat { switch self { case .compact: 0; case .regular: 1; case .roomy: 5 } }
    var fontSize: CGFloat { switch self { case .compact: 12; case .regular: 13; case .roomy: 13.5 } }
}

enum DateStyle: String, PrefOption {
    case relative, absolute, compact, iso
    var title: String {
        switch self {
        case .relative: "Relative (Today at 3:15 PM)"
        case .absolute: "Full (Dec 5, 2026 at 3:15 PM)"
        case .compact: "Compact (12/5/26, 3:15 PM)"
        case .iso: "ISO 8601 (2026-12-05 15:15)"
        }
    }
}

enum ConflictDefault: String, PrefOption {
    case ask, keepBoth, replace, skip
    var title: String {
        switch self {
        case .ask: "Ask every time"
        case .keepBoth: "Keep both"
        case .replace: "Replace (old item goes to Trash)"
        case .skip: "Skip"
        }
    }
    var policy: ConflictPolicy? {
        switch self {
        case .ask: nil
        case .keepBoth: .keepBoth
        case .replace: .replace
        case .skip: .skip
        }
    }
}

enum DragDefault: String, PrefOption {
    case automatic, copy, move
    var title: String {
        switch self {
        case .automatic: "Like Finder (move on same disk, copy across disks)"
        case .copy: "Always copy"
        case .move: "Always move"
        }
    }
}

enum LinkExpiry: String, PrefOption {
    case hour, day, week
    var title: String {
        switch self {
        case .hour: "1 hour"
        case .day: "1 day"
        case .week: "7 days (the S3 maximum)"
        }
    }
    var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .day: 86_400
        case .week: 604_800
        }
    }
}

/// A helper application the user can choose (terminal or editor). Only installed ones are offered.
struct HelperApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    var isInstalled: Bool { url != nil }

    static let terminals: [HelperApp] = [
        .init(bundleID: "com.apple.Terminal", name: "Terminal"),
        .init(bundleID: "com.googlecode.iterm2", name: "iTerm"),
        .init(bundleID: "dev.warp.Warp-Stable", name: "Warp"),
        .init(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
        .init(bundleID: "net.kovidgoyal.kitty", name: "kitty"),
        .init(bundleID: "org.alacritty", name: "Alacritty"),
    ]

    static let editors: [HelperApp] = [
        .init(bundleID: "com.apple.TextEdit", name: "TextEdit"),
        .init(bundleID: "com.barebones.bbedit", name: "BBEdit"),
        .init(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code"),
        .init(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        .init(bundleID: "dev.zed.Zed", name: "Zed"),
        .init(bundleID: "com.sublimetext.4", name: "Sublime Text"),
        .init(bundleID: "com.panic.Nova", name: "Nova"),
        .init(bundleID: "com.coteditor.CotEditor", name: "CotEditor"),
    ]
}

// MARK: - Date formatting driven by the Date Style preference

extension Fmt {
    private static let absolute: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    private static let compactF: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f
    }()
    private static let iso: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    static func date(_ d: Date, style: DateStyle) -> String {
        switch style {
        case .relative: date.string(from: d)
        case .absolute: absolute.string(from: d)
        case .compact: compactF.string(from: d)
        case .iso: iso.string(from: d)
        }
    }
}

// MARK: - Clutter files hidden by "Hide system clutter"

enum Clutter {
    static let names: Set<String> = [".DS_Store", ".localized", "Icon\r", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100", ".VolumeIcon.icns", ".com.apple.timemachine.donotpresent"]
    static func isClutter(_ name: String) -> Bool { names.contains(name) || name.hasPrefix("._") }
}
