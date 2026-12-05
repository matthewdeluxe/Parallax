import Foundation
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    /// Path relative to the browsed folder (differs from `name` in Flat View).
    let relativePath: String
    let ext: String
    /// True for real folders (and symlinks to folders); false for packages like .app.
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isSymlink: Bool
    let size: Int64
    let modified: Date
    let created: Date
    let kind: String
    let tags: [String]
    var folderSize: Int64?

    var id: URL { url }

    var sortSize: Int64 { isDirectory ? (folderSize ?? -1) : size }
    var displaySize: String {
        if isDirectory { return folderSize.map(Fmt.size) ?? "—" }
        return Fmt.size(size)
    }

    /// Where to navigate when "opening" this folder (resolves symlinks).
    var navigationURL: URL { isSymlink && !url.isRemote ? url.resolvingSymlinksInPath() : url }
    var isRemote: Bool { url.isRemote }

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey,
        .localizedTypeDescriptionKey, .tagNamesKey,
    ]

    /// An item on a server.
    init(remote url: URL, entry: RemoteEntry, relativePath: String? = nil) {
        self.url = url
        self.name = entry.name
        self.relativePath = relativePath ?? entry.name
        self.ext = (entry.name as NSString).pathExtension.lowercased()
        let pkg = !entry.isDirectory ? false : ["app", "bundle", "framework", "photoslibrary"].contains(self.ext)
        self.isPackage = pkg
        self.isDirectory = entry.isDirectory && !pkg
        self.isHidden = entry.name.hasPrefix(".")
        self.isSymlink = entry.isSymlink
        self.size = entry.size
        self.modified = entry.modified ?? .distantPast
        self.created = entry.modified ?? .distantPast
        if entry.isDirectory {
            self.kind = "Folder"
        } else {
            self.kind = UTType(filenameExtension: self.ext)?.localizedDescription ?? "Document"
        }
        self.tags = []
        self.folderSize = nil
    }

    init?(url: URL, relativeTo base: URL? = nil) {
        guard let v = try? url.resourceValues(forKeys: Set(Self.keys)) else { return nil }
        self.url = url
        self.name = url.lastPathComponent
        if let base {
            let b = base.standardizedFileURL.path
            let p = url.standardizedFileURL.path
            self.relativePath = p.hasPrefix(b + "/") ? String(p.dropFirst(b.count + 1)) : url.lastPathComponent
        } else {
            self.relativePath = url.lastPathComponent
        }
        self.ext = url.pathExtension.lowercased()
        let symlink = v.isSymbolicLink ?? false
        var dir = v.isDirectory ?? false
        if symlink {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.resolvingSymlinksInPath().path, isDirectory: &isDir) {
                dir = isDir.boolValue
            }
        }
        let pkg = v.isPackage ?? false
        self.isPackage = pkg
        self.isDirectory = dir && !pkg
        self.isHidden = v.isHidden ?? url.lastPathComponent.hasPrefix(".")
        self.isSymlink = symlink
        self.size = Int64(v.fileSize ?? 0)
        self.modified = v.contentModificationDate ?? .distantPast
        self.created = v.creationDate ?? .distantPast
        self.kind = v.localizedTypeDescription ?? (dir ? "Folder" : "Document")
        self.tags = v.tagNames ?? []
        self.folderSize = nil
    }
}
