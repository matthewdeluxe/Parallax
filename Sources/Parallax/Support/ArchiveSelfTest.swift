import AppKit

/// Developer-only test of zip browsing, driven by `PARALLAX_ZIP_SELFTEST=1`.
/// Builds archives with ditto and zip, then lists, extracts, adds, renames and deletes through the same
/// transfer code the panes use, checking every result with `unzip -t`. Prints PASS/FAIL lines, then quits.
@MainActor
enum ArchiveSelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "PASS  " : "FAIL  ") + what)
        if !ok { failures += 1 }
        fflush(stdout)
    }

    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["PARALLAX_ZIP_SELFTEST"] != nil else { return }
        Task {
            await run()
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    @discardableResult
    private static func sh(_ args: [String], in dir: URL) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: args[0])
        p.arguments = Array(args.dropFirst())
        p.currentDirectoryURL = dir
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        try? p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    private static func waitFor(_ job: TransferJob) async {
        while job.state.isActive { try? await Task.sleep(for: .milliseconds(30)) }
    }

    private static func names(_ u: URL) async -> Set<String> {
        Set(((try? await RemoteTransfer.contents(of: u)) ?? []).map { $0.rel + ($0.isDir ? "/" : "") })
    }

    private static func unzipOK(_ zip: URL) -> Bool {
        let (code, out) = sh(["/usr/bin/unzip", "-tq", zip.path], in: zip.deletingLastPathComponent())
        if code != 0 { print("      unzip -t: \(out.trimmingCharacters(in: .whitespacesAndNewlines))") }
        return code == 0
    }

    private static func run() async {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("px-zip-\(UUID().uuidString.prefix(6))")
        let src = work.appendingPathComponent("Project")
        try? fm.createDirectory(at: src.appendingPathComponent("docs/deep"), withIntermediateDirectories: true)
        var big = Data(count: 6_000_000)
        big.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        let text = String(repeating: "Parallax browses zips like folders. ", count: 40_000)
        try? big.write(to: src.appendingPathComponent("random.bin"))
        try? Data(text.utf8).write(to: src.appendingPathComponent("docs/readme ü.txt"))
        try? Data("deep\n".utf8).write(to: src.appendingPathComponent("docs/deep/leaf.md"))
        try? Data().write(to: src.appendingPathComponent("empty.txt"))

        // 1. Archives made by ditto (Finder's format), zip, and zip with forced Zip64.
        let dittoZip = work.appendingPathComponent("ditto.zip")
        sh(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", src.path, dittoZip.path], in: work)
        let infoZip = work.appendingPathComponent("infozip.zip")
        sh(["/usr/bin/zip", "-qr", infoZip.path, "Project"], in: work)
        let zip64 = work.appendingPathComponent("zip64.zip")
        sh(["/usr/bin/zip", "-qr", "-fz", zip64.path, "Project"], in: work)

        let expected: Set<String> = ["Project/", "Project/random.bin", "Project/empty.txt", "Project/docs/", "Project/docs/readme ü.txt",
                                     "Project/docs/deep/", "Project/docs/deep/leaf.md"]
        for z in [dittoZip, infoZip, zip64] {
            let root = ArchiveRegistry.rootURL(z)
            let got = await names(root)
            check(got == expected, "\(z.lastPathComponent): lists every item \(got.subtracting(expected).sorted()) \(expected.subtracting(got).sorted())")
        }

        // 2. Extract a folder out of each archive and compare bytes.
        for z in [dittoZip, infoZip, zip64] {
            let out = work.appendingPathComponent("out-\(z.deletingPathExtension().lastPathComponent)")
            try? fm.createDirectory(at: out, withIntermediateDirectories: true)
            let job = TransferQueue.shared.add("extract", symbol: "arrow.down") { c, p in
                try await RemoteTransfer.run([TransferSource(url: ArchiveRegistry.rootURL(z).child("Project"), isDirectory: true)],
                                             to: out, kind: .copy, policy: .replace, control: c, progress: p)
            }
            await waitFor(job)
            let b = try? Data(contentsOf: out.appendingPathComponent("Project/random.bin"))
            let t = try? String(contentsOf: out.appendingPathComponent("Project/docs/readme ü.txt"), encoding: .utf8)
            check(job.state == .done && b == big && t == text, "\(z.lastPathComponent): extracted files are byte-identical (\(job.state))")
        }

        // 3. Copy files into the ditto archive (append path), then check with unzip.
        let root = ArchiveRegistry.rootURL(dittoZip)
        let extra = work.appendingPathComponent("Added Folder")
        try? fm.createDirectory(at: extra.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: extra.appendingPathComponent("inner/notes.txt"))
        try? big.prefix(1_000_000).write(to: extra.appendingPathComponent("photo.jpg"))
        let before = (try? fm.attributesOfItem(atPath: dittoZip.path)[.size] as? Int) ?? 0
        let add = TransferQueue.shared.add("add", symbol: "arrow.up") { c, p in
            try await RemoteTransfer.run([TransferSource(url: extra, isDirectory: true)], to: root.child("Project"),
                                         kind: .copy, policy: .keepBoth, control: c, progress: p)
        }
        await waitFor(add)
        let afterAdd = await names(root)
        check(add.state == .done && afterAdd.isSuperset(of: ["Project/Added Folder/", "Project/Added Folder/inner/notes.txt", "Project/Added Folder/photo.jpg"]),
              "Copy a folder into the archive (\(add.state))")
        check(unzipOK(dittoZip), "unzip -t accepts the archive after adding")
        let after = (try? fm.attributesOfItem(atPath: dittoZip.path)[.size] as? Int) ?? 0
        check(after - before < 1_000_000 + 60_000, "Text was compressed and the JPEG stored (grew \(after - before) bytes)")

        // 4. Replace a file (forces a rewrite), rename a folder, delete a file and a folder.
        try? Data("replaced\n".utf8).write(to: work.appendingPathComponent("empty.txt"))
        let rep = TransferQueue.shared.add("replace", symbol: "arrow.up") { c, p in
            try await RemoteTransfer.run([TransferSource(url: work.appendingPathComponent("empty.txt"), isDirectory: false, size: 9)],
                                         to: root.child("Project"), kind: .copy, policy: .replace, control: c, progress: p)
        }
        await waitFor(rep)
        let check1 = work.appendingPathComponent("check1.txt")
        try? await RemoteManager.shared.run(root.remoteServerID!) {
            try await $0.download("/Project/empty.txt", to: check1, control: TransferControl(), progress: { _ in })
        }
        check(rep.state == .done && (try? String(contentsOf: check1, encoding: .utf8)) == "replaced\n", "Replace a file inside the archive")

        do {
            try await RemoteManager.shared.run(root.remoteServerID!) { try await $0.rename("/Project/docs", to: "/Project/Documentation") }
            let n = await names(root)
            check(n.contains("Project/Documentation/deep/leaf.md") && !n.contains("Project/docs/"), "Rename a folder (children follow)")
        } catch { check(false, "Rename: \(error.localizedDescription)") }

        let del = TransferQueue.shared.add("delete", symbol: "xmark") { c, p in
            try await RemoteTransfer.delete([TransferSource(url: root.child("Project/random.bin"), isDirectory: false),
                                             TransferSource(url: root.child("Project/Added Folder"), isDirectory: true)],
                                            progress: p, control: c)
        }
        await waitFor(del)
        let n2 = await names(root)
        check(del.state == .done && !n2.contains("Project/random.bin") && !n2.contains { $0.hasPrefix("Project/Added Folder") },
              "Delete a file and a folder (\(del.state))")
        check(unzipOK(dittoZip), "unzip -t accepts the archive after rewriting")

        // 5. New folder, then the whole archive extracted by the system tool matches what Parallax lists.
        try? await RemoteManager.shared.run(root.remoteServerID!) { try await $0.makeDirectory("/Project/New Folder") }
        let unz = work.appendingPathComponent("unzipped")
        sh(["/usr/bin/ditto", "-x", "-k", dittoZip.path, unz.path], in: work)
        let local = Set(((try? await RemoteTransfer.contents(of: unz)) ?? []).map { $0.rel + ($0.isDir ? "/" : "") })
        let listed = await names(root)
        check(local == listed, "ditto extracts exactly what Parallax lists \(local.symmetricDifference(listed).sorted())")
        check((try? String(contentsOf: unz.appendingPathComponent("Project/Documentation/readme ü.txt"), encoding: .utf8)) == text,
              "Rewritten entries keep their contents")

        // 6. Move an item out of the archive (copies, then removes it from the zip).
        let mv = TransferQueue.shared.add("move", symbol: "arrow.right") { c, p in
            try await RemoteTransfer.run([TransferSource(url: root.child("Project/Documentation"), isDirectory: true)], to: work,
                                         kind: .move, policy: .keepBoth, control: c, progress: p)
        }
        await waitFor(mv)
        let n3 = await names(root)
        check(mv.state == .done && fm.fileExists(atPath: work.appendingPathComponent("Documentation/deep/leaf.md").path)
              && !n3.contains { $0.hasPrefix("Project/Documentation") }, "Move a folder out of the archive (\(mv.state))")
        check(unzipOK(dittoZip), "unzip -t accepts the archive at the end")

        // 7. Not a zip.
        let fake = work.appendingPathComponent("fake.zip")
        try? Data("hello".utf8).write(to: fake)
        do {
            _ = try await RemoteManager.shared.run(ArchiveRegistry.id(for: fake)) { try await $0.list("/") }
            check(false, "A non-zip file reports an error")
        } catch { check(error.localizedDescription.contains("isn’t a zip"), "A non-zip file reports: \(error.localizedDescription)") }

        // 8. URL helpers.
        check(root.displayName == "ditto.zip", "Archive root is named after the file")
        check(root.parentURL == work.standardizedFileURL, "Up from the archive root goes to its folder")
        check(root.child("Project").abbreviatedPath.hasSuffix("ditto.zip/Project"), "Path reads \(root.child("Project").abbreviatedPath)")
        check(root.child("Project").pathComponentsURLs.dropLast().last == root, "Breadcrumbs include the archive")

        try? fm.removeItem(at: work)
    }
}

