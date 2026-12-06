import AppKit
import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

// MARK: - Formatting

enum Fmt {
    static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func size(_ b: Int64) -> String { bytes.string(fromByteCount: b) }

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .medium
        return f
    }()

    static func permissions(_ mode: Int, isDir: Bool) -> String {
        let chars = Array("rwxrwxrwx")
        var s = isDir ? "d" : "-"
        for i in 0..<9 {
            s.append((mode & (1 << (8 - i))) != 0 ? chars[i] : "-")
        }
        return s
    }
}

// MARK: - Icons

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    private static let perPathExtensions: Set<String> = ["app", "icns", "webloc", "alias", "prefpane", "appex", "bundle"]

    func icon(for item: FileItem) -> NSImage {
        if item.isRemote {
            if item.isDirectory || item.isPackage { return remoteFolder(item.url) }
            let key = "ext:" + item.ext
            if let img = cache.object(forKey: key as NSString) { return img }
            let img = NSWorkspace.shared.icon(for: UTType(filenameExtension: item.ext) ?? .data)
            cache.setObject(img, forKey: key as NSString)
            return img
        }
        let perPath = item.isDirectory || item.isPackage || item.ext.isEmpty || Self.perPathExtensions.contains(item.ext)
        let key = perPath ? item.url.path : "ext:" + item.ext
        if let img = cache.object(forKey: key as NSString) { return img }
        let img: NSImage
        if !perPath, let t = UTType(filenameExtension: item.ext) {
            img = NSWorkspace.shared.icon(for: t)
        } else {
            img = NSWorkspace.shared.icon(forFile: item.url.path)
        }
        cache.setObject(img, forKey: key as NSString)
        return img
    }

    /// Folder icon for a server location; the server root gets a network drive icon.
    private func remoteFolder(_ url: URL) -> NSImage {
        if let a = url.archiveFile, url.remotePath == "/" { return icon(for: a) }
        let key = (url.isRoot ? "remote:root" : "remote:folder") as NSString
        if let img = cache.object(forKey: key) { return img }
        let img = url.isRoot
            ? (NSImage(named: NSImage.networkName) ?? NSWorkspace.shared.icon(for: .folder))
            : NSWorkspace.shared.icon(for: .folder)
        cache.setObject(img, forKey: key)
        return img
    }

    func icon(for url: URL) -> NSImage {
        if url.isSearch { return NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search") ?? NSImage() }
        if url.isRemote { return remoteFolder(url) }
        let key = url.path as NSString
        if let img = cache.object(forKey: key) { return img }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Thumbnails

enum Thumbnails {
    static let cache = NSCache<NSString, NSImage>()

    static func load(_ url: URL, size: CGFloat) async -> NSImage? {
        let key = "\(url.path)@\(Int(size))" as NSString
        if let c = cache.object(forKey: key) { return c }
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        let req = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: size, height: size),
            scale: scale,
            representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
        let img = rep.nsImage
        cache.setObject(img, forKey: key)
        return img
    }
}

struct ThumbnailView: View {
    let item: FileItem
    let size: CGFloat
    @State private var thumb: NSImage?

    var body: some View {
        Image(nsImage: thumb ?? IconCache.shared.icon(for: item))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .shadow(color: thumb == nil ? .clear : .black.opacity(0.18), radius: 2, y: 1)
            .task(id: item.url) {
                guard !item.isDirectory, !item.isRemote else { return }
                thumb = await Thumbnails.load(item.url, size: size)
            }
    }
}

// MARK: - Finder tags

enum FinderTag: String, CaseIterable, Identifiable {
    case red = "Red", orange = "Orange", yellow = "Yellow", green = "Green", blue = "Blue", purple = "Purple", gray = "Gray"
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
    static func color(for name: String) -> Color {
        FinderTag(rawValue: name)?.color ?? .secondary
    }
}

// MARK: - Folder sizing

enum FolderSizer {
    static func size(of url: URL, cancelled: (() -> Bool)? = nil) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        var n = 0
        while let obj = e.nextObject() {
            guard let f = obj as? URL else { continue }
            n += 1
            if n % 2000 == 0, cancelled?() == true { break }
            let v = try? f.resourceValues(forKeys: Set(keys))
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? v?.fileSize ?? 0)
        }
        return total
    }

    /// Sum of logical sizes of a set of URLs (files and folders), used for progress.
    static func logicalSize(of urls: [URL]) -> Int64 {
        var total: Int64 = 0
        for u in urls {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isPackageKey])
            if v?.isDirectory == true {
                if let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey], options: [], errorHandler: { _, _ in true }) {
                    while let obj = e.nextObject() {
                        if let f = obj as? URL { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                    }
                }
            } else {
                total += Int64(v?.fileSize ?? 0)
            }
        }
        return max(total, 1)
    }
}

