import Testing
import Foundation
import CryptoKit
import UniformTypeIdentifiers
@testable import Parallax

/// A scratch folder that's deleted when the test ends.
final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("px-tests-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ rel: String, _ text: String) -> URL {
        let u = url.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: u)
        return u
    }
    func read(_ rel: String) -> String? { try? String(contentsOf: url.appendingPathComponent(rel), encoding: .utf8) }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(rel).path) }
}

// MARK: - Search

@Suite struct SearchTests {
    @Test func specRoundTripsThroughURL() {
        let spec = SearchSpec(query: "tax 2026", scope: URL(fileURLWithPath: "/Users/x/Documents"),
                              match: .names, kind: .pdf, age: .month, direct: true)
        #expect(spec.url.isSearch)
        #expect(SearchSpec(url: spec.url) == spec)
        #expect(SearchSpec(url: URL(string: "https://example.com")!) == nil)
    }

    @Test func spotlightQueryNeedsEveryWord() {
        let q = SearchSpec(query: "red apple", scope: nil, match: .names).spotlightQuery
        #expect(q == "kMDItemFSName == \"*red*\"cd && kMDItemFSName == \"*apple*\"cd")
    }

    @Test func spotlightQueryEscapesQuotesAndWildcards() {
        let q = SearchSpec(query: "a\"b*", scope: nil, match: .names).spotlightQuery
        #expect(q.contains("a\\\"b\\*"))
        #expect(NSPredicate(fromMetadataQueryString: q) != nil)
    }

    @Test func kindAndAgeBecomeClauses() {
        let q = SearchSpec(query: "x", scope: nil, kind: .images, age: .week).spotlightQuery
        #expect(q.contains("kMDItemContentTypeTree == \"public.image\""))
        #expect(q.contains("$time.today(-7)"))
    }

    @Test func directScanMatchesNamesThenContents() {
        let spec = SearchSpec(query: "invoice march", scope: nil)
        let v = URLResourceValues()
        #expect(spec.matches(URL(fileURLWithPath: "/a/Invoice March.pdf"), values: v, contents: { nil }))
        #expect(spec.matches(URL(fileURLWithPath: "/a/notes.txt"), values: v, contents: { "the march invoice" }))
        #expect(!spec.matches(URL(fileURLWithPath: "/a/notes.txt"), values: v, contents: { "only march" }))
        let names = SearchSpec(query: "invoice", scope: nil, match: .names)
        #expect(!names.matches(URL(fileURLWithPath: "/a/notes.txt"), values: v, contents: { "invoice" }))
    }
}

// MARK: - Treemap

@Suite struct TreemapTests {
    @Test func tilesFillTheRectangleInProportion() {
        let sizes: [Double] = [500, 250, 125, 75, 50]
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let tiles = Treemap.layout(sizes, in: rect)
        #expect(tiles.count == sizes.count)
        let total = sizes.reduce(0, +)
        for (s, t) in zip(sizes, tiles) {
            #expect(abs(Double(t.width * t.height) - s / total * 120_000) < 1)
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(t))
        }
        // No two tiles overlap.
        for i in tiles.indices { for j in tiles.indices where i < j {
            #expect(tiles[i].intersection(tiles[j]).width * tiles[i].intersection(tiles[j]).height < 0.01)
        } }
    }

    @Test func squarifiedTilesStayCloseToSquare() {
        let tiles = Treemap.layout(Array(repeating: 1, count: 16), in: CGRect(x: 0, y: 0, width: 400, height: 400))
        for t in tiles { #expect(max(t.width / t.height, t.height / t.width) < 1.6) }
    }

    @Test func emptyInputIsHarmless() {
        #expect(Treemap.layout([0, 0], in: CGRect(x: 0, y: 0, width: 10, height: 10)) == [.zero, .zero])
        #expect(Treemap.layout([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
    }
}

// MARK: - Checksums

@Suite struct ChecksumTests {
    @Test func digestsMatchCryptoKit() throws {
        let dir = TempDir()
        let payload = String(repeating: "parallax ", count: 50_000)
        let u = dir.write("big.txt", payload)
        let d = try Checksum.digests(of: u)
        let data = Data(payload.utf8)
        func hex<D: Sequence>(_ x: D) -> String where D.Element == UInt8 { x.map { String(format: "%02x", $0) }.joined() }
        #expect(d[.sha256] == hex(SHA256.hash(data: data)))
        #expect(d[.sha1] == hex(Insecure.SHA1.hash(data: data)))
        #expect(d[.md5] == hex(Insecure.MD5.hash(data: data)))
    }

    @Test func kindIsDetectedFromLength() {
        #expect(Checksum.kind(of: String(repeating: "a", count: 32)) == .md5)
        #expect(Checksum.kind(of: String(repeating: "B", count: 40)) == .sha1)
        #expect(Checksum.kind(of: " " + String(repeating: "0", count: 64) + "\n") == .sha256)
        #expect(Checksum.kind(of: "not a checksum") == nil)
    }
}

// MARK: - Git

@Suite struct GitTests {
    @Test func parsesBranchLines() {
        #expect(GitStatus.parseBranch("main...origin/main [ahead 2, behind 1]") == ("main", 2, 1))
        #expect(GitStatus.parseBranch("feature/x...origin/feature/x [behind 3]") == ("feature/x", 0, 3))
        #expect(GitStatus.parseBranch("main") == ("main", 0, 0))
        #expect(GitStatus.parseBranch("No commits yet on trunk") == ("trunk", 0, 0))
    }

