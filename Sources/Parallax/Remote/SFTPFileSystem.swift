import Foundation
import Citadel
import NIOCore
import NIOSSH
import Crypto

/// SFTP over SSH, using Citadel. One SSH connection carries one SFTP session; requests are multiplexed on it.
final class SFTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let ssh: SSHClient
    private let sftp: SFTPClient
    private static let chunk = 64 * 1024

    private init(ssh: SSHClient, sftp: SFTPClient) {
        self.ssh = ssh
        self.sftp = sftp
    }

    static func connect(_ server: RemoteServer, password: String) async throws -> SFTPFileSystem {
        let auth = try authentication(server, password: password)
        let validator = HostKeyValidator(host: server.host, port: server.port)
        let ssh: SSHClient
        do {
            ssh = try await SSHClient.connect(
                host: server.host, port: server.port,
                authenticationMethod: auth,
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                connectTimeout: .seconds(15))
        } catch let e as RemoteError {
            throw e
        } catch {
            if let refusal = validator.refusal { throw refusal }
            let text = String(describing: error).lowercased()
            if text.contains("auth") { throw RemoteError.authentication(server.host) }
            throw RemoteError.message("Couldn’t connect to \(server.host):\(server.port). \(error.localizedDescription)")
        }
        let sftp = try await ssh.openSFTP()
        return SFTPFileSystem(ssh: ssh, sftp: sftp)
    }

    private static func authentication(_ s: RemoteServer, password: String) throws -> SSHAuthenticationMethod {
        let keyPath = (s.keyPath as NSString).expandingTildeInPath
        guard !s.keyPath.isEmpty else { return .passwordBased(username: s.user, password: password) }
        guard let text = try? String(contentsOfFile: keyPath, encoding: .utf8) else {
            throw RemoteError.message("Couldn’t read the key file at \(s.keyPath).")
        }
        let passphrase = password.isEmpty ? nil : Data(password.utf8)
        if let k = try? Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: passphrase) {
            return .ed25519(username: s.user, privateKey: k)
        }
        if let k = try? Insecure.RSA.PrivateKey(sshRsa: text, decryptionKey: passphrase) {
            return .rsa(username: s.user, privateKey: k)
        }
        throw RemoteError.message("The key at \(s.keyPath) isn’t an OpenSSH Ed25519 or RSA private key, or its passphrase is wrong.")
    }

    // MARK: RemoteFileSystem

    /// Turns SFTP status codes into sentences that name the item.
    private func friendly<T>(_ path: String, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            let status: SFTPMessage.Status?
            if let s = error as? SFTPMessage.Status { status = s }
            else if case SFTPError.errorStatus(let s)? = error as? SFTPError { status = s }
            else { status = nil }
            guard let status else { throw error }
            let name = "“\((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)”"
            let detail = status.message.isEmpty ? "" : " (\(status.message))"
            switch status.errorCode {
            case .noSuchFile: throw RemoteError.message("\(name) doesn’t exist on the server, or its folder is missing.")
            case .permissionDenied: throw RemoteError.message("The server doesn’t allow access to \(name).")
            case .unsupportedOperation: throw RemoteError.unsupported("That operation")
            default: throw RemoteError.message("The server couldn’t complete the operation on \(name)\(detail).")
            }
        }
    }

    func list(_ path: String) async throws -> [RemoteEntry] {
        let names = try await friendly(path) { try await sftp.listDirectory(atPath: path) }
        var out: [RemoteEntry] = []
        for comp in names.flatMap(\.components) where RemoteEntry.isSafeName(comp.filename) {
            let a = comp.attributes
            let type = (a.permissions ?? 0) & 0o170000
            var isDir = type == 0o040000
            let isLink = type == 0o120000
            var size = Int64(a.size ?? 0)
            var modified = a.accessModificationTime?.modificationTime
            if isLink, let target = try? await sftp.getAttributes(at: path + "/" + comp.filename) {
                isDir = ((target.permissions ?? 0) & 0o170000) == 0o040000
                size = Int64(target.size ?? 0)
                modified = target.accessModificationTime?.modificationTime ?? modified
            }
            out.append(RemoteEntry(name: comp.filename, isDirectory: isDir, size: isDir ? 0 : size, modified: modified, isSymlink: isLink))
        }
        return out
    }

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let out = try FileHandle(forWritingTo: local)
        defer { try? out.close() }
        let file = try await friendly(path) { try await sftp.openFile(filePath: path, flags: .read) }
        do {
            var offset: UInt64 = 0
            while true {
                try await control.checkpoint()
                var buf = try await file.read(from: offset, length: UInt32(Self.chunk))
                let n = buf.readableBytes
                if n == 0 { break }
                if let bytes = buf.readBytes(length: n) { try out.write(contentsOf: bytes) }
                offset += UInt64(n)
                progress(Int64(n))
            }
            try await file.close()
        } catch {
            try? await file.close()
            throw error
        }
    }

    /// Writes to a hidden ".name.parallax-part" next to the target and moves it into place only when complete,
    /// so a failed or cancelled upload never leaves a damaged file where the old one was.
    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let part = Self.sibling(path, suffix: ".parallax-part")
        let input = try FileHandle(forReadingFrom: local)
        defer { try? input.close() }
        let file = try await friendly(path) { try await sftp.openFile(filePath: part, flags: [.write, .create, .truncate]) }
        do {
            var offset: UInt64 = 0
            while let data = try input.read(upToCount: Self.chunk), !data.isEmpty {
                try await control.checkpoint()
                try await file.write(ByteBuffer(bytes: data), at: offset)
                offset += UInt64(data.count)
                progress(Int64(data.count))
            }
            try await file.close()
        } catch {
            try? await file.close()
            try? await sftp.remove(at: part)
            throw error
        }
        try await moveIntoPlace(part, path)
    }

    /// ".name<suffix>" in the same folder as `path`.
    static func sibling(_ path: String, suffix: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        return ((dir.isEmpty ? "/" : dir) as NSString).appendingPathComponent("." + name + suffix)
    }

    /// Renames the finished upload over the target. SFTP v3 servers won't rename onto an existing file, so the old one
    /// is moved aside first and only removed once the new one is in place; if that fails it goes back.
    private func moveIntoPlace(_ part: String, _ path: String) async throws {
        if (try? await sftp.rename(at: part, to: path)) != nil { return }
        let old = Self.sibling(path, suffix: ".parallax-old")
        try? await sftp.remove(at: old)
        do {
            try await friendly(path) { try await sftp.rename(at: path, to: old) }
            try await friendly(path) { try await sftp.rename(at: part, to: path) }
        } catch {
            try? await sftp.rename(at: old, to: path)
            try? await sftp.remove(at: part)
            throw error
        }
        try? await sftp.remove(at: old)
    }

    func makeDirectory(_ path: String) async throws { try await friendly(path) { try await sftp.createDirectory(atPath: path) } }
    func removeFile(_ path: String) async throws { try await friendly(path) { try await sftp.remove(at: path) } }
    func removeDirectory(_ path: String) async throws { try await friendly(path) { try await sftp.rmdir(at: path) } }
    func rename(_ from: String, to: String) async throws { try await friendly(from) { try await sftp.rename(at: from, to: to) } }

    func close() async {
        try? await sftp.close()
        try? await ssh.close()
    }
}

