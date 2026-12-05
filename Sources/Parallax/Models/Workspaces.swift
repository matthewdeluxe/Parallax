import SwiftUI
import AppKit

/// A saved arrangement of the window: layout, both panes' tabs (with their view modes), and the drawers.
struct Workspace: Codable, Identifiable, Hashable {
    struct TabState: Codable, Hashable {
        /// A file path, or a `remote://` address for servers and archives.
        var location: String
        var viewMode: String?
    }
    struct PaneState: Codable, Hashable {
        var tabs: [TabState]
        var active: Int
    }

    var id = UUID()
    var name: String
    var layout: String
    var activeSide: String
    var left: PaneState
    var right: PaneState
    var showInspector = false
    var showTerminal = false
    var saved = Date()

    var tabCount: Int { left.tabs.count + (layout == AppModel.Layout.single.rawValue ? 0 : right.tabs.count) }

    /// Short description for menus and Settings, e.g. "Dual Pane · 5 tabs".
    var summary: String {
        let l = AppModel.Layout(rawValue: layout) ?? .dual
        let kind = l == .single ? "Single pane" : l == .vertical ? "Stacked panes" : "Dual pane"
        return "\(kind) · \(tabCount) tab\(tabCount == 1 ? "" : "s")"
    }

    /// Folder names, left pane first, for a one-line preview.
    var places: String {
        let tabs = left.tabs + (layout == AppModel.Layout.single.rawValue ? [] : right.tabs)
        return tabs.map { Workspace.url($0.location).displayName }.joined(separator: ", ")
    }

    static func location(_ u: URL) -> String { u.isRemote || u.isSearch ? u.absoluteString : u.path }
    static func url(_ s: String) -> URL {
        s.hasPrefix(RemoteURL.scheme + "://") || s.hasPrefix(SearchSpec.scheme + "://") ? (URL(string: s) ?? URL(fileURLWithPath: "/")) : URL(fileURLWithPath: s)
    }
}

/// Saved workspaces, in the user's order (UserDefaults, as JSON).
@Observable @MainActor
final class WorkspaceStore {
    static let shared = WorkspaceStore()
    nonisolated static let key = "workspaces"
    private(set) var all: [Workspace] = []

    private init() { reload() }

    func reload() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        all = data.flatMap { try? JSONDecoder().decode([Workspace].self, from: $0) } ?? []
    }

    func named(_ name: String) -> Workspace? {
        all.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// Adds a workspace, replacing one with the same name.
    func save(_ w: Workspace) {
        if let i = all.firstIndex(where: { $0.id == w.id || $0.name.localizedCaseInsensitiveCompare(w.name) == .orderedSame }) {
            var w = w
            w.id = all[i].id
            all[i] = w
        } else {
            all.append(w)
        }
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].name = name
        persist()
    }

    func remove(_ id: UUID) { all.removeAll { $0.id == id }; persist() }

    func move(from: IndexSet, to: Int) { all.move(fromOffsets: from, toOffset: to); persist() }

    private func persist() { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key) }
}

extension AppModel {
    /// The window as it is now.
    func captureWorkspace(named name: String) -> Workspace {
        func pane(_ p: Pane) -> Workspace.PaneState {
            Workspace.PaneState(tabs: p.tabs.map { .init(location: Workspace.location($0.url), viewMode: $0.viewMode.rawValue) },
                                active: p.tabs.firstIndex { $0.id == p.activeTabID } ?? 0)
        }
        return Workspace(name: name, layout: layout.rawValue, activeSide: activeSide.rawValue, left: pane(left), right: pane(right),
                         showInspector: showInspector, showTerminal: showTerminal)
    }

    func saveWorkspace(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        WorkspaceStore.shared.save(captureWorkspace(named: trimmed))
        showToast("Saved workspace “\(trimmed)”", symbol: "square.stack.3d.up.fill")
    }