    @Test func parsesPorcelainOutput() {
        let fields = ["## main...origin/main [ahead 1]", " M README.md", "M  src/app.js", "A  new.txt", "?? notes.txt",
                      "!! build/", "R  renamed.txt", "old.txt", "UU conflict.txt", " D gone.txt", ""]
        let data = Data(fields.joined(separator: "\0").utf8)
        let s = GitStatus.parse(data, root: URL(fileURLWithPath: "/repo"))
        #expect(s.branch == "main" && s.ahead == 1)
        #expect(s.mark("README.md", isDirectory: false) == GitMark(state: .modified, staged: false))
        #expect(s.mark("src/app.js", isDirectory: false) == GitMark(state: .modified, staged: true))
        #expect(s.mark("new.txt", isDirectory: false)?.state == .added)
        #expect(s.mark("notes.txt", isDirectory: false)?.state == .untracked)
        #expect(s.mark("renamed.txt", isDirectory: false)?.state == .renamed)
        #expect(s.mark("old.txt", isDirectory: false) == nil, "a rename's old path isn't an entry of its own")
        #expect(s.mark("conflict.txt", isDirectory: false)?.state == .conflicted)
        #expect(s.mark("gone.txt", isDirectory: false)?.state == .deleted)
        #expect(s.mark("build/deep/thing.o", isDirectory: false)?.state == .ignored)
        #expect(s.mark("src", isDirectory: true) == GitMark(state: .modified, inside: true))
        #expect(s.changedCount == 7)
    }

    @Test func relativePathsCopeWithPrivatePrefix() {
        let s = GitStatus.parse(Data(), root: URL(fileURLWithPath: "/var/folders/repo"))
        #expect(s.relative(URL(fileURLWithPath: "/private/var/folders/repo/a/b.txt")) == "a/b.txt")
        #expect(s.relative(URL(fileURLWithPath: "/var/folders/repo/c.txt")) == "c.txt")
        #expect(s.relative(URL(fileURLWithPath: "/elsewhere/c.txt")) == nil)
    }
}

// MARK: - Undo

@Suite struct UndoTests {
    @Test func describesOperations() {
        let a = URL(fileURLWithPath: "/x/a.txt"), b = URL(fileURLWithPath: "/x/b.txt"), c = URL(fileURLWithPath: "/y/a.txt")
        #expect(UndoEntry.describe(.moved([(from: a, to: b)])) == "Rename “a.txt” to “b.txt”")
        #expect(UndoEntry.describe(.moved([(from: a, to: c)])) == "Move “a.txt” to “y”")
        #expect(UndoEntry.describe(.created([a, b])) == "Create 2 items")
        #expect(UndoEntry.describe(.trashed([(original: a, trash: b)])) == "Trash “a.txt”")
    }

    @Test func reversingTwiceRestoresTheOriginal() {
        let dir = TempDir()
        let a = dir.write("a.txt", "A"), b = dir.url.appendingPathComponent("b.txt")
        try? FileManager.default.moveItem(at: a, to: b)
        let (undone, failed) = AppModel.reverse(.moved([(from: a, to: b)]))
        #expect(failed.isEmpty && dir.exists("a.txt") && !dir.exists("b.txt"))
        let (redone, _) = AppModel.reverse(undone!)
        #expect(redone != nil && dir.exists("b.txt") && !dir.exists("a.txt"))
    }

    @Test func reversingAMissingItemFails() {
        let dir = TempDir()
        let gone = dir.url.appendingPathComponent("gone.txt")
        let (result, failed) = AppModel.reverse(.moved([(from: dir.url.appendingPathComponent("x.txt"), to: gone)]))
        #expect(result == nil && failed == ["gone.txt"])
    }
}

// MARK: - Text files

@Suite struct TextFileTests {
    @Test func recognisesTextFiles() throws {
        let dir = TempDir()
        dir.write("notes.txt", "hello")
        dir.write("Makefile", "all:\n")
        dir.write("app.env", "KEY=1\n")
        dir.write("utf8-cut.txt", String(repeating: "é", count: 3000))
        try Data([0, 1, 2, 3]).write(to: dir.url.appendingPathComponent("blob"))
        func editable(_ n: String) -> Bool { FileItem(url: dir.url.appendingPathComponent(n)).map(TextFile.isEditable) ?? false }
        #expect(editable("notes.txt") && editable("Makefile") && editable("app.env") && editable("utf8-cut.txt"))
        #expect(!editable("blob"))
    }

    @Test func savingKeepsTagsAndEncoding() throws {
        let dir = TempDir()
        let u = dir.url.appendingPathComponent("latin.txt")
        try "caf\u{e9}\n".data(using: .macOSRoman)!.write(to: u)
        try (u as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)
        let (text, enc) = try TextFile.read(u)
        #expect(enc == .macOSRoman && text == "café\n")
        try TextFile.write(text + "crème\n", encoding: enc, to: u)
        #expect(try Data(contentsOf: u) == "café\ncrème\n".data(using: .macOSRoman))
        #expect((try u.resourceValues(forKeys: [.tagNamesKey])).tagNames == ["Blue"])
    }
}

// MARK: - Sync

