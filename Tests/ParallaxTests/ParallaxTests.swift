import Testing
import Foundation
import CryptoKit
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

// MARK: - Cloud

@Suite struct CloudTests {
    @Test func pkceChallengeMatchesRFC7636() {
        // The worked example from RFC 7636, appendix B.
        #expect(CloudAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = CloudAuth.randomString()
        #expect(v.count >= 43 && !v.contains("=") && !v.contains("+") && !v.contains("/"))
    }

    @Test func dropboxHeaderEscapesNonASCII() {
        let h = DropboxFileSystem.headerJSON(["path": "/Fotos/Café 😀.jpg"])
        #expect(h.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(h.contains("Caf\\u00e9") && h.contains("\\ud83d\\ude00"))
        // Still valid JSON that decodes to the original.
        let back = try? JSONSerialization.jsonObject(with: Data(h.utf8)) as? [String: String]
        #expect(back?["path"] == "/Fotos/Café 😀.jpg")
        #expect(DropboxFileSystem.apiPath("/") == "" && DropboxFileSystem.apiPath("/a/b/") == "/a/b")
    }

    @Test func oneDriveAddressesItemsByPath() {
        #expect(OneDriveFileSystem.item("/") == "/me/drive/root")
        #expect(OneDriveFileSystem.item("/", "/children") == "/me/drive/root/children")
        #expect(OneDriveFileSystem.item("/Docs/a b#1.txt") == "/me/drive/root:/Docs/a%20b%231.txt")
        #expect(OneDriveFileSystem.item("/Docs", "/children") == "/me/drive/root:/Docs:/children")
        #expect(OneDriveFileSystem.encode("/100%/ü") == "100%25/%C3%BC")
    }

    @Test func authorizeURLCarriesPKCE() {
        var s = RemoteServer()
        s.kind = .dropbox
        let u = CloudAuth.authorizeURL(s, challenge: "abc", state: "xyz")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(u.host == "www.dropbox.com")
        #expect(q["code_challenge"] == "abc" && q["code_challenge_method"] == "S256" && q["state"] == "xyz")
        #expect(q["token_access_type"] == "offline" && q["redirect_uri"] == CloudApps.redirectURI)
        s.kind = .onedrive
        #expect(CloudAuth.authorizeURL(s, challenge: "abc", state: "xyz").host == "login.microsoftonline.com")
        // Self-test servers send everything to the given host.
        s.host = "127.0.0.1"; s.port = 8790; s.useTLS = false
        #expect(CloudEndpoints(s).token.absoluteString == "http://127.0.0.1:8790/token")
    }

    @Test func formEncodingEscapesReservedCharacters() {
        let body = String(decoding: CloudAuth.formEncode(["b": "x y&z=1", "a": "1/2"]), as: UTF8.self)
        #expect(body == "a=1%2F2&b=x%20y%26z%3D1")
    }

    @Test func loopbackReceiverCatchesTheRedirect() async throws {
        let port: UInt16 = 47_000 + UInt16.random(in: 0..<900)
        let receiver = try LoopbackReceiver(port: port)
        defer { receiver.stop() }
        try await receiver.start()
        async let query = receiver.waitForCallback(timeout: 10)
        let (data, resp) = try await URLSession.shared.data(from: URL(string: "http://localhost:\(port)/oauth?code=c0de&state=s%20t")!)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("signed in"))
        let q = try await query
        #expect(q["code"] == "c0de" && q["state"] == "s t")
    }

    @Test func cloudKindsSignInInsteadOfPasswords() {
        #expect(RemoteKind.dropbox.isCloud && RemoteKind.onedrive.isCloud && !RemoteKind.sftp.isCloud)
        var s = RemoteServer()
        s.kind = .dropbox
        #expect(s.displayName == "Dropbox")
        #expect(s.publicAddress("/Photos/2026") == "https://www.dropbox.com/home/Photos/2026")
    }
}

// MARK: - Cloud upload recovery

@Suite struct CloudRecoveryTests {
    @Test func oneDriveResumesFromNextExpectedRange() {
        #expect(OneDriveFileSystem.firstExpected(["26214400-"]) == 26_214_400)
        #expect(OneDriveFileSystem.firstExpected(["12-55", "77-"]) == 12)
        #expect(OneDriveFileSystem.firstExpected([]) == nil)
        #expect(OneDriveFileSystem.isRetryable(503) && OneDriveFileSystem.isRetryable(416) && !OneDriveFileSystem.isRetryable(409))
        #expect(OneDriveFileSystem.isTransient(URLError(.timedOut)) && !OneDriveFileSystem.isTransient(URLError(.cancelled)))
    }

    @Test func dropboxCorrectOffsetIsFoundWhereverItIsNested() {
        let append = Data(#"{"error_summary":"incorrect_offset/","error":{".tag":"incorrect_offset","correct_offset":8388608}}"#.utf8)
        let finish = Data(#"{"error":{".tag":"lookup_failed","lookup_failed":{".tag":"incorrect_offset","correct_offset":42}}}"#.utf8)
        #expect(DropboxFileSystem.correctOffset(append) == 8_388_608)
        #expect(DropboxFileSystem.correctOffset(finish) == 42)
        #expect(DropboxFileSystem.correctOffset(Data(#"{"error":{".tag":"not_found"}}"#.utf8)) == nil)
    }

    @Test func retryDelayFollowsRetryAfter() {
        #expect(CloudSession.retryDelay("7", attempt: 1) == 7)
        #expect(CloudSession.retryDelay(nil, attempt: 3) == 6)
        #expect(CloudSession.retryDelay("600", attempt: 1) == 30)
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
