import SwiftUI
import AppKit
import Darwin
import SwiftTerm

/// The shell running in the terminal drawer. It lives for the whole session, so hiding the drawer keeps its state.
@Observable @MainActor
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalSession()

    @ObservationIgnored let view: LocalProcessTerminalView
    /// The shell's working folder, refreshed while the drawer is open.
    private(set) var directory: URL?
    /// Something other than the shell (an editor, a long command) is in the foreground.
    private(set) var isBusy = false
    private(set) var exited = false
    private(set) var title = ""
    @ObservationIgnored private var started = false
    /// A folder to switch to as soon as the shell is idle again.
    @ObservationIgnored private var pending: URL?
    @ObservationIgnored private var busyPolls = 0

    override init() {
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        super.init()
        view.processDelegate = self
        view.optionAsMetaKey = true
        applyStyle()
    }

    var hasFocus: Bool {
        guard let r = view.window?.firstResponder as? NSView else { return false }
        return r === view || r.isDescendant(of: view)
    }

    /// Gives the terminal keyboard focus. Right after the drawer opens SwiftUI may not have put the view in a
    /// window yet, so this keeps trying for up to two seconds rather than silently doing nothing.
    func focus(attempts: Int = 40) {
        if let w = view.window, w.makeFirstResponder(view) { return }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.focus(attempts: attempts - 1) }
    }

    func applyStyle() {
        let size = CGFloat(UserDefaults.standard.double(forKey: Pref.terminalFontSize))
        view.font = NSFont.monospacedSystemFont(ofSize: size > 0 ? size : 12, weight: .regular)
        view.nativeForegroundColor = .textColor
        view.nativeBackgroundColor = .textBackgroundColor
        view.caretColor = .controlAccentColor
    }

    /// Starts the login shell once, in `folder`.
    func startIfNeeded(in folder: URL?) {
        guard !started else { return }
        started = true
        exited = false
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = folder ?? home
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        env.append("TERM_PROGRAM=Parallax")
        env.append("HOME=\(home.path)")
        if let p = ProcessInfo.processInfo.environment["PATH"] { env.append("PATH=\(p)") }
        view.startProcess(executable: shell, args: ["-l"], environment: env,
                          execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: dir.path)
        directory = dir
    }

    func restart(in folder: URL?) {
        if view.process.running { view.process.terminate() }
        started = false
        view.getTerminal().resetToInitialState()
        startIfNeeded(in: folder)
    }

    /// Whether a program other than the shell has the terminal right now.
    private var foregroundIsBusy: Bool { tcgetpgrp(view.process.childfd) != view.process.shellPid }

    /// Refreshes the working folder and busy state, and applies a folder change that was waiting.
    func poll() {
        guard view.process.running else { return }
        let busy = foregroundIsBusy
        // Prompts often run quick helpers after each command; only call it busy if it lasts.
        busyPolls = busy ? busyPolls + 1 : 0
        isBusy = busyPolls >= 2
        if let d = Self.workingDirectory(view.process.shellPid) { directory = d }
        if !busy, let p = pending { pending = nil; changeDirectory(p) }
    }

    /// Moves the shell to `folder` now, or as soon as the program running in it finishes.
    /// Returns whether it changed right away.
    @discardableResult
    func follow(_ folder: URL) -> Bool {
        guard started, view.process.running else { return false }
        if foregroundIsBusy { pending = folder; return false }
        pending = nil
        changeDirectory(folder)
        return true
    }

    private func changeDirectory(_ folder: URL) {
        if let d = Self.workingDirectory(view.process.shellPid), d.standardizedFileURL.path == folder.standardizedFileURL.path { return }
        // ^U clears anything half-typed; the leading space keeps the cd out of shell history.
        send("\u{15} cd -- \(Self.quote(folder.path))\r")
        directory = folder
    }

    func send(_ text: String) { view.process.send(data: ArraySlice(Array(text.utf8))) }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func workingDirectory(_ pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    // MARK: LocalProcessTerminalViewDelegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.title = title }
    }

    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let d = directory, let u = URL(string: d), u.isFileURL else { return }
        Task { @MainActor in self.directory = u }
    }

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.exited = true
            self.started = false
        }
    }
}

/// Hosts the session's terminal view.
private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession
    func makeNSView(context: Context) -> LocalProcessTerminalView { session.view }
    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}
}

/// The drawer under the panes: a shell that follows the active pane's folder.
struct TerminalDrawer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Pref.terminalFollow) private var follow = true
    @AppStorage(Pref.terminalHeight) private var height = 240.0
    @State private var session = TerminalSession.shared
    @State private var dragStart: Double?

    /// The local folder the active pane stands for (nil on servers).
    private var paneFolder: URL? { app.activeTab.url.localFolder }

    var body: some View {
        VStack(spacing: 0) {
            handle
            header
            Divider()
            TerminalHost(session: session)
                .padding(.leading, 8).padding(.top, 4)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(height: height)
        .onAppear {
            session.startIfNeeded(in: paneFolder)
            focusTerminal()
        }
        .onChange(of: app.activeTab.url) { _, _ in followPane() }
        .onChange(of: app.activeSide) { _, _ in followPane() }
        .onChange(of: scheme) { _, _ in session.applyStyle() }
        .task {
            while !Task.isCancelled {
                session.poll()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func followPane() {
        guard follow, let f = paneFolder else { return }
        session.follow(f)
    }

    private func focusTerminal() { session.focus() }

    /// Drag to resize.
    private var handle: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.001))
            .frame(height: 5)
            .overlay(alignment: .top) { Divider() }
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let start = dragStart ?? height
                    dragStart = start
                    height = min(max(start - g.translation.height, 120), 700)
                }
                .onEnded { _ in dragStart = nil })
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill").foregroundStyle(.tint)
            Text(session.directory.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Terminal")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1).truncationMode(.head)
            if session.exited {
                Text("Exited").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            } else if session.isBusy {
                Text(session.title.isEmpty ? "Running" : session.title).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                    .help("A program is running, so the terminal won’t change folders until it finishes.")
            } else if paneFolder == nil {
                Text("Stays here while the pane is on a server").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(isOn: $follow) { Label("Follow Pane", systemImage: "link") }
                .toggleStyle(.button)
                .help("Change folders with the active pane")
                .onChange(of: follow) { _, on in if on { followPane() } }
            Button { if let d = session.directory { app.activeTab.navigate(to: d) } } label: {
                Label("Show in Pane", systemImage: "arrow.up.doc")
            }
            .help("Open the terminal’s folder in the active pane")
            .disabled(session.directory == nil)
            if session.exited {
                Button { session.restart(in: paneFolder); focusTerminal() } label: { Label("Restart", systemImage: "arrow.clockwise") }
            }
            Button { withAnimation(.snappy(duration: 0.22)) { app.showTerminal = false } } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Hide Terminal (⌃`)")
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
    }
}