@Suite(.serialized) struct SyncTests {
    func kinds(_ plan: [SyncAction]) -> [String] {
        plan.map { "\($0.kind.rawValue)\($0.conflict ? "!" : ""):\($0.rel)\($0.toDest ? ">" : "<")" }.sorted()
    }

    @Test func oneWayPlanFindsNewChangedAndExtra() async throws {
        let dir = TempDir()
        dir.write("src/new.txt", "n"); dir.write("src/same.txt", "s"); dir.write("src/changed.txt", "longer")
        dir.write("dst/same.txt", "s"); dir.write("dst/changed.txt", "x"); dir.write("dst/extra.txt", "e")
        dir.write("src/.git/HEAD", "ref")
        let src = dir.url.appendingPathComponent("src"), dst = dir.url.appendingPathComponent("dst")
        let plan = try await FolderSync.plan(src, dst, compare: .sizeOnly, deleteExtras: true)
        #expect(kinds(plan) == ["add:new.txt>", "delete:extra.txt>", "update:changed.txt>"])
        let withGit = try await FolderSync.plan(src, dst, compare: .sizeOnly, deleteExtras: false, skipVersionControl: false)
        #expect(kinds(withGit).contains("folder:.git>"))
    }

    @Test func twoWayNeedsABaselineBeforeDeleting() async throws {
        let dir = TempDir()
        let a = dir.url.appendingPathComponent("A"), b = dir.url.appendingPathComponent("B")
        dir.write("A/one.txt", "1"); dir.write("B/two.txt", "2")
        SyncBaseline.forget(a, b)
        defer { SyncBaseline.forget(a, b) }
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)) == ["add:one.txt>", "add:two.txt<"])
        // Pretend that sync happened.
        dir.write("B/one.txt", "1"); dir.write("A/two.txt", "2")
        try await FolderSync.recordBaseline(a, b)
        #expect(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly).isEmpty)
        try FileManager.default.removeItem(at: a.appendingPathComponent("two.txt"))
        dir.write("B/one.txt", "1 edited")
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)) == ["delete:two.txt>", "update:one.txt<"])
    }

    @Test func skippedChangesStayVisibleAfterSync() async throws {
        let dir = TempDir()
        let a = dir.url.appendingPathComponent("A"), b = dir.url.appendingPathComponent("B")
        dir.write("A/both.txt", "1"); dir.write("B/both.txt", "22")
        dir.write("A/gone.txt", "g"); dir.write("B/gone.txt", "g")
        SyncBaseline.forget(a, b)
        defer { SyncBaseline.forget(a, b) }
        // A conflict switched off in the preview must not be recorded as in sync.
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)).contains { $0.hasPrefix("update!:both.txt") })
        try await FolderSync.recordBaseline(a, b, unsynced: ["both.txt"])
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)).contains { $0.hasPrefix("update!:both.txt") })
        // Nor a delete that was switched off: it's offered again next time.
        try FileManager.default.removeItem(at: a.appendingPathComponent("gone.txt"))
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)).contains("delete:gone.txt>"))
        try await FolderSync.recordBaseline(a, b, unsynced: ["both.txt", "gone.txt"])
        #expect(kinds(try await FolderSync.planTwoWay(a, b, compare: .sizeOnly)).contains("delete:gone.txt>"))
    }

    @Test func baselineWorksEitherWayRound() throws {
        let a = URL(fileURLWithPath: "/tmp/px-a-\(UUID())"), b = URL(fileURLWithPath: "/tmp/px-b-\(UUID())")
        defer { SyncBaseline.forget(a, b) }
        try SyncBaseline.save(a, b, [("f.txt", false, 1, nil)], [("f.txt", false, 2, nil)])
        #expect(SyncBaseline.load(a, b)?["f.txt"]?.a.size == 1)
        #expect(SyncBaseline.load(b, a)?["f.txt"]?.a.size == 2)
        #expect(SyncBaseline.lastSynced(b, a) != nil)
    }

    @Test func flippingAConflictSwapsPaths() {
        var act = SyncAction(kind: .update, rel: "a.txt", destRel: "a-dest.txt", size: 1, conflict: true)
        act.flip(SyncRequest(source: URL(fileURLWithPath: "/l"), destination: URL(fileURLWithPath: "/r")))
        #expect(!act.toDest && !act.conflict && act.rel == "a-dest.txt" && act.destRel == "a.txt")
    }
}

// MARK: - Zip

@Suite struct ZipTests {
    @Test func readsAndExtractsAnArchiveMadeByDitto() throws {
        let dir = TempDir()
        dir.write("Kit/readme.txt", "Brand kit\n")
        dir.write("Kit/Logos/logo ü.svg", String(repeating: "<svg/>", count: 2000))
        let zip = dir.url.appendingPathComponent("Kit.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", dir.url.appendingPathComponent("Kit").path, zip.path]
        try p.run(); p.waitUntilExit()
        let entries = try ZipReader.read(zip).entries
        let logo = try #require(entries.first { ZipReader.normalize($0.name) == "Kit/Logos/logo ü.svg" })
        let h = try FileHandle(forReadingFrom: zip)
        defer { try? h.close() }
        var out = Data()
        try ZipReader.extract(h, logo, archiveName: "Kit.zip") { out.append($0) }
        #expect(String(decoding: out, as: UTF8.self) == String(repeating: "<svg/>", count: 2000))
    }

