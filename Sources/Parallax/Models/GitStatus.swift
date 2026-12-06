import Foundation
import SwiftUI

/// How git sees one file or folder.
enum GitState: Int, Comparable, Sendable {
    // Higher wins when summarising a folder.
    case ignored = 0, untracked, renamed, deleted, added, modified, conflicted

    static func < (a: GitState, b: GitState) -> Bool { a.rawValue < b.rawValue }

    var letter: String {
        switch self {
        case .ignored: "!"
        case .untracked: "?"
        case .renamed: "R"
        case .deleted: "D"
        case .added: "A"
        case .modified: "M"
        case .conflicted: "U"
        }
    }

    var title: String {
        switch self {
        case .ignored: "Ignored"
        case .untracked: "Untracked"
        case .renamed: "Renamed"
        case .deleted: "Deleted"
        case .added: "Added"
        case .modified: "Modified"
        case .conflicted: "Conflict"
        }
    }

    var color: Color {
        switch self {
        case .ignored: .secondary
        case .untracked: .teal
        case .renamed: .purple
        case .deleted: .red
        case .added: .green
        case .modified: .orange
        case .conflicted: .pink
        }
    }
}

struct GitMark: Hashable, Sendable {
    let state: GitState
    /// All of the change is staged for the next commit.
    var staged = false
    /// A folder summarising changes inside it.
    var inside = false

    var help: String {
        if inside { return "Contains \(state.title.lowercased()) files" }
        return state.title + (staged ? " (staged)" : state == .modified || state == .added || state == .deleted || state == .renamed ? " (not staged)" : "")
    }
}

/// `git status` for the repository a folder is in.
struct GitSnapshot: Sendable, Equatable {
    /// The working tree, spelled the way the browsed folder was.
    let root: URL
    let branch: String
    let ahead: Int
    let behind: Int
    /// Repository-relative path → mark.
    let files: [String: GitMark]
    /// Folders with changes inside them.
    let folders: [String: GitState]
    /// Untracked or ignored folders (git reports the folder, not what's in it).
    let wholeFolders: [String: GitState]

    var changedCount: Int { files.values.filter { $0.state != .ignored }.count }

    /// The mark for an item at `rel` (relative to the repository root).
    func mark(_ rel: String, isDirectory: Bool) -> GitMark? {
        if let m = files[rel] { return m }
        if isDirectory, let s = folders[rel] { return GitMark(state: s, inside: true) }
        // Inside an untracked or ignored folder.
        var p = rel
        while let slash = p.lastIndex(of: "/") {
            p = String(p[..<slash])
            if let s = wholeFolders[p] { return GitMark(state: s) }
        }
        return nil
    }

    /// Path of `url` inside the repository, when `url` is spelled like `root` (as items listed from the browsed folder are).
    func relative(_ url: URL) -> String? {
        let r = root.path, p = url.path
        // Item URLs can carry /private where the tab's didn't.
        for (a, b) in [(r, p), ("/private" + r, p), (r, "/private" + p)] where b.hasPrefix(a + "/") {
            return String(b.dropFirst(a.count + 1))
        }
        return nil
    }
}

