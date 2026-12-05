import Foundation
import CryptoKit

/// File hashing, streamed so large files don't load into memory.
enum Checksum: String, CaseIterable, Identifiable, Sendable {
    case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256"
    var id: String { rawValue }

    /// Hex digests for every algorithm, reading the file once. `limit` hashes only the first bytes.
    static func digests(of url: URL, _ algorithms: [Checksum] = allCases, limit: Int? = nil,
                        cancelled: () -> Bool = { false }) throws -> [Checksum: String] {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256()
        var remaining = limit ?? .max
        while remaining > 0 {
            if cancelled() { throw CancellationError() }
            let chunk = try autoreleasepool { try h.read(upToCount: min(1 << 20, remaining)) }
            guard let chunk, !chunk.isEmpty else { break }
            remaining -= chunk.count
            if algorithms.contains(.md5) { md5.update(data: chunk) }
            if algorithms.contains(.sha1) { sha1.update(data: chunk) }
            if algorithms.contains(.sha256) { sha256.update(data: chunk) }
        }
        func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
        var out: [Checksum: String] = [:]
        if algorithms.contains(.md5) { out[.md5] = hex(md5.finalize()) }
        if algorithms.contains(.sha1) { out[.sha1] = hex(sha1.finalize()) }
        if algorithms.contains(.sha256) { out[.sha256] = hex(sha256.finalize()) }
        return out
    }

    /// Which algorithm a pasted checksum looks like, by length.
    static func kind(of text: String) -> Checksum? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.allSatisfy(\.isHexDigit) else { return nil }
        return [32: .md5, 40: .sha1, 64: .sha256][t.count]
    }
}

/// A set of files with identical contents.
struct DuplicateGroup: Identifiable, Sendable {
    struct File: Identifiable, Hashable, Sendable {
        let url: URL
        let modified: Date
        var id: URL { url }
    }
    let id = UUID()
    let size: Int64
    var files: [File]
    /// Space freed by keeping just one copy.
    var wasted: Int64 { size * Int64(max(files.count - 1, 0)) }
}

/// Finds duplicate files: groups by size, then by a hash of the first 64 KB, then by a full SHA-256.
@Observable @MainActor
final class DuplicateScan {
    enum Phase: Equatable { case idle, listing, comparing, done }
    private(set) var phase: Phase = .idle
    private(set) var filesSeen = 0
    private(set) var hashed = 0
    private(set) var toHash = 0
    private(set) var groups: [DuplicateGroup] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    var wasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }

    func start(_ folders: [URL], minSize: Int64, includeHidden: Bool) {
        task?.cancel()
        groups = []; filesSeen = 0; hashed = 0; toHash = 0
        phase = .listing
        let progress = Progress()
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let p = progress.snapshot()
                    self?.filesSeen = p.seen; self?.hashed = p.hashed; self?.toHash = p.toHash
                    if p.comparing, self?.phase == .listing { self?.phase = .comparing }
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
            let found = DuplicateScan.find(folders, minSize: minSize, includeHidden: includeHidden, progress: progress)
            ticker.cancel()
            let p = progress.snapshot()
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.groups = found
                self.filesSeen = p.seen; self.hashed = p.hashed; self.toHash = p.toHash
                self.phase = .done
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Drops files that were trashed; groups left with one file disappear.
    func remove(_ urls: Set<URL>) {
        groups = groups.compactMap { g in
            var g = g
            g.files.removeAll { urls.contains($0.url) }
            return g.files.count > 1 ? g : nil
        }
    }

    final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var seen = 0, hashed = 0, toHash = 0, comparing = false
        func saw() { lock.withLock { seen += 1 } }
        func begin(_ n: Int) { lock.withLock { toHash = n; comparing = true } }
        func didHash() { lock.withLock { hashed += 1 } }
        func snapshot() -> (seen: Int, hashed: Int, toHash: Int, comparing: Bool) { lock.withLock { (seen, hashed, toHash, comparing) } }
    }

    nonisolated static func find(_ folders: [URL], minSize: Int64, includeHidden: Bool, progress: Progress) -> [DuplicateGroup] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]
        var bySize: [Int64: [DuplicateGroup.File]] = [:]
        var seenIDs = Set<String>()
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        for folder in folders {
            guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in true }) else { continue }
            while let u = e.nextObject() as? URL {
                if Task.isCancelled { return [] }
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                // The same file reached twice (overlapping folders, hard links) isn't a duplicate.
                if let rid = v.fileResourceIdentifier { if !seenIDs.insert("\(rid)").inserted { continue } }
                progress.saw()
                let size = Int64(v.fileSize ?? 0)
                guard size >= max(minSize, 1) else { continue }
                bySize[size, default: []].append(.init(url: u.standardizedFileURL, modified: v.contentModificationDate ?? .distantPast))
            }
        }
        let candidates = bySize.filter { $0.value.count > 1 }
        progress.begin(candidates.values.reduce(0) { $0 + $1.count })

        var groups: [DuplicateGroup] = []
        for (size, files) in candidates {
            if Task.isCancelled { return [] }
            // Quick pass on the first 64 KB; files that differ there are dropped before a full read.
            var byHead: [String: [DuplicateGroup.File]] = [:]
            for f in files {
                if let d = try? Checksum.digests(of: f.url, [.sha256], limit: 65_536, cancelled: { Task.isCancelled })[.sha256] {
                    byHead[d, default: []].append(f)
                }
                if size <= 65_536 { progress.didHash() }
            }
            for same in byHead.values where same.count > 1 {
                if size <= 65_536 {
                    groups.append(.init(size: size, files: same))
                    continue
                }
                var byFull: [String: [DuplicateGroup.File]] = [:]
                for f in same {
                    if let d = try? Checksum.digests(of: f.url, [.sha256], cancelled: { Task.isCancelled })[.sha256] {
                        byFull[d, default: []].append(f)
                    }
                    progress.didHash()
                }
                for g in byFull.values where g.count > 1 { groups.append(.init(size: size, files: g.sorted { $0.modified > $1.modified })) }
            }
            if size > 65_536 { for (_, s) in byHead where s.count == 1 { progress.didHash() } }
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }
}
