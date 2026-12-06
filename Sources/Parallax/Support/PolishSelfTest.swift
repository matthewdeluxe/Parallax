import Foundation
import AppKit

/// `PARALLAX_POLISH_SELFTEST=1`: undo history, inline rename, git status, the text editor and two-way sync.
@MainActor
enum PolishSelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["PARALLAX_POLISH_SELFTEST"] != nil else { return }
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
            let work = fm.temporaryDirectory.appendingPathComponent("px-polish-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
            func write(_ rel: String, _ text: String, in base: URL? = nil) {
                let u = (base ?? work).appendingPathComponent(rel)
                try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(text.utf8).write(to: u)
            }
            func read(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
            func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

            // --- Undo history
            let files = work.appendingPathComponent("Files")
            write("a.txt", "alpha", in: files)
            write("c.txt", "gamma", in: files)
            let tab = app.activeTab
            tab.navigate(to: files)
            _ = await wait { tab.items.count == 2 }
            app.undoHistory = []; app.redoHistory = []
            if let a = tab.items.first(where: { $0.name == "a.txt" }) { check(app.rename(a, to: "b.txt") == nil, "Rename succeeds") }
            check(app.undoHistory.last?.title == "Rename “a.txt” to “b.txt”", "History names the rename (\(app.undoHistory.last?.title ?? "-"))")
            app.undo()
            check(exists(files.appendingPathComponent("a.txt")) && !exists(files.appendingPathComponent("b.txt")), "Undo puts the old name back")
            check(app.undoHistory.isEmpty && app.redoHistory.count == 1 && app.redoMenuTitle == "Redo Rename “a.txt” to “b.txt”", "Undone rename can be redone")
            app.redo()
            check(exists(files.appendingPathComponent("b.txt")) && app.undoHistory.count == 1 && app.redoHistory.isEmpty, "Redo renames again")
            app.trash([files.appendingPathComponent("c.txt")])
            app.newFolder()
            check(await wait { app.renaming != nil }, "New Folder starts an inline rename")
            check(app.renaming?.lastPathComponent == "untitled folder", "…of the new folder (\(app.renaming?.lastPathComponent ?? "-"))")
            app.renaming = nil
            check(app.undoHistory.map(\.title) == ["Rename “a.txt” to “b.txt”", "Trash “c.txt”", "New Folder “untitled folder”"],
                  "History lists every operation (\(app.undoHistory.map(\.title)))")
            if let first = app.undoHistory.first { app.undo(through: first) }
            let names = ((try? fm.contentsOfDirectory(atPath: files.path)) ?? []).sorted()
            check(names == ["a.txt", "c.txt"], "Undo to Here reverses all three (\(names))")
            check(app.undoHistory.isEmpty && app.redoHistory.count == 3, "All three can be redone")
            if let last = app.redoHistory.first { app.redo(through: last) }
            let again = ((try? fm.contentsOfDirectory(atPath: files.path)) ?? []).sorted()
            check(again == ["b.txt", "untitled folder"], "Redo to Here replays them (\(again))")
            // A new operation clears what could be redone.
            app.undo()
            if let b = FileItem(url: files.appendingPathComponent("b.txt")) { _ = app.rename(b, to: "d.txt") }
            check(app.redoHistory.isEmpty, "A new operation clears redo")
            // Undoing something whose file has gone fails cleanly.
            try? fm.removeItem(at: files.appendingPathComponent("d.txt"))
            let before = app.undoHistory.count
            app.undo()
            check(app.undoHistory.count == before - 1 && app.redoHistory.isEmpty,
                  "Undo of a vanished file is dropped, not redoable (\(before)→\(app.undoHistory.map(\.title)), redo \(app.redoHistory.map(\.title)))")

            // --- Git status
            check(GitStatus.parseBranch("main...origin/main [ahead 1, behind 2]") == ("main", 1, 2), "Parse branch with ahead/behind")
            check(GitStatus.parseBranch("No commits yet on trunk") == ("trunk", 0, 0), "Parse branch in an empty repository")
            if let git = GitStatus.executable {
                let repo = work.appendingPathComponent("Repo")
                write("tracked.txt", "one\n", in: repo)
                write("src/main.swift", "print(1)\n", in: repo)
                write(".gitignore", "build/\n", in: repo)
                func runGit(_ args: [String]) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: git)
                    p.arguments = ["-C", repo.path, "-c", "user.name=Parallax Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + args
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    try? p.run(); p.waitUntilExit()
                }
                runGit(["init", "-q", "-b", "main"])
                runGit(["add", "."])
                runGit(["commit", "-q", "-m", "init"])
                write("tracked.txt", "two\n", in: repo)
                write("src/main.swift", "print(2)\n", in: repo)
                runGit(["add", "src/main.swift"])
                write("staged.txt", "new\n", in: repo)
                runGit(["add", "staged.txt"])
                write("untracked.txt", "?\n", in: repo)
                write("build/out.o", "obj", in: repo)
                if let snap = GitStatus.snapshot(for: repo.appendingPathComponent("src")) {
                    check(snap.branch == "main", "Branch is main (\(snap.branch))")
                    check(snap.mark("tracked.txt", isDirectory: false) == GitMark(state: .modified, staged: false), "Modified, unstaged")
                    check(snap.mark("src/main.swift", isDirectory: false) == GitMark(state: .modified, staged: true), "Modified, staged")
                    check(snap.mark("staged.txt", isDirectory: false)?.state == .added, "Added")
                    check(snap.mark("untracked.txt", isDirectory: false)?.state == .untracked, "Untracked")
                    check(snap.mark("build", isDirectory: true)?.state == .ignored && snap.mark("build/out.o", isDirectory: false)?.state == .ignored,
                          "Ignored folder and what's in it")
                    check(snap.mark("src", isDirectory: true) == GitMark(state: .modified, inside: true), "Folder summarises changes inside")
                    check(snap.mark(".gitignore", isDirectory: false) == nil, "Unchanged file has no mark")
                    check(snap.changedCount == 4, "Four changes counted (\(snap.changedCount))")
                } else {
                    check(false, "git status snapshot")
                }
                tab.navigate(to: repo)
                check(await wait { tab.git != nil && !tab.items.isEmpty }, "Tab picks up git status")
                let mark = tab.items.first { $0.name == "tracked.txt" }.flatMap { tab.gitMark($0) }
                check(mark?.state == .modified, "Tab item has its mark")
                runGit(["add", "tracked.txt"])
                check(await wait(5) { tab.items.first { $0.name == "tracked.txt" }.flatMap { tab.gitMark($0) }?.staged == true },
                      "Staging in a terminal updates the column")
                check(GitStatus.snapshot(for: files) == nil, "No snapshot outside a repository")
            } else {
                print("SKIP  git not installed")
            }

            // --- Text editor
            let text = work.appendingPathComponent("Text")
            write("notes.txt", "hello\n", in: text)
            write("main.swift", "let x = 1\n", in: text)
            write("Makefile", "all:\n\techo hi\n", in: text)
            write("app.env", "KEY=value\n", in: text)
            try? Data([0, 1, 2, 3, 255]).write(to: text.appendingPathComponent("blob"))
            try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: text.appendingPathComponent("image.png"))
            func editable(_ n: String) -> Bool { FileItem(url: text.appendingPathComponent(n)).map(TextFile.isEditable) ?? false }
            check(editable("notes.txt") && editable("main.swift") && editable("Makefile") && editable("app.env"), "Text, code, Makefile and .env are editable")
            check(!editable("blob") && !editable("image.png"), "Binary files and images aren't")
            let notes = text.appendingPathComponent("notes.txt")
            try? (notes as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
            do {
                let (s, enc) = try TextFile.read(notes)
                try TextFile.write(s + "edited ü\n", encoding: enc, to: notes)
                let tags = (try? notes.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
                check(read(notes) == "hello\nedited ü\n", "Save writes the new text")
                check(tags == ["Red"], "Save keeps the file's tags (\(tags))")
            } catch { check(false, "Text save: \(error.localizedDescription)") }

            // --- Two-way sync
            let left = work.appendingPathComponent("Left"), right = work.appendingPathComponent("Right")
            write("a.txt", "only left", in: left)
            write("both.txt", "same", in: left)
            write("sub/x.txt", "x1", in: left)
            write("b.txt", "only right", in: right)
            write(".git/HEAD", "ref: refs/heads/main", in: left)
            write("both.txt", "same", in: right)
            let old = Date().addingTimeInterval(-3600)
            for u in [left.appendingPathComponent("both.txt"), right.appendingPathComponent("both.txt")] {
                try? fm.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
            }
            SyncBaseline.forget(left, right)
            func describe(_ plan: [SyncAction]) -> [String] {
                plan.map { "\($0.kind.rawValue)\($0.conflict ? "!" : ""):\($0.rel)\($0.toDest ? ">" : "<")" }.sorted()
            }
            @MainActor func apply(_ plan: [SyncAction]) async -> Bool {
                let job = TransferQueue.shared.add("Self-test two-way sync", symbol: "arrow.triangle.2.circlepath") { control, progress in
                    try await FolderSync.run(plan, from: left, to: right, control: control, progress: progress)
                    try await FolderSync.recordBaseline(left, right)
                }
                let end = Date().addingTimeInterval(30)
                while job.state.isActive && Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
                return job.state == .done
            }
            do {
                let first = try await FolderSync.planTwoWay(left, right, compare: .sizeAndDate)
                check(describe(first) == ["add:a.txt>", "add:b.txt<", "add:sub/x.txt>", "folder:sub>"], "First two-way plan copies both ways (\(describe(first)))")
                check(await apply(first), "First two-way sync runs")
                check(!exists(right.appendingPathComponent(".git")), "Version-control folders are left out")
                check(read(right.appendingPathComponent("a.txt")) == "only left" && read(left.appendingPathComponent("b.txt")) == "only right"
                      && read(right.appendingPathComponent("sub/x.txt")) == "x1", "Both folders have everything")
                check(SyncBaseline.load(right, left)?["sub/x.txt"] != nil, "Baseline is found with the folders either way round")
                let settled = try await FolderSync.planTwoWay(left, right, compare: .sizeAndDate)
                check(settled.isEmpty, "Nothing left to do afterwards (\(describe(settled)))")

                // Delete on one side, edit on the other, edit both, add new.
                try? fm.removeItem(at: left.appendingPathComponent("a.txt"))
                write("sub/x.txt", "x2 from right", in: right)
                write("both.txt", "left wins!", in: left)
                write("both.txt", "right loses", in: right)
                try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: right.appendingPathComponent("both.txt").path)
                write("new.txt", "fresh", in: left)
                try? fm.removeItem(at: right.appendingPathComponent("b.txt"))
                write("b.txt", "edited after delete", in: left)
                let second = try await FolderSync.planTwoWay(left, right, compare: .sizeAndDate)
                check(describe(second) == ["add:b.txt>", "add:new.txt>", "delete:a.txt>", "update!:both.txt>", "update:sub/x.txt<"],
                      "Second plan: delete, edit, conflict, new, restore (\(describe(second)))")
                check(second.first { $0.rel == "b.txt" }?.note?.contains("changed here") == true, "Restoring an edited file says why")
                var flipped = second
                if let i = flipped.firstIndex(where: { $0.conflict }) {
                    flipped[i].flip(SyncRequest(source: left, destination: right))
                    check(!flipped[i].toDest && !flipped[i].conflict, "Flipping a conflict copies the other way")
                }
                check(await apply(second), "Second two-way sync runs")
                check(!exists(right.appendingPathComponent("a.txt")), "Deleted on the left → deleted on the right")
                check(read(left.appendingPathComponent("sub/x.txt")) == "x2 from right", "Edit on the right → copied left")
                check(read(right.appendingPathComponent("both.txt")) == "left wins!", "Conflict: newer copy wins")
                check(read(right.appendingPathComponent("new.txt")) == "fresh" && read(right.appendingPathComponent("b.txt")) == "edited after delete",
                      "New and restored files copied")
                let third = try await FolderSync.planTwoWay(left, right, compare: .sizeAndDate)
                check(third.isEmpty, "In sync again (\(describe(third)))")

                // A deleted folder is deleted whole on the other side.
                try? fm.removeItem(at: right.appendingPathComponent("sub"))
                let fourth = try await FolderSync.planTwoWay(left, right, compare: .sizeAndDate)
                check(describe(fourth) == ["delete:sub<"], "Deleted folder is one delete (\(describe(fourth)))")
            } catch { check(false, "Two-way sync: \(error.localizedDescription)") }
            SyncBaseline.forget(left, right)

            try? fm.removeItem(at: work)
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
