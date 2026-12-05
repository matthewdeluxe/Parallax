import Foundation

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
    var navigationURL: URL { isSymlink ? url.resolvingSymlinksInPath() : url }

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey,
        .localizedTypeDescriptionKey, .tagNamesKey,
    ]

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
