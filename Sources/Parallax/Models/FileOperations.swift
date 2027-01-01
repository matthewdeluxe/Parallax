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
    /// Entered while background work is touching files, so quitting can wait for a cancelled one to clean up.
    @ObservationIgnored let work = DispatchGroup()

    var isFailed: Bool { if case .failed = state { true } else { false } }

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

/// State shared with copyfile's C progress callback.
private final class CopyProgress {
    let cancel: CancelFlag
    let report: (Int64) -> Void
    var finished: Int64 = 0
    var current: Int64 = 0
    var cancelled = false
    /// errno at the point copyfile reported an error; quitting the copy can overwrite it.
    var failure: Int32 = 0
    private var last = DispatchTime(uptimeNanoseconds: 0)

    init(cancel: CancelFlag, report: @escaping (Int64) -> Void) { self.cancel = cancel; self.report = report }

    /// At most every 50 ms.
    func send() {
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - last.uptimeNanoseconds > 50_000_000 else { return }
        last = now
        report(finished + current)
    }
}

enum FileWorker {
    struct TransferResult {
        /// Items copied or moved, as (source, destination).
        var done: [(URL, URL)] = []
        /// Destinations of a move whose original couldn't be removed, so they ended up as copies.
        var copied: [URL] = []
        var replaced: [(original: URL, trash: URL)] = []
        var error: String?
    }

