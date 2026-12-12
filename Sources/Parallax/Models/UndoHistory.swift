import SwiftUI
import AppKit

/// One file operation that can be undone (or, after undoing, redone).
struct UndoEntry: Identifiable {
    let id = UUID()
    /// What happened, in a form that can be reversed.
    var record: UndoRecord
    let title: String
    let symbol: String
    var date: Date

    init(_ record: UndoRecord, title: String? = nil, date: Date = Date()) {
        self.record = record
        self.title = title ?? UndoEntry.describe(record)
        self.symbol = UndoEntry.symbol(record, title: self.title)
        self.date = date
    }

    /// Files the operation touched, for the history list.
    var names: [String] {
        switch record {
        case .moved(let m): m.map(\.to.lastPathComponent)
        case .created(let c): c.map(\.lastPathComponent)
        case .trashed(let t): t.map(\.original.lastPathComponent)
        case .batch(let b): b.last.map { UndoEntry(record: $0).names } ?? []
        }
    }

    private init(record: UndoRecord) { self.init(record, title: "") }

    static func describe(_ r: UndoRecord) -> String {
        func n(_ c: Int) -> String { "\(c) item\(c == 1 ? "" : "s")" }
        switch r {
        case .moved(let m):
            let renames = m.allSatisfy { $0.from.deletingLastPathComponent().standardizedFileURL == $0.to.deletingLastPathComponent().standardizedFileURL }
            if renames {
                return m.count == 1 ? "Rename “\(m[0].from.lastPathComponent)” to “\(m[0].to.lastPathComponent)”" : "Rename \(n(m.count))"
            }
            let dest = m.first?.to.deletingLastPathComponent().lastPathComponent ?? ""
            return m.count == 1 ? "Move “\(m[0].from.lastPathComponent)” to “\(dest)”" : "Move \(n(m.count)) to “\(dest)”"
        case .created(let c):
            return c.count == 1 ? "Create “\(c[0].lastPathComponent)”" : "Create \(n(c.count))"
        case .trashed(let t):
            return t.count == 1 ? "Trash “\(t[0].original.lastPathComponent)”" : "Trash \(n(t.count))"
        case .batch(let b):
            return b.last.map(describe) ?? ""
        }
    }

    static func symbol(_ r: UndoRecord, title: String) -> String {
        if title.hasPrefix("Rename") { return "character.cursor.ibeam" }
        if title.hasPrefix("Copy") || title.hasPrefix("Duplicate") { return "doc.on.doc" }
        if title.hasPrefix("Compress") { return "doc.zipper" }
        if title.hasPrefix("New Folder") { return "folder.badge.plus" }
        switch r {
        case .moved: return "arrow.right.doc.on.clipboard"
        case .created: return "plus.square.on.square"
        case .trashed: return "trash"
        case .batch(let b): return b.last.map { symbol($0, title: title) } ?? "doc.on.doc"
        }
    }
}

extension AppModel {
    static let undoLimit = 100

    /// Adds a finished operation to the history. A new operation clears what could be redone.
    func recordUndo(_ rec: UndoRecord, title: String? = nil) {
        undoHistory.append(UndoEntry(rec, title: title))
        if undoHistory.count > Self.undoLimit { undoHistory.removeFirst(undoHistory.count - Self.undoLimit) }
        redoHistory.removeAll()
    }

    var canUndo: Bool { !undoHistory.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }
    var undoMenuTitle: String { undoHistory.last.map { "Undo \($0.title)" } ?? "Undo" }
    var redoMenuTitle: String { redoHistory.last.map { "Redo \($0.title)" } ?? "Redo" }

