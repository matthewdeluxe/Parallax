import SwiftUI

struct SyncRequest: Identifiable {
    let id = UUID()
    var source: URL
    var destination: URL
}

/// One change a sync would make in the destination.
struct SyncAction: Identifiable, Hashable {
    enum Kind: String { case add, update, delete, folder }
    let id = UUID()
    let kind: Kind
    let rel: String
    /// Path in the destination (NFC when the destination is a server).
    var destRel: String
    let size: Int64
    var include = true

    var symbol: String {
        switch kind {
        case .add: "plus.circle.fill"
        case .update: "arrow.triangle.2.circlepath.circle.fill"
        case .delete: "minus.circle.fill"
        case .folder: "folder.circle.fill"
        }
    }
    var color: Color {
        switch kind {
        case .add, .folder: .green
        case .update: .blue
        case .delete: .red
        }
    }
    var verb: String {
        switch kind {
        case .add: "New"
        case .update: "Changed"
        case .delete: "Delete"
        case .folder: "New folder"
        }
    }
}

enum SyncCompare: String, CaseIterable, Identifiable {
    case sizeAndDate, sizeOnly
    var id: String { rawValue }
    var title: String { self == .sizeAndDate ? "Size and date" : "Size only" }
}

enum FolderSync {
    /// Works out what to change so `dest` matches `source` (one-way, like Transmit's Synchronize).
    static func plan(_ source: URL, _ dest: URL, compare: SyncCompare, deleteExtras: Bool) async throws -> [SyncAction] {
        async let a = RemoteTransfer.contents(of: source)
        async let b = RemoteTransfer.contents(of: dest)
        let src = try await a, dst = try await b
        // Compare names in NFC so "ü" typed two ways is the same file.
        let dmap = Dictionary(dst.map { ($0.rel.nfc, $0) }, uniquingKeysWith: { x, _ in x })
        let smap = Dictionary(src.map { ($0.rel.nfc, $0) }, uniquingKeysWith: { x, _ in x })
        let destName: (String) -> String = { dest.isRemote ? $0.nfc : $0 }
        var out: [SyncAction] = []
        for s in src.sorted(by: { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending }) {
            if Clutter.isClutter((s.rel as NSString).lastPathComponent) { continue }
            guard let d = dmap[s.rel.nfc] else {
                out.append(SyncAction(kind: s.isDir ? .folder : .add, rel: s.rel, destRel: destName(s.rel), size: s.isDir ? 0 : s.size))
                continue
            }
            if s.isDir || d.isDir { continue }
            var changed = s.size != d.size
            // Two seconds of slack: FAT and some servers round times.
            if compare == .sizeAndDate, let sm = s.modified, let dm = d.modified, sm.timeIntervalSince(dm) > 2 { changed = true }
            if changed { out.append(SyncAction(kind: .update, rel: s.rel, destRel: d.rel, size: s.size)) }
        }
        if deleteExtras {
            // Only the topmost extra item; deleting a folder takes its contents with it.
            var deleted: [String] = []
            for d in dst.sorted(by: { $0.rel < $1.rel }) where smap[d.rel.nfc] == nil {
                if Clutter.isClutter((d.rel as NSString).lastPathComponent) { continue }
                if deleted.contains(where: { d.rel.hasPrefix($0 + "/") }) { continue }
                deleted.append(d.rel)
                out.append(SyncAction(kind: .delete, rel: d.rel, destRel: d.rel, size: d.isDir ? 0 : d.size))
            }
        }
        return out
    }

    /// Applies the chosen actions in the transfer queue.
    static func run(_ actions: [SyncAction], from source: URL, to dest: URL, control: TransferControl, progress: TransferProgress) async throws {
        let copies = actions.filter { $0.kind == .add || $0.kind == .update }
        let weight: Int64 = source.isRemote && dest.isRemote ? 2 : 1
        progress.setTotals(bytes: copies.reduce(Int64(0)) { $0 + $1.size } * weight, files: actions.count)
        for f in actions where f.kind == .folder {
            try await control.checkpoint()
            progress.begin(f.rel)
            try await RemoteTransfer.makeFolder(dest.child(f.destRel))
            progress.finish("folder:" + f.rel)
        }
        for c in copies {
            try await control.checkpoint()
            let key = "copy:" + c.rel
            if progress.isCompleted(key) { progress.add(c.size * weight); progress.finish(key); continue }
            progress.begin((c.rel as NSString).lastPathComponent)
            // Parent folders of files inside new folders were created above.
            try await RemoteTransfer.copyFile(source.child(c.rel), dest.child(c.destRel), policy: .replace, control: control, progress: progress)
            progress.finish(key)
        }
        for d in actions.filter({ $0.kind == .delete }).sorted(by: { $0.rel.count > $1.rel.count }) {
            try await control.checkpoint()
            progress.begin(d.rel)
            try await RemoteTransfer.deleteSource(TransferSource(url: dest.child(d.destRel), isDirectory: nil))
            progress.finish("delete:" + d.rel)
        }
    }
}

