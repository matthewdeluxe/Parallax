import Foundation

/// Something to copy. `isDirectory` may be unknown for remote URLs that aren't in any open listing.
struct TransferSource: Sendable {
    let url: URL
    var isDirectory: Bool?
    var size: Int64 = 0
}

/// Copies and moves between any two places — this Mac or any saved server — file by file,
/// reporting bytes to a `TransferProgress` and honouring pause and cancel.
extension String {
    /// Unicode NFC, the form servers and other platforms expect for file names.
    var nfc: String { precomposedStringWithCanonicalMapping }
}

enum RemoteTransfer {
    private enum Step {
        case folder(URL)
        case file(from: URL, to: URL, size: Int64)
    }

    // MARK: Listing anywhere

    static func names(in folder: URL) async throws -> Set<String> {
        if let sid = folder.remoteServerID {
            let path = folder.remotePath
            return Set(try await RemoteManager.shared.run(sid) { try await $0.list(path) }.map(\.name))
        }
        return Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    /// Fills in whether a remote source is a folder, by looking at its parent's listing.
    private static func resolve(_ s: TransferSource) async throws -> TransferSource {
        guard s.isDirectory == nil else { return s }
        if let sid = s.url.remoteServerID {
            let parent = s.url.parentURL.remotePath, name = s.url.lastPathComponent
            let entry = try await RemoteManager.shared.run(sid) { try await $0.list(parent) }.first { $0.name == name }
            return TransferSource(url: s.url, isDirectory: entry?.isDirectory ?? false, size: entry?.size ?? 0)
        }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: s.url.path, isDirectory: &isDir)
        let size = (try? s.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return TransferSource(url: s.url, isDirectory: isDir.boolValue, size: Int64(size))
    }

    /// Every item inside a folder: relative path, whether it's a folder, size, modification date.
    static func contents(of folder: URL) async throws -> [(rel: String, isDir: Bool, size: Int64, modified: Date?)] {
        if let sid = folder.remoteServerID {
            let path = folder.remotePath
            return try await RemoteManager.shared.run(sid) { try await $0.walk(path) }
                .map { ($0.relative, $0.entry.isDirectory && !$0.entry.isSymlink, $0.entry.size, $0.entry.modified) }
        }
        var out: [(String, Bool, Int64, Date?)] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return [] }
        let base = folder.standardizedFileURL.path
        while let u = e.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let p = u.standardizedFileURL.path
            let rel = p.hasPrefix(base + "/") ? String(p.dropFirst(base.count + 1)) : u.lastPathComponent
            let isDir = (v?.isDirectory ?? false) && !(v?.isSymbolicLink ?? false)
            out.append((rel, isDir, Int64(v?.fileSize ?? 0), v?.contentModificationDate))
        }
        return out
    }

    // MARK: Containment

    /// True when `u` is `root` or somewhere inside it. A last check before writing, so a name from a server
    /// can never put a file outside the folder it was meant for.
    static func isInside(_ u: URL, _ root: URL) -> Bool {
        if let id = u.remoteServerID {
            guard id == root.remoteServerID else { return false }
            let r = root.remotePath, p = u.remotePath
            return p == r || r == "/" || p.hasPrefix(r + "/")
        }
        guard u.isFileURL, root.isFileURL else { return false }
        let r = root.standardizedFileURL.path, p = u.standardizedFileURL.path
        return p == r || r == "/" || p.hasPrefix(r + "/")
    }

    /// Throws unless `u` is inside `root`.
    static func requireInside(_ u: URL, _ root: URL) throws {
        guard isInside(u, root) else {
            throw RemoteError.message("Parallax skipped this transfer because an item’s name would have put it outside “\(root.lastPathComponent)”.")
        }
    }

    // MARK: Run

    /// Copies (or moves) `sources` into the folder `dest`. Returns the top-level destination URLs.
    @discardableResult
    static func run(_ sources: [TransferSource], to dest: URL, kind: TransferKind, policy: ConflictPolicy,
                    control: TransferControl, progress: TransferProgress) async throws -> [URL] {
        var taken = try await names(in: dest)
        var steps: [Step] = []
        var created: [URL] = []
        var moved: [TransferSource] = []

        for raw in sources {
            try await control.checkpoint()
            let src = try await resolve(raw)
            // Servers get precomposed (NFC) names; macOS can hand out decomposed ones.
            let toServer = dest.isRemote
            var name = toServer ? src.url.lastPathComponent.nfc : src.url.lastPathComponent
            if taken.contains(name) {
                switch policy {
                case .skip: continue
                case .keepBoth: name = Naming.uniqueName(name, taken: taken)
                case .replace: break
                }
            }
            taken.insert(name)
            let target = dest.child(name)
            try requireInside(target, dest)
            created.append(target)
            moved.append(src)
            if src.isDirectory == true {
                steps.append(.folder(target))
                for c in try await contents(of: src.url) {
                    let from = src.url.child(c.rel), to = target.child(toServer ? c.rel.nfc : c.rel)
                    try requireInside(to, target)
                    steps.append(c.isDir ? .folder(to) : .file(from: from, to: to, size: c.size))
                }
            } else {
                steps.append(.file(from: src.url, to: target, size: src.size))
            }
        }

        // Server-to-server copies pass through this Mac, so they count twice.
        let weight: (URL, URL) -> Int64 = { a, b in a.isRemote && b.isRemote ? 2 : 1 }
        let total = steps.reduce(Int64(0)) { acc, s in
            if case let .file(f, t, size) = s { return acc + size * weight(f, t) }
            return acc
        }
        let files = steps.filter { if case .file = $0 { true } else { false } }.count
        progress.setTotals(bytes: total, files: files)

        for step in steps {
            try await control.checkpoint()
            switch step {
            case .folder(let u):
                try await makeFolder(u)
            case let .file(from, to, size):
                let key = to.absoluteString
                if progress.isCompleted(key) {
                    progress.add(size * weight(from, to))
                    progress.finish(key)
                    continue
                }
                progress.begin(from.lastPathComponent)
                try await copyFile(from, to, policy: policy, control: control, progress: progress)
                progress.finish(key)
            }
        }

        if kind == .move {
            for s in moved { try await deleteSource(s) }
        }
        return created
    }

    // MARK: Primitives

    static func makeFolder(_ u: URL) async throws {
        if let sid = u.remoteServerID {
            let path = u.remotePath
            let parent = u.parentURL.remotePath, name = u.lastPathComponent
            try await RemoteManager.shared.run(sid) { fs in
                do { try await fs.makeDirectory(path) } catch {
                    // Fine if it already exists (merging into a folder).
                    let exists = (try? await fs.list(parent))?.contains { $0.name == name && $0.isDirectory } ?? false
                    if !exists { throw error }
                }
            }
        } else {
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        }
    }

    static func copyFile(_ from: URL, _ to: URL, policy: ConflictPolicy, control: TransferControl, progress: TransferProgress) async throws {
        let add: ByteProgress = { progress.add($0) }
        switch (from.remoteServerID, to.remoteServerID) {
        case (nil, nil):
            let fm = FileManager.default
            if fm.fileExists(atPath: to.path) { try fm.trashItem(at: to, resultingItemURL: nil) }
            try fm.copyItem(at: from, to: to)
            progress.add(Int64((try? from.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0))

        case (nil, let sid?):
            let path = to.remotePath
            try await RemoteManager.shared.run(sid) { try await $0.upload(from, to: path, control: control, progress: add) }

        case (let sid?, nil):
            let part = to.deletingLastPathComponent().appendingPathComponent(".\(to.lastPathComponent).parallax-part")
            let path = from.remotePath
            do {
                try await RemoteManager.shared.run(sid) { try await $0.download(path, to: part, control: control, progress: add) }
                let fm = FileManager.default
                if fm.fileExists(atPath: to.path) { try fm.trashItem(at: to, resultingItemURL: nil) }
                try fm.moveItem(at: part, to: to)
            } catch {
                try? FileManager.default.removeItem(at: part)
                throw error
            }

        case let (a?, b?):
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("parallax-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let src = from.remotePath, dst = to.remotePath
            try await RemoteManager.shared.run(a) { try await $0.download(src, to: tmp, control: control, progress: add) }
            try await RemoteManager.shared.run(b) { try await $0.upload(tmp, to: dst, control: control, progress: add) }
        }
    }

    static func deleteSource(_ s: TransferSource) async throws {
        if let sid = s.url.remoteServerID {
            let path = s.url.remotePath, dir = s.isDirectory ?? false
            try await RemoteManager.shared.run(sid) { try await $0.delete(path, isDirectory: dir) }
        } else {
            try FileManager.default.trashItem(at: s.url, resultingItemURL: nil)
        }
    }

    /// Deletes remote items (permanently — servers have no Trash).
    static func delete(_ items: [TransferSource], progress: TransferProgress, control: TransferControl) async throws {
        progress.setTotals(bytes: 0, files: items.count)
        for raw in items {
            try await control.checkpoint()
            let s = try await resolve(raw)
            progress.begin(s.url.lastPathComponent)
            try await deleteSource(s)
            progress.finish(s.url.absoluteString)
        }
    }
}