/// Checks the server's host key: keys accepted before, then ~/.ssh/known_hosts, then the person.
/// A changed key is never accepted without asking.
final class HostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    /// Why the key was refused, for a clearer error than the transport's.
    private(set) var refusal: RemoteError?

    init(host: String, port: Int) { self.host = host; self.port = port }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = HostKeys.normalize(String(openSSHPublicKey: hostKey))
        let question: HostKeyPrompt.Question
        if let saved = HostKeys.saved(host, port) {
            if saved == presented { return validationCompletePromise.succeed(()) }
            question = .changed(old: saved)
        } else {
            switch HostKeys.systemVerdict(host: host, port: port, key: presented) {
            case .trusted:
                HostKeys.save(presented, host: host, port: port)
                return validationCompletePromise.succeed(())
            case .revoked:
                refusal = .hostKeyRevoked(host)
                return validationCompletePromise.fail(RemoteError.hostKeyRevoked(host))
            case .changed(let old): question = .changed(old: old)
            case .unknown: question = .new
            }
        }
        let (host, port) = (host, port)
        Task { @MainActor in
            if await HostKeyPrompt.ask(question, host: host, port: port, key: presented) {
                HostKeys.save(presented, host: host, port: port)
                validationCompletePromise.succeed(())
            } else {
                let e: RemoteError
                switch question {
                case .changed: e = .hostKeyChanged(host)
                case .new: e = .hostKeyNotTrusted(host)
                }
                self.refusal = e
                validationCompletePromise.fail(e)
            }
        }
    }

    /// Forgets a server's key (used when a server is removed).
    static func forget(host: String, port: Int) { HostKeys.save(nil, host: host, port: port) }
}