    @Test func namesCannotEscapeTheArchive() {
        #expect(ZipReader.normalize("../../etc/passwd") == "etc/passwd")
        #expect(ZipReader.normalize("a\\b\\") == "a/b/")
        #expect(ZipReader.normalize("./x/./y") == "x/y")
    }

    @Test func dosTimesRoundTripToTwoSeconds() {
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 15, minute: 9, second: 26))!
        let e = DOSTime.encode(d)
        #expect(DOSTime.date(time: e.time, date: e.date) == d)
    }
}

// MARK: - Odds and ends

@Suite struct MiscTests {
    @Test func uniqueNames() {
        #expect(Naming.uniqueName("a.txt", taken: []) == "a.txt")
        #expect(Naming.uniqueName("a.txt", taken: ["a.txt"]) == "a 2.txt")
        #expect(Naming.uniqueName("a.txt", taken: ["a.txt", "a copy.txt"], copyStyle: true) == "a copy 2.txt")
        #expect(Naming.uniqueName("Folder", taken: ["Folder", "Folder 2"]) == "Folder 3")
    }

    @Test func remotePathsAreNormalised() {
        #expect(RemoteURL.normalize("//a/./b/../c/") == "/a/c")
        #expect(RemoteURL.normalize("") == "/")
        let id = UUID()
        let u = RemoteURL.make(id, "/photos/2026")
        #expect(u.isRemote && u.remoteServerID == id && u.remotePath == "/photos/2026")
    }

    @Test(arguments: KeymapPreset.allCases)
    func presetsHaveNoClashingShortcuts(_ preset: KeymapPreset) {
        var seen: [KeyCombo: ShortcutAction] = [:]
        for (action, combos) in preset.bindings {
            for c in combos {
                #expect(seen[c] == nil, "\(preset.title): \(c.key)+\(c.mods) used by \(action) and \(seen[c].map { "\($0)" } ?? "")")
                seen[c] = action
            }
        }
    }
}

// MARK: - Untrusted names

/// A server that answers every listing with the same entries, some of them hostile.
private final class HostileServer: RemoteFileSystem, @unchecked Sendable {
    var listed: [String] = []
    func list(_ path: String) async throws -> [RemoteEntry] {
        listed.append(path)
        guard path == "/root" else { return [] }
        return ["ok.txt", "..", ".", "", "../../escape", "a/b", "nul\0x"].map { RemoteEntry(name: $0, isDirectory: false, size: 1, modified: nil) }
            + [RemoteEntry(name: "..", isDirectory: true, size: 0, modified: nil)]
    }
    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {}
    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {}
    func makeDirectory(_ path: String) async throws {}
    func removeFile(_ path: String) async throws {}
    func removeDirectory(_ path: String) async throws {}
    func rename(_ from: String, to: String) async throws {}
    func close() async {}
}

