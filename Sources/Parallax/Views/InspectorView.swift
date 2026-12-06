import SwiftUI
import Quartz
import UniformTypeIdentifiers
import ImageIO

struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .compact)!
        v.autostarts = false
        v.shouldCloseWithWindow = false
        v.previewItem = url as NSURL
        return v
    }

    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url {
            v.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) {
        v.close()
    }
}

struct InspectorView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let tab = app.activeTab
        let sel = tab.selectedItems
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if sel.count == 1, let item = sel.first, item.isRemote {
                    RemoteInspector(item: item).id(item.url)
                } else if sel.count == 1, let item = sel.first {
                    SingleInspector(item: item)
                        .id(item.url)
                } else if sel.count > 1 {
                    MultiInspector(items: sel)
                } else {
                    FolderInspector(tab: tab)
                        .id(tab.url)
                }
            }
            .padding(16)
        }
        .background(.background)
    }
}

private struct InfoGrid: View {
    let rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                GridRow {
                    Text(r.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(r.1).textSelection(.enabled).lineLimit(3)
                }
            }
        }
        .font(.system(size: 11.5))
    }
}

private struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .tracking(0.6)
    }
}

struct SingleInspector: View {
    @Environment(AppModel.self) private var app
    let item: FileItem
    @State private var folderSize: Int64?
    @State private var extra: [(String, String)] = []
    @State private var posix: [(String, String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if item.isDirectory {
                    Image(nsImage: IconCache.shared.icon(for: item))
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .frame(height: 150)
                } else if TextFile.isEditable(item) {
                    TextPreview(item: item)
                } else {
                    QuickLookView(url: item.url)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled).lineLimit(3)
                Text(item.kind).font(.callout).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button { app.open([item.url], in: app.activeTab) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                Button { app.quickLookURL = item.url } label: { Label("Look", systemImage: "eye") }
                Button { app.revealInFinder([item.url]) } label: { Label("Finder", systemImage: "macwindow") }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)

            Divider()
            SectionHeader(title: "General")
            InfoGrid(rows: general)

            if !extra.isEmpty {
                SectionHeader(title: "Details")
                InfoGrid(rows: extra)
            }

            SectionHeader(title: "Permissions")
            InfoGrid(rows: posix)

            SectionHeader(title: "Tags")
            HStack(spacing: 8) {
                ForEach(FinderTag.allCases) { t in
                    let on = item.tags.contains(t.rawValue)
                    Button { app.setTag(t, on: [item.url]) } label: {
                        Circle().fill(t.color).frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.white, lineWidth: on ? 2 : 0).padding(1))
                            .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white).opacity(on ? 1 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(t.rawValue)
                }
            }

            if !item.isDirectory {
                SectionHeader(title: "Checksums")
                ChecksumSection(url: item.url).id(item.url)
            }
        }
        .task(id: item.url) { await loadDetails() }
    }

    private var general: [(String, String)] {
        var r: [(String, String)] = []
        if item.isDirectory {
            r.append(("Size", folderSize.map { Fmt.size($0) } ?? "Calculating…"))
        } else {
            r.append(("Size", "\(Fmt.size(item.size)) (\(item.size.formatted()) bytes)"))
        }
        r.append(("Where", item.url.deletingLastPathComponent().abbreviatedPath))
        r.append(("Created", Fmt.longDate.string(from: item.created)))
        r.append(("Modified", Fmt.longDate.string(from: item.modified)))
        if let t = UTType(filenameExtension: item.ext), !item.isDirectory { r.append(("Type", t.identifier)) }
        if item.isSymlink { r.append(("Points to", item.url.resolvingSymlinksInPath().abbreviatedPath)) }
        return r
    }

    private func loadDetails() async {
        let url = item.url
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            posix = [
                ("Mode", Fmt.permissions(mode, isDir: item.isDirectory) + "  (" + String(mode, radix: 8) + ")"),
                ("Owner", attrs[.ownerAccountName] as? String ?? "—"),
                ("Group", attrs[.groupOwnerAccountName] as? String ?? "—"),
            ]
        }
        var ex: [(String, String)] = []
        if let t = UTType(filenameExtension: item.ext), t.conforms(to: .image),
           let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                ex.append(("Dimensions", "\(w) × \(h)"))
            }
            if let dpi = props[kCGImagePropertyDPIWidth] as? Double { ex.append(("Resolution", "\(Int(dpi)) dpi")) }
            if let cs = props[kCGImagePropertyColorModel] as? String { ex.append(("Color", cs)) }
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let d = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                ex.append(("Taken", d))
            }
        }
        if let item = NSMetadataItem(url: url) {
            if let dur = item.value(forAttribute: NSMetadataItemDurationSecondsKey) as? Double {
                ex.append(("Duration", Duration.seconds(dur).formatted(.time(pattern: .hourMinuteSecond))))
            }
            if let from = item.value(forAttribute: NSMetadataItemWhereFromsKey) as? [String], let f = from.first {
                ex.append(("Where from", f))
            }
            if let used = item.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date {
                ex.append(("Last opened", Fmt.date.string(from: used)))
            }
        }
        if let app = NSWorkspace.shared.urlForApplication(toOpen: url), !item.isDirectory {
            ex.append(("Opens with", app.deletingPathExtension().lastPathComponent))
        }
        extra = ex
        if item.isDirectory {
            folderSize = await Task.detached(priority: .utility) { FolderSizer.size(of: url) }.value
        }
    }
}