/// Developer-only test of saved workspaces, driven by `PARALLAX_WORKSPACE_SELFTEST=1`.
@MainActor
enum WorkspaceSelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["PARALLAX_WORKSPACE_SELFTEST"] != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            var failures = 0
            func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 }; fflush(stdout) }
            guard let app = AppModel.current else { print("no app"); exit(2) }
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("px-ws-\(UUID().uuidString.prefix(6))")
            let a = work.appendingPathComponent("Alpha"), b = work.appendingPathComponent("Beta"), gone = work.appendingPathComponent("Gone")
            for d in [a, b, gone] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
            let zipURL = work.appendingPathComponent("Pack.zip")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", a.path, zipURL.path]; try? p.run(); p.waitUntilExit()
            let inZip = ArchiveRegistry.rootURL(zipURL).child("Alpha")

            // Arrange: left has Alpha (icons) + zip, right has Beta + Gone, right active, vertical layout.
            app.layout = .vertical
            app.left.tabs = [app.left.makeTab(a), app.left.makeTab(inZip)]
            app.left.tabs[0].viewMode = .icons
            app.left.activeTabID = app.left.tabs[1].id
            app.right.tabs = [app.right.makeTab(b), app.right.makeTab(gone)]
            app.right.activeTabID = app.right.tabs[0].id
            app.activeSide = .right
            let name = "Self-test \(UUID().uuidString.prefix(4))"
            app.saveWorkspace(named: name)
            guard let saved = WorkspaceStore.shared.named(name) else { check(false, "Workspace saved"); exit(1) }
            check(saved.tabCount == 4 && saved.summary == "Stacked panes · 4 tabs", "Saved: \(saved.summary) — \(saved.places)")

            // Saving again with the same name replaces it.
            app.saveWorkspace(named: name.uppercased())
            check(WorkspaceStore.shared.all.filter { $0.name.lowercased() == name.lowercased() }.count == 1, "Same name replaces instead of duplicating")

            // Scramble, delete one folder, then restore.
            app.layout = .single
            app.left.tabs = [app.left.makeTab(fm.homeDirectoryForCurrentUser)]
            app.left.activeTabID = app.left.tabs[0].id
            app.right.tabs = [app.right.makeTab(fm.homeDirectoryForCurrentUser)]
            app.right.activeTabID = app.right.tabs[0].id
            try? fm.removeItem(at: gone)
            app.apply(WorkspaceStore.shared.named(name)!)
            check(app.layout == .vertical && app.activeSide == .right, "Layout and active pane restored")
            check(app.left.tabs.map(\.url) == [a.standardizedFileURL, inZip], "Left tabs restored, archive tab included")
            check(app.left.tab.url == inZip && app.left.tabs[0].viewMode == .icons, "Active tab and view mode restored")
            check(app.right.tabs.map(\.url) == [b.standardizedFileURL], "Missing folder skipped")
            check(app.toast?.text.contains("no longer available") == true, "Toast mentions the skipped location (\(app.toast?.text ?? "none"))")

            // JSON round trip.
            let data = try? JSONEncoder().encode(WorkspaceStore.shared.all)
            let back = data.flatMap { try? JSONDecoder().decode([Workspace].self, from: $0) }
            check(back == WorkspaceStore.shared.all, "Workspaces survive a JSON round trip")

            if let w = WorkspaceStore.shared.named(name) { WorkspaceStore.shared.remove(w.id) }
            check(WorkspaceStore.shared.named(name) == nil, "Delete workspace")
            try? fm.removeItem(at: work)
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED"); fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}

