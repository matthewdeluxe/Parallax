import SwiftUI
import AppKit

// MARK: - Command palette

enum Fuzzy {
    static func score(_ query: String, _ text: String) -> Int? {
        let q = query.lowercased(), s = text.lowercased()
        if q.isEmpty { return 0 }
        if s.hasPrefix(q) { return 1000 - s.count }
        if let r = s.range(of: q) { return 700 - s.distance(from: s.startIndex, to: r.lowerBound) }
        var score = 0
        var si = s.startIndex
        var prev: String.Index?
        for ch in q {
            guard si < s.endIndex, let idx = s[si...].firstIndex(of: ch) else { return nil }
            if let p = prev, s.index(after: p) == idx { score += 8 }
            if idx == s.startIndex || " -_./".contains(s[s.index(before: idx)]) { score += 10 }
            score += 1
            prev = idx
            si = s.index(after: idx)
        }
        return score
    }
}

struct CommandPaletteOverlay: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var index = 0
    @State private var commands: [PaletteCommand] = []
    @FocusState private var focused: Bool

    private var results: [PaletteCommand] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [PaletteCommand] = []
        if q.hasPrefix("/") || q.hasPrefix("~") {
            out.append(.init(id: "path", title: "Go to “\(q)”", subtitle: (q as NSString).expandingTildeInPath, symbol: "arrow.right.circle.fill", category: "Path") { [app] in app.goPath(q) })
        }
        if q.hasPrefix("*") || q.contains("?") {
            out.append(.init(id: "selmatch", title: "Select items matching “\(q)”", symbol: "checkmark.circle.badge.questionmark", category: "Select") { [app] in app.activeTab.selectMatching(q) })
        }
        if q.isEmpty { return out + commands.filter { $0.category == "Command" } + commands.filter { $0.category != "Command" && $0.category != "Folder" } }
        let scored = commands.compactMap { c -> (PaletteCommand, Int)? in
            let a = Fuzzy.score(q, c.title)
            let b = c.subtitle.flatMap { Fuzzy.score(q, $0) }.map { $0 / 2 }
            guard let s = [a, b].compactMap({ $0 }).max() else { return nil }
            return (c, s + (c.category == "Command" ? 5 : 0))
        }
        return out + scored.sorted { $0.1 > $1.1 }.prefix(60).map(\.0)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "command")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.tint)
                    TextField("Search commands, folders, or type a path…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 18))
                        .focused($focused)
                        .onSubmit { run() }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(results.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                        .onExitCommand { close() }
                        .onChange(of: query) { _, _ in index = 0 }
                    Text("esc").font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                Divider()
                let res = results
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(res.enumerated()), id: \.element.id) { i, c in
                                PaletteRow(command: c, selected: i == index)
                                    .id(c.id)
                                    .onTapGesture { index = i; run() }
                                    .onHover { if $0 { index = i } }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: index) { _, i in
                        if i < res.count { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(res[i].id) } }
                    }
                }
                if res.isEmpty {
                    Text("No matches").foregroundStyle(.secondary).padding(20)
                }
            }
            .frame(width: 640)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
            .padding(.top, 70)
            .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
        .onAppear {
            commands = app.paletteCommands()
            DispatchQueue.main.async { focused = true }
        }
    }

    private func run() {
        let r = results
        guard index < r.count else { return }
        let c = r[index]
        close()
        DispatchQueue.main.async { c.action() }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.12)) { app.showPalette = false }
    }
}

struct PaletteRow: View {
    let command: PaletteCommand
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: command.symbol)
                .font(.system(size: 14))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white.opacity(0.2) : Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(command.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                if let s = command.subtitle {
                    Text(s).font(.system(size: 11)).opacity(0.7).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if command.category != "Command" {
                Text(command.category).font(.system(size: 10, weight: .medium)).opacity(0.6)
            }
            if let k = command.shortcut {
                Text(k)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.white.opacity(0.2) : Color.primary.opacity(0.07)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }
}

// MARK: - Rename sheet

struct RenameSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: FileItem
    @State private var name = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: IconCache.shared.icon(for: item)).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading) {
                    Text("Rename").font(.headline)
                    Text(item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: commit).keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            name = item.name
            focused = true
            // Select the base name only, Finder-style.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
                    let base = item.isDirectory || item.ext.isEmpty ? item.name : (item.name as NSString).deletingPathExtension
                    tv.setSelectedRange(NSRange(location: 0, length: (base as NSString).length))
                }
            }
        }
    }

    private func commit() {
        if let e = app.rename(item, to: name) { error = e } else { dismiss() }
    }
}

// MARK: - Batch rename (Opus-style advanced rename with live preview)

