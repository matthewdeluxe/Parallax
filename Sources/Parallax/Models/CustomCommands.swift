import Foundation
import SwiftUI

/// A shell command the user adds to the Commands menu, toolbar and context menu.
struct CustomCommand: Codable, Identifiable, Hashable, Sendable {
    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Runs quietly with progress in the operations HUD.
        case background
        /// Types the command into the terminal drawer.
        case terminal
        var id: String { rawValue }
        var title: String { self == .background ? "In the background" : "In the terminal drawer" }
    }

    var id = UUID()
    var name: String
    var symbol: String = "terminal"
    /// zsh script. Selected paths are $1, $2… ("$@"); see `CustomCommand.help` for the variables.
    var script: String
    var mode: Mode = .background
    /// Runs once per selected item instead of once with all of them.
    var eachFile = false
    /// Reload both panes when it finishes.
    var refresh = true
    /// Show what it printed when it finishes.
    var showOutput = false
    /// Hidden from menus but kept.
    var enabled = true

    static let help = """
    Runs with zsh in the active pane’s folder. Selected items are "$@" ($1, $2…), or the folder when nothing is selected.
    $PARALLAX_DIR is this pane’s folder, $PARALLAX_OTHER_DIR the other pane’s.
    """

    /// Ready-made commands offered in Settings.
    static let examples: [CustomCommand] = [
        .init(name: "Count Lines", symbol: "number", script: #"wc -l "$@" | sort -n"#, refresh: false, showOutput: true),
        .init(name: "Git Status", symbol: "arrow.triangle.branch", script: "git status", mode: .terminal, refresh: false),
        .init(name: "Make Executable", symbol: "gearshape.2", script: #"chmod +x "$@""#),
        .init(name: "Resize Images to 1600px", symbol: "photo", script: #"for f in "$@"; do sips -Z 1600 "$f" --out "${f%.*}-1600.${f##*.}" >/dev/null; done"#),
        .init(name: "Copy as Markdown Links", symbol: "link", script: #"for f in "$@"; do printf '[%s](%s)\n' "${f:t}" "$f"; done | pbcopy"#, refresh: false),
        .init(name: "Open in VS Code", symbol: "chevron.left.forwardslash.chevron.right", script: #"open -a "Visual Studio Code" "$@""#, refresh: false),
    ]
}

@Observable @MainActor
final class CommandStore {
    static let shared = CommandStore()
    nonisolated static let key = "customCommands"
    var all: [CustomCommand] = [] { didSet { persist() } }
    var enabled: [CustomCommand] { all.filter(\.enabled) }

    private init() { reload() }

    func reload() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        let loaded = data.flatMap { try? JSONDecoder().decode([CustomCommand].self, from: $0) } ?? []
        if loaded != all { all = loaded }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(all), d != UserDefaults.standard.data(forKey: Self.key) {
            UserDefaults.standard.set(d, forKey: Self.key)
        }
    }

    func upsert(_ c: CustomCommand) {
        if let i = all.firstIndex(where: { $0.id == c.id }) { all[i] = c } else { all.append(c) }
    }
}

/// What a background command printed, shown in a sheet.
struct CommandOutput: Identifiable {
    let id = UUID()
    let name: String
    let text: String
    let status: Int32
}

extension AppModel {
    /// Runs a custom command on the selection (or the folder) in the active pane.
    func run(_ command: CustomCommand) {
        let tab = activeTab
        guard let folder = tab.url.localFolder, folder.isFileURL, !tab.url.isInArchive else { notOnServers(command.name); return }
        let selected = tab.selectedURLs.filter(\.isFileURL)
        let args = (selected.isEmpty ? [folder] : selected).map(\.path)
        let other = isDual ? otherTab.url.localFolder?.path : nil
        let env = ["PARALLAX_DIR": folder.path, "PARALLAX_OTHER_DIR": other ?? ""]
        switch command.mode {
        case .terminal: runInTerminal(command, args: args, env: env, folder: folder)
        case .background: runInBackground(command, args: args, env: env, folder: folder)
        }
    }

    private func runInTerminal(_ c: CustomCommand, args: [String], env: [String: String], folder: URL) {
        if !showTerminal { toggleTerminal() }
        let term = TerminalSession.shared
        let fresh = !term.view.process.running
        term.startIfNeeded(in: folder)
        let q = TerminalSession.quote
        let vars = env.sorted { $0.key < $1.key }.map { "\($0.key)=\(q($0.value))" }.joined(separator: " ")
        let line: String
        if c.eachFile {
            line = "for __f in \(args.map(q).joined(separator: " ")); do \(vars) /bin/zsh -c \(q(c.script)) \(q(c.name)) \"$__f\"; done"
        } else {
            line = "\(vars) /bin/zsh -c \(q(c.script)) \(q(c.name)) \(args.map(q).joined(separator: " "))"
        }
        // Wait a moment for a fresh shell's prompt, and make sure it's in the pane's folder.
        DispatchQueue.main.asyncAfter(deadline: .now() + (fresh ? 0.8 : 0.05)) {
            if term.isBusy { self.showToast("The terminal is busy. Try again when the command finishes.", symbol: "terminal"); return }
            term.send("\u{15}cd -- \(q(folder.path)) && \(line)\r")
            term.focus()
        }
    }

    private func runInBackground(_ c: CustomCommand, args: [String], env: [String: String], folder: URL) {
        let op = FileOperation(title: c.name, symbol: c.symbol)
        op.detail = args.count == 1 ? (args[0] as NSString).lastPathComponent : "\(args.count) items"
        ops.append(op)
        let flag = op.cancelFlag
        let runs: [[String]] = c.eachFile ? args.map { [$0] } : [args]
        let work = op.work
        work.enter()
        Task.detached(priority: .userInitiated) { [weak self] in
            var output = Data()
            var status: Int32 = 0
            for (i, a) in runs.enumerated() {
                if flag.isCancelled { break }
                let r = CommandRunner.run(c.script, name: c.name, args: a, env: env, in: folder, cancel: flag)
                output.append(r.output)
                if r.status != 0 { status = r.status }
                let done = Double(i + 1) / Double(runs.count)
                await MainActor.run { op.progress = done }
            }
            let text = String(decoding: output.prefix(2_000_000), as: UTF8.self)
            let final = status
            work.leave()
            await MainActor.run {
                guard let self else { return }
                if op.state == .running {
                    if final == 0 { op.state = .finished; op.progress = 1 }
                    else {
                        let last = text.split(separator: "\n").last.map(String.init) ?? "Exit status \(final)"
                        op.state = .failed(last)
                    }
                }
                if c.refresh { self.refreshAll() }
                if c.showOutput || (final != 0 && !text.isEmpty && op.state != .cancelled) {
                    self.commandOutput = CommandOutput(name: c.name, text: text, status: final)
                } else if final == 0, op.state != .cancelled {
                    self.showToast("\(c.name) finished", symbol: c.symbol)
                }
                Task { try? await Task.sleep(for: .seconds(3)); self.ops.removeAll { $0 === op && $0.state != .running && !$0.isFailed } }
            }
        }
    }
}

/// Runs a zsh script and collects stdout and stderr together.
enum CommandRunner {
    static func run(_ script: String, name: String, args: [String], env: [String: String], in folder: URL,
                    cancel: CancelFlag? = nil) -> (status: Int32, output: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // -l picks up the user's PATH (Homebrew and so on).
        p.arguments = ["-l", "-c", script, name] + args
        p.currentDirectoryURL = folder
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let collected = LockedData()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { collected.append(d) }
        }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return (127, Data(error.localizedDescription.utf8))
        }
        while p.isRunning {
            if cancel?.isCancelled == true { p.terminate() }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = (try? pipe.fileHandleForReading.readToEnd()) ?? nil
        if let rest { collected.append(rest) }
        return (p.terminationStatus, collected.value)
    }

    final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ d: Data) { lock.withLock { if data.count < 4_000_000 { data.append(d) } } }
        var value: Data { lock.withLock { data } }
    }
}
