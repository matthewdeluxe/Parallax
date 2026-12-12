import Foundation
import Security
import SwiftUI

/// The protocols Parallax can browse.
enum RemoteKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case sftp, webdav, s3
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sftp: "SFTP"
        case .webdav: "WebDAV"
        case .s3: "Amazon S3"
        }
    }
    var symbol: String {
        switch self {
        case .sftp: "terminal"
        case .webdav: "globe"
        case .s3: "shippingbox"
        }
    }
    var defaultPort: Int {
        switch self {
        case .sftp: 22
        case .webdav: 443
        case .s3: 443
        }
    }
    var userLabel: String { self == .s3 ? "Access Key ID" : "User" }
    var passwordLabel: String { self == .s3 ? "Secret Key" : "Password" }
}

/// A saved connection. Passwords and secret keys live in the Keychain, never in this record.
struct RemoteServer: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String = ""
    var kind: RemoteKind = .sftp
    var host: String = ""
    var port: Int = 22
    var user: String = ""
    /// Folder to open on connect ("/" for the root). For S3 the first component is the bucket.
    var initialPath: String = "/"
    /// WebDAV and S3: use HTTPS.
    var useTLS = true
    /// S3 region, e.g. us-east-1.
    var region: String = "us-east-1"
    /// SFTP: optional private key file used instead of a password.
    var keyPath: String = ""

    var displayName: String { name.isEmpty ? (host.isEmpty ? "Untitled Server" : host) : name }

    /// The URL of a folder or file on this server.
    func url(_ path: String) -> URL { RemoteURL.make(id, path) }
    var rootURL: URL { url("/") }
    var startURL: URL { url(initialPath.isEmpty ? "/" : initialPath) }

    /// Human-facing address for "Copy Path", e.g. sftp://me@host/var/www.
    func publicAddress(_ path: String) -> String {
        let scheme: String
        switch kind {
        case .sftp: scheme = "sftp"
        case .webdav: scheme = useTLS ? "https" : "http"
        case .s3:
            // Bucket paths read like s3://bucket/key; the bucket list names the endpoint.
            if path != "/" { return "s3:/" + path }
            return host.isEmpty ? "s3:// (Amazon S3, \(region))" : "s3:// (\(host)\(port == (useTLS ? 443 : 80) ? "" : ":\(port)"))"
        }
        let userPart = user.isEmpty || kind == .webdav ? "" : user + "@"
        let portPart = port == kind.defaultPort || (kind == .webdav && !useTLS && port == 80) ? "" : ":\(port)"
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return "\(scheme)://\(userPart)\(host)\(portPart)\(encoded)"
    }
}

/// Remote locations are addressed as `remote://<server-id>/path`, so the rest of the app can keep using URLs.
enum RemoteURL {
    static let scheme = "remote"

    static func make(_ server: UUID, _ path: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = server.uuidString.lowercased()
        c.path = normalize(path)
        return c.url!
    }

    /// Collapses "//", "." and "..", and removes any trailing slash (except for the root).
    static func normalize(_ path: String) -> String {
        var out: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { _ = out.popLast(); continue }
            out.append(part)
        }
        return "/" + out.joined(separator: "/")
    }
}

extension URL {
    var isRemote: Bool { scheme == RemoteURL.scheme }
    var remoteServerID: UUID? { isRemote ? host.flatMap { UUID(uuidString: $0) } : nil }
    /// The path on the server (always starts with "/", no trailing slash).
    var remotePath: String { RemoteURL.normalize(path) }

    /// One canonical form per location: standardized for local files, normalized for remote ones.
    var canonical: URL {
        if let id = remoteServerID { return RemoteURL.make(id, remotePath) }
        if isSearch { return self }
        return standardizedFileURL
    }

    /// Parent folder that also works for remote URLs.
    var parentURL: URL {
        if let id = remoteServerID {
            // An archive's top level sits in the folder that holds the archive.
            if remotePath == "/", let archive = ArchiveRegistry.archive(id) { return archive.deletingLastPathComponent().standardizedFileURL }

            let p = (remotePath as NSString).deletingLastPathComponent
            return RemoteURL.make(id, p.isEmpty ? "/" : p)
        }
        // Up from search results goes to the folder that was searched.
        if let spec = searchSpec { return spec.scope ?? FileManager.default.homeDirectoryForCurrentUser }
        return deletingLastPathComponent().standardizedFileURL
    }

    func child(_ name: String) -> URL {
        if let id = remoteServerID { return RemoteURL.make(id, remotePath + "/" + name) }
        return appendingPathComponent(name)
    }
}

// MARK: - Store

/// Saved servers (UserDefaults, as JSON) with passwords in the Keychain.
@Observable @MainActor
final class ServerStore {
    static let shared = ServerStore()
    private static let key = "remoteServers"

    private(set) var servers: [RemoteServer] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([RemoteServer].self, from: data) {
            servers = list
        }
        ServerDirectory.update(servers)
    }

    func server(_ id: UUID?) -> RemoteServer? { id.flatMap { id in servers.first { $0.id == id } } }

    /// Saves the server, and its secret when one is given. Returns false if the Keychain wouldn't store the secret.
    @discardableResult
    func save(_ s: RemoteServer, password: String?) -> Bool {
        if let i = servers.firstIndex(where: { $0.id == s.id }) { servers[i] = s } else { servers.append(s) }
        persist()
        if let password { return Keychain.set(password, for: s.id) }
        return true
    }

    func remove(_ id: UUID) {
        servers.removeAll { $0.id == id }
        Keychain.delete(id)
        persist()
    }

    func move(from: IndexSet, to: Int) {
        servers.move(fromOffsets: from, toOffset: to)
        persist()
    }

    /// Re-reads after Settings import or reset.
    func reload() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        servers = data.flatMap { try? JSONDecoder().decode([RemoteServer].self, from: $0) } ?? []
        ServerDirectory.update(servers)
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key)
        ServerDirectory.update(servers)
    }
}

/// Thread-safe snapshot of the saved servers, for code that isn't on the main actor (display names, workers).
enum ServerDirectory {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var byID: [UUID: RemoteServer] = [:]

    static func update(_ list: [RemoteServer]) {
        lock.lock(); defer { lock.unlock() }
        byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static func server(_ id: UUID?) -> RemoteServer? {
        guard let id else { return nil }
        lock.lock(); defer { lock.unlock() }
        return byID[id]
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "Parallax Remote Server"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    /// Saves (or, for an empty secret, removes) a server's secret. Updates in place, so a failed write never leaves
    /// the old secret deleted. Returns false, with the reason logged, if the Keychain refused.
    @discardableResult
    static func set(_ secret: String, for id: UUID) -> Bool {
        let q = query(id)
        guard !secret.isEmpty else {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let fields: [String: Any] = [kSecValueData as String: Data(secret.utf8),
                                     kSecAttrLabel as String: "Parallax: \(ServerDirectory.server(id)?.displayName ?? "server")"]
        var status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(fields) { $1 } as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("Parallax: Keychain refused to save the secret for %@ (%d: %@)", id.uuidString, status,
                  (SecCopyErrorMessageString(status, nil) as String?) ?? "unknown")
        }
        return status == errSecSuccess
    }

    static func get(_ id: UUID) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}
