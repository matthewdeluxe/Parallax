import Foundation
import CryptoKit

/// Maps archive locations to stable IDs so a zip can be browsed through `remote://<id>/path` URLs.
/// IDs come from the archive's path, so restored tabs find the same archive again.
enum ArchiveRegistry {
    private static let key = "archiveLocations"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var map: [UUID: URL] = {
        let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return Dictionary(saved.compactMap { k, v in UUID(uuidString: k).map { ($0, URL(fileURLWithPath: v)) } },
                          uniquingKeysWith: { a, _ in a })
    }()

    static let extensions: Set<String> = ["zip"]

    static func isArchive(_ url: URL) -> Bool { url.isFileURL && extensions.contains(url.pathExtension.lowercased()) }

    static func id(for archive: URL) -> UUID {
        let path = archive.standardizedFileURL.path
        var bytes = Array(SHA256.hash(data: Data(("parallax-archive:" + path).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        lock.lock()
        let isNew = map[id] == nil
        map[id] = URL(fileURLWithPath: path)
        if map.count > 200 { map = map.filter { FileManager.default.fileExists(atPath: $0.value.path) } }
        let snapshot = map
        lock.unlock()
        if isNew {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key.uuidString, $0.value.path) }), forKey: key)
        }
        return id
    }

    static func archive(_ id: UUID?) -> URL? {
        guard let id else { return nil }
        lock.lock(); defer { lock.unlock() }
        return map[id]
    }

    /// The root of an archive, ready to navigate to.
    static func rootURL(_ archive: URL) -> URL { RemoteURL.make(id(for: archive), "/") }
}

extension URL {
    /// The zip file this location is inside, if it's an archive location.
    var archiveFile: URL? { ArchiveRegistry.archive(remoteServerID) }
    var isInArchive: Bool { archiveFile != nil }

    /// The local folder that best stands for this location: itself on this Mac, the archive's folder inside an archive,
    /// nothing on a server.
    var localFolder: URL? {
        if isFileURL { return self }
        if let spec = searchSpec { return spec.scope }
        return archiveFile?.deletingLastPathComponent()
    }
}

/// Browses and edits a zip archive through the same interface as a server.
///
/// Reads come from the archive on disk. Every change writes a complete new archive next to it and swaps it in,
/// so an interrupted change never leaves a damaged zip. Adding files clones the archive (instant on APFS)
/// and appends; deleting and renaming rewrite it.
final class ZipFileSystem: RemoteFileSystem, @unchecked Sendable {
    let archive: URL
    private let lock = NSLock()
    private var directory = ZipReader.Directory(entries: [], centralOffset: 0)
    private var stamp: [FileAttributeKey: AnyHashable] = [:]
    /// Changes run one at a time.
    private let writer = DispatchQueue(label: "parallax.zip.writer")

    init(_ archive: URL) throws {
        self.archive = archive
        try reloadIfChanged(force: true)
    }

    private var name: String { archive.lastPathComponent }

    // MARK: State

