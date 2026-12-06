import SwiftUI

/// The Search sheet's starting values; editing an existing search replaces that tab's results.
struct SearchDraft: Identifiable {
    let id = UUID()
    var spec: SearchSpec
    /// The results tab being edited, if any.
    var editing: BrowserTab?
}

extension AppModel {
    /// Opens the Search sheet for the active pane's folder (or the folder an open search covers).
    func startSearch() {
        if let spec = activeTab.url.searchSpec {
            searchDraft = SearchDraft(spec: spec, editing: activeTab)
            return
        }
        let scope = activeTab.url.localFolder ?? FileManager.default.homeDirectoryForCurrentUser
        searchDraft = SearchDraft(spec: SearchSpec(query: "", scope: scope))
    }

    /// Shows results in the active tab when it's already a search, otherwise in a new tab.
    func runSearch(_ spec: SearchSpec, in tab: BrowserTab? = nil) {
        if let tab {
            tab.navigate(to: spec.url)
        } else {
            let t = activePane.newTab(url: spec.url)
            activePane.activeTabID = t.id
        }
        saveSession()
    }
}

struct SearchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let draft: SearchDraft
    @State private var spec: SearchSpec
    @State private var whole = false
    @FocusState private var focused: Bool

    init(draft: SearchDraft) {
        self.draft = draft
        _spec = State(initialValue: draft.spec)
        _whole = State(initialValue: draft.spec.scope == nil)
    }

    private var folder: URL { draft.spec.scope ?? app.activeTab.url.localFolder ?? FileManager.default.homeDirectoryForCurrentUser }
    private var canSearch: Bool { !spec.query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).foregroundStyle(.tint)
                TextField("Search for", text: $spec.query, prompt: Text("Words in the name or inside the file"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit(run)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Where").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Picker("Where", selection: $whole) {
                        Label(FileManager.default.displayName(atPath: folder.path), systemImage: "folder").tag(false)
                        Label("This Mac", systemImage: "desktopcomputer").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                GridRow {
                    Text("Match").foregroundStyle(.secondary)
                    Picker("Match", selection: $spec.match) {
                        ForEach(SearchSpec.Match.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                GridRow {
                    Text("Kind").foregroundStyle(.secondary)
                    HStack {
                        Picker("Kind", selection: $spec.kind) {
                            ForEach(SearchSpec.Kind.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Picker("Modified", selection: $spec.age) {
                            ForEach(SearchSpec.Age.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                GridRow {
                    Text("Using").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Picker("Using", selection: $spec.direct) {
                            Text("Spotlight").tag(false)
                            Text("Folder scan").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .disabled(whole)
                        Text(whole || !spec.direct
                             ? "Fast, using the Spotlight index. Updates live as files change."
                             : "Reads every file in the folder. Slower, but finds things Spotlight doesn’t index, such as external drives.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Search", action: run).keyboardShortcut(.defaultAction).disabled(!canSearch)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { focused = true }
    }

    private func run() {
        guard canSearch else { return }
        var s = spec
        s.query = s.query.trimmingCharacters(in: .whitespaces)
        s.scope = whole ? nil : folder
        if whole { s.direct = false }
        app.runSearch(s, in: draft.editing)
        dismiss()
    }
}

/// Shown above search results: what was searched, progress, and ways to change it.
struct SearchBar: View {
    @Environment(AppModel.self) private var app
    let tab: BrowserTab
    let spec: SearchSpec

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(spec.title) in \(spec.scopeName)").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(spec.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if tab.searching {
                ProgressView().controlSize(.small)
                Text(tab.items.isEmpty ? "Searching…" : "\(tab.items.count) so far").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("\(tab.items.count == SearchRun.limit ? "First " : "")\(tab.items.count) result\(tab.items.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !spec.direct, spec.scope != nil, !tab.searching, tab.items.isEmpty {
                Button("Scan Folder Instead") {
                    var s = spec; s.direct = true
                    app.runSearch(s, in: tab)
                }
                .help("Spotlight found nothing. Read every file in the folder instead.")
            }
            Button("Edit…") { app.searchDraft = SearchDraft(spec: spec, editing: tab) }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.07))
    }
}
