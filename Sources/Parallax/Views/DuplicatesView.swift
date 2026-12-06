import SwiftUI
import AppKit

struct DuplicatesRequest: Identifiable {
    let id = UUID()
    let folders: [URL]
    /// The other pane's folder, offered as an extra place to look.
    let other: URL?
}

extension AppModel {
    func findDuplicates() {
        let dirs = activeTab.selectedItems.filter(\.isDirectory).map(\.url).filter(\.isFileURL)
        guard let here = activeTab.url.localFolder, here.isFileURL else { notOnServers("Find Duplicates"); return }
        let other = isDual ? otherTab.url.localFolder.flatMap { $0.isFileURL && $0 != here ? $0 : nil } : nil
        duplicatesRequest = DuplicatesRequest(folders: dirs.isEmpty ? [here] : dirs, other: other)
    }
}

struct DuplicatesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: DuplicatesRequest
    @State private var scan = DuplicateScan()
    @State private var includeOther = false
    @State private var includeHidden = false
    @State private var minSize: Int64 = 1024
    @State private var marked: Set<URL> = []
    @State private var confirm = false

    private var folders: [URL] { request.folders + (includeOther ? request.other.map { [$0] } ?? [] : []) }
    private var markedBytes: Int64 {
        scan.groups.reduce(0) { sum, g in sum + Int64(g.files.filter { marked.contains($0.url) }.count) * g.size }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch scan.phase {
            case .idle: setup
            case .listing, .comparing: progress
            case .done: results
            }
            Divider()
            footer
        }
        .frame(width: 820, height: 620)
        .onDisappear { scan.cancel() }
        .onAppear {
            if ProcessInfo.processInfo.environment["PARALLAX_TOOL"] == "dupes" {
                scan.start(folders, minSize: minSize, includeHidden: includeHidden)
            }
        }
        .confirmationDialog("Move \(marked.count) duplicate\(marked.count == 1 ? "" : "s") to the Trash?", isPresented: $confirm) {
            Button("Move to Trash (\(Fmt.size(markedBytes)))", role: .destructive, action: trashMarked)
        } message: { Text("One copy of every file is always kept. ⌘Z in Parallax puts them back.") }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.on.square.dashed").font(.title3).foregroundStyle(.tint)
            Text("Find Duplicates").font(.headline)
            Text(folders.map { FileManager.default.displayName(atPath: $0.path) }.joined(separator: ", "))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            if scan.phase == .done, !scan.groups.isEmpty {
                Text("\(scan.groups.count) set\(scan.groups.count == 1 ? "" : "s") · \(Fmt.size(scan.wasted)) could be freed")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    private var setup: some View {
        Form {
            Section {
                ForEach(request.folders, id: \.self) { f in
                    Label(f.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder")
                }
                if let o = request.other {
                    Toggle("Also look in \(FileManager.default.displayName(atPath: o.path)) (other pane)", isOn: $includeOther)
                }
            } header: { Text("Look in these folders and everything inside them") }
            Section {
                Picker("Ignore files smaller than", selection: $minSize) {
                    Text("Nothing (include empty files)").tag(Int64(0))
                    Text("1 KB").tag(Int64(1024))
                    Text("100 KB").tag(Int64(100 * 1024))
                    Text("1 MB").tag(Int64(1024 * 1024))
                    Text("10 MB").tag(Int64(10 * 1024 * 1024))
                }
                Toggle("Include hidden files", isOn: $includeHidden)
            } footer: {
                Text("Files are compared by their contents, not their names. Matching sizes are checked with a SHA-256 hash of the whole file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var progress: some View {
        VStack(spacing: 12) {
            if scan.phase == .comparing, scan.toHash > 0 {
                ProgressView(value: Double(scan.hashed), total: Double(scan.toHash)).frame(width: 320)
                Text("Comparing \(scan.toHash.formatted()) files with matching sizes…").font(.headline)
            } else {
                ProgressView().controlSize(.large)
                Text("Listing files…").font(.headline)
            }
            Text("\(scan.filesSeen.formatted()) files looked at").monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var results: some View {
        if scan.groups.isEmpty {
            ContentUnavailableView("No Duplicates", systemImage: "checkmark.seal",
                                   description: Text("Every file in \(scan.filesSeen.formatted()) is unique."))
                .frame(maxHeight: .infinity)
        } else {
            List {
                ForEach(scan.groups) { g in
                    Section {
                        ForEach(g.files) { f in row(f, in: g) }
                    } header: {
                        HStack {
                            Text("\(g.files.count) copies of \(g.files[0].url.lastPathComponent)")
                            Spacer()
                            Text("\(Fmt.size(g.size)) each").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
        }
    }

    private func row(_ f: DuplicateGroup.File, in g: DuplicateGroup) -> some View {
        let isMarked = marked.contains(f.url)
        // Never let every copy in a set be marked.
        let lastKept = !isMarked && g.files.filter { !marked.contains($0.url) }.count == 1
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { isMarked }, set: { on in if on { marked.insert(f.url) } else { marked.remove(f.url) } }))
                .labelsHidden().disabled(lastKept)
                .help(lastKept ? "This is the last copy, so it’s kept" : "Mark to move to the Trash")
            Image(nsImage: IconCache.shared.icon(for: f.url)).resizable().frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(f.url.lastPathComponent).strikethrough(isMarked).lineLimit(1)
                Text((f.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Text(f.modified.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            Button { app.reveal(f.url); dismiss() } label: { Image(systemName: "arrow.right.circle") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Pane")
        }
        .opacity(isMarked ? 0.6 : 1)
        .contextMenu {
            Button("Show in Pane") { app.reveal(f.url); dismiss() }
            Button("Quick Look") { app.quickLookURL = f.url }
            Button("Keep Only This Copy") { for o in g.files where o.url != f.url { marked.insert(o.url) }; marked.remove(f.url) }
        }
    }

    private var footer: some View {
        HStack {
            if scan.phase == .done, !scan.groups.isEmpty {
                Menu("Mark") {
                    Button("All But the Newest in Each Set") { mark(keepNewest: true) }
                    Button("All But the Oldest in Each Set") { mark(keepNewest: false) }
                    Divider()
                    Button("Clear Marks") { marked = [] }
                }
                .fixedSize()
                if !marked.isEmpty {
                    Text("\(marked.count) marked · \(Fmt.size(markedBytes))").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            switch scan.phase {
            case .idle:
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Find Duplicates") { scan.start(folders, minSize: minSize, includeHidden: includeHidden) }
                    .keyboardShortcut(.defaultAction)
            case .listing, .comparing:
                Button("Stop") { scan.cancel(); dismiss() }
            case .done:
                Button("Start Over") { marked = []; scan = DuplicateScan() }
                if !marked.isEmpty {
                    Button("Move to Trash…", role: .destructive) { confirm = true }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }

    private func mark(keepNewest: Bool) {
        marked = []
        for g in scan.groups {
            let keep = keepNewest ? g.files.max { $0.modified < $1.modified } : g.files.min { $0.modified < $1.modified }
            for f in g.files where f.url != keep?.url { marked.insert(f.url) }
        }
    }

    private func trashMarked() {
        let gone = app.trash(Array(marked))
        scan.remove(Set(gone))
        marked.subtract(gone)
    }
}

/// Inspector section: checksums of a file, computed on request, with a check against the clipboard.
struct ChecksumSection: View {
    let url: URL
    @State private var values: [Checksum: String] = [:]
    @State private var working = false
    @State private var clip = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if values.isEmpty {
                Button(working ? "Calculating…" : "Calculate Checksums") { Task { await compute() } }
                    .controlSize(.small).disabled(working)
            } else {
                ForEach(Checksum.allCases) { c in
                    if let v = values[c] {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(c.rawValue).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                            Text(v).font(.system(size: 10, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                            Spacer(minLength: 0)
                            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(v, forType: .string) } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy \(c.rawValue)")
                        }
                    }
                }
                if let kind = Checksum.kind(of: clip) {
                    let ok = values[kind]?.caseInsensitiveCompare(clip.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                    Label(ok ? "Matches the \(kind.rawValue) on the clipboard" : "Doesn’t match the \(kind.rawValue) on the clipboard",
                          systemImage: ok ? "checkmark.seal.fill" : "xmark.seal.fill")
                        .font(.caption).foregroundStyle(ok ? .green : .red)
                }
            }
        }
        .onAppear { clip = NSPasteboard.general.string(forType: .string) ?? "" }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            clip = NSPasteboard.general.string(forType: .string) ?? ""
        }
    }

    private func compute() async {
        working = true
        clip = NSPasteboard.general.string(forType: .string) ?? ""
        let u = url
        let r = await Task.detached(priority: .userInitiated) { try? Checksum.digests(of: u) }.value
        values = r ?? [:]
        working = false
    }
}

/// Sheets for the Phase 4 tools, kept apart from MainView so it type-checks quickly.
struct ToolSheets: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var app = app
        content
            .sheet(item: $app.searchDraft) { SearchSheet(draft: $0) }
            .sheet(item: $app.diskUsageRoot) { DiskUsageView(request: $0) }
            .sheet(item: $app.duplicatesRequest) { DuplicatesView(request: $0) }
            .sheet(item: $app.commandOutput) { CommandOutputView(output: $0) }
    }
}