// MARK: - Naming helpers

enum Naming {
    /// Unique name among `taken` ("name 2.ext", …), for places FileManager can't check (servers).
    static func uniqueName(_ name: String, taken: Set<String>, copyStyle: Bool = false) -> String {
        if !taken.contains(name) { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        func make(_ suffix: String) -> String { ext.isEmpty ? base + suffix : base + suffix + "." + ext }
        if copyStyle, !taken.contains(make(" copy")) { return make(" copy") }
        var n = 2
        while taken.contains(make(copyStyle ? " copy \(n)" : " \(n)")) { n += 1 }
        return make(copyStyle ? " copy \(n)" : " \(n)")
    }

    /// Finder-style unique name: "name 2.ext", "name 3.ext"…; with `copy` style: "name copy.ext", "name copy 2.ext".
    static func uniqueURL(for url: URL, copyStyle: Bool = false) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        func make(_ suffix: String) -> URL {
            let name = ext.isEmpty ? base + suffix : base + suffix + "." + ext
            return dir.appendingPathComponent(name)
        }
        if copyStyle {
            let first = make(" copy")
            if !fm.fileExists(atPath: first.path) { return first }
        }
        var n = 2
        while true {
            let candidate = make(copyStyle ? " copy \(n)" : " \(n)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

// MARK: - Window accessor

struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Misc

extension URL {
    var displayName: String {
        if let spec = searchSpec { return spec.title }
        if isRemote {
            if remotePath == "/" {
                if let a = archiveFile { return a.lastPathComponent }
                return ServerDirectory.server(remoteServerID)?.displayName ?? "Server"
            }
            return (remotePath as NSString).lastPathComponent
        }
        return FileManager.default.displayName(atPath: path)
    }
    var isRoot: Bool { isSearch ? false : isRemote ? remotePath == "/" && !isInArchive : standardizedFileURL.path == "/" }

    var pathComponentsURLs: [URL] {
        if let spec = searchSpec { return (spec.scope?.pathComponentsURLs ?? []) + [self] }
        if isRemote {
            var list = [canonical]
            var u = canonical
            while u.remotePath != "/" { u = u.parentURL; list.insert(u, at: 0) }
            // Inside an archive, the crumbs continue from the folder that holds it.
            if let a = archiveFile { return a.deletingLastPathComponent().pathComponentsURLs + list }
            return list
        }
        var list: [URL] = []
        var u = standardizedFileURL
        list.append(u)
        while u.path != "/" {
            u = u.deletingLastPathComponent().standardizedFileURL
            list.insert(u, at: 0)
        }
        return list
    }

    var abbreviatedPath: String {
        if let spec = searchSpec {
            return "Searching \(spec.scope.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "this Mac") for \(spec.title)"
        }
        if let a = archiveFile { return a.abbreviatedPath + (remotePath == "/" ? "" : remotePath) }
        if isRemote, let s = ServerDirectory.server(remoteServerID) { return s.publicAddress(remotePath) }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// Thread-safe cancellation flag shared between the UI and background work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _value }
    func cancel() { lock.lock(); _value = true; lock.unlock() }
}
