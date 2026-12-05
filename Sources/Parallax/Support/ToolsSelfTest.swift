import Foundation
import AppKit

/// `PARALLAX_TOOLS_SELFTEST=1`: search, disk usage, duplicates, checksums, linked panes and custom commands.
@MainActor
enum ToolsSelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["PARALLAX_TOOLS_SELFTEST"] != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            var failures = 0
            func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 }; fflush(stdout) }
            @MainActor func wait(_ seconds: Double = 10, _ cond: () -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
                return cond()
            }
            guard let app = AppModel.current else { print("no app"); exit(2) }
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("px-tools-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
            func write(_ rel: String, _ text: String) {
                let u = work.appendingPathComponent(rel)
                try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(text.utf8).write(to: u)
            }
            let big = String(repeating: "parallax duplicate payload ", count: 8000) // ~216 KB
            write("A/notes.txt", "Meeting about the quarterly invoice\n")
            write("A/Invoice 2026.pdf", "%PDF fake")
            write("A/Sub/deep.swift", "let zebraCrossing = 1\n")
            write("A/Sub/copy1.bin", big)
            write("B/Sub/copy2.bin", big)
            write("B/Sub/near.bin", String(big.dropLast(1)) + "X")      // same size, differs at the end
            write("B/Sub/head.bin", "Y" + String(big.dropFirst(1)))      // same size, differs at the start
            write("B/small1.txt", String(repeating: "s", count: 3000))
            write("B/small2.txt", String(repeating: "s", count: 3000))
            try? fm.createDirectory(at: work.appendingPathComponent("B/Only In B"), withIntermediateDirectories: true)
            let a = work.appendingPathComponent("A"), b = work.appendingPathComponent("B")

            // --- Search (folder scan)
            @MainActor func search(_ spec: SearchSpec) async -> [String] {
                var result: [URL] = []; var done = false
                let run = SearchRun(spec) { urls, running in result = urls; done = !running }
                _ = await wait { done }
                run.stop()
                return result.map(\.lastPathComponent).sorted()
            }
            check(await search(SearchSpec(query: "invoice", scope: a, direct: true)) == ["Invoice 2026.pdf", "notes.txt"],
                  "Folder scan finds names and contents")
            check(await search(SearchSpec(query: "invoice", scope: a, match: .names, direct: true)) == ["Invoice 2026.pdf"],
                  "Names only skips contents")
            check(await search(SearchSpec(query: "zebra", scope: a, kind: .code, direct: true)) == ["deep.swift"], "Kind filter (source code)")
            check(await search(SearchSpec(query: "invoice", scope: a, kind: .images, direct: true)).isEmpty, "Kind filter excludes")
            let spec = SearchSpec(query: "a b", scope: a, match: .names, kind: .pdf, age: .week, direct: true)
            check(SearchSpec(url: spec.url) == spec, "Search spec round-trips through its URL")
            check(spec.spotlightQuery.contains("kMDItemFSName == \"*a*\"cd") && spec.spotlightQuery.contains("$time.today(-7)"),
                  "Spotlight query: \(spec.spotlightQuery)")
            check(NSPredicate(fromMetadataQueryString: SearchSpec(query: "x\"y", scope: nil).spotlightQuery) != nil, "Spotlight query escapes quotes")

            // Results tab
            let tab = app.activeTab
            app.runSearch(SearchSpec(query: "invoice", scope: a, direct: true), in: tab)
            _ = await wait { !tab.searching && tab.items.count == 2 }
            check(tab.isSearch && tab.items.count == 2 && tab.title == "“invoice”", "Search results open in a tab (\(tab.items.count) items)")
            tab.goUp()
            _ = await wait { tab.url == a.standardizedFileURL }
            check(tab.url == a.standardizedFileURL, "Up from results goes to the searched folder")

            // --- Disk usage
            let progress = UsageScan.ScanProgress()
            let tree = UsageScan.scan(work, progress: progress)
            let expectedFiles = 9
            check(tree.fileCount == expectedFiles && progress.snapshot().files == expectedFiles, "Disk usage counts \(tree.fileCount) files")
            check(tree.size == tree.children.reduce(0) { $0 + $1.size } && tree.children.first?.size ?? 0 >= tree.children.last?.size ?? 0,
                  "Folder size is the sum of its children, largest first")
            if let bNode = tree.children.first(where: { $0.name == "B" }), let sub = bNode.children.first(where: { $0.name == "Sub" }), let f = sub.children.first {
                let before = tree.size
                sub.remove(f)
                check(tree.size == before - f.size && bNode.size == sub.size + bNode.children.filter { $0 !== sub }.reduce(0) { $0 + $1.size },
                      "Removing an item shrinks every parent")
            } else { check(false, "Disk usage tree has B/Sub") }

            // Treemap: tiles fill the rect without overlapping, areas in proportion.
            let sizes: [Double] = [500, 300, 120, 50, 20, 10]
            let rect = CGRect(x: 0, y: 0, width: 600, height: 400)
            let tiles = Treemap.layout(sizes, in: rect)
            let area = tiles.reduce(0) { $0 + $1.width * $1.height }
            var overlap = false
            for i in tiles.indices { for j in tiles.indices where j > i { let x = tiles[i].intersection(tiles[j]); if x.width > 0.01 && x.height > 0.01 { overlap = true } } }
            let proportional = zip(sizes, tiles).allSatisfy { abs(Double($1.width * $1.height) / Double(area) - $0 / sizes.reduce(0, +)) < 0.001 }
            check(abs(area - rect.width * rect.height) < 1 && !overlap && proportional && tiles.allSatisfy { rect.insetBy(dx: -0.01, dy: -0.01).contains($0) },
                  "Treemap tiles fill the area in proportion without overlap")
            let worst = tiles.map { max($0.width / $0.height, $0.height / $0.width) }.max() ?? 99
            check(worst < 4, "Treemap tiles stay squarish (worst ratio \(String(format: "%.2f", worst)))")

            // --- Duplicates
            let groups = DuplicateScan.find([a, b], minSize: 1, includeHidden: false, progress: .init())
            let names = groups.map { $0.files.map(\.url.lastPathComponent).sorted() }.sorted { $0[0] < $1[0] }
            check(names == [["copy1.bin", "copy2.bin"], ["small1.txt", "small2.txt"]], "Duplicates found by content: \(names)")
            check(DuplicateScan.find([a, a], minSize: 1, includeHidden: false, progress: .init()).isEmpty, "The same file listed twice isn’t a duplicate")
            check(DuplicateScan.find([a, b], minSize: 100_000, includeHidden: false, progress: .init()).count == 1, "Minimum size skips small files")

            // --- Checksums against shasum / md5
            func tool(_ path: String, _ args: [String]) -> String {
                let r = CommandRunner.run("\"$@\"", name: "x", args: [path] + args, env: [:], in: work)
                return String(decoding: r.output, as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
            }
            let file = work.appendingPathComponent("A/Sub/copy1.bin")
            let d = (try? Checksum.digests(of: file)) ?? [:]
            check(d[.sha256] == tool("/usr/bin/shasum", ["-a", "256", file.path]), "SHA-256 matches shasum")
            check(d[.sha1] == tool("/usr/bin/shasum", ["-a", "1", file.path]), "SHA-1 matches shasum")
            check(d[.md5] == tool("/sbin/md5", ["-q", file.path]).trimmingCharacters(in: .whitespacesAndNewlines), "MD5 matches md5")
            check(Checksum.kind(of: d[.sha1] ?? "") == .sha1 && Checksum.kind(of: "hello") == nil, "Recognises a pasted checksum")

            // --- Linked panes
            app.layout = .dual
            app.left.tab.navigate(to: a)
            app.right.tab.navigate(to: b)
            app.linkedPanes = true
            app.left.tab.navigate(to: a.appendingPathComponent("Sub"))
            check(app.right.tab.url == b.appendingPathComponent("Sub").standardizedFileURL, "Linked: into a folder both have")
            app.left.tab.goUp()
            check(app.right.tab.url == b.standardizedFileURL && app.left.tab.url == a.standardizedFileURL, "Linked: up a level")
            app.right.tab.navigate(to: b.appendingPathComponent("Only In B"))
            check(app.left.tab.url == a.standardizedFileURL, "Linked: stays put when the other pane has no such folder")
            app.right.tab.goUp()
            app.linkedPanes = false
            app.left.tab.navigate(to: a.appendingPathComponent("Sub"))
            check(app.right.tab.url == b.standardizedFileURL, "Unlinked panes move on their own")
            app.left.tab.goUp()

            // --- Custom commands
            let r = CommandRunner.run(#"printf '%s|' "$@" "$PARALLAX_DIR"; echo; echo oops >&2; exit 3"#, name: "t",
                                      args: ["one", "two words"], env: ["PARALLAX_DIR": "/here"], in: work)
            let out = String(decoding: r.output, as: UTF8.self)
            check(r.status == 3 && out.contains("one|two words|/here|") && out.contains("oops"), "Command runner passes args, env, stderr and status")
            app.activeSide = .left
            _ = await wait { !app.activeTab.isLoading }
            _ = await wait { app.activeTab.items.count >= 3 }
            app.activeTab.setSelection(Set(app.activeTab.items.filter { !$0.isDirectory }.map(\.url)))
            let cmd = CustomCommand(name: "Self-test stamp", script: #"for f in "$@"; do echo "${f:t}" >> stamp.txt; done; echo "$PARALLAX_OTHER_DIR" >> stamp.txt"#,
                                    eachFile: true)
            app.run(cmd)
            let stamp = a.appendingPathComponent("stamp.txt")
            _ = await wait { ((try? String(contentsOf: stamp, encoding: .utf8)) ?? "").split(separator: "\n").count >= 4 }
            let lines = ((try? String(contentsOf: stamp, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            check(Set(lines) == ["notes.txt", "Invoice 2026.pdf", b.path] && lines.count == 4, "Custom command runs once per item in the pane’s folder: \(lines)")
            _ = await wait { app.activeTab.items.contains { $0.name == "stamp.txt" } }
            check(app.activeTab.items.contains { $0.name == "stamp.txt" }, "Pane refreshes after the command")

            let store = CommandStore.shared
            let saved = store.all
            store.upsert(cmd)
            store.reload()
            check(store.all.contains { $0.id == cmd.id && $0.eachFile }, "Commands are saved")
            store.all = saved

            try? fm.removeItem(at: work)
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