    func undo() {
        if let r = NSApp.keyWindow?.firstResponder, r is NSText {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        guard !undoHistory.isEmpty else { NSSound.beep(); return }
        step(undo: true)
    }

    func redo() {
        if let r = NSApp.keyWindow?.firstResponder, r is NSText {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            return
        }
        guard !redoHistory.isEmpty else { NSSound.beep(); return }
        step(undo: false)
    }

    /// Undoes every operation newer than `entry`, and `entry` itself.
    func undo(through entry: UndoEntry) {
        guard let i = undoHistory.firstIndex(where: { $0.id == entry.id }) else { return }
        let count = undoHistory.count - i
        var done = 0
        for _ in 0..<count where step(undo: true, quiet: true) { done += 1 }
        showToast(done == count ? "Undid \(count) operation\(count == 1 ? "" : "s")" : "Undid \(done) of \(count) operations",
                  symbol: "arrow.uturn.backward.circle.fill")
    }

    /// Redoes every undone operation up to and including `entry`.
    func redo(through entry: UndoEntry) {
        guard let i = redoHistory.firstIndex(where: { $0.id == entry.id }) else { return }
        let count = redoHistory.count - i
        var done = 0
        for _ in 0..<count where step(undo: false, quiet: true) { done += 1 }
        showToast("Redid \(done) operation\(done == 1 ? "" : "s")", symbol: "arrow.uturn.forward.circle.fill")
    }

    /// Reverses the newest entry on one stack and moves it to the other.
    @discardableResult
    private func step(undo: Bool, quiet: Bool = false) -> Bool {
        guard var entry = undo ? undoHistory.popLast() : redoHistory.popLast() else { return false }
        let (result, failed) = Self.reverse(entry.record)
        defer { refreshAll() }
        guard let result else {
            showToast("Couldn’t \(undo ? "undo" : "redo") \(entry.title.lowercasedFirst): \(failed.prefix(2).joined(separator: ", ")) \(failed.count == 1 ? "is" : "are") no longer there",
                      symbol: "exclamationmark.triangle.fill")
            return false
        }
        entry.record = result
        entry.date = Date()
        if undo { redoHistory.append(entry) } else { undoHistory.append(entry) }
        if !quiet {
            showToast("\(undo ? "Undid" : "Redid") \(entry.title.lowercasedFirst)\(failed.isEmpty ? "" : " (\(failed.count) skipped)")",
                      symbol: undo ? "arrow.uturn.backward.circle.fill" : "arrow.uturn.forward.circle.fill")
        }
        return true
    }

    /// Reverses an operation on disk and returns a record of what that did (so it can be reversed again),
    /// plus the names of items that couldn't be reversed. Nil when nothing could be.
    nonisolated static func reverse(_ rec: UndoRecord) -> (UndoRecord?, [String]) {
        let fm = FileManager.default
        var failed: [String] = []
        switch rec {
        case .moved(let moves):
            var done: [(from: URL, to: URL)] = []
            for m in moves.reversed() {
                if (try? fm.moveItem(at: m.to, to: m.from)) != nil { done.append((from: m.to, to: m.from)) } else { failed.append(m.to.lastPathComponent) }
            }
            return (done.isEmpty ? nil : .moved(done), failed)
        case .created(let urls):
            var done: [(original: URL, trash: URL)] = []
            for u in urls {
                var res: NSURL?
                if (try? fm.trashItem(at: u, resultingItemURL: &res)) != nil, let r = res as URL? { done.append((u, r)) } else { failed.append(u.lastPathComponent) }
            }
            return (done.isEmpty ? nil : .trashed(done), failed)
        case .trashed(let items):
            var done: [(from: URL, to: URL)] = []
            for i in items {
                if (try? fm.moveItem(at: i.trash, to: i.original)) != nil { done.append((from: i.trash, to: i.original)) } else { failed.append(i.original.lastPathComponent) }
            }
            return (done.isEmpty ? nil : .moved(done), failed)
        case .batch(let steps):
            // Newest step first; the result lists what was done in order, so reversing it again replays it backwards.
            var results: [UndoRecord] = []
            for step in steps.reversed() {
                let (r, f) = reverse(step)
                failed += f
                if let r { results.append(r) }
            }
            return (results.isEmpty ? nil : .batch(results), failed)
        }
    }
}

extension String {
    var lowercasedFirst: String { isEmpty ? self : prefix(1).lowercased() + dropFirst() }
}

/// Every file operation this session, newest first, with undo and redo to any point.
struct UndoHistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var hovered: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.headline)
                Spacer()
                Button { app.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(app.undoMenuTitle).disabled(!app.canUndo)
                Button { app.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help(app.redoMenuTitle).disabled(!app.canRedo)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if app.undoHistory.isEmpty && app.redoHistory.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text("No file operations yet").foregroundStyle(.secondary)
                    Text("Renames, moves, copies, new items and trashing show up here, and you can undo back to any of them.")
                        .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        // Undone operations sit above the current point, greyed, ready to redo.
                        ForEach(app.redoHistory) { e in
                            row(e, undone: true, newest: e.id == app.redoHistory.first?.id)
                        }
                        if !app.redoHistory.isEmpty && !app.undoHistory.isEmpty {
                            HStack(spacing: 6) {
                                Rectangle().fill(Color.accentColor).frame(height: 1.5)
                                Text("NOW").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                                Rectangle().fill(Color.accentColor).frame(height: 1.5)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 3)
                        }
                        ForEach(app.undoHistory.reversed()) { e in
                            row(e, undone: false, newest: e.id == app.undoHistory.last?.id)
                        }
                    }
                    .padding(6)
                }
                // Popovers don't size scroll views to their content.
                .frame(height: min(420, CGFloat(app.undoHistory.count + app.redoHistory.count) * 46 + (app.redoHistory.isEmpty ? 12 : 34)))
            }
        }
        .frame(width: 380)
    }

    private func row(_ e: UndoEntry, undone: Bool, newest: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.symbol)
                .font(.system(size: 13))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .foregroundStyle(undone ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).lineLimit(1).truncationMode(.middle)
                    .strikethrough(undone, color: .secondary)
                    .foregroundStyle(undone ? .secondary : .primary)
                Text(detail(e)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if hovered == e.id || newest {
                Button(undone ? (newest ? "Redo" : "Redo to Here") : (newest ? "Undo" : "Undo to Here")) {
                    if undone { app.redo(through: e) } else { app.undo(through: e) }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovered == e.id ? Color.primary.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? e.id : (hovered == e.id ? nil : hovered) }
    }

    private func detail(_ e: UndoEntry) -> String {
        let time = e.date.formatted(.relative(presentation: .named))
        let names = e.names
        guard names.count > 1 else { return time }
        return time + " · " + names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : "")
    }
}