struct BatchRenameView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case replace = "Find & Replace", affix = "Add Text", sequence = "Sequence", casing = "Change Case"
        var id: String { rawValue }
    }
    enum Casing: String, CaseIterable, Identifiable {
        case lower = "lowercase", upper = "UPPERCASE", title = "Title Case", sentence = "Sentence case"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .replace
    @State private var find = ""
    @State private var replace = ""
    @State private var regex = false
    @State private var ignoreCase = true
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var pattern = "[N] ###"
    @State private var start = 1
    @State private var step = 1
    @State private var casing: Casing = .lower
    @State private var includeExtension = false
    @State private var items: [FileItem] = []

    private var preview: [(FileItem, String)] {
        items.enumerated().map { i, item in (item, newName(for: item, index: i)) }
    }

    private var problems: [URL: String] {
        var out: [URL: String] = [:]
        let p = preview
        var counts: [String: Int] = [:]
        for (_, n) in p { counts[n.lowercased(), default: 0] += 1 }
        let renamingFrom = Set(items.map { $0.name.lowercased() })
        for (item, n) in p {
            if n.isEmpty { out[item.url] = "Empty name" }
            else if n.contains("/") { out[item.url] = "Contains “/”" }
            else if counts[n.lowercased(), default: 0] > 1 { out[item.url] = "Duplicate" }
            else if n != item.name, !renamingFrom.contains(n.lowercased()),
                    FileManager.default.fileExists(atPath: item.url.deletingLastPathComponent().appendingPathComponent(n).path) {
                out[item.url] = "Exists"
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "textformat.abc").font(.title2).foregroundStyle(.tint)
                Text("Batch Rename \(items.count) Item\(items.count == 1 ? "" : "s")").font(.title3.weight(.semibold))
            }
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    switch mode {
                    case .replace:
                        TextField("Find", text: $find)
                        TextField("Replace with", text: $replace)
                        HStack {
                            Toggle("Regular expression", isOn: $regex)
                            Toggle("Ignore case", isOn: $ignoreCase)
                        }
                        if regex { Text("Use $1, $2… to reference capture groups.").font(.caption).foregroundStyle(.secondary) }
                    case .affix:
                        TextField("Prefix", text: $prefix)
                        TextField("Suffix (before extension)", text: $suffix)
                    case .sequence:
                        TextField("Pattern", text: $pattern)
                        Text("[N] = original name, ### = zero-padded counter, [D] = modified date (yyyy-MM-dd)")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Stepper("Start at \(start)", value: $start, in: 0...100_000)
                            Stepper("Step \(step)", value: $step, in: 1...1000)
                        }
                    case .casing:
                        Picker("Case", selection: $casing) {
                            ForEach(Casing.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Toggle("Include file extension", isOn: $includeExtension)
                }
                .textFieldStyle(.roundedBorder)
                .padding(6)
            }

            let probs = problems
            Table(preview.map { RenamePreviewRow(item: $0.0, newName: $0.1) }) {
                TableColumn("Original") { (p: RenamePreviewRow) in Text(p.item.name).lineLimit(1).foregroundStyle(.secondary) }
                TableColumn("New Name") { (p: RenamePreviewRow) in
                    HStack {
                        Text(p.newName).lineLimit(1)
                            .foregroundStyle(probs[p.id] != nil ? Color.red : (p.newName != p.item.name ? Color.accentColor : Color.primary))
                            .fontWeight(p.newName != p.item.name ? .medium : .regular)
                        if let pr = probs[p.id] {
                            Spacer()
                            Text(pr).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }
            .frame(minHeight: 220)

            HStack {
                let changes = preview.filter { $0.0.name != $0.1 }.count
                Text("\(changes) of \(items.count) will change").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    app.batchRename(preview.map { ($0.0.url, $0.1) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!probs.isEmpty || changes == 0)
            }
        }
        .padding(20)
        .frame(width: 640, height: 600)
        .onAppear {
            let tab = app.activeTab
            items = tab.selectedItems.isEmpty ? tab.visible : tab.selectedItems
        }
    }

    private func newName(for item: FileItem, index: Int) -> String {
        let ns = item.name as NSString
        let hasExt = !item.isDirectory && !ns.pathExtension.isEmpty && !includeExtension
        var base = hasExt ? ns.deletingPathExtension : item.name
        let ext = hasExt ? "." + ns.pathExtension : ""
        switch mode {
        case .replace:
            guard !find.isEmpty else { break }
            if regex {
                if let re = try? NSRegularExpression(pattern: find, options: ignoreCase ? [.caseInsensitive] : []) {
                    base = re.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..., in: base), withTemplate: replace)
                }
            } else {
                base = base.replacingOccurrences(of: find, with: replace, options: ignoreCase ? [.caseInsensitive] : [])
            }
        case .affix:
            base = prefix + base + suffix
        case .sequence:
            let n = start + index * step
            var out = pattern.replacingOccurrences(of: "[N]", with: base)
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            out = out.replacingOccurrences(of: "[D]", with: df.string(from: item.modified))
            if let r = out.range(of: "#+", options: .regularExpression) {
                let width = out.distance(from: r.lowerBound, to: r.upperBound)
                out.replaceSubrange(r, with: String(format: "%0\(width)d", n))
            }
            base = out
        case .casing:
            switch casing {
            case .lower: base = base.lowercased()
            case .upper: base = base.uppercased()
            case .title: base = base.capitalized
            case .sentence: base = base.prefix(1).uppercased() + base.dropFirst().lowercased()
            }
        }
        return base + ext
    }
}

struct RenamePreviewRow: Identifiable {
    let item: FileItem
    let newName: String
    var id: URL { item.url }
}

// MARK: - Operations HUD

struct OperationsHUD: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(app.ops) { op in
                OperationCard(op: op)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(width: 320, alignment: .trailing)
    }
}