/// Preview of a one-way sync, with every change listed and switchable before anything happens.
struct SyncSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var request: SyncRequest
    @State private var compare: SyncCompare = .sizeAndDate
    @State private var deleteExtras = false
    @State private var actions: [SyncAction] = []
    @State private var scanning = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            options
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 640, height: 560)
        .task(id: "\(request.source)|\(request.destination)|\(compare.rawValue)|\(deleteExtras)") { await scan() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            endpoint(request.source, label: "From")
            Button {
                request = SyncRequest(source: request.destination, destination: request.source)
            } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .clipShape(Circle())
            .help("Swap direction")
            endpoint(request.destination, label: "To")
        }
        .padding(18)
    }

    private func endpoint(_ u: URL, label: String) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.shared.icon(for: u)).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(label.uppercased()).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                Text(u.displayName).font(.headline).lineLimit(1)
                Text(u.abbreviatedPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var options: some View {
        HStack(spacing: 18) {
            Picker("Compare by", selection: $compare) {
                ForEach(SyncCompare.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Toggle("Delete items not in “\(request.source.displayName)”", isOn: $deleteExtras)
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        if scanning {
            VStack(spacing: 10) {
                ProgressView()
                Text("Comparing folders…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                Text(error).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if actions.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green)
                Text("Already in sync").font(.headline)
                Text("“\(request.destination.displayName)” has everything in “\(request.source.displayName)”.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach($actions) { $a in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $a.include).labelsHidden()
                        Image(systemName: a.symbol).foregroundStyle(a.color)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((a.rel as NSString).lastPathComponent).lineLimit(1)
                            let parent = (a.rel as NSString).deletingLastPathComponent
                            if !parent.isEmpty { Text(parent).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer()
                        Text(a.verb).font(.caption).foregroundStyle(a.color)
                        if a.size > 0 {
                            Text(Fmt.size(a.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 70, alignment: .trailing)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var footer: some View {
        let chosen = actions.filter(\.include)
        let bytes = chosen.filter { $0.kind != .delete }.reduce(Int64(0)) { $0 + $1.size }
        let summary = [
            count(chosen, .add, "new"), count(chosen, .update, "changed"),
            count(chosen, .folder, "folder"), count(chosen, .delete, "to delete"),
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack {
            if !actions.isEmpty && !scanning {
                Button(chosen.count == actions.count ? "Deselect All" : "Select All") {
                    let all = chosen.count != actions.count
                    for i in actions.indices { actions[i].include = all }
                }
                Text(summary + (bytes > 0 ? " — \(Fmt.size(bytes))" : "")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Synchronize") { start(chosen) }
                .keyboardShortcut(.defaultAction)
                .disabled(scanning || chosen.isEmpty)
        }
        .padding(16)
    }

    private func count(_ list: [SyncAction], _ k: SyncAction.Kind, _ word: String) -> String? {
        let n = list.filter { $0.kind == k }.count
        guard n > 0 else { return nil }
        return k == .folder ? "\(n) new folder\(n == 1 ? "" : "s")" : "\(n) \(word)"
    }

    private func scan() async {
        scanning = true
        error = nil
        do {
            actions = try await FolderSync.plan(request.source, request.destination, compare: compare, deleteExtras: deleteExtras)
        } catch {
            self.error = error.localizedDescription
            actions = []
        }
        scanning = false
    }

    private func start(_ chosen: [SyncAction]) {
        // A file inside a new folder needs that folder even if the folder row was switched off.
        var list = chosen
        let folders = Set(chosen.filter { $0.kind == .folder }.map(\.rel))
        for a in actions where a.kind == .folder && !folders.contains(a.rel) {
            if chosen.contains(where: { $0.rel.hasPrefix(a.rel + "/") && $0.kind != .delete }) { list.append(a) }
        }
        list.sort { $0.rel.count < $1.rel.count }
        let src = request.source, dst = request.destination
        TransferQueue.shared.add("Synchronizing \(src.displayName) → \(dst.displayName)", symbol: "arrow.triangle.2.circlepath") { control, progress in
            try await FolderSync.run(list, from: src, to: dst, control: control, progress: progress)
        } onComplete: { [weak app] ok in
            app?.reloadTabs(showing: [dst])
            if ok { app?.playSound("Glass"); app?.showToast("“\(dst.displayName)” is in sync", symbol: "checkmark.circle.fill") }
        }
        TransferQueue.shared.showPanel = true
        dismiss()
    }
}

extension AppModel {
    func startSync() {
        guard isDual else { showToast("Switch to dual pane to synchronize", symbol: "rectangle.split.2x1"); return }
        guard activeTab.url != otherTab.url else { showToast("Both panes show the same folder", symbol: "arrow.triangle.2.circlepath"); return }
        syncRequest = SyncRequest(source: activeTab.url, destination: otherTab.url)
    }
}
