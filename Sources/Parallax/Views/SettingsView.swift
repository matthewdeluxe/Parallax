import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, panes, operations, connections, workspaces, commands, keyboard, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .panes: "Panes & Lists"
        case .operations: "File Operations"
        case .connections: "Connections"
        case .workspaces: "Workspaces"
        case .commands: "Commands"
        case .keyboard: "Keyboard"
        case .advanced: "Advanced"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .panes: "rectangle.split.2x1"
        case .operations: "doc.on.doc"
        case .connections: "network"
        case .workspaces: "square.stack.3d.up"
        case .commands: "terminal"
        case .keyboard: "keyboard"
        case .advanced: "slider.horizontal.3"
        }
    }
    var height: CGFloat {
        switch self {
        case .general: 470
        case .appearance: 600
        case .panes: 570
        case .operations: 560
        case .connections: 640
        case .workspaces: 480
        case .commands: 560
        case .keyboard: 680
        case .advanced: 680
        }
    }
}

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = SettingsTab.general.rawValue
    @AppStorage(Pref.accent) private var accent = AccentChoice.system.rawValue

    private var current: SettingsTab { SettingsTab(rawValue: tab) ?? .general }

    var body: some View {
        let a = AccentChoice(rawValue: accent) ?? .system
        TabView(selection: $tab) {
            ForEach(SettingsTab.allCases) { t in
                content(t)
                    .tabItem { Label(t.title, systemImage: t.symbol) }
                    .tag(t.rawValue)
            }
        }
        .frame(width: 760, height: current.height)
        .animation(.snappy(duration: 0.2), value: tab)
        .tint(a == .system ? nil : a.color)
        .accentColor(a == .system ? nil : a.color)
    }

    @ViewBuilder private func content(_ t: SettingsTab) -> some View {
        switch t {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .panes: PanesSettings()
        case .operations: OperationsSettings()
        case .connections: ConnectionsSettings()
        case .workspaces: WorkspacesSettings()
        case .commands: CommandsSettings()
        case .keyboard: KeyboardSettings()
        case .advanced: AdvancedSettings()
        }
    }
}

