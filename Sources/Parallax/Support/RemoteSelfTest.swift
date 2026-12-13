import AppKit

/// Developer-only end-to-end test of a server connection, driven by
/// `PARALLAX_REMOTE_SELFTEST="kind|host|port|user|password|basePath|tls"` (e.g. "sftp|127.0.0.1|2222|px|secret|/|0").
/// Exercises the transfer queue (with pause/resume), uploads, downloads, rename, sync, edit-in-place and delete,
/// prints PASS/FAIL lines, then quits. `PARALLAX_S3_VECTORS=1` checks S3 signing against AWS's examples.
@MainActor
enum RemoteSelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "PASS  " : "FAIL  ") + what)
        if !ok { failures += 1 }
        fflush(stdout)
    }

    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        if env["PARALLAX_S3_VECTORS"] != nil {
            for (name, got, want) in S3FileSystem.signatureVectors() { check(got == want, "S3 SigV4 \(name): \(got.prefix(16))…") }
            if env["PARALLAX_REMOTE_SELFTEST"] == nil { exit(failures == 0 ? 0 : 1) }
        }
        guard let spec = env["PARALLAX_REMOTE_SELFTEST"] else { return }
        let p = spec.components(separatedBy: "|")
        guard p.count >= 6, let kind = RemoteKind(rawValue: p[0]), let port = Int(p[2]) else { print("bad spec"); exit(2) }
        var s = RemoteServer()
        s.name = "Self-test \(kind.title)"
        s.kind = kind; s.host = p[1]; s.port = port; s.user = p[3]
        // S3: connect at the bucket list; the test bucket is created during the run.
        s.initialPath = kind == .s3 ? "/" : p[5]; s.useTLS = p.count > 6 ? p[6] == "1" : false
        Task {
            await run(s, password: p[4], base: p[5] == "/" ? "" : p[5])
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func waitFor(_ job: TransferJob, timeout: Double = 60) async {
        let start = Date()
        while job.state.isActive && Date().timeIntervalSince(start) < timeout { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// A remembered key connects silently; a different remembered key asks and, refused, blocks the connection.
    private static func checkHostKeys(_ s: RemoteServer, password: String, asked: () -> [String]) async {
        let saved = HostKeys.saved(s.host, s.port)
        check(saved != nil && asked().count == 1 && asked()[0].hasPrefix("new SHA256:"),
              "Host key asked once and saved (\(asked().first ?? "not asked"))")
        try? await RemoteManager.test(s, secret: password)
        check(asked().count == 1, "Saved host key connects without asking")
        // Pretend the server's key changed: remember a different key of the same type.
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
        HostKeys.save(other, host: s.host, port: s.port)
        do {
            try await RemoteManager.test(s, secret: password)
            check(false, "Changed host key blocks the connection")
        } catch RemoteError.hostKeyChanged {
            check(asked().last == "changed", "Changed host key blocks the connection")
        } catch {
            check(false, "Changed host key blocks the connection: \(error.localizedDescription)")
        }
        HostKeys.save(saved, host: s.host, port: s.port)
    }

    private static func run(_ s: RemoteServer, password: String, base: String) async {
        let fm = FileManager.default
        ServerStore.shared.save(s, password: password)
        defer { ServerStore.shared.remove(s.id) }
        let sid = s.id

        // SFTP: new keys are trusted without asking, changed keys are refused, and the saved key is checked.
        var asked: [String] = []
        if s.kind == .sftp {
            HostKeyPrompt.decide = { q, _, key in
                if case .new = q { asked.append("new " + HostKeys.fingerprint(key)); return true }
                asked.append("changed"); return false
            }
            HostKeyValidator.forget(host: s.host, port: s.port)
        }

        // Connect (and for S3, make the test bucket).
        do {
            try await RemoteManager.test(s, secret: password)
            check(true, "Test Connection")
        } catch {
            check(false, "Test Connection: \(error.localizedDescription)"); return
        }
        if s.kind == .sftp { await checkHostKeys(s, password: password, asked: { asked }) }
        if s.kind == .s3, !base.isEmpty {
            let buckets = (try? await RemoteManager.shared.run(sid) { try await $0.list("/") }) ?? []
            if !buckets.contains(where: { "/" + $0.name == base }) {
                do {
                    try await RemoteManager.shared.run(sid) { try await $0.makeDirectory(base) }
                    check(true, "Create bucket \(base)")
                } catch { check(false, "Create bucket: \(error.localizedDescription)"); return }
            }
        }
        do {
            let root = try await RemoteManager.shared.run(sid) { try await $0.list(base.isEmpty ? "/" : base) }
            check(true, "List \(base.isEmpty ? "/" : base) (\(root.count) items)")
        } catch { check(false, "List: \(error.localizedDescription)"); return }

        // Local test tree: 3 MB random file, a text file in a subfolder, a name with spaces and unicode.
        let work = fm.temporaryDirectory.appendingPathComponent("px-selftest-\(UUID().uuidString.prefix(6))")
        let tree = work.appendingPathComponent("Upload Test")
        try? fm.createDirectory(at: tree.appendingPathComponent("sub folder"), withIntermediateDirectories: true)
        var big = Data(count: 3_000_000)
        big.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        try? big.write(to: tree.appendingPathComponent("big.bin"))
        try? Data("hello from Parallax\n".utf8).write(to: tree.appendingPathComponent("sub folder/notes ü.txt"))

        let remoteBase = RemoteURL.make(sid, base.isEmpty ? "/" : base)
        let remoteTree = remoteBase.child("Upload Test")
        _ = try? await RemoteManager.shared.run(sid) { try await $0.delete(remoteTree.remotePath, isDirectory: true) }

        // Upload through the queue, pausing partway.
        let queue = TransferQueue.shared
        let up = queue.add("Self-test upload", symbol: "arrow.up.circle") { control, progress in
            try await RemoteTransfer.run([TransferSource(url: tree, isDirectory: true)], to: remoteBase, kind: .copy,
                                         policy: .replace, control: control, progress: progress)
        }
        try? await Task.sleep(for: .milliseconds(30))
        queue.pause(up)
        let pausedAt = up.sink.snapshot.done
        // WebDAV and S3 send each file in one request, so a request already in flight may still finish:
        // give it time to land, then require that nothing more moves while paused.
        try? await Task.sleep(for: .milliseconds(600))
        let settled = up.sink.snapshot.done
        try? await Task.sleep(for: .milliseconds(600))
        let stillAt = up.sink.snapshot.done
        if up.state == .done || pausedAt >= 3_000_020 {
            print("SKIP  Pause (upload finished before the pause landed — one HTTP request per file)")
        } else {
            check(up.state == .paused && stillAt == settled, "Pause holds the upload (\(pausedAt) → \(settled) → \(stillAt) bytes)")
        }
        queue.resume(up)
        await waitFor(up)
        check(up.state == .done, "Upload folder via queue (\(up.state))")
        check(up.bytesTotal == 3_000_000 + 20, "Upload byte total \(up.bytesTotal)")

        let listing = (try? await RemoteManager.shared.run(sid) { try await $0.walk(remoteTree.remotePath) }) ?? []
        let names = Set(listing.map(\.relative))
        check(names.contains("big.bin") && names.contains("sub folder/notes ü.txt"), "Remote tree has uploaded files \(names.sorted())")
        let bigEntry = listing.first { $0.relative == "big.bin" }?.entry
        check(bigEntry?.size == 3_000_000, "Remote size matches (\(bigEntry?.size ?? -1))")

        // Download it back and compare.
        let back = work.appendingPathComponent("back")
        try? fm.createDirectory(at: back, withIntermediateDirectories: true)
        let down = queue.add("Self-test download", symbol: "arrow.down.circle") { control, progress in
            try await RemoteTransfer.run([TransferSource(url: remoteTree, isDirectory: nil)], to: back, kind: .copy,
                                         policy: .replace, control: control, progress: progress)
        }
        await waitFor(down)
        let got = try? Data(contentsOf: back.appendingPathComponent("Upload Test/big.bin"))
        let txt = try? String(contentsOf: back.appendingPathComponent("Upload Test/sub folder/notes ü.txt"), encoding: .utf8)
        check(down.state == .done && got == big, "Download round-trip is byte-identical (\(down.state))")
        check(txt == "hello from Parallax\n", "Unicode name and text content survive")

        // Rename.
        let renamedPath = remoteTree.child("big renamed.bin").remotePath
        do {
            try await RemoteManager.shared.run(sid) { try await $0.rename(remoteTree.child("big.bin").remotePath, to: renamedPath) }
            let after = Set(((try? await RemoteManager.shared.run(sid) { try await $0.list(remoteTree.remotePath) }) ?? []).map(\.name))
            check(after.contains("big renamed.bin") && !after.contains("big.bin"), "Rename file")
        } catch { check(false, "Rename: \(error.localizedDescription)") }

        // Sync: local tree → remote. big.bin is "new" again, "big renamed.bin" is extra.
        do {
            try? Data("changed!\n".utf8).write(to: tree.appendingPathComponent("sub folder/notes ü.txt"))
            let plan = try await FolderSync.plan(tree, remoteTree, compare: .sizeOnly, deleteExtras: true)
            let kinds = plan.map { "\($0.kind.rawValue):\($0.rel)" }.sorted()
            check(kinds == ["add:big.bin", "delete:big renamed.bin", "update:sub folder/notes ü.txt"], "Sync preview \(kinds)")
            let job = queue.add("Self-test sync", symbol: "arrow.triangle.2.circlepath") { control, progress in
                try await FolderSync.run(plan, from: tree, to: remoteTree, control: control, progress: progress)
            }
            await waitFor(job)
            let again = try await FolderSync.plan(tree, remoteTree, compare: .sizeOnly, deleteExtras: true)
            check(job.state == .done && again.isEmpty, "Sync applied; second preview is empty (\(again.map(\.rel)))")
        } catch { check(false, "Sync: \(error.localizedDescription)") }

        // Edit in place: open a working copy, save it, watch it upload.
        if let app = AppModel.current {
            let fileURL = remoteTree.child("sub folder/notes ü.txt")
            let item = FileItem(remote: fileURL, entry: RemoteEntry(name: "notes ü.txt", isDirectory: false, size: 9, modified: nil))
            if let local = await app.fetchWorkingCopy(item) {
                RemoteEditWatcher.shared.watch(local: local, remote: fileURL, model: app)
                try? await Task.sleep(for: .milliseconds(1200))
                try? Data("edited in place\n".utf8).write(to: local)
                try? await Task.sleep(for: .seconds(3))
                let check2 = work.appendingPathComponent("edit-check.txt")
                _ = try? await RemoteManager.shared.run(sid) {
                    try await $0.download(fileURL.remotePath, to: check2, control: TransferControl(), progress: { _ in })
                }
                let content = try? String(contentsOf: check2, encoding: .utf8)
                check(content == "edited in place\n", "Edit in place uploads saved changes (\(content ?? "nil"))")

                // Someone else changes the file on the server; the next save must not overwrite it.
                let theirs = work.appendingPathComponent("theirs.txt")
                try? Data("changed on the server meanwhile\n".utf8).write(to: theirs)
                _ = try? await RemoteManager.shared.run(sid) {
                    try await $0.upload(theirs, to: fileURL.remotePath, control: TransferControl(), progress: { _ in })
                }
                try? await Task.sleep(for: .milliseconds(1200))
                try? Data("my second edit\n".utf8).write(to: local)
                try? await Task.sleep(for: .seconds(4))
                let after = (try? await RemoteManager.shared.run(sid) { try await $0.list(fileURL.parentURL.remotePath) })?.map(\.name) ?? []
                let kept = work.appendingPathComponent("edit-check-2.txt")
                _ = try? await RemoteManager.shared.run(sid) {
                    try await $0.download(fileURL.remotePath, to: kept, control: TransferControl(), progress: { _ in })
                }
                let original = try? String(contentsOf: kept, encoding: .utf8)
                check(after.contains("notes ü (my edits).txt") && original == "changed on the server meanwhile\n",
                      "Edit in place keeps a server-side change and saves edits as a copy (\(after.sorted()))")
            } else {
                let why = TransferQueue.shared.jobs.compactMap { j -> String? in if case .failed(let w) = j.state { return w } else { return nil } }.first
                check(false, "Edit in place: couldn't fetch working copy (\(why ?? "no error"))")
            }
        }

        // S3 presigned link opens without credentials.
        if s.kind == .s3, let fs = try? await RemoteManager.shared.fileSystem(sid) as? S3FileSystem,
           let link = fs.presignedURL(remoteTree.child("big.bin").remotePath, expires: 600) {
            let data = try? await URLSession.shared.data(from: link).0
            check(data == big, "Presigned link downloads the file")
        }

        // Connection loss: drop the connection and make sure the next call reconnects.
        await RemoteManager.shared.disconnect(sid)
        let relisted = try? await RemoteManager.shared.run(sid) { try await $0.list(remoteTree.remotePath) }
        check(relisted != nil, "Reconnects after disconnect")

        // Delete the tree.
        let del = queue.add("Self-test delete", symbol: "xmark.bin") { control, progress in
            try await RemoteTransfer.delete([TransferSource(url: remoteTree, isDirectory: true)], progress: progress, control: control)
        }
        await waitFor(del)
        let gone = !(((try? await RemoteManager.shared.run(sid) { try await $0.list(remoteBase.remotePath) }) ?? []).contains { $0.name == "Upload Test" })
        check(del.state == .done && gone, "Delete folder tree (\(del.state))")

        await RemoteManager.shared.disconnect(sid)
        try? fm.removeItem(at: work)
    }
}