struct OperationCard: View {
    @Environment(AppModel.self) private var app
    let op: FileOperation

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(tint.opacity(0.15)).frame(width: 30, height: 30)
                Image(systemName: icon).foregroundStyle(tint).font(.system(size: 13, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(op.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                switch op.state {
                case .running:
                    ProgressView(value: op.progress).progressViewStyle(.linear).controlSize(.small)
                    Text(op.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .finished:
                    Text("Done").font(.system(size: 11)).foregroundStyle(.secondary)
                case .cancelled:
                    Text("Cancelled").font(.system(size: 11)).foregroundStyle(.secondary)
                case .failed(let e):
                    Text(e).font(.system(size: 11)).foregroundStyle(.red).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            Button {
                if op.state == .running { op.cancel() } else { app.dismiss(op) }
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(op.state == .running ? "Cancel" : "Dismiss")
        }
        .padding(12)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 5)
    }

    private var icon: String {
        switch op.state {
        case .running: op.symbol
        case .finished: "checkmark"
        case .cancelled: "stop.fill"
        case .failed: "exclamationmark"
        }
    }

    private var tint: Color {
        switch op.state {
        case .running: .accentColor
        case .finished: .green
        case .cancelled: .secondary
        case .failed: .red
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("foldersFirst") private var foldersFirst = true
    @AppStorage("showFunctionBar") private var showFunctionBar = true
    @AppStorage("restoreSession") private var restoreSession = true
    @AppStorage("showHiddenDefault") private var showHiddenDefault = false

    var body: some View {
        TabView {
            Form {
                Section("Browsing") {
                    Toggle("Keep folders on top when sorting", isOn: $foldersFirst)
                        .onChange(of: foldersFirst) { _, v in app.setFoldersFirst(v) }
                    Toggle("Show hidden files in new windows", isOn: $showHiddenDefault)
                    Toggle("Restore tabs from last session", isOn: $restoreSession)
                }
                Section("Interface") {
                    Toggle("Show function key bar", isOn: $showFunctionBar)
                    Picker("Default layout", selection: Binding(get: { app.layout }, set: { app.layout = $0 })) {
                        ForEach(AppModel.Layout.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("Full Disk Access") {
                    Text("To browse protected locations (Mail, Safari, other users’ data) grant Parallax Full Disk Access.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Open Privacy & Security…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            ShortcutsHelp()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }
        .frame(width: 520, height: 460)
    }
}

struct ShortcutsHelp: View {
    private let rows: [(String, String)] = [
        ("Tab", "Switch active pane"),
        ("Space / F3", "Quick Look"),
        ("Return / F4", "Open"),
        ("⌫", "Enclosing folder"),
        ("F2", "Rename"),
        ("F5 / F6", "Copy / Move to other pane"),
        ("F7", "New folder"),
        ("F8 / ⌘⌫", "Move to Trash"),
        ("F9", "Terminal here"),
        ("⌘K", "Command palette"),
        ("⌘F", "Filter current pane"),
        ("⇧⌘G", "Go to folder (edit path)"),
        ("⌘T / ⌘W", "New / close tab"),
        ("⌘U", "Swap panes"),
        ("⌘=", "Same folder in other pane"),
        ("⌥⌘C", "Compare folders"),
        ("⌥⌘F", "Flat view"),
        ("⌥⌘S", "Calculate folder sizes"),
        ("⇧⌘R", "Batch rename"),
        ("⌘Z", "Undo last file operation"),
    ]
    var body: some View {
        List(rows, id: \.0) { r in
            HStack {
                Text(r.0).font(.system(.body, design: .rounded).weight(.semibold)).frame(width: 110, alignment: .leading)
                Text(r.1).foregroundStyle(.secondary)
            }
        }
    }
}