    private func currentStamp() throws -> [FileAttributeKey: AnyHashable] {
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw RemoteError.message("“\(name)” is no longer at \((archive.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).")
        }
        let a = try FileManager.default.attributesOfItem(atPath: archive.path)
        var s: [FileAttributeKey: AnyHashable] = [:]
        for k in [FileAttributeKey.size, .modificationDate, .systemFileNumber] { s[k] = a[k] as? AnyHashable }
        return s
    }

    /// Re-reads the central directory if the file changed on disk.
    private func reloadIfChanged(force: Bool = false) throws {
        let s = try currentStamp()
        lock.lock()
        let same = s == stamp
        lock.unlock()
        if same && !force { return }
        let dir = try ZipReader.read(archive)
        lock.lock()
        directory = dir
        stamp = s
        lock.unlock()
    }

    private var entries: [ZipEntry] { lock.withLock { directory.entries } }

    private static func key(_ path: String) -> String { String(RemoteURL.normalize(path).dropFirst()) }

    /// Hidden from listings: macOS resource-fork shadows.
    private static func isJunk(_ name: String) -> Bool { name.hasPrefix("__MACOSX/") || name == "__MACOSX/" }

    // MARK: Reading

    func list(_ path: String) async throws -> [RemoteEntry] {
        try reloadIfChanged()
        let base = Self.key(path)
        let prefix = base.isEmpty ? "" : base + "/"
        var out: [String: RemoteEntry] = [:]
        var found = base.isEmpty
        for e in entries where !Self.isJunk(e.name) && e.name.hasPrefix(prefix) {
            found = true
            let rest = e.name.dropFirst(prefix.count)
            guard !rest.isEmpty else { continue }
            if let slash = rest.firstIndex(of: "/") {
                let n = String(rest[..<slash])
                let explicit = rest.index(after: slash) == rest.endIndex
                if explicit || out[n] == nil {
                    out[n] = RemoteEntry(name: n, isDirectory: true, size: 0, modified: explicit ? e.modified : out[n]?.modified ?? e.modified)
                }
            } else {
                out[String(rest)] = RemoteEntry(name: String(rest), isDirectory: false, size: Int64(e.size), modified: e.modified)
            }
        }
        if !found {
            throw RemoteError.message("“\((path as NSString).lastPathComponent)” isn’t in \(name).")
        }
        return Array(out.values)
    }

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        try reloadIfChanged()
        let k = Self.key(path)
        guard let e = entries.first(where: { $0.name == k }) else {
            throw RemoteError.message("“\((path as NSString).lastPathComponent)” isn’t in \(name).")
        }
        let archive = self.archive, name = self.name
        try await Task.detached(priority: .userInitiated) {
            FileManager.default.createFile(atPath: local.path, contents: nil)
            let out = try FileHandle(forWritingTo: local)
            defer { try? out.close() }
            let h = try FileHandle(forReadingFrom: archive)
            defer { try? h.close() }
            try ZipReader.extract(h, e, archiveName: name) { d in
                try control.check()
                try out.write(contentsOf: d)
                progress(Int64(d.count))
            }
            if e.modified > .distantPast {
                try? FileManager.default.setAttributes([.modificationDate: e.modified], ofItemAtPath: local.path)
            }
        }.value
    }

    // MARK: Changing

    private enum Item {
        case existing(ZipEntry)
        case staged(name: String, StagedData, Date)
        case folder(name: String, Date)

        var name: String {
            switch self {
            case .existing(let e): e.name
            case .staged(let n, _, _), .folder(let n, _): n
            }
        }
    }

    /// Runs a change on the writer queue: `edit` turns the current entries into the new list, which is then written.
    private func change(_ edit: @escaping @Sendable ([ZipEntry]) throws -> [Item]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            writer.async {
                do {
                    try self.reloadIfChanged()
                    let items = try edit(self.entries)
                    try self.write(items)
                    try self.reloadIfChanged(force: true)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func write(_ items: [Item]) throws {
        let fm = FileManager.default
        let old = entries
        let tempDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: archive, create: true)
        defer { try? fm.removeItem(at: tempDir) }
        let temp = tempDir.appendingPathComponent(name)

        // Only additions after the existing entries, in order: clone and append.
        let keepsAll = items.count >= old.count && zip(items, old).allSatisfy { item, e in
            if case .existing(let x) = item { return x.name == e.name && x.localOffset == e.localOffset }
            return false
        }
        let src = try FileHandle(forReadingFrom: archive)
        defer { try? src.close() }
        var written: [ZipEntry] = []
        if keepsAll {
            try fm.copyItem(at: archive, to: temp)
            let h = try FileHandle(forUpdating: temp)
            defer { try? h.close() }
            let start = lock.withLock { directory.centralOffset }
            try h.truncate(atOffset: start)
            try h.seek(toOffset: start)
            written = old
            for item in items.dropFirst(old.count) { written.append(try writeItem(item, to: h, from: src)) }
            try ZipWriter.writeCentral(h, written)
        } else {
            fm.createFile(atPath: temp.path, contents: nil)
            let h = try FileHandle(forWritingTo: temp)
            defer { try? h.close() }
            for item in items { written.append(try writeItem(item, to: h, from: src)) }
            try ZipWriter.writeCentral(h, written)
        }
        _ = try fm.replaceItemAt(archive, withItemAt: temp, backupItemName: nil, options: [])
    }

    private func writeItem(_ item: Item, to h: FileHandle, from src: FileHandle) throws -> ZipEntry {
        switch item {
        case .existing(let e):
            let dataStart = try ZipReader.dataOffset(src, e, archiveName: name)
            let out = try ZipWriter.writeLocal(h, name: e.name, method: e.method, crc: e.crc, compressedSize: e.compressedSize,
                                               size: e.size, modified: e.modified, mode: e.unixMode)
            try src.seek(toOffset: dataStart)
            try ZipWriter.copy(src, to: h, count: e.compressedSize)
            // Encryption headers travel with the data; keep the flag so readers know.
            var kept = out
            kept.flags |= e.flags & 1
            if e.flags & 1 != 0 { try patchFlags(h, at: out.localOffset, flags: kept.flags) }
            return kept
        case let .staged(n, data, modified):
            let out = try ZipWriter.writeLocal(h, name: n, method: data.method, crc: data.crc, compressedSize: data.compressedSize,
                                               size: data.size, modified: modified, mode: nil)
            let s = try FileHandle(forReadingFrom: data.file)
            defer { try? s.close() }
            try ZipWriter.copy(s, to: h, count: data.compressedSize)
            return out
        case let .folder(n, modified):
            return try ZipWriter.writeLocal(h, name: n, method: 0, crc: 0, compressedSize: 0, size: 0, modified: modified, mode: nil)
        }
    }

    private func patchFlags(_ h: FileHandle, at offset: UInt64, flags: UInt16) throws {
        let end = try h.offset()
        try h.seek(toOffset: offset + 6)
        var w = ByteWriter(); w.u16(flags)
        try h.write(contentsOf: Data(w.bytes))
        try h.seek(toOffset: end)
    }

    private func exists(_ k: String, in list: [ZipEntry]) -> (file: Bool, folder: Bool) {
        var file = false, folder = false
        for e in list {
            if e.name == k { file = true }
            if e.name.hasPrefix(k + "/") { folder = true }
        }
        return (file, folder)
    }

    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let k = Self.key(path)
        guard !k.isEmpty else { throw RemoteError.message("Can’t replace the archive’s top level.") }
        let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("parallax-zip-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        // Compress outside the writer queue so other changes aren't held up.
        let staged = try await Task.detached(priority: .userInitiated) {
            try ZipWriter.stage(local, in: stageDir, control: control, progress: progress)
        }.value
        defer { try? FileManager.default.removeItem(at: staged.file) }
        let modified = (try? local.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        try await change { list in
            // Replacing a file drops the old entry (which forces a rewrite); otherwise it's an append.
            list.filter { $0.name != k }.map(Item.existing) + [.staged(name: k, staged, modified)]
        }
    }

    func makeDirectory(_ path: String) async throws {
        let k = Self.key(path)
        try await change { [self] list in
            let e = exists(k, in: list)
            if e.file || e.folder || list.contains(where: { $0.name == k + "/" }) {
                throw RemoteError.message("“\((k as NSString).lastPathComponent)” already exists.")
            }
            return list.map(Item.existing) + [.folder(name: k + "/", Date())]
        }
    }

    func removeFile(_ path: String) async throws { try await delete(path, isDirectory: false) }
    func removeDirectory(_ path: String) async throws { try await delete(path, isDirectory: true) }

    /// Removes a file or a whole folder in one rewrite.
    func delete(_ path: String, isDirectory: Bool) async throws {
        let k = Self.key(path)
        try await change { list in
            let kept = list.filter { $0.name != k && !$0.name.hasPrefix(k + "/") }
            if kept.count == list.count { throw RemoteError.message("“\((k as NSString).lastPathComponent)” isn’t in the archive.") }
            return kept.map(Item.existing)
        }
    }

    func rename(_ from: String, to: String) async throws {
        let a = Self.key(from), b = Self.key(to)
        guard a != b else { return }
        try await change { [self] list in
            if exists(b, in: list).file || exists(b, in: list).folder {
                throw RemoteError.message("“\((b as NSString).lastPathComponent)” already exists.")
            }
            var hit = false
            let out = list.map { e -> Item in
                var e = e
                if e.name == a || e.name == a + "/" { e.name = b + (e.isDirectory ? "/" : ""); hit = true }
                else if e.name.hasPrefix(a + "/") { e.name = b + "/" + e.name.dropFirst(a.count + 1); hit = true }
                return .existing(e)
            }
            if !hit { throw RemoteError.message("“\((a as NSString).lastPathComponent)” isn’t in the archive.") }
            return out
        }
    }

    func close() async {}
}