struct MultiInspector: View {
    let items: [FileItem]
    @State private var total: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { i, item in
                    Image(nsImage: IconCache.shared.icon(for: item))
                        .resizable().frame(width: 96, height: 96)
                        .rotationEffect(.degrees(Double(i) * 7 - 10))
                        .offset(x: CGFloat(i) * 10 - 15)
                        .shadow(radius: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            Text("\(items.count) items selected").font(.system(size: 15, weight: .semibold))
            InfoGrid(rows: [
                ("Files", "\(items.filter { !$0.isDirectory }.count)"),
                ("Folders", "\(items.filter(\.isDirectory).count)"),
                ("Total size", total.map { Fmt.size($0) } ?? "Calculating…"),
            ])
        }
        .task(id: items.map(\.url)) {
            let urls = items.map(\.url)
            total = await Task.detached(priority: .utility) {
                urls.reduce(Int64(0)) { acc, u in
                    let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey])
                    return acc + (v?.isDirectory == true ? FolderSizer.size(of: u) : Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0))
                }
            }.value
        }
    }
}

struct FolderInspector: View {
    let tab: BrowserTab

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(nsImage: IconCache.shared.icon(for: tab.url))
                .resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity).frame(height: 130)
            Text(tab.url.displayName).font(.system(size: 15, weight: .semibold))
            Text(tab.url.abbreviatedPath).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            SectionHeader(title: "Contents")
            InfoGrid(rows: [
                ("Folders", "\(tab.items.filter(\.isDirectory).count)"),
                ("Files", "\(tab.items.filter { !$0.isDirectory }.count)"),
                ("Hidden", "\(tab.items.filter(\.isHidden).count)"),
                ("Files total", Fmt.size(tab.items.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) })),
            ])
            if let server = tab.server {
                SectionHeader(title: "Server")
                InfoGrid(rows: [("Protocol", server.kind.title), ("Address", server.publicAddress("/")), ("User", server.user.isEmpty ? "—" : server.user)])
            }
            if let free = tab.volumeFree, let total = tab.volumeTotal, total > 0 {
                SectionHeader(title: "Volume")
                VStack(alignment: .leading, spacing: 6) {
                    CapacityBar(free: free, total: total, width: 240)
                    Text("\(Fmt.size(free)) available of \(Fmt.size(total))")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Text("Select an item to see its preview and details.")
                .font(.callout).foregroundStyle(.tertiary)
                .padding(.top, 8)
        }
    }
}

/// Details for an item on a server; the preview downloads a working copy on request.
struct RemoteInspector: View {
    @Environment(AppModel.self) private var app
    let item: FileItem
    @State private var preview: URL?
    @State private var loading = false
    @State private var folderSize: Int64?

    private var server: RemoteServer? { ServerDirectory.server(item.url.remoteServerID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let preview {
                    QuickLookView(url: preview)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
                } else {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: IconCache.shared.icon(for: item))
                            .resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity).frame(height: 150)
                        if let s = server { ServerBadge(kind: s.kind, size: 30).offset(x: -60) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled).lineLimit(3)
                Text(item.kind).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button { app.open([item.url], in: app.activeTab) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
                if !item.isDirectory {
                    Button {
                        loading = true
                        Task { preview = await app.fetchWorkingCopy(item); loading = false }
                    } label: {
                        if loading { ProgressView().controlSize(.mini) } else { Label("Preview", systemImage: "eye") }
                    }
                    .disabled(preview != nil || loading)
                }
                if server?.kind == .s3, !item.isDirectory {
                    Button { app.copyRemoteLink([item.url]) } label: { Label("Link", systemImage: "link") }
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Divider()
            SectionHeader(title: "General")
            InfoGrid(rows: rows)
        }
        .task(id: item.url) {
            if item.isDirectory, let sid = item.url.remoteServerID {
                let path = item.url.remotePath
                folderSize = try? await RemoteManager.shared.run(sid) { fs in
                    try await fs.walk(path).reduce(Int64(0)) { $0 + ($1.entry.isDirectory ? 0 : $1.entry.size) }
                }
            }
        }
    }

    private var rows: [(String, String)] {
        var r: [(String, String)] = []
        if item.isDirectory {
            r.append(("Size", folderSize.map { Fmt.size($0) } ?? "Calculating…"))
        } else {
            r.append(("Size", "\(Fmt.size(item.size)) (\(item.size.formatted()) bytes)"))
        }
        r.append(("Where", item.url.parentURL.abbreviatedPath))
        if item.modified != .distantPast { r.append(("Modified", Fmt.longDate.string(from: item.modified))) }
        if let s = server { r.append(("Server", "\(s.displayName) (\(s.kind.title))")) }
        if item.isSymlink { r.append(("Link", "Symbolic link")) }
        return r
    }
}