enum GitStatus {
    /// The git executable, without triggering the Command Line Tools installer when there is none.
    static let executable: String? = {
        let fm = FileManager.default
        for p in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: p) { return p }
        let dev = (try? String(contentsOfFile: "/var/db/xcode_select_link", encoding: .utf8)) ?? ""
        let candidates = [
            (try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")).map { $0 + "/usr/bin/git" },
            dev.isEmpty ? nil : dev + "/usr/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        ].compactMap { $0 }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }()

    /// The working tree containing `folder`, found by looking for `.git` in it and its parents.
    static func repositoryRoot(for folder: URL) -> URL? {
        guard folder.isFileURL else { return nil }
        var u = folder.standardizedFileURL
        let fm = FileManager.default
        while u.path != "/" {
            if fm.fileExists(atPath: u.appendingPathComponent(".git").path) { return u }
            u = u.deletingLastPathComponent()
        }
        return nil
    }

    /// Runs `git status` for the repository containing `folder`. Nil outside a repository.
    static func snapshot(for folder: URL) -> GitSnapshot? {
        guard let git = executable, let root = repositoryRoot(for: folder) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", root.path, "--no-optional-locks", "status", "--porcelain=v1", "-z", "-b", "--ignored", "--untracked-files=normal"]
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return parse(data, root: root)
    }

    static func parse(_ data: Data, root: URL) -> GitSnapshot {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var branch = "", ahead = 0, behind = 0
        var files: [String: GitMark] = [:]
        var whole: [String: GitState] = [:]
        var i = 0
        while i < fields.count {
            let f = fields[i]
            i += 1
            guard f.count >= 3 else { continue }
            if f.hasPrefix("## ") {
                (branch, ahead, behind) = parseBranch(String(f.dropFirst(3)))
                continue
            }
            let x = f[f.startIndex], y = f[f.index(after: f.startIndex)]
            var path = String(f.dropFirst(3))
            // Renames and copies are followed by the old path.
            if x == "R" || x == "C" { i += 1 }
            let state: GitState
            switch (x, y) {
            case ("?", "?"): state = .untracked
            case ("!", "!"): state = .ignored
            case ("U", _), (_, "U"), ("A", "A"), ("D", "D"): state = .conflicted
            default:
                if x == "R" || y == "R" { state = .renamed }
                else if x == "A" { state = y == "D" ? .deleted : .added }
                else if x == "D" || y == "D" { state = .deleted }
                else { state = .modified }
            }
            if path.hasSuffix("/") {
                path.removeLast()
                whole[path] = state
            }
            files[path] = GitMark(state: state, staged: y == " ")
        }
        // Summarise changes up through their folders. Ignored items don't make a folder look changed.
        var folders: [String: GitState] = [:]
        for (path, m) in files where m.state != .ignored {
            var p = path
            while let slash = p.lastIndex(of: "/") {
                p = String(p[..<slash])
                if let old = folders[p], old >= m.state { break }
                folders[p] = max(folders[p] ?? m.state, m.state)
            }
        }
        return GitSnapshot(root: root, branch: branch, ahead: ahead, behind: behind, files: files, folders: folders, wholeFolders: whole)
    }

    /// "main...origin/main [ahead 1, behind 2]" → ("main", 1, 2)
    static func parseBranch(_ s: String) -> (String, Int, Int) {
        var name = s
        var ahead = 0, behind = 0
        if let b = s.firstIndex(of: "[") {
            let info = s[s.index(after: b)...].dropLast()
            for part in info.split(separator: ",") {
                let t = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
                if t.count == 2, let n = Int(t[1]) { if t[0] == "ahead" { ahead = n } else if t[0] == "behind" { behind = n } }
            }
            name = String(s[..<b]).trimmingCharacters(in: .whitespaces)
        }
        if name.hasPrefix("No commits yet on ") { name = String(name.dropFirst("No commits yet on ".count)) }
        if let dots = name.range(of: "...") { name = String(name[..<dots.lowerBound]) }
        if name.hasPrefix("HEAD (no branch)") { name = "detached HEAD" }
        return (name, ahead, behind)
    }
}

/// The small coloured letter shown in the Git column.
struct GitBadge: View {
    let mark: GitMark

    var body: some View {
        Group {
            if mark.inside {
                Circle().fill(mark.state.color.opacity(0.85)).frame(width: 6, height: 6)
            } else {
                Text(mark.state.letter)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(mark.state == .ignored ? AnyShapeStyle(.tertiary) : AnyShapeStyle(mark.state.color))
                    .frame(width: 16, height: 15)
                    .background(RoundedRectangle(cornerRadius: 3.5).fill(mark.state.color.opacity(mark.staged ? 0.22 : 0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(mark.state.color.opacity(mark.staged ? 0.6 : 0), lineWidth: 1))
            }
        }
        .frame(maxWidth: .infinity)
        .help(mark.help)
    }
}
