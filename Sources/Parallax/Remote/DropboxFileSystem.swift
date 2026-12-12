import Foundation

/// Dropbox through its HTTP API (v2). Paths are the same as in the Dropbox folder; the root is "".
final class DropboxFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let session: CloudSession
    private let endpoints: CloudEndpoints
    /// Files up to this size go up in one request; bigger ones use an upload session.
    /// `PARALLAX_CLOUD_SMALL_CHUNKS` shrinks both to 1 MB so the self-test exercises sessions with small files.
    static let smallChunks = ProcessInfo.processInfo.environment["PARALLAX_CLOUD_SMALL_CHUNKS"] != nil
    static let singleUploadLimit: Int64 = smallChunks ? 1024 * 1024 : 150 * 1024 * 1024
    static let chunkSize = smallChunks ? 1024 * 1024 : 8 * 1024 * 1024

    private init(session: CloudSession, endpoints: CloudEndpoints) {
        self.session = session
        self.endpoints = endpoints
    }

    static func connect(_ s: RemoteServer, refreshToken: String) async throws -> DropboxFileSystem {
        guard !refreshToken.isEmpty else { throw RemoteError.message("Sign in to Dropbox first. Edit “\(s.displayName)” and click Sign In.") }
        let fs = DropboxFileSystem(session: CloudSession(server: s, refreshToken: refreshToken), endpoints: CloudEndpoints(s))
        _ = try await fs.account()
        return fs
    }

    /// The email address for freshly issued tokens, shown in the connection editor.
    static func account(_ s: RemoteServer, tokens: CloudTokens) async throws -> String {
        let fs = DropboxFileSystem(session: CloudSession(server: s, tokens: tokens), endpoints: CloudEndpoints(s))
        defer { Task { await fs.close() } }
        return try await fs.account()
    }

    /// The signed-in account's email address.
    func account() async throws -> String {
        let json = try await rpc("users/get_current_account", nil)
        return json["email"] as? String ?? ""
    }

    // MARK: Requests

    static func apiPath(_ path: String) -> String {
        let p = RemoteURL.normalize(path)
        return p == "/" ? "" : p
    }

    /// Dropbox-API-Arg carries JSON in an HTTP header, so anything outside ASCII has to be escaped.
    static func headerJSON(_ obj: [String: Any]) -> String {
        let raw = String(decoding: CloudJSON.body(obj), as: UTF8.self)
        var out = ""
        for u in raw.utf16 {
            if u < 0x7F { out.unicodeScalars.append(Unicode.Scalar(u)!) } else { out += String(format: "\\u%04x", u) }
        }
        return out
    }

    @discardableResult
    private func rpc(_ endpoint: String, _ args: [String: Any]?) async throws -> [String: Any] {
        let url = endpoints.api.appendingPathComponent(endpoint)
        let body = args.map(CloudJSON.body)
        let (data, resp) = try await session.send { token in
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = body
            }
            return r
        }
        try check(resp, data, endpoint)
        return CloudJSON.object(data)
    }

    private func contentRequest(_ endpoint: String, args: [String: Any], token: String) -> URLRequest {
        var r = URLRequest(url: endpoints.content.appendingPathComponent(endpoint))
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue(Self.headerJSON(args), forHTTPHeaderField: "Dropbox-API-Arg")
        return r
    }

    private func check(_ resp: HTTPURLResponse, _ data: Data, _ what: String) throws {
        guard !(200..<300).contains(resp.statusCode) else { return }
        throw Self.error(resp.statusCode, data, what)
    }

    static func error(_ code: Int, _ data: Data, _ what: String) -> RemoteError {
        let summary = CloudJSON.object(data)["error_summary"] as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
        if code == 401 { return .message("Dropbox refused the sign-in. Edit the connection and sign in again.") }
        if summary.contains("not_found") { return .message("That item doesn’t exist on Dropbox any more.") }
        if summary.contains("conflict") { return .message("An item with that name already exists on Dropbox.") }
        if summary.contains("insufficient_space") { return .message("Your Dropbox is full.") }
        if summary.contains("disallowed_name") || summary.contains("malformed_path") { return .message("Dropbox doesn’t allow that name.") }
        if summary.contains("too_many_write_operations") { return .message("Dropbox is busy with other changes. Try again in a moment.") }
        return code == 409 ? .message("Dropbox: \(summary)") : .http(code, what)
    }

    // MARK: Listing

    func list(_ path: String) async throws -> [RemoteEntry] {
        var json = try await rpc("files/list_folder", ["path": Self.apiPath(path), "limit": 2000])
        var out: [RemoteEntry] = []
        while true {
            for e in json["entries"] as? [[String: Any]] ?? [] {
                guard let name = e["name"] as? String, let tag = e[".tag"] as? String, tag != "deleted" else { continue }
                let dir = tag == "folder"
                out.append(RemoteEntry(name: name, isDirectory: dir, size: (e["size"] as? NSNumber)?.int64Value ?? 0,
                                       modified: CloudJSON.date(e["client_modified"]) ?? CloudJSON.date(e["server_modified"])))
            }
            guard json["has_more"] as? Bool == true, let cursor = json["cursor"] as? String else { return out.safeNames }
            json = try await rpc("files/list_folder/continue", ["cursor": cursor])
        }
    }

    // MARK: Transfers

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let args: [String: Any] = ["path": Self.apiPath(path)]
        do {
            try await session.download({ self.contentRequest("files/download", args: args, token: $0) }, to: local, control: control, progress: progress)
        } catch RemoteError.http(let code, _) where code == 409 {
            throw RemoteError.message("That file doesn’t exist on Dropbox any more.")
        }
    }

    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let size = local.fileSize
        var commit: [String: Any] = ["path": Self.apiPath(path), "mode": "overwrite", "mute": true, "strict_conflict": false]
        if let m = local.fileModificationDate { commit["client_modified"] = CloudJSON.string(m) }

        if size <= Self.singleUploadLimit {
            let (data, resp) = try await session.send({ token in
                var r = self.contentRequest("files/upload", args: commit, token: token)
                r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                return r
            }, body: .file(local), control: control, progress: progress)
            try check(resp, data, path)
            return
        }

        // Upload session: start, append in chunks, then commit with the last one. (Only for files over
        // 150 MB, so the first chunk is never the last.)
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        var offset: Int64 = 0, attempts = 0
        var sessionID = ""
        while offset < size {
            try await control.checkpoint()
            try handle.seek(toOffset: UInt64(offset))
            let chunk = try handle.read(upToCount: Self.chunkSize) ?? Data()
            guard !chunk.isEmpty else { throw RemoteError.message("“\(local.lastPathComponent)” got shorter while it was uploading.") }
            let last = offset + Int64(chunk.count) >= size
            let endpoint: String, args: [String: Any]
            if sessionID.isEmpty {
                endpoint = "files/upload_session/start"; args = ["close": false]
            } else if last {
                endpoint = "files/upload_session/finish"
                args = ["cursor": ["session_id": sessionID, "offset": offset], "commit": commit]
            } else {
                endpoint = "files/upload_session/append_v2"
                args = ["cursor": ["session_id": sessionID, "offset": offset], "close": false]
            }
            let result: (Data, HTTPURLResponse)
            do {
                result = try await session.send({ token in
                    var r = self.contentRequest(endpoint, args: args, token: token)
                    r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                    return r
                }, body: .data(chunk), control: control)
            } catch let e where OneDriveFileSystem.isTransient(e) && attempts < 5 {
                attempts += 1
                try await Task.sleep(for: .seconds(CloudSession.retryDelay(nil, attempt: attempts)))
                continue
            }
            let (data, resp) = result
            if !(200..<300).contains(resp.statusCode) {
                // A chunk whose answer was lost may have arrived: Dropbox says where to carry on.
                if !sessionID.isEmpty, let correct = Self.correctOffset(data), attempts < 5 {
                    attempts += 1
                    if correct > offset { progress(correct - offset) }
                    offset = correct
                    continue
                }
                if resp.statusCode >= 500 && attempts < 5 {
                    attempts += 1
                    try await Task.sleep(for: .seconds(CloudSession.retryDelay(nil, attempt: attempts)))
                    continue
                }
                throw Self.error(resp.statusCode, data, path)
            }
            if sessionID.isEmpty {
                guard let id = CloudJSON.object(data)["session_id"] as? String else { throw RemoteError.message("Dropbox didn’t start the upload.") }
                sessionID = id
            }
            offset += Int64(chunk.count)
            progress(Int64(chunk.count))
            attempts = 0
        }
    }

    /// The `correct_offset` from an `incorrect_offset` error, wherever Dropbox nests it.
    static func correctOffset(_ data: Data) -> Int64? {
        func find(_ v: Any?) -> Int64? {
            guard let d = v as? [String: Any] else { return nil }
            if d[".tag"] as? String == "incorrect_offset", let n = d["correct_offset"] as? NSNumber { return n.int64Value }
            for value in d.values { if let n = find(value) { return n } }
            return nil
        }
        return find(CloudJSON.object(data)["error"])
    }

    // MARK: Management

    func makeDirectory(_ path: String) async throws {
        do {
            try await rpc("files/create_folder_v2", ["path": Self.apiPath(path), "autorename": false])
        } catch RemoteError.message(let m) where m.contains("already exists") {
            // Copying into a folder that's already there is fine.
        }
    }

    func removeFile(_ path: String) async throws { try await rpc("files/delete_v2", ["path": Self.apiPath(path)]) }
    func removeDirectory(_ path: String) async throws { try await removeFile(path) }

    /// Dropbox deletes whole folders in one call.
    func delete(_ path: String, isDirectory: Bool) async throws { try await removeFile(path) }

    func rename(_ from: String, to: String) async throws {
        try await rpc("files/move_v2", ["from_path": Self.apiPath(from), "to_path": Self.apiPath(to), "autorename": false])
    }

    func close() async { await session.close() }
}
