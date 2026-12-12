import SwiftUI
import CryptoKit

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
    var rel: String
    /// Path in the destination (NFC when the destination is a server).
    var destRel: String
    let size: Int64
    var include = true
    /// Copies from source to destination (always, in one-way sync). False: the other way, or a delete in the source.
    var toDest = true
    /// Changed on both sides since the last sync; the newer copy wins unless you flip it.
    var conflict = false
    var note: String?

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
    /// Copies a changed file the other way instead (two-way sync).
    mutating func flip(_ r: SyncRequest) {
        toDest.toggle()
        (rel, destRel) = (destRel, rel)
        conflict = false
        note = "Keeping the copy in “\((toDest ? r.source : r.destination).displayName)”"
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

enum SyncMode: String, CaseIterable, Identifiable {
    case oneWay, twoWay
    var id: String { rawValue }
    var title: String { self == .oneWay ? "One way" : "Two way" }
}

enum SyncCompare: String, CaseIterable, Identifiable {
    case sizeAndDate, sizeOnly
    var id: String { rawValue }
    var title: String { self == .sizeAndDate ? "Size and date" : "Size only" }
}

enum FolderSync {
    /// Works out what to change so `dest` matches `source` (one-way, like Transmit's Synchronize).
    /// Repository data that's almost never wanted in a sync.
    static let versionControl: Set<String> = [".git", ".svn", ".hg"]
    static func isVersionControl(_ rel: String) -> Bool { rel.split(separator: "/").contains { versionControl.contains(String($0)) } }

    static func plan(_ source: URL, _ dest: URL, compare: SyncCompare, deleteExtras: Bool, skipVersionControl: Bool = true) async throws -> [SyncAction] {
        async let a = RemoteTransfer.contents(of: source)
        async let b = RemoteTransfer.contents(of: dest)
        var src = try await a, dst = try await b
        if skipVersionControl { src.removeAll { isVersionControl($0.rel) }; dst.removeAll { isVersionControl($0.rel) } }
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

    typealias Listing = [(rel: String, isDir: Bool, size: Int64, modified: Date?)]

    /// Works out what to copy each way so both folders end up with everything.
    ///
    /// Without a record of the last sync nothing is deleted: items missing on one side are copied over.
    /// With one, an item that was there last time and is now gone on one side was deleted there, so it's
    /// deleted on the other side too (unless it changed there since, in which case it's copied back).
    /// Files changed on both sides are conflicts: the newer copy wins, and you can flip each one.
    static func planTwoWay(_ a: URL, _ b: URL, compare: SyncCompare, skipVersionControl: Bool = true) async throws -> [SyncAction] {
        async let la = RemoteTransfer.contents(of: a)
        async let lb = RemoteTransfer.contents(of: b)
        var left = try await la, right = try await lb
        if skipVersionControl { left.removeAll { isVersionControl($0.rel) }; right.removeAll { isVersionControl($0.rel) } }
        let base = SyncBaseline.load(a, b) ?? [:]
        let amap = Dictionary(left.map { ($0.rel.nfc, $0) }, uniquingKeysWith: { x, _ in x })
        let bmap = Dictionary(right.map { ($0.rel.nfc, $0) }, uniquingKeysWith: { x, _ in x })
        func name(_ rel: String, on side: URL) -> String { side.isRemote ? rel.nfc : rel }
        func same(_ x: Listing.Element, _ y: Listing.Element) -> Bool {
            guard x.size == y.size else { return false }
            guard compare == .sizeAndDate, let xm = x.modified, let ym = y.modified else { return true }
            return abs(xm.timeIntervalSince(ym)) <= 2
        }
        func changed(_ e: Listing.Element, since s: SyncBaseline.Side) -> Bool {
            if e.size != s.size { return true }
            guard compare == .sizeAndDate, let m = e.modified, let sm = s.modified else { return false }
            return abs(m.timeIntervalSince(sm)) > 2
        }
        func copy(_ e: Listing.Element, toB: Bool, kind: SyncAction.Kind? = nil, conflict: Bool = false, note: String? = nil) -> SyncAction {
            SyncAction(kind: kind ?? (e.isDir ? .folder : .add), rel: e.rel, destRel: name(e.rel, on: toB ? b : a),
                       size: e.isDir ? 0 : e.size, toDest: toB, conflict: conflict, note: note)
        }
        var out: [SyncAction] = []
        let keys = Set(amap.keys).union(bmap.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for k in keys {
            if Clutter.isClutter((k as NSString).lastPathComponent) { continue }
            let ea = amap[k], eb = bmap[k], was = base[k]
            switch (ea, eb) {
            case let (x?, y?):
                if x.isDir || y.isDir || same(x, y) { continue }
                let aChanged = was.map { changed(x, since: $0.a) } ?? true
                let bChanged = was.map { changed(y, since: $0.b) } ?? true
                // Synced last time and untouched since (copies can carry different dates).
                if was != nil && !aChanged && !bChanged { continue }
                if aChanged && !bChanged {
                    out.append(copy(x, toB: true, kind: .update))
                } else if bChanged && !aChanged {
                    out.append(copy(y, toB: false, kind: .update))
                } else {
                    let aNewer = (x.modified ?? .distantPast) >= (y.modified ?? .distantPast)
                    out.append(copy(aNewer ? x : y, toB: aNewer, kind: .update, conflict: true,
                                    note: was == nil ? "Different on each side" : "Changed on both sides"))
                }
            case let (x?, nil):
                out.append(contentsOf: oneSided(x, onA: true, was: was))
            case let (nil, y?):
                out.append(contentsOf: oneSided(y, onA: false, was: was))
            default: break
            }
        }
        func oneSided(_ e: Listing.Element, onA: Bool, was: SyncBaseline.Entry?) -> [SyncAction] {
            guard let was else { return [copy(e, toB: onA)] }
            // It was on both sides last time, so it's been deleted on the other one.
            if !e.isDir && changed(e, since: onA ? was.a : was.b) {
                return [copy(e, toB: onA, note: "Deleted on the other side, but changed here since")]
            }
            return [SyncAction(kind: .delete, rel: e.rel, destRel: e.rel, size: e.isDir ? 0 : e.size, toDest: !onA,
                               note: "Deleted in “\((onA ? b : a).displayName)”")]
        }
        // A folder that still has something to copy out of it isn't deleted: it's recreated on the other side instead.
        var result: [SyncAction] = []
        for act in out {
            guard act.kind == .delete else { result.append(act); continue }
            let fromSameSide = out.contains { $0.kind != .delete && $0.toDest != act.toDest && $0.rel.hasPrefix(act.rel + "/") }
            if fromSameSide {
                result.append(SyncAction(kind: .folder, rel: act.rel, destRel: name(act.rel, on: act.toDest ? a : b), size: 0, toDest: !act.toDest))
                continue
            }
            // Deleting a folder takes its contents with it.
            if result.contains(where: { $0.kind == .delete && $0.toDest == act.toDest && act.rel.hasPrefix($0.rel + "/") }) { continue }
            result.append(act)
        }
        return result
    }

    /// Remembers both folders as they are now, for the next two-way sync. `unsynced` holds the relative paths of
    /// planned changes that weren't applied (switched off in the preview), which must not be recorded as in sync.
    static func recordBaseline(_ a: URL, _ b: URL, unsynced: Set<String> = []) async throws {
        async let la = RemoteTransfer.contents(of: a)
        async let lb = RemoteTransfer.contents(of: b)
        try SyncBaseline.save(a, b, try await la, try await lb, unsynced: unsynced)
    }

    /// Applies the chosen actions in the transfer queue.
    static func run(_ actions: [SyncAction], from source: URL, to dest: URL, control: TransferControl, progress: TransferProgress) async throws {
        let copies = actions.filter { $0.kind == .add || $0.kind == .update }
        let weight: Int64 = source.isRemote && dest.isRemote ? 2 : 1
        progress.setTotals(bytes: copies.reduce(Int64(0)) { $0 + $1.size } * weight, files: actions.count)
        // Where each action reads from and writes to.
        func from(_ a: SyncAction) -> URL { a.toDest ? source : dest }
        func to(_ a: SyncAction) -> URL { a.toDest ? dest : source }
        func key(_ prefix: String, _ a: SyncAction) -> String { "\(prefix):\(a.toDest ? ">" : "<"):\(a.rel)" }
        // Every path stays inside the two folders being synced, whatever names the listings returned.
        for a in actions {
            try RemoteTransfer.requireInside(to(a).child(a.destRel), to(a))
            if a.kind != .delete { try RemoteTransfer.requireInside(from(a).child(a.rel), from(a)) }
        }
        for f in actions.filter({ $0.kind == .folder }).sorted(by: { $0.rel.count < $1.rel.count }) {
            try await control.checkpoint()
            if progress.isCompleted(key("folder", f)) { continue }
            progress.begin(f.rel)
            try await RemoteTransfer.makeFolder(to(f).child(f.destRel))
            progress.finish(key("folder", f))
        }
        for c in copies {
            try await control.checkpoint()
            let k = key("copy", c)
            if progress.isCompleted(k) { progress.add(c.size * weight); progress.finish(k); continue }
            progress.begin((c.rel as NSString).lastPathComponent)
            // Parent folders of files inside new folders were created above.
            try await RemoteTransfer.copyFile(from(c).child(c.rel), to(c).child(c.destRel), policy: .replace, control: control, progress: progress)
            progress.finish(k)
        }
        for d in actions.filter({ $0.kind == .delete }).sorted(by: { $0.rel.count > $1.rel.count }) {
            try await control.checkpoint()
            if progress.isCompleted(key("delete", d)) { continue }
            progress.begin(d.rel)
            try await RemoteTransfer.deleteSource(TransferSource(url: to(d).child(d.destRel), isDirectory: nil))
            progress.finish(key("delete", d))
        }
    }
}

/// What two folders looked like after their last two-way sync, so deletions can be told apart from new items.
enum SyncBaseline {
    struct Side: Codable { var size: Int64; var modified: Date? }
    struct Entry: Codable { var isDir: Bool; var a: Side; var b: Side }
    private struct File: Codable { var a: String; var b: String; var date: Date; var entries: [String: Entry] }

    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Parallax/Sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// One file per pair of folders, whichever way round they're given.
    private static func location(_ a: URL, _ b: URL) -> (URL, swapped: Bool) {
        let x = a.absoluteString, y = b.absoluteString
        let key = x < y ? x + "\n" + y : y + "\n" + x
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24)
        return (folder.appendingPathComponent("\(name).json"), x > y)
    }

    static func load(_ a: URL, _ b: URL) -> [String: Entry]? {
        let (u, swapped) = location(a, b)
        guard let d = try? Data(contentsOf: u), let f = try? JSONDecoder().decode(File.self, from: d) else { return nil }
        return swapped ? f.entries.mapValues { Entry(isDir: $0.isDir, a: $0.b, b: $0.a) } : f.entries
    }

    static func lastSynced(_ a: URL, _ b: URL) -> Date? {
        let (u, _) = location(a, b)
        guard let d = try? Data(contentsOf: u), let f = try? JSONDecoder().decode(File.self, from: d) else { return nil }
        return f.date
    }

    /// Saves both listings as the new baseline. Items under a path in `unsynced` (switched off in the preview)
    /// keep their previous record, or get none, so the next sync still sees them as different.
    static func save(_ a: URL, _ b: URL, _ left: FolderSync.Listing, _ right: FolderSync.Listing, unsynced: Set<String> = []) throws {
        let (u, swapped) = location(a, b)
        let previous = (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.entries ?? [:]
        let skipped = Set(unsynced.map(\.nfc))
        func isSkipped(_ rel: String) -> Bool {
            skipped.contains(rel) || skipped.contains { rel.hasPrefix($0 + "/") }
        }
        let rmap = Dictionary(right.map { ($0.rel.nfc, $0) }, uniquingKeysWith: { x, _ in x })
        var entries: [String: Entry] = [:]
        for l in left {
            let k = l.rel.nfc
            if !skipped.isEmpty && isSkipped(k) {
                if let old = previous[k] { entries[k] = old }
                continue
            }
            guard let r = rmap[k], l.isDir == r.isDir else { continue }
            let sa = Side(size: l.isDir ? 0 : l.size, modified: l.modified), sb = Side(size: r.isDir ? 0 : r.size, modified: r.modified)
            entries[k] = Entry(isDir: l.isDir, a: swapped ? sb : sa, b: swapped ? sa : sb)
        }
        // A skipped item that's now only on the right keeps its record too, so a skipped delete is offered again.
        for r in right where !skipped.isEmpty && entries[r.rel.nfc] == nil && isSkipped(r.rel.nfc) {
            if let old = previous[r.rel.nfc] { entries[r.rel.nfc] = old }
        }
        let (x, y) = swapped ? (b, a) : (a, b)
        try JSONEncoder().encode(File(a: x.absoluteString, b: y.absoluteString, date: Date(), entries: entries)).write(to: u, options: .atomic)
    }

    static func forget(_ a: URL, _ b: URL) { try? FileManager.default.removeItem(at: location(a, b).0) }
}

/// Preview of a one-way sync, with every change listed and switchable before anything happens.
struct SyncSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var request: SyncRequest
    @State private var compare: SyncCompare = .sizeAndDate
    @AppStorage("syncMode") private var modeRaw = SyncMode.oneWay.rawValue
    @AppStorage("syncSkipVCS") private var skipVCS = true
    @State private var lastSynced: Date?
    private var mode: SyncMode { SyncMode(rawValue: modeRaw) ?? .oneWay }
    private var twoWay: Bool { mode == .twoWay }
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
        .task(id: "\(request.source)|\(request.destination)|\(compare.rawValue)|\(deleteExtras)|\(modeRaw)|\(skipVCS)") { await scan() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            endpoint(request.source, label: twoWay ? "Between" : "From")
            if twoWay {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.tint)
                    .frame(width: 30)
            } else {
                Button {
                    request = SyncRequest(source: request.destination, destination: request.source)
                } label: {
                    Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .clipShape(Circle())
                .help("Swap direction")
            }
            endpoint(request.destination, label: twoWay ? "And" : "To")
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 18) {
                Picker("Sync", selection: $modeRaw) {
                    ForEach(SyncMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).fixedSize()
                Picker("Compare by", selection: $compare) {
                    ForEach(SyncCompare.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Toggle("Skip .git folders", isOn: $skipVCS)
                    .help("Leave out version-control data (.git, .svn, .hg), which belongs to each copy of a repository")
                if !twoWay {
                    Toggle("Delete items not in “\(request.source.displayName)”", isOn: $deleteExtras)
                }
                Spacer()
            }
            if twoWay {
                HStack(spacing: 4) {
                    Image(systemName: lastSynced == nil ? "info.circle" : "clock")
                    if let lastSynced {
                        Text("Last synced \(lastSynced.formatted(.relative(presentation: .named))). Items deleted on one side since then are deleted on the other.")
                    } else {
                        Text("First two-way sync of these folders: nothing will be deleted. Parallax remembers the result so deletions sync next time.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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
                Text(twoWay ? "“\(request.source.displayName)” and “\(request.destination.displayName)” have the same files."
                            : "“\(request.destination.displayName)” has everything in “\(request.source.displayName)”.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach($actions) { $a in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $a.include).labelsHidden()
                        Image(systemName: a.conflict ? "exclamationmark.triangle.fill" : a.symbol).foregroundStyle(a.conflict ? .orange : a.color)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((a.rel as NSString).lastPathComponent).lineLimit(1)
                            let parent = (a.rel as NSString).deletingLastPathComponent
                            let detail = [parent.isEmpty ? nil : parent, a.note].compactMap { $0 }.joined(separator: " · ")
                            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(a.conflict ? .orange : .secondary).lineLimit(1) }
                        }
                        Spacer()
                        if twoWay {
                            let target = a.toDest ? request.destination : request.source
                            if a.kind == .update {
                                // Changed files can go either way; flip to keep the other copy.
                                Button { a.flip(request) } label: {
                                    Image(systemName: a.toDest ? "arrow.right" : "arrow.left")
                                }
                                .buttonStyle(.borderless)
                                .help("Copy \(a.toDest ? "to “\(request.destination.displayName)”" : "to “\(request.source.displayName)”"). Click to copy the other way instead.")
                            } else {
                                Image(systemName: a.kind == .delete ? "trash" : (a.toDest ? "arrow.right" : "arrow.left"))
                                    .foregroundStyle(.secondary)
                                    .help(a.kind == .delete ? "Delete in “\(target.displayName)”" : "Copy to “\(target.displayName)”")
                            }
                        }
                        Text(a.verb).font(.caption).foregroundStyle(a.color).frame(minWidth: 64, alignment: .trailing)
                        Text(a.size > 0 ? Fmt.size(a.size) : "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 70, alignment: .trailing)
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
            if twoWay {
                lastSynced = SyncBaseline.lastSynced(request.source, request.destination)
                actions = try await FolderSync.planTwoWay(request.source, request.destination, compare: compare, skipVersionControl: skipVCS)
                // Already matching: remember that, so later deletions are recognised.
                if actions.isEmpty {
                    try? await FolderSync.recordBaseline(request.source, request.destination)
                    lastSynced = Date()
                }
            } else {
                actions = try await FolderSync.plan(request.source, request.destination, compare: compare, deleteExtras: deleteExtras, skipVersionControl: skipVCS)
            }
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
        let both = twoWay
        let final = list
        // Changes left out of this sync stay out of the baseline, so they show up again next time.
        let applied = Set(final.map(\.id))
        let unsynced = Set(actions.filter { !applied.contains($0.id) }.flatMap { [$0.rel, $0.destRel] })
        TransferQueue.shared.add("Synchronizing \(src.displayName) \(both ? "⇄" : "→") \(dst.displayName)", symbol: "arrow.triangle.2.circlepath") { control, progress in
            try await FolderSync.run(final, from: src, to: dst, control: control, progress: progress)
            if both { try await FolderSync.recordBaseline(src, dst, unsynced: unsynced) }
        } onComplete: { [weak app] ok in
            app?.reloadTabs(showing: both ? [src, dst] : [dst])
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
