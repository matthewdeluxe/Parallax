import Foundation
import SwiftUI

/// A background file operation shown in the operations HUD.
@Observable @MainActor
final class FileOperation: Identifiable {
    enum State: Equatable { case running, finished, failed(String), cancelled }

    let id = UUID()
    let title: String
    let symbol: String
    var detail: String = ""
    var progress: Double = 0
    var state: State = .running
    @ObservationIgnored let cancelFlag = CancelFlag()

    init(title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    func cancel() {
        cancelFlag.cancel()
        state = .cancelled
    }
}

enum TransferKind { case copy, move }

enum ConflictPolicy { case replace, keepBoth, skip }

struct ConflictPrompt: Identifiable {
    let id = UUID()
    let names: [String]
    let destination: URL
    let resolve: (ConflictPolicy) -> Void

    var message: String {
        let list = names.prefix(4).joined(separator: ", ")
        let more = names.count > 4 ? " and \(names.count - 4) more" : ""
        return "\(list)\(more) already exist\(names.count == 1 ? "s" : "") in “\(destination.displayName)”."
    }
}

/// Reversible record of a completed operation (for ⌘Z).
enum UndoRecord {
    case moved([(from: URL, to: URL)])
    case created([URL])
    case trashed([(original: URL, trash: URL)])
    /// Several steps of one operation, in the order they happened (e.g. replaced items trashed, then the copy).
    indirect case batch([UndoRecord])

    var label: String {
        switch self {
        case .moved(let m): "Move of \(m.count) item\(m.count == 1 ? "" : "s")"
        case .created(let c): "Creation of \(c.count) item\(c.count == 1 ? "" : "s")"
        case .trashed(let t): "Trash of \(t.count) item\(t.count == 1 ? "" : "s")"
        case .batch(let b): b.last?.label ?? ""
        }
    }
}

enum FileWorker {
    /// Performs a copy or move on a background thread, reporting progress. With `.replace`, each item goes to a
    /// hidden name first and the existing one is trashed only once that worked; `replaced` lists what was trashed.
    static func transfer(
        _ sources: [URL], to dest: URL, kind: TransferKind, policy: ConflictPolicy,
        cancel: CancelFlag,
        progress: @escaping @Sendable (Double, String) -> Void
    ) -> (done: [(URL, URL)], replaced: [(original: URL, trash: URL)], error: String?) {
        let fm = FileManager.default
        let total = max(Double(FolderSizer.logicalSize(of: sources)), 1)
        var completed: Double = 0
        var done: [(URL, URL)] = []
        var replaced: [(original: URL, trash: URL)] = []
        for src in sources {
            if cancel.isCancelled { break }
            let itemSize = Double(FolderSizer.logicalSize(of: [src]))
            progress(completed / total, src.lastPathComponent)
            var target = dest.appendingPathComponent(src.lastPathComponent)
            var replacing = false
            let sameFolder = src.deletingLastPathComponent().standardizedFileURL == dest.standardizedFileURL
            if sameFolder {
                if kind == .move { continue }
                target = Naming.uniqueURL(for: target, copyStyle: true)
            } else if fm.fileExists(atPath: target.path) {
                switch policy {
                case .skip: completed += itemSize; continue
                case .keepBoth: target = Naming.uniqueURL(for: target)
                case .replace: replacing = true
                }
            }
            let staging = replacing ? dest.appendingPathComponent(".parallax-\(UUID().uuidString)") : target
            do {
                if kind == .copy {
                    try fm.copyItem(at: src, to: staging)
                } else {
                    try fm.moveItem(at: src, to: staging)
                }
            } catch {
                try? fm.removeItem(at: staging)
                return (done, replaced, error.localizedDescription)
            }
            if replacing {
                var res: NSURL?
                do {
                    try fm.trashItem(at: target, resultingItemURL: &res)
                } catch {
                    // Leave everything as it was.
                    if kind == .move { try? fm.moveItem(at: staging, to: src) } else { try? fm.removeItem(at: staging) }
                    return (done, replaced, "Couldn’t replace “\(target.lastPathComponent)”: \(error.localizedDescription)")
                }
                if let r = res as URL? { replaced.append((target, r)) }
                do { try fm.moveItem(at: staging, to: target) } catch {
                    return (done, replaced, "Couldn’t finish replacing “\(target.lastPathComponent)”: \(error.localizedDescription). The old one is in the Trash.")
                }
            }
            done.append((src, target))
            completed += itemSize
            progress(min(completed / total, 1), src.lastPathComponent)
        }
        return (done, replaced, nil)
    }

    /// Names for zip's command line, relative to the sources' folder and never parseable as options.
    static func zipArguments(for sources: [URL]) -> [String] { sources.map { "./" + $0.lastPathComponent } }

    static func compress(_ sources: [URL], in dir: URL) -> (URL?, String?) {
        let p = Process()
        let out: URL
        if sources.count == 1 {
            out = Naming.uniqueURL(for: dir.appendingPathComponent(sources[0].lastPathComponent + ".zip"))
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", sources[0].path, out.path]
        } else {
            out = Naming.uniqueURL(for: dir.appendingPathComponent("Archive.zip"))
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.currentDirectoryURL = dir
            // "./" keeps a name that starts with "-" from being read as an option (zip's -TT runs a command).
            // zip drops the "./" when it stores the name.
            p.arguments = ["-r", "-q", "-y", out.path] + zipArguments(for: sources)
        }
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? (out, nil) : (nil, "Compression failed (status \(p.terminationStatus))")
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}