/// Developer-only test of the terminal drawer, driven by `PARALLAX_TERMINAL_SELFTEST=1`.
/// Checks the shell's real working folder (from the process table) as the pane moves around.
@MainActor
enum TerminalSelfTest {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["PARALLAX_TERMINAL_SELFTEST"] != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            var failures = 0
            func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 }; fflush(stdout) }
            guard let app = AppModel.current else { exit(2) }
            let fm = FileManager.default
            let work = URL(fileURLWithPath: (fm.temporaryDirectory.path as NSString).resolvingSymlinksInPath)
                .appendingPathComponent("px-term-\(UUID().uuidString.prefix(6))")
            let a = work.appendingPathComponent("Alpha")
            let odd = work.appendingPathComponent("it's a \"test\" $HOME")
            let c = work.appendingPathComponent("Gamma")
            for d in [a, odd, c] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
            let s = TerminalSession.shared
            @MainActor func cwd() async -> String? {
                try? await Task.sleep(for: .milliseconds(900))
                return TerminalSession.workingDirectory(s.view.process.shellPid)?.resolvingSymlinksInPath().path
            }

            app.layout = .single
            app.activeTab.navigate(to: a)
            app.toggleTerminal()
            try? await Task.sleep(for: .seconds(2.5))
            check(s.view.process.running, "Shell started (pid \(s.view.process.shellPid))")
            do { let now = await cwd(); check(now == a.path, "Starts in the pane's folder") }
            check(s.hasFocus, "Drawer takes keyboard focus")

            app.activeTab.navigate(to: odd)
            do { let now = await cwd(); check(now == odd.path, "Follows into a folder with quotes, spaces and $") }

            let zip = work.appendingPathComponent("Pack.zip")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", a.path, zip.path]; try? p.run(); p.waitUntilExit()
            app.activeTab.navigate(to: ArchiveRegistry.rootURL(zip).child("Alpha"))
            do { let now = await cwd(); check(now == work.path, "Inside an archive, goes to the archive's folder") }

            // A running program keeps the shell where it is.
            s.send("sleep 4\r")
            try? await Task.sleep(for: .milliseconds(600))
            app.activeTab.navigate(to: c)
            try? await Task.sleep(for: .milliseconds(1000))
            check(s.isBusy, "Busy while a program runs")
            do { let now = await cwd(); check(now == work.path, "Doesn't change folders while busy") }
            try? await Task.sleep(for: .seconds(3.5))
            do { let now = await cwd(); check(now == c.path, "Catches up with the pane once the program ends") }
            app.activeTab.navigate(to: a)
            app.activeTab.navigate(to: c)
            do { let now = await cwd(); check(now == c.path, "Quick back-to-back moves end in the right folder") }

            s.send("echo hello > made-by-drawer.txt\r")
            try? await Task.sleep(for: .seconds(1))
            check((try? String(contentsOf: c.appendingPathComponent("made-by-drawer.txt"), encoding: .utf8)) == "hello\n",
                  "Commands run in the followed folder")

            // Keys typed in the terminal don't trigger file shortcuts.
            check(app.terminalFocused, "App knows the terminal has focus")

            if let snap = env["PARALLAX_TERMINAL_SNAPSHOT"] {
                s.send("clear; ls -la\r")
                try? await Task.sleep(for: .seconds(1.5))
                if let w = app.mainWindow { DebugHooks.snapshot(w, to: snap) }
            }

            app.showTerminal = false
            try? fm.removeItem(at: work)
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED"); fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