@Suite struct UntrustedNameTests {
    @Test func onlyPlainNamesAreSafe() {
        for ok in ["a.txt", ".hidden", "...", "a b", "ü", "a\\b"] { #expect(RemoteEntry.isSafeName(ok), "\(ok)") }
        for bad in ["", ".", "..", "a/b", "/", "../x", "x\0"] { #expect(!RemoteEntry.isSafeName(bad), "\(bad)") }
    }

    @Test func walkSkipsNamesThatClimbOut() async throws {
        let fs = HostileServer()
        let found = try await fs.walk("/root")
        #expect(found.map(\.relative) == ["ok.txt"])
        // The ".." folder wasn't followed, so the walk can't loop back on itself.
        #expect(fs.listed == ["/root"])
    }

    @Test func containmentCatchesEscapes() {
        let dest = URL(fileURLWithPath: "/tmp/px dest")
        #expect(RemoteTransfer.isInside(dest.appendingPathComponent("a/b.txt"), dest))
        #expect(RemoteTransfer.isInside(dest, dest))
        #expect(!RemoteTransfer.isInside(dest.appendingPathComponent("../x"), dest))
        #expect(!RemoteTransfer.isInside(URL(fileURLWithPath: "/tmp/px dest2/x"), dest))
        let id = UUID(), root = RemoteURL.make(id, "/bucket/in")
        #expect(RemoteTransfer.isInside(root.child("f"), root))
        #expect(!RemoteTransfer.isInside(root.child("../../etc"), root))
        #expect(!RemoteTransfer.isInside(RemoteURL.make(UUID(), "/bucket/in/f"), root))
        #expect(RemoteTransfer.isInside(RemoteURL.make(id, "/anything"), RemoteURL.make(id, "/")))
    }

    @Test func compressTreatsDashNamesAsFiles() throws {
        #expect(FileWorker.zipArguments(for: [URL(fileURLWithPath: "/x/-TT"), URL(fileURLWithPath: "/x/a")]) == ["./-TT", "./a"])
        let dir = TempDir()
        let a = dir.write("-T", "t"), b = dir.write("a.txt", "a")
        let (out, err) = FileWorker.compress([a, b], in: dir.url)
        #expect(err == nil)
        let names = try out.map { try ZipReader.read($0).entries.map(\.name).sorted() }
        #expect(names == ["-T", "a.txt"])
    }
}

// MARK: - Safer overwrites

@Suite struct OverwriteTests {
    @Test func replaceIsUndoable() throws {
        let dir = TempDir()
        let src = dir.write("A/f.txt", "new")
        dir.write("B/f.txt", "old")
        let dest = dir.url.appendingPathComponent("B")
        let result = FileWorker.transfer([src], to: dest, kind: .copy, policy: .replace, cancel: CancelFlag()) { _, _ in }
        #expect(result.error == nil && result.replaced.count == 1)
        #expect(dir.read("B/f.txt") == "new")
        // No staging files left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dest.path) == ["f.txt"])

        let record: UndoRecord = .batch([.trashed(result.replaced), .created(result.done.map(\.1))])
        let (undone, failed) = AppModel.reverse(record)
        #expect(failed.isEmpty && dir.read("B/f.txt") == "old")
        let (redone, _) = AppModel.reverse(try #require(undone))
        #expect(redone != nil && dir.read("B/f.txt") == "new")
        try? FileManager.default.removeItem(at: result.replaced[0].trash)
    }

    @Test func editsGoToASeparateCopyWhenTheServerChanged() {
        let then = RemoteEntry(name: "a.txt", isDirectory: false, size: 10, modified: Date(timeIntervalSince1970: 1000))
        var now = then
        #expect(!RemoteEditWatcher.changed(now, since: then))
        now.modified = Date(timeIntervalSince1970: 1001)
        #expect(!RemoteEditWatcher.changed(now, since: then))
        now.size = 11
        #expect(RemoteEditWatcher.changed(now, since: then))
        #expect(RemoteEditWatcher.editsName("notes.txt", taken: []) == "notes (my edits).txt")
        #expect(RemoteEditWatcher.editsName("notes.txt", taken: ["notes (my edits).txt"]) == "notes (my edits) 2.txt")
        #expect(RemoteEditWatcher.editsName("Makefile", taken: []) == "Makefile (my edits)")
    }

    @Test func sftpUploadsGoToAHiddenSibling() {
        #expect(SFTPFileSystem.sibling("/home/me/a.txt", suffix: ".parallax-part") == "/home/me/.a.txt.parallax-part")
        #expect(SFTPFileSystem.sibling("/a.txt", suffix: ".parallax-old") == "/.a.txt.parallax-old")
    }
}

// MARK: - SSH host keys

@Suite struct HostKeyTests {
    static let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
    static let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8g"

    @Test func fingerprintMatchesOpenSSH() {
        #expect(HostKeys.fingerprint(Self.key + " me@host") == "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")
        #expect(HostKeys.typeName(Self.key) == "ED25519")
        #expect(HostKeys.normalize(Self.key + "  comment here") == Self.key)
    }

    @Test func plainAndPortEntries() {
        let text = """
        # comment
        files.example.com,10.0.0.5 \(Self.key) admin@files
        [files.example.com]:2222 \(Self.other)
        """
        #expect(HostKeys.lookup(text, host: "Files.Example.com", port: 22, key: Self.key) == .trusted)
        #expect(HostKeys.lookup(text, host: "10.0.0.5", port: 22, key: Self.key) == .trusted)
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 2222, key: Self.other) == .trusted)
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 2222, key: Self.key) == .changed(old: Self.other))
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 2200, key: Self.key) == .unknown)
        #expect(HostKeys.lookup(text, host: "elsewhere.example.com", port: 22, key: Self.key) == .unknown)
    }

    @Test func hashedEntries() {
        let text = """
        |1|MDEyMzQ1Njc4OWFiY2RlZmdoaWo=|dlZy1BhhmqCymzNE9N/Y+JvpDAQ= \(Self.key)
        |1|MDEyMzQ1Njc4OWFiY2RlZmdoaWo=|uusxunoQboTaL8sDyBW5ozrEtS8= \(Self.key)
        """
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 22, key: Self.key) == .trusted)
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 2222, key: Self.key) == .trusted)
        #expect(HostKeys.lookup(text, host: "files.example.com", port: 22, key: Self.other) == .changed(old: Self.key))
        #expect(HostKeys.lookup(text, host: "other.example.com", port: 22, key: Self.key) == .unknown)
    }

    @Test func wildcardsNegationAndMarkers() {
        let text = """
        *.example.com,!secret.example.com \(Self.key)
        @revoked * \(Self.other)
        @cert-authority *.example.com \(Self.other)
        """
        #expect(HostKeys.lookup(text, host: "a.example.com", port: 22, key: Self.key) == .trusted)
        #expect(HostKeys.lookup(text, host: "secret.example.com", port: 22, key: Self.key) == .unknown)
        #expect(HostKeys.lookup(text, host: "a.example.com", port: 22, key: Self.other) == .revoked)
        #expect(HostKeys.glob("files?.ex*.com", "files1.example.com"))
        #expect(!HostKeys.glob("files?.ex*.com", "files12.example.org"))
    }

    @Test func savedKeysAreKeptPerHostAndPort() {
        let host = "px-test-\(UUID().uuidString.prefix(6)).invalid"
        defer { HostKeys.save(nil, host: host, port: 22); HostKeys.save(nil, host: host, port: 2222) }
        HostKeys.save(Self.key + " comment", host: host, port: 22)
        #expect(HostKeys.saved(host.uppercased(), 22) == Self.key)
        #expect(HostKeys.saved(host, 2222) == nil)
        HostKeyValidator.forget(host: host, port: 22)
        #expect(HostKeys.saved(host, 22) == nil)
    }
}