// MARK: - Shared pieces

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct OptionPicker<T: PrefOption>: View {
    let title: String
    @Binding var raw: String
    var style: Style = .menu
    enum Style { case menu, radio, segmented }

    var body: some View {
        let p = Picker(title, selection: $raw) {
            ForEach(Array(T.allCases)) { o in Text(o.title).tag(o.rawValue) }
        }
        switch style {
        case .menu: p.pickerStyle(.menu)
        case .radio: p.pickerStyle(.radioGroup)
        case .segmented: p.pickerStyle(.segmented)
        }
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Pref.startupMode) private var startup = StartupMode.restore.rawValue
    @AppStorage(Pref.startLeft) private var startLeft = ""
    @AppStorage(Pref.startRight) private var startRight = ""
    @AppStorage(Pref.folderOpenMode) private var folderOpen = FolderOpenMode.sameTab.rawValue

    var body: some View {
        Form {
            Section("When Parallax opens") {
                OptionPicker<StartupMode>(title: "Start with", raw: $startup, style: .radio)
                if startup == StartupMode.folders.rawValue {
                    FolderChoiceRow(title: app.isDual ? "Left pane" : "Folder", path: $startLeft)
                    if app.isDual { FolderChoiceRow(title: "Right pane", path: $startRight) }
                }
            }
            Section("Windows & tabs") {
                Picker("Pane layout", selection: Binding(get: { app.layout }, set: { l in withAnimation { app.layout = l } })) {
                    ForEach(AppModel.Layout.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                OptionPicker<FolderOpenMode>(title: "Open folders", raw: $folderOpen)
                Caption("Opening several folders at once always gives each its own tab.")
            }
            UpdateSettingsSection()
            Section("Sidebar") {
                LabeledContent("Recent folders") {
                    Button("Clear \(app.recents.count) Recent") { app.recents = []; UserDefaults.standard.removeObject(forKey: "recents") }
                        .disabled(app.recents.isEmpty)
                }
                LabeledContent("Favorites") {
                    Text("\(app.favorites.count) folders — drag folders into the sidebar to add more")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct FolderChoiceRow: View {
    let title: String
    @Binding var path: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Image(nsImage: IconCache.shared.icon(for: URL(fileURLWithPath: path))).resizable().frame(width: 16, height: 16)
                Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Button("Choose…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true
                    p.canChooseFiles = false
                    p.directoryURL = URL(fileURLWithPath: path)
                    if p.runModal() == .OK, let u = p.url { path = u.path }
                }
            }
        }
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @AppStorage(Pref.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Pref.accent) private var accent = AccentChoice.system.rawValue
    @AppStorage(Pref.density) private var density = RowDensity.regular.rawValue
    @AppStorage(Pref.dateStyle) private var dateStyle = DateStyle.relative.rawValue
    @AppStorage(Pref.showFunctionBar) private var showFunctionBar = true
    @AppStorage(Pref.showStatusBar) private var showStatusBar = true
    @AppStorage(Pref.dimInactivePane) private var dimInactive = true

    var body: some View {
        Form {
            Section("Theme") {
                HStack(spacing: 18) {
                    ForEach(AppearanceMode.allCases) { m in
                        ThemeCard(mode: m, selected: appearance == m.rawValue) {
                            appearance = m.rawValue
                            m.apply()
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                LabeledContent("Accent colour") {
                    HStack(spacing: 8) {
                        ForEach(AccentChoice.allCases) { a in
                            AccentSwatch(choice: a, selected: accent == a.rawValue) { accent = a.rawValue }
                        }
                    }
                }
            }
            Section("Lists") {
                OptionPicker<RowDensity>(title: "Row size", raw: $density, style: .segmented)
                OptionPicker<DateStyle>(title: "Dates", raw: $dateStyle)
                LabeledContent("Preview") {
                    let style = DateStyle(rawValue: dateStyle) ?? .relative
                    Text(Fmt.date(Date().addingTimeInterval(-3 * 3600), style: style))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Section("Window") {
                Toggle("Show function key bar", isOn: $showFunctionBar)
                Toggle("Show status bar under each pane", isOn: $showStatusBar)
                Toggle("Dim the inactive pane", isOn: $dimInactive)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThemeCard: View {
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    switch mode {
                    case .light: mini(dark: false)
                    case .dark: mini(dark: true)
                    case .system:
                        mini(dark: false)
                            .overlay(mini(dark: true).mask(HStack(spacing: 0) { Color.clear; Color.black }))
                    }
                }
                .frame(width: 112, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 3 : 1))
                Text(mode.title).font(.callout.weight(selected ? .semibold : .regular))
            }
        }
        .buttonStyle(.plain)
    }

    private func mini(dark: Bool) -> some View {
        let bg = dark ? Color(white: 0.16) : Color(white: 0.97)
        let bar = dark ? Color(white: 0.24) : Color(white: 0.88)
        let row = dark ? Color(white: 0.34) : Color(white: 0.80)
        return VStack(spacing: 0) {
            bar.frame(height: 14)
            HStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<4, id: \.self) { r in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(r == 1 && i == 0 ? Color.accentColor : row)
                                .frame(width: CGFloat(30 + (r * 7) % 16), height: 5)
                        }
                    }
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(bg)
                }
            }
            .background(bar)
        }
    }
}

private struct AccentSwatch: View {
    let choice: AccentChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if choice == .system {
                    Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red], center: .center))
                } else {
                    Circle().fill(choice.color)
                }
                if selected { Circle().fill(.white).frame(width: 6, height: 6) }
            }
            .frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
            .padding(2)
            .overlay(Circle().strokeBorder(selected ? Color.primary.opacity(0.35) : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(choice.title)
    }
}

// MARK: - Panes & Lists

struct PanesSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Pref.foldersFirst) private var foldersFirst = true
    @AppStorage(Pref.showHiddenDefault) private var showHiddenDefault = false
    @AppStorage(Pref.hideClutter) private var hideClutter = true
    @AppStorage(Pref.hideSingleTabBar) private var hideSingleTabBar = false
    @AppStorage(Pref.defaultViewMode) private var defaultView = ViewMode.list.rawValue
    @AppStorage(Pref.mediaFoldersAsIcons) private var mediaIcons = true
    @AppStorage(Pref.archivesAsFolders) private var archivesAsFolders = true
    @AppStorage(Pref.colSize) private var colSize = true
    @AppStorage(Pref.colKind) private var colKind = true
    @AppStorage(Pref.colModified) private var colModified = true
    @AppStorage(Pref.colCreated) private var colCreated = false
    @AppStorage(Pref.colExt) private var colExt = false
    @AppStorage(Pref.colGit) private var colGit = true
    @AppStorage(Pref.gitStatus) private var gitStatus = true

    var body: some View {
        Form {
            Section("Sorting & hidden files") {
                Toggle("Keep folders above files", isOn: $foldersFirst)
                    .onChange(of: foldersFirst) { _, v in app.setFoldersFirst(v) }
                Toggle("Show hidden files when Parallax opens", isOn: $showHiddenDefault)
                Toggle("Always hide .DS_Store and other system clutter", isOn: $hideClutter)
                    .onChange(of: hideClutter) { _, _ in app.recomputeAll() }
                Caption("Clutter stays hidden even while hidden files are shown (⇧⌘.).")
            }
            Section("Views") {
                Picker("New tabs open as", selection: $defaultView) {
                    ForEach(ViewMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                Toggle("Show Pictures and Movies as icons", isOn: $mediaIcons)
                Toggle("Hide the tab bar when a pane has one tab", isOn: $hideSingleTabBar)
                Toggle("Open zip archives like folders", isOn: $archivesAsFolders)
                Caption("Browse inside .zip files and copy items in and out. Hold ⌥ while opening to use Archive Utility instead.")
            }
            Section("Columns shown in list view") {
                HStack(spacing: 18) {
                    Toggle("Size", isOn: $colSize)
                    Toggle("Kind", isOn: $colKind)
                    Toggle("Date Modified", isOn: $colModified)
                    Toggle("Date Created", isOn: $colCreated)
                    Toggle("Extension", isOn: $colExt)
                    Toggle("Git status (in repositories)", isOn: $colGit)
                }
                .toggleStyle(.checkbox)
                Caption("Right-click a column header to change the columns in one pane only.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - File operations

struct OperationsSettings: View {
    @AppStorage(Pref.conflictDefault) private var conflict = ConflictDefault.ask.rawValue
    @AppStorage(Pref.dragDefault) private var drag = DragDefault.automatic.rawValue
    @AppStorage(Pref.confirmTrash) private var confirmTrash = false
    @AppStorage(Pref.inlineRename) private var inlineRename = true
    @AppStorage(Pref.playSounds) private var playSounds = true

    var body: some View {
        Form {
            Section("When an item with the same name already exists") {
                OptionPicker<ConflictDefault>(title: "Then", raw: $conflict, style: .radio)
                Caption("Copying into the same folder always makes a “copy” instead.")
            }
            Section("Dragging files") {
                OptionPicker<DragDefault>(title: "Dropping files", raw: $drag, style: .radio)
                Caption("Hold ⌥ while dropping to copy, or ⌘ to move, whatever this is set to.")
            }
            Section("Renaming") {
                Toggle("Rename in place, in the list or icon view", isOn: $inlineRename)
                Caption("Return saves the new name and Escape cancels. Turn this off to rename in a separate window instead.")
            }
            Section("Deleting") {
                Toggle("Ask before moving items to the Trash", isOn: $confirmTrash)
                Caption("Trashing can be undone with ⌘Z. Delete Immediately always asks first.")
            }
            Section("Feedback") {
                Toggle("Play sounds when transfers finish and items are trashed", isOn: $playSounds)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Keyboard

struct KeyboardSettings: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var recording: ShortcutAction?
    @State private var monitor: Any?
    @State private var notice: String?

    private var keymap: Keymap { app.keymap }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ForEach(KeymapPreset.allCases) { p in
                    PresetCard(preset: p, selected: keymap.preset == p) {
                        stopRecording()
                        keymap.apply(p)
                        notice = "Using the \(p.title) shortcuts."
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if keymap.customized {
                    Label("Customized from \(keymap.preset.title)", systemImage: "pencil.circle.fill")
                        .foregroundStyle(.orange)
                    Button("Reset") { keymap.apply(keymap.preset); notice = "Reset to \(keymap.preset.title)." }
                } else if let notice {
                    Text(notice).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Search commands", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            .font(.callout)

            List {
                ForEach(ShortcutAction.Group.allCases) { g in
                    let actions = ShortcutAction.allCases.filter { $0.group == g && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
                    if !actions.isEmpty {
                        Section(g.rawValue) {
                            ForEach(actions) { a in
                                ShortcutRow(action: a, combos: keymap.combos(a), recording: recording == a,
                                            onRecord: { startRecording(a) },
                                            onRemove: { c in keymap.set(a, keymap.combos(a).filter { $0 != c }) })
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))

            Text(recording == nil
                 ? "Click + to add a shortcut. Plain keys like Space, Return and ⌫ only work while a file list has focus."
                 : "Press the new shortcut for “\(recording!.title)” — Esc cancels.")
                .font(.callout)
                .foregroundStyle(recording == nil ? Color.secondary : Color.accentColor)
        }
        .padding(20)
        .onDisappear { stopRecording() }
    }

    private func startRecording(_ a: ShortcutAction) {
        stopRecording()
        recording = a
        notice = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let action = recording else { return e }
            if e.keyCode == 53 && e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            guard let combo = KeyCombo(event: e) else { NSSound.beep(); return nil }
            if let reserved = KeyCombo.reserved[combo] {
                notice = "\(combo.display) is reserved for \(reserved)."
                NSSound.beep()
            } else {
                let other = keymap.conflict(for: combo, excluding: action)
                if !keymap.combos(action).contains(combo) {
                    keymap.set(action, keymap.combos(action) + [combo])
                }
                notice = other.map { "\(combo.display) moved from “\($0)” to “\(action.title)”." } ?? "\(combo.display) now runs “\(action.title)”."
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }
}

private struct PresetCard: View {
    let preset: KeymapPreset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(preset.title).font(.headline)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                }
                Text(preset.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    let combos: [KeyCombo]
    let recording: Bool
    let onRecord: () -> Void
    let onRemove: (KeyCombo) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(action.title)
            Spacer()
            ForEach(combos, id: \.self) { c in
                KeyChip(combo: c, onRemove: { onRemove(c) })
            }
            Button(action: onRecord) {
                Image(systemName: recording ? "record.circle" : "plus")
                    .foregroundStyle(recording ? Color.red : Color.secondary)
                    .symbolEffect(.pulse, isActive: recording)
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .help("Add a shortcut")
        }
        .padding(.vertical, 1)
    }
}

private struct KeyChip: View {
    let combo: KeyCombo
    let onRemove: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 3) {
            Text(combo.display).font(.system(size: 11.5, weight: .medium, design: .rounded))
            if hover {
                Button(action: onRemove) { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12)))
        .onHover { hover = $0 }
    }
}

// MARK: - Advanced

struct AdvancedSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Pref.terminalApp) private var terminal = "com.apple.Terminal"
    @AppStorage(Pref.editorApp) private var editor = "com.apple.TextEdit"
    @AppStorage(Pref.terminalFollow) private var terminalFollow = true
    @AppStorage(Pref.terminalFontSize) private var terminalFontSize = 12.0
    @State private var fullDiskAccess = AdvancedSettings.hasFullDiskAccess()
    @State private var confirmReset = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("Helper apps") {
                HelperPicker(title: "Terminal", apps: HelperApp.terminals, selection: $terminal)
                HelperPicker(title: "Text editor", apps: HelperApp.editors, selection: $editor)
                Caption("Used by Open Terminal Here and Edit in Text Editor. Only installed apps are listed.")
            }
            Section("Terminal drawer") {
                Toggle("Follow the active pane’s folder", isOn: $terminalFollow)
                Stepper(value: $terminalFontSize, in: 9...24) {
                    LabeledContent("Font size", value: "\(Int(terminalFontSize)) pt")
                }
                .onChange(of: terminalFontSize) { _, _ in TerminalSession.shared.applyStyle() }
                Caption("Show it with ⌃` (View › Show Terminal). It runs your login shell and won’t change folders while a program is running in it.")
            }
            Section("Full Disk Access") {
                LabeledContent("Status") {
                    Label(fullDiskAccess ? "Granted" : "Not granted",
                          systemImage: fullDiskAccess ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(fullDiskAccess ? .green : .orange)
                }
                Caption("Full Disk Access lets Parallax browse protected places such as Mail, Safari and other apps’ data.")
                HStack {
                    Button("Open Privacy & Security…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                    Button("Check Again") { fullDiskAccess = Self.hasFullDiskAccess() }
                }
            }
            Section("Settings") {
                HStack {
                    Button("Export Settings…") { exportSettings() }
                    Button("Import Settings…") { importSettings() }
                    Spacer()
                    Button("Reset All Settings…", role: .destructive) { confirmReset = true }
                }
                if let message { Caption(message) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset Settings", role: .destructive) { resetSettings() }
        } message: {
            Text("Every preference and keyboard shortcut goes back to its default. Your favorites are kept.")
        }
    }

    static func hasFullDiskAccess() -> Bool {
        FileManager.default.isReadableFile(atPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    }

    private func exportSettings() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Parallax Settings.plist"
        p.allowedContentTypes = [.propertyList]
        guard p.runModal() == .OK, let url = p.url else { return }
        let d = UserDefaults.standard
        var dict: [String: Any] = [:]
        for k in Pref.exportableKeys { if let v = d.object(forKey: k) { dict[k] = v } }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: url)
            message = "Exported \(dict.count) settings to \(url.lastPathComponent)."
        } catch { message = "Export failed: \(error.localizedDescription)" }
    }

    private func importSettings() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.propertyList]
        guard p.runModal() == .OK, let url = p.url else { return }
        guard let data = try? Data(contentsOf: url),
              let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            message = "That file isn’t a Parallax settings file."
            return
        }
        let allowed = Set(Pref.exportableKeys)
        let d = UserDefaults.standard
        var n = 0
        for (k, v) in dict where allowed.contains(k) { d.set(v, forKey: k); n += 1 }
        app.reloadPreferences()
        ServerStore.shared.reload(); WorkspaceStore.shared.reload()
        message = "Imported \(n) settings."
    }

    private func resetSettings() {
        let d = UserDefaults.standard
        for k in Array(Pref.defaults.keys) + [Pref.layout, "keymap", "keymapPreset"] { d.removeObject(forKey: k) }
        // Saved servers are kept, like favorites.
        app.reloadPreferences()
        message = "All settings were reset."
    }
}

private struct HelperPicker: View {
    let title: String
    let apps: [HelperApp]
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(apps.filter(\.isInstalled)) { a in
                Label {
                    Text(a.name)
                } icon: {
                    if let u = a.url { Image(nsImage: IconCache.shared.icon(for: u)) }
                }
                .tag(a.bundleID)
            }
        }
    }
}
