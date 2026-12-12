import Foundation
import SwiftUI

/// One entry in a remote folder listing.
struct RemoteEntry: Sendable, Hashable {
    var name: String
    var isDirectory: Bool
    var size: Int64
    var modified: Date?
    var isSymlink = false

    /// Whether a name from a server can be used as one path component. Servers are untrusted: a name that is empty,
    /// "." or "..", or that holds "/" or NUL, could point a download outside the folder it was meant for.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

extension Array where Element == RemoteEntry {
    /// Drops entries whose names can't be used safely as a path component.
    var safeNames: [RemoteEntry] { filter { RemoteEntry.isSafeName($0.name) } }
}

enum RemoteError: LocalizedError {
    case unknownServer
    case authentication(String)
    case hostKeyChanged(String)
    case hostKeyNotTrusted(String)
    case hostKeyRevoked(String)
    case http(Int, String)
    case unsupported(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .unknownServer: "This server is no longer saved."
        case .authentication(let s): "Couldn’t sign in to \(s). Check the user name and password."
        case .hostKeyChanged(let host):
            "The identity of \(host) has changed since you last connected, so Parallax didn’t connect. This can mean someone is intercepting the connection."
        case .hostKeyNotTrusted(let host): "Didn’t connect to \(host) because its host key wasn’t trusted."
        case .hostKeyRevoked(let host): "The host key of \(host) is marked as revoked in known_hosts, so Parallax didn’t connect."
        case .http(let code, let path): "The server answered \(code) (\(HTTPURLResponse.localizedString(forStatusCode: code))) for \(path)."
        case .unsupported(let what): "\(what) isn’t supported on this server."
        case .message(let m): m
        }
    }
}

/// Pause / cancel switch shared between the transfer queue and a running transfer.
final class TransferControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _paused = false
    private var _cancelled = false

    var isPaused: Bool { lock.withLock { _paused } }
    var isCancelled: Bool { lock.withLock { _cancelled } }
    func pause() { lock.withLock { _paused = true } }
    func resume() { lock.withLock { _paused = false } }
    func cancel() { lock.withLock { _cancelled = true; _paused = false } }

    /// Call between chunks: waits while paused, throws once cancelled.
    func checkpoint() async throws {
        while isPaused && !isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
        if isCancelled || Task.isCancelled { throw CancellationError() }
    }
}

/// Byte-count callback; called with the number of new bytes moved since the last call.
typealias ByteProgress = @Sendable (Int64) -> Void

/// What every remote protocol provides. Paths are absolute ("/a/b"), without a trailing slash.
protocol RemoteFileSystem: AnyObject, Sendable {
    func list(_ path: String) async throws -> [RemoteEntry]
    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws
    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws
    func makeDirectory(_ path: String) async throws
    func removeFile(_ path: String) async throws
    /// Removes an empty folder.
    func removeDirectory(_ path: String) async throws
    func rename(_ from: String, to: String) async throws
    /// Deletes a file or a whole folder tree. Protocols that delete trees natively override this.
    func delete(_ path: String, isDirectory: Bool) async throws
    func close() async
}

extension RemoteFileSystem {
    func delete(_ path: String, isDirectory: Bool) async throws {
        guard isDirectory else { try await removeFile(path); return }
        for e in try await list(path).safeNames {
            try await delete(path + "/" + e.name, isDirectory: e.isDirectory && !e.isSymlink)
        }
        try await removeDirectory(path)
    }

    /// Every file under a folder, with paths relative to it (folders listed before their contents).
    func walk(_ path: String) async throws -> [(relative: String, entry: RemoteEntry)] {
        var out: [(String, RemoteEntry)] = []
        var queue: [String] = [""]
        while let rel = queue.first {
            queue.removeFirst()
            for e in try await list(rel.isEmpty ? path : path + "/" + rel).safeNames {
                let r = rel.isEmpty ? e.name : rel + "/" + e.name
                out.append((r, e))
                if e.isDirectory && !e.isSymlink { queue.append(r) }
            }
        }
        return out
    }
}

// MARK: - Connections

/// Opens and caches one connection per saved server.
@Observable @MainActor
final class RemoteManager {
    static let shared = RemoteManager()

    enum Status: Equatable { case connecting, connected, failed(String) }

    private(set) var status: [UUID: Status] = [:]
    @ObservationIgnored private var live: [UUID: any RemoteFileSystem] = [:]
    @ObservationIgnored private var pending: [UUID: Task<any RemoteFileSystem, Error>] = [:]

    func isConnected(_ id: UUID) -> Bool { status[id] == .connected }

    /// The connection for a server, connecting first if needed.
    func fileSystem(_ id: UUID) async throws -> any RemoteFileSystem {
        if let fs = live[id] { return fs }
        if let t = pending[id] { return try await t.value }
        if let archive = ArchiveRegistry.archive(id) {
            let fs = try await Task.detached(priority: .userInitiated) { try ZipFileSystem(archive) }.value
            live[id] = fs
            return fs
        }
        guard let server = ServerStore.shared.server(id) else { throw RemoteError.unknownServer }
        let secret = Keychain.get(id) ?? ""
        status[id] = .connecting
        let task = Task.detached(priority: .userInitiated) { () async throws -> any RemoteFileSystem in
            // Overall limit: a server that accepts the socket but stalls the handshake shouldn't spin forever.
            try await withThrowingTaskGroup(of: (any RemoteFileSystem)?.self) { group in
                group.addTask {
                    switch server.kind {
                    case .sftp: return try await SFTPFileSystem.connect(server, password: secret)
                    case .webdav: return try await WebDAVFileSystem.connect(server, password: secret)
                    case .s3: return try await S3FileSystem.connect(server, secret: secret)
                    }
                }
                group.addTask {
                    // A host-key question pauses the clock: the limit counts from when it's answered.
                    try await Task.sleep(for: .seconds(25))
                    while await HostKeyPrompt.holdsTimeout(grace: .seconds(25)) { try await Task.sleep(for: .seconds(1)) }
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                guard let fs = first else {
                    throw RemoteError.message("\(server.displayName) didn’t respond within 25 seconds.")
                }
                return fs
            }
        }
        pending[id] = task
        defer { pending[id] = nil }
        do {
            let fs = try await task.value
            live[id] = fs
            status[id] = .connected
            return fs
        } catch {
            status[id] = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Runs `body` with the server's connection, reconnecting once if the old connection dropped.
    func run<T: Sendable>(_ id: UUID, _ body: @Sendable (any RemoteFileSystem) async throws -> T) async throws -> T {
        let fs = try await fileSystem(id)
        do {
            return try await body(fs)
        } catch where Self.isConnectionLoss(error) {
            await disconnect(id)
            return try await body(try await fileSystem(id))
        }
    }

    func disconnect(_ id: UUID) async {
        let fs = live.removeValue(forKey: id)
        status[id] = nil
        await fs?.close()
    }

    func disconnectAll() async {
        for id in Array(live.keys) { await disconnect(id) }
    }

    nonisolated static func isConnectionLoss(_ error: Error) -> Bool {
        let text = String(describing: error).lowercased()
        return text.contains("ioOnClosedChannel".lowercased()) || text.contains("alreadyclosed") || text.contains("channel closed")
            || text.contains("connectionreset") || text.contains("connection reset")
    }
}