// MARK: - Zip rewrites keep entry details

@Suite struct ZipPreservationTests {
    private func run(_ tool: String, _ args: [String], in dir: URL) throws -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out, as: UTF8.self))
    }

    /// Info-ZIP's ZipCrypto entries use a data descriptor and a time-based password check;
    /// after Parallax rewrites the archive they must still decrypt.
    @Test func passwordProtectedEntriesSurviveARewrite() async throws {
        let dir = TempDir()
        dir.write("keep.txt", String(repeating: "secret notes\n", count: 400))
        dir.write("drop.txt", "remove me")
        let zip = dir.url.appendingPathComponent("enc.zip")
        #expect(try run("/usr/bin/zip", ["-q", "-P", "pw123", "enc.zip", "keep.txt", "drop.txt"], in: dir.url).status == 0)
        let before = try #require(try ZipReader.read(zip).entries.first { $0.name == "keep.txt" })
        #expect(before.isEncrypted)

        let fs = try ZipFileSystem(zip)
        try await fs.delete("/drop.txt", isDirectory: false)   // forces a full rewrite
        let after = try ZipReader.read(zip).entries
        #expect(after.map(\.name) == ["keep.txt"])
        #expect(after[0].flags & ZipEntry.keptFlags == before.flags & ZipEntry.keptFlags)
        #expect(after[0].dosStamp == before.dosStamp)

        let test = try run("/usr/bin/unzip", ["-P", "pw123", "-t", "enc.zip"], in: dir.url)
        #expect(test.status == 0, "\(test.output)")
        #expect(test.output.contains("No errors"), "\(test.output)")
    }

    /// Entries Parallax can't read itself (here a fake AES one, method 99) keep their extra fields and bytes.
    @Test func unknownExtraFieldsAndMethodsAreKept() async throws {
        let dir = TempDir()
        let zip = dir.url.appendingPathComponent("aes.zip")
        FileManager.default.createFile(atPath: zip.path, contents: nil)
        let payload = Data((0..<300).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        var aes = ByteWriter()
        aes.u16(0x9901); aes.u16(7); aes.u16(2); aes.append(Array("AE".utf8)); aes.append([3]); aes.u16(8)
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        do {
            let h = try FileHandle(forWritingTo: zip)
            var a = try ZipWriter.writeLocal(h, name: "vault.bin", method: 99, crc: 0, compressedSize: UInt64(payload.count),
                                             size: 1000, modified: when, mode: nil, flags: 1, keep: aes.bytes, centralExtra: aes.bytes)
            try h.write(contentsOf: payload)
            let b = try ZipWriter.writeLocal(h, name: "other.txt", method: 0, crc: CRC32.update(0, Data("hi".utf8)),
                                             compressedSize: 2, size: 2, modified: when, mode: nil)
            try h.write(contentsOf: Data("hi".utf8))
            a.extra = aes.bytes
            try ZipWriter.writeCentral(h, [a, b])
            try h.close()
        }
        let fs = try ZipFileSystem(zip)
        try await fs.rename("/other.txt", to: "/renamed.txt")
        let entries = try ZipReader.read(zip).entries
        let v = try #require(entries.first { $0.name == "vault.bin" })
        #expect(v.method == 99 && v.isEncrypted && v.size == 1000)
        #expect(v.extra == aes.bytes)
        #expect(entries.contains { $0.name == "renamed.txt" })
        let h = try FileHandle(forReadingFrom: zip)
        defer { try? h.close() }
        let local = try ZipReader.localHeader(h, v, archiveName: "aes.zip")
        #expect(local.extra == aes.bytes)
        try h.seek(toOffset: local.dataStart)
        #expect(try h.read(upToCount: payload.count) == payload)
    }
}

// MARK: - S3 copy results

@Suite struct S3CopyTests {
    @Test func errorInsideA200IsAFailure() {
        let body = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Error><Code>InternalError</Code><Message>We encountered an internal error. Please try again.</Message></Error>
        """.utf8)
        let e = S3FileSystem.copyFailure(body, name: "photo.jpg")
        #expect(e?.errorDescription?.contains("We encountered an internal error") == true)
        #expect(e?.errorDescription?.contains("photo.jpg") == true)
    }

    @Test func missingResultIsAFailure() {
        #expect(S3FileSystem.copyFailure(Data(), name: "a") != nil)
        #expect(S3FileSystem.copyFailure(Data("<Something/>".utf8), name: "a") != nil)
    }

    @Test func copyResultIsSuccess() {
        let body = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <CopyObjectResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><LastModified>2026-12-13T10:00:00.000Z</LastModified><ETag>"9b2cf535f27731c974343645a3985328"</ETag></CopyObjectResult>
        """.utf8)
        #expect(S3FileSystem.copyFailure(body, name: "a") == nil)
    }
}

// MARK: - Copy progress

