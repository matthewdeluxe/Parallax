import Foundation

/// OneDrive (personal, work or school) through Microsoft Graph, addressing items by path under the drive root.
final class OneDriveFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let session: CloudSession
    private let graph: URL
    /// Upload session chunks must be a multiple of 320 KiB.
    static let chunkSize = (ProcessInfo.processInfo.environment["PARALLAX_CLOUD_SMALL_CHUNKS"] != nil ? 4 : 32) * 320 * 1024

    private init(session: CloudSession, graph: URL) {
        self.session = session
        self.graph = graph
    }

    static func connect(_ s: RemoteServer, refreshToken: String) async throws -> OneDriveFileSystem {
        guard !refreshToken.isEmpty else { throw RemoteError.message("Sign in to OneDrive first. Edit “\(s.displayName)” and click Sign In.") }
        let fs = OneDriveFileSystem(session: CloudSession(server: s, refreshToken: refreshToken), graph: CloudEndpoints(s).api)
        _ = try await fs.account()
        return fs
    }

    static func account(_ s: RemoteServer, tokens: CloudTokens) async throws -> String {
        let fs = OneDriveFileSystem(session: CloudSession(server: s, tokens: tokens), graph: CloudEndpoints(s).api)
        defer { Task { await fs.close() } }
        return try await fs.account()
    }

    func account() async throws -> String {
        let json = try await call("GET", "/me?$select=mail,userPrincipalName,displayName")
        return json["mail"] as? String ?? json["userPrincipalName"] as? String ?? json["displayName"] as? String ?? ""
    }

    // MARK: Addressing

    /// Each path segment percent-encoded for Graph's `root:/path:` syntax.
    static func encode(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#[]@!$&'()*+,=:%")
        return RemoteURL.normalize(path).split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
    }

    /// "/me/drive/root" or "/me/drive/root:/a/b:" followed by `suffix` (e.g. "/children").
    static func item(_ path: String, _ suffix: String = "") -> String {
        let p = RemoteURL.normalize(path)
        if p == "/" { return "/me/drive/root" + suffix }
        return "/me/drive/root:/" + encode(p) + (suffix.isEmpty ? "" : ":" + suffix)
    }

    private func url(_ relative: String) -> URL {
        relative.hasPrefix("http") ? URL(string: relative)! : URL(string: graph.absoluteString + relative)!
    }

    @discardableResult
    private func call(_ method: String, _ relative: String, json: [String: Any]? = nil, accept404: Bool = false) async throws -> [String: Any] {
        let u = url(relative)
        let body = json.map(CloudJSON.body)
        let (data, resp) = try await session.send { token in
            var r = URLRequest(url: u)
            r.httpMethod = method
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = body
            }
            return r
        }
        if accept404 && resp.statusCode == 404 { return [:] }
        guard (200..<300).contains(resp.statusCode) else { throw Self.error(resp.statusCode, data, relative) }
        return CloudJSON.object(data)
    }

    static func error(_ code: Int, _ data: Data, _ what: String) -> RemoteError {
        let err = CloudJSON.object(data)["error"] as? [String: Any] ?? [:]
        let c = err["code"] as? String ?? "", m = err["message"] as? String ?? ""
        switch (code, c) {
        case (401, _): return .message("OneDrive refused the sign-in. Edit the connection and sign in again.")
        case (404, _), (_, "itemNotFound"): return .message("That item doesn’t exist on OneDrive any more.")
        case (409, _), (_, "nameAlreadyExists"): return .message("An item with that name already exists on OneDrive.")
        case (507, _), (_, "quotaLimitReached"): return .message("Your OneDrive is full.")
        case (_, "invalidRequest") where m.lowercased().contains("name"): return .message("OneDrive doesn’t allow that name.")
        default: return m.isEmpty ? .http(code, what) : .message("OneDrive: \(m)")
        }
    }

    // MARK: Listing

    func list(_ path: String) async throws -> [RemoteEntry] {
        var next: String? = Self.item(path, "/children") + "?$top=1000&$select=name,size,folder,file,fileSystemInfo,lastModifiedDateTime"
        var out: [RemoteEntry] = []
        while let page = next {
            let json = try await call("GET", page)
            for e in json["value"] as? [[String: Any]] ?? [] {
                guard let name = e["name"] as? String else { continue }
                let info = e["fileSystemInfo"] as? [String: Any]
                out.append(RemoteEntry(name: name, isDirectory: e["folder"] != nil, size: (e["size"] as? NSNumber)?.int64Value ?? 0,
                                       modified: CloudJSON.date(info?["lastModifiedDateTime"]) ?? CloudJSON.date(e["lastModifiedDateTime"])))
            }
            next = json["@odata.nextLink"] as? String
        }
        return out.safeNames
    }

    // MARK: Transfers

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        // Graph hands out a short-lived, pre-authorised address for the content; fetch that without our token.
        let meta = try await call("GET", Self.item(path))
        guard let link = (meta["@microsoft.graph.downloadUrl"] as? String).flatMap(URL.init(string:)) else {
            throw RemoteError.message(meta["folder"] != nil ? "That’s a folder." : "OneDrive didn’t offer a download for this file.")
        }
        try await session.http.download(URLRequest(url: link), to: local, control: control, progress: progress)
    }

    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let size = local.fileSize
        if size == 0 {
            let u = url(Self.item(path, "/content"))
            let (data, resp) = try await session.send({ token in
                var r = URLRequest(url: u)
                r.httpMethod = "PUT"
                r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                return r
            }, body: .data(Data()), control: control)
            guard (200..<300).contains(resp.statusCode) else { throw Self.error(resp.statusCode, data, path) }
            return
        }
        // An upload session also sets the file's modification date, which keeps sync comparisons honest.
        var item: [String: Any] = ["@microsoft.graph.conflictBehavior": "replace"]
        if let m = local.fileModificationDate { item["fileSystemInfo"] = ["lastModifiedDateTime": CloudJSON.string(m)] }
        let created = try await call("POST", Self.item(path, "/createUploadSession"), json: ["item": item])
        guard let target = (created["uploadUrl"] as? String).flatMap(URL.init(string:)) else {
            throw RemoteError.message("OneDrive didn’t start the upload.")
        }
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        var offset: Int64 = 0, attempts = 0
        do {
            while offset < size {
                try await control.checkpoint()
                try handle.seek(toOffset: UInt64(offset))
                let chunk = try handle.read(upToCount: Self.chunkSize) ?? Data()
                guard !chunk.isEmpty else { throw RemoteError.message("“\(local.lastPathComponent)” got shorter while it was uploading.") }
                var r = URLRequest(url: target)
                r.httpMethod = "PUT"
                r.setValue("bytes \(offset)-\(offset + Int64(chunk.count) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
                var wait: Double
                do {
                    let (data, resp) = try await session.http.perform(r, body: .data(chunk), control: control)
                    if (200..<300).contains(resp.statusCode) {
                        offset += Int64(chunk.count)
                        progress(Int64(chunk.count))
                        attempts = 0
                        continue
                    }
                    // 416: OneDrive has a different idea of how much arrived; ask it below.
                    guard Self.isRetryable(resp.statusCode), attempts < 5 else { throw Self.error(resp.statusCode, data, path) }
                    wait = CloudSession.retryDelay(resp.value(forHTTPHeaderField: "Retry-After"), attempt: attempts + 1)
                } catch let e where Self.isTransient(e) && attempts < 5 {
                    wait = CloudSession.retryDelay(nil, attempt: attempts + 1)
                }
                attempts += 1
                try await Task.sleep(for: .seconds(wait))
                // Resume where OneDrive says it is: a chunk whose answer was lost may still have arrived.
                if let next = try? await nextExpected(target) {
                    if next > offset { progress(next - offset) }
                    offset = next
                }
            }
        } catch {
            // Let OneDrive discard the half-finished upload.
            var r = URLRequest(url: target)
            r.httpMethod = "DELETE"
            _ = try? await session.http.perform(r)
            throw error
        }
    }

    static func isRetryable(_ code: Int) -> Bool { code == 416 || code == 429 || code >= 500 }

    /// Network failures worth retrying (not cancellation, not bad input).
    static func isTransient(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet,
                .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed].contains(e.code)
    }

    /// The first byte the upload session still needs, from its `nextExpectedRanges` (e.g. "26214400-").
    private func nextExpected(_ target: URL) async throws -> Int64? {
        let (data, resp) = try await session.http.perform(URLRequest(url: target))
        guard (200..<300).contains(resp.statusCode) else { return nil }
        return Self.firstExpected(CloudJSON.object(data)["nextExpectedRanges"] as? [String] ?? [])
    }

    static func firstExpected(_ ranges: [String]) -> Int64? {
        ranges.first.flatMap { $0.split(separator: "-", omittingEmptySubsequences: false).first }.flatMap { Int64($0) }
    }

    // MARK: Management

    func makeDirectory(_ path: String) async throws {
        let p = RemoteURL.normalize(path)
        let parent = (p as NSString).deletingLastPathComponent, name = (p as NSString).lastPathComponent
        do {
            try await call("POST", Self.item(parent.isEmpty ? "/" : parent, "/children"),
                           json: ["name": name, "folder": [String: Any](), "@microsoft.graph.conflictBehavior": "fail"])
        } catch RemoteError.message(let m) where m.contains("already exists") {
            // Already there: fine for copying into it.
        }
    }

    func removeFile(_ path: String) async throws { try await call("DELETE", Self.item(path)) }
    func removeDirectory(_ path: String) async throws { try await removeFile(path) }

    /// OneDrive deletes folders with everything in them (into its recycle bin).
    func delete(_ path: String, isDirectory: Bool) async throws { try await removeFile(path) }

    func rename(_ from: String, to: String) async throws {
        let a = RemoteURL.normalize(from), b = RemoteURL.normalize(to)
        let fromParent = (a as NSString).deletingLastPathComponent, toParent = (b as NSString).deletingLastPathComponent
        var patch: [String: Any] = ["name": (b as NSString).lastPathComponent]
        if fromParent != toParent {
            let parent = try await call("GET", Self.item(toParent.isEmpty ? "/" : toParent) + "?$select=id")
            guard let id = parent["id"] as? String else { throw RemoteError.message("That folder doesn’t exist on OneDrive.") }
            patch["parentReference"] = ["id": id]
        }
        try await call("PATCH", Self.item(a), json: patch)
    }

    func close() async { await session.close() }
}