    /// Restores a workspace. Folders that no longer exist and servers that were removed are skipped.
    func apply(_ w: Workspace) {
        var skipped = 0
        func usable(_ t: Workspace.TabState) -> URL? {
            let u = Workspace.url(t.location)
            if u.isSearch { return u }
            if let a = u.archiveFile { if FileManager.default.fileExists(atPath: a.path) { return u } }
            else if u.isRemote { if ServerDirectory.server(u.remoteServerID) != nil { return u } }
            else if FileManager.default.fileExists(atPath: u.path) { return u }
            skipped += 1
            return nil
        }
        func restore(_ p: Pane, _ s: Workspace.PaneState) {
            var tabs: [BrowserTab] = []
            var active = 0
            for (i, t) in s.tabs.enumerated() {
                guard let u = usable(t) else { continue }
                if i == s.active { active = tabs.count }
                let tab = p.makeTab(u)
                if let m = t.viewMode.flatMap(ViewMode.init(rawValue:)) { tab.viewMode = m }
                tabs.append(tab)
            }
            guard !tabs.isEmpty else { return }
            p.tabs = tabs
            p.activeTabID = tabs[active].id
        }
        withAnimation(.snappy(duration: 0.25)) {
            layout = Layout(rawValue: w.layout) ?? layout
            restore(left, w.left)
            restore(right, w.right)
            activeSide = Pane.Side(rawValue: w.activeSide) ?? .left
            if layout == .single { activeSide = .left }
            showInspector = w.showInspector
            showTerminal = w.showTerminal
        }
        saveSession()
        if skipped > 0 {
            showToast("Opened “\(w.name)” — \(skipped) location\(skipped == 1 ? " is" : "s are") no longer available", symbol: "exclamationmark.triangle.fill")
        } else {
            showToast("Opened workspace “\(w.name)”", symbol: "square.stack.3d.up.fill")
        }
    }
}

// MARK: - Views

/// Asks for a name and saves the current window as a workspace.
struct SaveWorkspaceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    private var existing: Workspace? { WorkspaceStore.shared.named(name.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        let preview = app.captureWorkspace(named: name)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 26)).foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
                    .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save Workspace").font(.headline)
                    Text("Keeps the layout and every tab in both panes, so you can come back to it in one click.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("Name", text: $name, prompt: Text("e.g. Photo workflow"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
            VStack(alignment: .leading, spacing: 4) {
                Label(preview.summary, systemImage: "rectangle.split.2x1")
                Text(preview.places).lineLimit(2).foregroundStyle(.secondary)
            }
            .font(.callout)
            if let e = existing {
                Label("Replaces the saved workspace “\(e.name)”.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Save" : "Replace", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { focused = true }
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        app.saveWorkspace(named: name)
        dismiss()
    }
}

/// Settings › Workspaces.
struct WorkspacesSettings: View {
    @Environment(AppModel.self) private var app
    @State private var store = WorkspaceStore.shared
    @State private var renaming: Workspace?
    @State private var newName = ""

    var body: some View {
        Form {
            Section {
                if store.all.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "square.stack.3d.up").font(.title).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No workspaces yet").font(.headline)
                            Text("Arrange panes and tabs the way you like, then choose Workspaces › Save Workspace… (⌃⌘S).")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(Array(store.all.enumerated()), id: \.element.id) { i, w in
                    HStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.tint).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(w.name)
                                if i < 9 { Text("⌃⌘\(i + 1)").font(.caption.monospaced()).foregroundStyle(.tertiary) }
                            }
                            Text("\(w.summary) — \(w.places)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Open") { app.apply(w) }
                        Menu {
                            Button("Update with Current Window") {
                                var u = app.captureWorkspace(named: w.name); u.id = w.id
                                store.save(u)
                            }
                            Button("Rename…") { newName = w.name; renaming = w }
                            Divider()
                            Button("Delete", role: .destructive) { store.remove(w.id) }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                }
                .onMove { store.move(from: $0, to: $1) }
                HStack {
                    Spacer()
                    Button("Save Current Window…") { app.showSaveWorkspace = true }
                }
            } header: {
                Text("Saved workspaces")
            } footer: {
                Caption("The first nine open with ⌃⌘1 – ⌃⌘9. Drag to reorder. Folders that no longer exist are skipped when a workspace opens.")
            }
        }
        .formStyle(.grouped)
        .alert("Rename Workspace", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let r = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty { store.rename(r.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}