@Suite struct CopyProgressTests {
    @Test func copiesTreesLikeFinder() throws {
        let dir = TempDir()
        dir.write("Src/a.txt", "alpha")
        dir.write("Src/sub/b.txt", String(repeating: "b", count: 10_000))
        let src = dir.url.appendingPathComponent("Src")
        try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        _ = "tagged".withCString { v in setxattr(src.appendingPathComponent("a.txt").path, "com.parallax.test", v, 6, 0, 0) }
        let dst = dir.url.appendingPathComponent("Copy")
        var reports: [Int64] = []
        try FileWorker.copyItem(src, to: dst, clone: false, cancel: CancelFlag()) { reports.append($0) }
        let fm = FileManager.default
        #expect(try String(contentsOf: dst.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")
        #expect(try Data(contentsOf: dst.appendingPathComponent("sub/b.txt")).count == 10_000)
        #expect(try fm.destinationOfSymbolicLink(atPath: dst.appendingPathComponent("link").path) == "a.txt")
        var buf = [CChar](repeating: 0, count: 16)
        #expect(getxattr(dst.appendingPathComponent("a.txt").path, "com.parallax.test", &buf, 16, 0, 0) == 6)
        #expect(reports == reports.sorted())
        #expect(throws: (any Error).self) { try FileWorker.copyItem(src, to: dst, cancel: CancelFlag()) { _ in } }
    }

    @Test func cancelStopsABigCopyAndCleansUp() throws {
        let dir = TempDir()
        let big = dir.url.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big)
        let chunk = Data(count: 1 << 20)
        for _ in 0..<200 { h.write(chunk) }
        try h.close()
        let dst = dir.url.appendingPathComponent("copy.bin")
        let flag = CancelFlag()
        var seen: Int64 = 0
        #expect(throws: CancellationError.self) {
            try FileWorker.copyItem(big, to: dst, clone: false, cancel: flag) { seen = $0; flag.cancel() }
        }
        #expect(seen > 0 && seen < 200 << 20, "progress before the cancel landed: \(seen)")
        #expect(!FileManager.default.fileExists(atPath: dst.path))
    }
}

// MARK: - Moves across volumes and failures

/// A small disk image mounted in a temporary folder, for behaviour that needs a second volume.
final class ScratchVolume {
    private let dir = TempDir()
    private(set) var url: URL
    private var image: URL { dir.url.appendingPathComponent("v.dmg") }

    init(megabytes: Int) throws {
        url = dir.url.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Self.hdiutil(["create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "pxtest", image.path])
        try attach()
    }
    deinit { try? Self.hdiutil(["detach", "-force", url.path]) }

    func remountReadOnly() throws {
        try Self.hdiutil(["detach", "-force", url.path])
        try attach(["-readonly"])
    }

    private func attach(_ extra: [String] = []) throws {
        try Self.hdiutil(["attach", "-nobrowse", "-mountpoint", url.path, image.path] + extra)
    }

    private static func hdiutil(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw CocoaError(.executableLoad) }
    }
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.withLock { values.append(v) } }
    var all: [Double] { lock.withLock { values } }
}

@Suite(.serialized) struct MoveTests {
    private func bigFile(_ url: URL, megabytes: Int) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        for _ in 0..<megabytes { try h.write(contentsOf: Data(count: 1 << 20)) }
    }

    @Test func movingToAnotherVolumeReportsBytesAndRemovesTheOriginal() throws {
        let dir = TempDir()
        let volume = try ScratchVolume(megabytes: 80)
        defer { withExtendedLifetime(volume) {} }
        let src = dir.url.appendingPathComponent("big.bin")
        try bigFile(src, megabytes: 40)
        #expect(FileWorker.isOnAnotherVolume(src, than: volume.url))
        #expect(FileWorker.isVolumeRoot(volume.url) && !FileWorker.isVolumeRoot(src))
        let reports = Reports()
        let result = FileWorker.transfer([src], to: volume.url, kind: .move, policy: .keepBoth, cancel: CancelFlag()) { p, _ in reports.add(p) }
        #expect(result.error == nil && result.done.count == 1 && result.copied.isEmpty)
        #expect(!dir.exists("big.bin"))
        #expect(FileManager.default.fileExists(atPath: volume.url.appendingPathComponent("big.bin").path))
        #expect(reports.all.contains { $0 > 0 && $0 < 1 }, "partial progress: \(reports.all)")
    }

    @Test func cancellingAMoveToAnotherVolumeKeepsTheOriginal() throws {
        let dir = TempDir()
        let volume = try ScratchVolume(megabytes: 80)
        defer { withExtendedLifetime(volume) {} }
        let src = dir.url.appendingPathComponent("big.bin")
        try bigFile(src, megabytes: 40)
        let flag = CancelFlag()
        let result = FileWorker.transfer([src], to: volume.url, kind: .move, policy: .keepBoth, cancel: flag) { p, _ in
            if p > 0 { flag.cancel() }
        }
        #expect(result.done.isEmpty && result.error == nil)
        #expect(dir.exists("big.bin"))
        #expect(!FileManager.default.fileExists(atPath: volume.url.appendingPathComponent("big.bin").path))
    }

    @Test func anOriginalThatCannotBeRemovedIsReportedAndKept() throws {
        let dir = TempDir()
        let volume = try ScratchVolume(megabytes: 10)
        defer { withExtendedLifetime(volume) {} }
        try Data("keep".utf8).write(to: volume.url.appendingPathComponent("a.txt"))
        try volume.remountReadOnly()
        let src = volume.url.appendingPathComponent("a.txt")
        let result = FileWorker.transfer([src], to: dir.url, kind: .move, policy: .keepBoth, cancel: CancelFlag()) { _, _ in }
        #expect(result.done.isEmpty && result.copied.count == 1)
        #expect(result.error?.contains("original couldn’t be removed") == true, "\(result.error ?? "-")")
        #expect(dir.read("a.txt") == "keep")
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test func aFullDestinationStopsTheBatch() throws {
        let dir = TempDir()
        let volume = try ScratchVolume(megabytes: 10)
        defer { withExtendedLifetime(volume) {} }
        let big = dir.url.appendingPathComponent("big.bin")
        try bigFile(big, megabytes: 30)
        let small = dir.write("small.txt", "s")
        let result = FileWorker.transfer([big, small], to: volume.url, kind: .move, policy: .keepBoth, cancel: CancelFlag()) { _, _ in }
        #expect(result.done.isEmpty)
        #expect(result.error?.hasPrefix("Stopped because the destination is full.") == true, "\(result.error ?? "-")")
        #expect(dir.exists("big.bin") && dir.exists("small.txt"))
        #expect(!FileManager.default.fileExists(atPath: volume.url.appendingPathComponent("big.bin").path))
    }

    @Test func oneFailureDoesNotStopTheRest() {
        let dir = TempDir()
        let gone = dir.url.appendingPathComponent("gone.txt")
        let kept = dir.write("kept.txt", "k")
        dir.write("B/other.txt", "o")
        let dest = dir.url.appendingPathComponent("B")
        for kind in [TransferKind.copy, .move] {
            let result = FileWorker.transfer([gone, kept], to: dest, kind: kind, policy: .keepBoth, cancel: CancelFlag()) { _, _ in }
            #expect(result.done.count == 1)
            #expect(result.error?.hasPrefix("gone.txt: ") == true, "\(result.error ?? "-")")
        }
        #expect(dir.exists("B/kept.txt") && dir.exists("B/kept 2.txt") && !dir.exists("kept.txt"))
    }

    @Test func summaryCountsFailedItems() {
        #expect(FileWorker.failureSummary([], kind: .copy, stoppedForSpace: false) == nil)
        let two = FileWorker.failureSummary([("a", "x"), ("b", "y")], kind: .move, stoppedForSpace: false)
        #expect(two == "Couldn’t move 2 items.\na: x\nb: y")
    }
}