    /// Performs a copy or move on a background thread, reporting progress. A move to another volume is a copy
    /// followed by removing the original, so it reports bytes and can be cancelled like a copy. With `.replace`,
    /// each item goes to a hidden name first and the existing one is trashed only once that worked. An item that
    /// fails doesn't stop the rest, unless the destination is full.
    static func transfer(
        _ sources: [URL], to dest: URL, kind: TransferKind, policy: ConflictPolicy,
        cancel: CancelFlag,
        progress: @escaping @Sendable (Double, String) -> Void
    ) -> TransferResult {
        let fm = FileManager.default
        let total = max(Double(FolderSizer.logicalSize(of: sources)), 1)
        var completed: Double = 0
        var result = TransferResult()
        var failures: [(name: String, message: String)] = []
        var stopped = false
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
            // Only a move within one volume is a rename; anything else copies and leaves the source alone.
            let renames = kind == .move && !isOnAnotherVolume(src, than: dest)
            do {
                if renames {
                    try fm.moveItem(at: src, to: staging)
                } else {
                    if kind == .move && isVolumeRoot(src) {
                        throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "A whole drive can’t be moved. Copy it instead."])
                    }
                    let base = completed
                    try copyItem(src, to: staging, cancel: cancel) { bytes in
                        progress(min((base + Double(bytes)) / total, 1), src.lastPathComponent)
                    }
                }
            } catch is CancellationError {
                break
            } catch {
                // copyItem and moveItem clean up after themselves; `staging` may be somebody else's file.
                failures.append((src.lastPathComponent, error.localizedDescription))
                completed += itemSize
                if isOutOfSpace(error) { stopped = true; break }
                continue
            }
            // Puts things back as they were before this item.
            func discardStaging() {
                if renames { try? fm.moveItem(at: staging, to: src) } else { try? fm.removeItem(at: staging) }
            }
            if replacing {
                var res: NSURL?
                do {
                    try fm.trashItem(at: target, resultingItemURL: &res)
                } catch {
                    discardStaging()
                    failures.append((src.lastPathComponent, "Couldn’t replace the existing item. \(error.localizedDescription)"))
                    completed += itemSize
                    continue
                }
                if let r = res as URL? { result.replaced.append((target, r)) }
                do { try fm.moveItem(at: staging, to: target) } catch {
                    discardStaging()
                    failures.append((src.lastPathComponent, "Couldn’t finish replacing it. \(error.localizedDescription) The old one is in the Trash."))
                    completed += itemSize
                    continue
                }
            }
            if kind == .move && !renames {
                do {
                    try fm.removeItem(at: src)
                    result.done.append((src, target))
                } catch {
                    result.copied.append(target)
                    failures.append((src.lastPathComponent, "Copied, but the original couldn’t be removed. \(error.localizedDescription)"))
                }
            } else {
                result.done.append((src, target))
            }
            completed += itemSize
            progress(min(completed / total, 1), src.lastPathComponent)
        }
        result.error = failureSummary(failures, kind: kind, stoppedForSpace: stopped)
        return result
    }

    /// The text for a failed operation's card: one line per item that failed.
    static func failureSummary(_ failures: [(name: String, message: String)], kind: TransferKind, stoppedForSpace: Bool) -> String? {
        guard !failures.isEmpty else { return nil }
        var lines = failures.prefix(20).map { "\($0.name): \($0.message)" }
        if failures.count > 20 { lines.append("…and \(failures.count - 20) more") }
        if failures.count > 1 { lines.insert("Couldn’t \(kind == .copy ? "copy" : "move") \(failures.count) items.", at: 0) }
        if stoppedForSpace { lines.insert("Stopped because the destination is full.", at: 0) }
        return lines.joined(separator: "\n")
    }

    static func isOutOfSpace(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain { return e.code == Int(ENOSPC) || e.code == Int(EDQUOT) }
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
    }

    /// Whether moving `src` into `folder` crosses volumes. A symbolic link counts where the link itself is.
    static func isOnAnotherVolume(_ src: URL, than folder: URL) -> Bool {
        var a = stat(), b = stat()
        guard lstat(src.path, &a) == 0, stat(folder.path, &b) == 0 else { return false }
        return a.st_dev != b.st_dev
    }

    /// Whether `url` is where a volume is mounted: "moving" one would empty the whole drive.
    static func isVolumeRoot(_ url: URL) -> Bool {
        var a = stat(), b = stat()
        guard lstat(url.path, &a) == 0, lstat(url.deletingLastPathComponent().path, &b) == 0 else { return false }
        return a.st_dev != b.st_dev
    }

    // MARK: Copying with progress

    /// Copies `src` to `dst` (which must not exist yet) the way FileManager.copyItem does: metadata, extended
    /// attributes and ACLs, clones on APFS, symbolic links as links. Unlike copyItem it reports bytes copied
    /// as it goes (throttled) and stops promptly when cancelled, throwing CancellationError. On any failure the
    /// partial copy is removed. `clone: false` forces a real copy (for tests).
    static func copyItem(_ src: URL, to dst: URL, clone: Bool = true, cancel: CancelFlag,
                         bytes: @escaping (Int64) -> Void) throws {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: dst.path)) == nil else {   // lstat: a dangling link counts too
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: dst.path])
        }
        guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
        defer { copyfile_state_free(state) }
        let ctx = Unmanaged.passRetained(CopyProgress(cancel: cancel, report: bytes))
        defer { ctx.release() }
        let callback: copyfile_callback_t = { what, stage, state, path, _, info in
            guard let info else { return COPYFILE_CONTINUE }
            let p = Unmanaged<CopyProgress>.fromOpaque(info).takeUnretainedValue()
            if p.cancel.isCancelled { p.cancelled = true; return COPYFILE_QUIT }
            if stage == COPYFILE_ERR { p.failure = errno; return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                p.current = Int64(copied)
                p.send()
            } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
                // Cloned files skip the data callbacks, so count each finished file by its size.
                var st = stat()
                if let path, lstat(path, &st) == 0 { p.finished += Int64(st.st_size) }
                p.current = 0
                p.send()
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ctx.toOpaque())
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW)
        if clone { flags |= copyfile_flags_t(COPYFILE_CLONE) }
        let rc = copyfile(src.path, dst.path, state, flags)
        let last = errno
        guard rc != 0 else { return }
        let failure = ctx.takeUnretainedValue().failure
        let code = failure != 0 ? failure : last
        try? fm.removeItem(at: dst)
        if ctx.takeUnretainedValue().cancelled || cancel.isCancelled { throw CancellationError() }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code == 0 ? EIO : code),
                      userInfo: [NSFilePathErrorKey: src.path, NSURLErrorKey: src])
    }

    /// Names for zip's command line, relative to the sources' folder and never parseable as options.
    static func zipArguments(for sources: [URL]) -> [String] { sources.map { "./" + $0.lastPathComponent } }

    static func compress(_ sources: [URL], in dir: URL, cancel: CancelFlag? = nil) -> (URL?, String?) {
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
            while p.isRunning {
                if cancel?.isCancelled == true { p.terminate(); break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            p.waitUntilExit()
            if cancel?.isCancelled == true {
                try? FileManager.default.removeItem(at: out)
                return (nil, nil)
            }
            return p.terminationStatus == 0 ? (out, nil) : (nil, "Compression failed (status \(p.terminationStatus))")
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}