// MARK: - Recents

@Suite struct RecentsTests {
    private func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/\(n)") }

    @Test func newestGoesFirstWithoutDuplicates() {
        #expect(AppModel.updatedRecents([u("a"), u("b")], visiting: u("c")) == [u("c"), u("a"), u("b")])
        #expect(AppModel.updatedRecents([u("a"), u("b"), u("c")], visiting: u("c")) == [u("c"), u("a"), u("b")])
    }

    @Test func revisitingTheNewestChangesNothing() {
        let list = [u("a"), u("b")]
        #expect(AppModel.updatedRecents(list, visiting: u("a")) == list)
    }

    @Test func keepsFifteen() {
        let list = (0..<15).map { u("f\($0)") }
        let out = AppModel.updatedRecents(list, visiting: u("new"))
        #expect(out.count == 15 && out.first == u("new") && !out.contains(u("f14")))
    }
}

@Suite struct DragItemTests {
    /// A pane's own drop reads the private type, so it doesn't depend on a sandbox extension for the file URL.
    @Test func providerCarriesTheItemURLForOurOwnDrops() async throws {
        for url in [URL(fileURLWithPath: "/tmp/a b.txt"), URL(string: "sftp://host/dir/file.txt")!] {
            let p = DragItems.provider(for: url)
            #expect(p.hasItemConformingToTypeIdentifier(UTType.parallaxItem.identifier))
            let data: Data? = await withCheckedContinuation { c in
                p.loadDataRepresentation(forTypeIdentifier: UTType.parallaxItem.identifier) { d, _ in c.resume(returning: d) }
            }
            let back = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap { URL(string: $0) }
            #expect(back == url)
        }
    }
}

@Suite @MainActor struct DragSelectionTests {
    private func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/\(n)") }

    @Test func modifiersCombineWithTheExistingSelection() {
        let base: Set = [u("a"), u("b")], hit: Set = [u("b"), u("c")]
        #expect(DragSelection.combine(base: base, hit: hit, command: false, shift: false) == hit)
        #expect(DragSelection.combine(base: base, hit: hit, command: false, shift: true) == [u("a"), u("b"), u("c")])
        #expect(DragSelection.combine(base: base, hit: hit, command: true, shift: false) == [u("a"), u("c")])
    }

    @Test func rectangleWorksInAnyDirectionAndIsNeverEmpty() {
        #expect(DragSelection.rect(CGPoint(x: 10, y: 40), CGPoint(x: 30, y: 5)) == CGRect(x: 10, y: 5, width: 20, height: 35))
        #expect(!DragSelection.rect(CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 50)).isEmpty)
    }

    @Test func cellFramesRememberScrolledAwayItemsUntilTheNextDrag() {
        let frames = CellFrames()
        frames.set(u("a"), CGRect(x: 0, y: 0, width: 10, height: 10))
        frames.beginDrag()
        frames.remove(u("a"))
        #expect(frames.urls(intersecting: CGRect(x: 5, y: 5, width: 1, height: 1)) == [u("a")])
        #expect(!frames.contains(CGPoint(x: 5, y: 5)))
        frames.beginDrag()
        #expect(frames.urls(intersecting: CGRect(x: 5, y: 5, width: 1, height: 1)).isEmpty)
    }
}
