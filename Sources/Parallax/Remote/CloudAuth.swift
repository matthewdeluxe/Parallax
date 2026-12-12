import Foundation
import AppKit
import CryptoKit
import Network

/// The app registrations Parallax signs in with. Desktop apps use PKCE, so these IDs aren't secrets and can be
/// published. See docs/cloud-apps.md for how to make your own. `PARALLAX_DROPBOX_APP_KEY` and
/// `PARALLAX_ONEDRIVE_CLIENT_ID` override them for development.
enum CloudApps {
    static let dropboxAppKey = ""
    static let oneDriveClientID = ""

    /// Where the browser hands the sign-in back to Parallax. Register exactly this address with both services.
    static let redirectPort: UInt16 = 47293
    static var redirectURI: String { "http://localhost:\(redirectPort)/oauth" }

    static func clientID(_ kind: RemoteKind) -> String {
        let env = ProcessInfo.processInfo.environment
        switch kind {
        case .dropbox: return env["PARALLAX_DROPBOX_APP_KEY"] ?? dropboxAppKey
        case .onedrive: return env["PARALLAX_ONEDRIVE_CLIENT_ID"] ?? oneDriveClientID
        default: return ""
        }
    }

    static func isConfigured(_ kind: RemoteKind) -> Bool { !clientID(kind).isEmpty }
}

/// Addresses for one cloud service. A server with a host set (used by the self-tests) sends everything there instead.
struct CloudEndpoints: Sendable {
    let authorize: URL
    let token: URL
    /// Dropbox: RPC endpoints. OneDrive: Microsoft Graph.
    let api: URL
    /// Dropbox: upload and download endpoints. OneDrive: same as `api`.
    let content: URL
    let scopes: String

    init(_ s: RemoteServer) {
        let override: String? = s.host.isEmpty ? nil : "\(s.useTLS ? "https" : "http")://\(s.host):\(s.port)"
        switch s.kind {
        case .onedrive:
            let login = override ?? "https://login.microsoftonline.com/common/oauth2/v2.0"
            authorize = URL(string: login + "/authorize")!
            token = URL(string: login + "/token")!
            api = URL(string: (override ?? "https://graph.microsoft.com") + "/v1.0")!
            content = api
            scopes = "Files.ReadWrite User.Read offline_access"
        default:
            authorize = URL(string: (override ?? "https://www.dropbox.com") + "/oauth2/authorize")!
            token = URL(string: (override ?? "https://api.dropboxapi.com") + "/oauth2/token")!
            api = URL(string: (override ?? "https://api.dropboxapi.com") + "/2")!
            content = URL(string: (override ?? "https://content.dropboxapi.com") + "/2")!
            scopes = "account_info.read files.metadata.read files.metadata.write files.content.read files.content.write"
        }
    }
}

struct CloudTokens: Sendable {
    var access: String
    var refresh: String
    var expires: Date
}

enum CloudAuth {
    // MARK: PKCE

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomString(bytes: Int = 32) -> String {
        var d = Data(count: bytes)
        d.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64URL(d)
    }

    static func challenge(for verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    static func authorizeURL(_ s: RemoteServer, challenge: String, state: String) -> URL {
        let e = CloudEndpoints(s)
        var c = URLComponents(url: e.authorize, resolvingAgainstBaseURL: false)!
        var q = [URLQueryItem(name: "client_id", value: CloudApps.clientID(s.kind)),
                 URLQueryItem(name: "response_type", value: "code"),
                 URLQueryItem(name: "redirect_uri", value: CloudApps.redirectURI),
                 URLQueryItem(name: "code_challenge", value: challenge),
                 URLQueryItem(name: "code_challenge_method", value: "S256"),
                 URLQueryItem(name: "state", value: state),
                 URLQueryItem(name: "scope", value: e.scopes)]
        if s.kind == .dropbox {
            q.append(URLQueryItem(name: "token_access_type", value: "offline"))
        } else {
            q.append(URLQueryItem(name: "prompt", value: "select_account"))
        }
        c.queryItems = q
        return c.url!
    }

    // MARK: Sign-in

    /// Opens the service's sign-in page in the browser and waits for it to come back. Returns fresh tokens.
    static func signIn(_ s: RemoteServer) async throws -> CloudTokens {
        guard CloudApps.isConfigured(s.kind) else {
            throw RemoteError.message("\(s.kind.title) sign-in isn’t set up in this copy of Parallax.")
        }
        let verifier = randomString(), state = randomString(bytes: 16)
        let receiver = try LoopbackReceiver(port: CloudApps.redirectPort, state: state)
        defer { receiver.stop() }
        try await receiver.start()
        let page = authorizeURL(s, challenge: challenge(for: verifier), state: state)
        if !s.host.isEmpty && ProcessInfo.processInfo.environment["PARALLAX_OAUTH_AUTOFOLLOW"] != nil {
            // Self-test against the fake server: follow its redirect here instead of opening a browser.
            Task.detached { _ = try? await URLSession.shared.data(from: page) }
        } else {
            await MainActor.run { _ = NSWorkspace.shared.open(page) }
        }
        let query = try await receiver.waitForCallback(timeout: 600)
        await MainActor.run { NSApp.activate() }
        if let err = query["error"] {
            if err == "access_denied" { throw CancellationError() }
            throw RemoteError.message("\(s.kind.title) didn’t sign you in: \(query["error_description"] ?? err)")
        }
        guard query["state"] == state, let code = query["code"] else {
            throw RemoteError.message("The sign-in didn’t come back from \(s.kind.title). Try again.")
        }
        var form = ["grant_type": "authorization_code", "code": code, "client_id": CloudApps.clientID(s.kind),
                    "redirect_uri": CloudApps.redirectURI, "code_verifier": verifier]
        if s.kind == .onedrive { form["scope"] = CloudEndpoints(s).scopes }
        return try await tokenRequest(s, form: form, previousRefresh: nil)
    }

    /// A new access token from a refresh token. Microsoft hands out a new refresh token each time; Dropbox keeps the old one.
    static func refresh(_ s: RemoteServer, refreshToken: String) async throws -> CloudTokens {
        var form = ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": CloudApps.clientID(s.kind)]
        if s.kind == .onedrive { form["scope"] = CloudEndpoints(s).scopes }
        return try await tokenRequest(s, form: form, previousRefresh: refreshToken)
    }

    static func formEncode(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&").utf8)
    }

    private static func tokenRequest(_ s: RemoteServer, form: [String: String], previousRefresh: String?) async throws -> CloudTokens {
        var r = URLRequest(url: CloudEndpoints(s).token)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = formEncode(form)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let access = json["access_token"] as? String else {
            let err = json["error"] as? String ?? ""
            if err == "invalid_grant" || err == "invalid_client" || err == "unauthorized_client" {
                throw RemoteError.message("Parallax’s access to \(s.kind.title) has expired or was turned off. Edit “\(s.displayName)” and sign in again.")
            }
            let why = json["error_description"] as? String ?? err
            throw RemoteError.message("\(s.kind.title) sign-in failed\(why.isEmpty ? "" : ": " + why)")
        }
        guard let refresh = json["refresh_token"] as? String ?? previousRefresh else {
            throw RemoteError.message("\(s.kind.title) didn’t allow offline access, so Parallax can’t stay signed in.")
        }
        let seconds = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        return CloudTokens(access: access, refresh: refresh, expires: Date().addingTimeInterval(seconds))
    }
}

/// Keeps a cloud account's access token fresh and sends API calls with it: refreshes ahead of expiry,
/// retries once on 401, and waits out rate limits.
actor CloudSession {
    let server: RemoteServer
    let http = HTTPTransport()
    private var tokens: CloudTokens

    init(server: RemoteServer, refreshToken: String) {
        self.server = server
        tokens = CloudTokens(access: "", refresh: refreshToken, expires: .distantPast)
    }

    /// Starts from tokens that were just issued, e.g. right after signing in.
    init(server: RemoteServer, tokens: CloudTokens) {
        self.server = server
        self.tokens = tokens
    }

    /// The refresh in flight, shared by every request that needs a new token at the same time.
    private var refreshing: Task<CloudTokens, Error>?

    func accessToken() async throws -> String {
        if tokens.expires.timeIntervalSinceNow > 60, !tokens.access.isEmpty { return tokens.access }
        return try await renew().access
    }

    /// One refresh at a time: callers that arrive while one is running wait for it instead of starting another.
    private func renew() async throws -> CloudTokens {
        if let running = refreshing { return try await running.value }
        let server = self.server, refreshToken = tokens.refresh
        let task = Task { try await CloudAuth.refresh(server, refreshToken: refreshToken) }
        refreshing = task
        defer { refreshing = nil }
        let new = try await task.value
        if new.refresh != tokens.refresh, ServerDirectory.server(server.id) != nil { Keychain.set(new.refresh, for: server.id) }
        tokens = new
        return new
    }

    /// A request was refused with `used`. Forget that token, unless another request has already replaced it.
    private func refused(_ used: String) {
        if tokens.access == used { tokens.expires = .distantPast }
    }

    /// Seconds to wait before retrying a rate-limited request: the server's Retry-After (in seconds), or a backoff.
    static func retryDelay(_ header: String?, attempt: Int) -> Double {
        min(header.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? Double(attempt * 2), 30)
    }

    /// Sends a request built by `make` with a valid token, handling expiry and rate limits.
    func send(_ make: @Sendable (String) -> URLRequest, body: HTTPTransport.Body = .none,
              control: TransferControl? = nil, progress: ByteProgress? = nil) async throws -> (Data, HTTPURLResponse) {
        var renewed = false, attempts = 0
        while true {
            let token = try await accessToken()
            let (data, resp) = try await http.perform(make(token), body: body, control: control, progress: progress)
            attempts += 1
            switch resp.statusCode {
            case 401 where !renewed:
                renewed = true
                refused(token)
                continue
            case 429 where attempts < 5, 503 where attempts < 5:
                try await Task.sleep(for: .seconds(Self.retryDelay(resp.value(forHTTPHeaderField: "Retry-After"), attempt: attempts)))
                continue
            default:
                return (data, resp)
            }
        }
    }

    /// Streams a download to disk, renewing the token once if it was refused and waiting out rate limits.
    func download(_ make: @Sendable (String) -> URLRequest, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        var renewed = false, attempts = 0
        while true {
            attempts += 1
            let token = try await accessToken()
            do {
                try await http.download(make(token), to: local, control: control, progress: progress)
                return
            } catch RemoteError.http(401, _) where !renewed {
                renewed = true
                refused(token)
            } catch RemoteError.http(let code, _) where (code == 429 || code == 503) && attempts < 5 {
                try await Task.sleep(for: .seconds(Self.retryDelay(nil, attempt: attempts)))
            }
        }
    }

    func close() { http.invalidate() }
}

// MARK: - Loopback redirect

/// A tiny HTTP listener on localhost that catches the browser's redirect at the end of sign-in.
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "parallax.oauth")
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?
    private let lock = NSLock()
    /// The `state` the redirect must carry. Nil accepts any (unused outside tests).
    let expectedState: String?

    init(port: UInt16, state: String? = nil) throws {
        expectedState = state
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        do {
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            throw RemoteError.message("Parallax couldn’t listen for the sign-in on port \(port). Is another sign-in already open?")
        }
    }

    func start() async throws {
        let started = StartGate()
        listener.newConnectionHandler = { [weak self] c in self?.handle(c) }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: started.open(nil)
            case .failed(let e): started.open(RemoteError.message("Parallax couldn’t listen for the sign-in: \(e.localizedDescription)"))
            default: break
            }
        }
        listener.start(queue: queue)
        try await started.wait()
    }

    func stop() {
        listener.cancel()
        finish(.failure(CancellationError()))
    }

    /// Waits for `GET /oauth?...` and returns its query parameters.
    func waitForCallback(timeout: Double) async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { c in
                    self.lock.lock()
                    if let r = self.result { self.lock.unlock(); c.resume(with: r); return }
                    self.continuation = c
                    self.lock.unlock()
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw RemoteError.message("The sign-in timed out. Try again.")
            }
            defer { group.cancelAll() }
            return try await withTaskCancellationHandler {
                try await group.next()!
            } onCancel: {
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ r: Result<[String: String], Error>) {
        lock.lock()
        if result == nil { result = r }
        let c = continuation
        continuation = nil
        let final = result!
        lock.unlock()
        c?.resume(with: final)
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let head = String(decoding: data ?? Data(), as: UTF8.self)
            let target = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://localhost" + target)
            var q: [String: String] = [:]
            for item in comps?.queryItems ?? [] { q[item.name] = item.value ?? "" }
            // Only the redirect carrying this sign-in's state counts; anything else (a stray page, a reload) is ignored.
            let isCallback = comps?.path == "/oauth" && self.expectedState.map { q["state"] == $0 } ?? true
            let failed = q["error"] != nil
            let body = isCallback ? (failed ? Self.failedPage : Self.page) : "Not found"
            let response = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            c.send(content: Data(response.utf8), completion: .contentProcessed { _ in c.cancel() })
            if isCallback { self.finish(.success(q)) }
        }
    }

    private static let failedPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Parallax</title>
    <style>body{font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;color:#333}
    @media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}</style></head>
    <body><div><h2>You’re not signed in</h2><p>Close this tab and go back to Parallax to try again.</p></div></body></html>
    """

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Parallax</title>
    <style>body{font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;color:#333}
    @media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}</style></head>
    <body><div><h2>You’re signed in</h2><p>You can close this tab and go back to Parallax.</p></div></body></html>
    """
}

/// One-shot signal for the listener becoming ready.
private final class StartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done: Error??
    private var waiter: CheckedContinuation<Void, Error>?

    func open(_ error: Error?) {
        lock.lock()
        guard done == nil else { lock.unlock(); return }
        done = .some(error)
        let w = waiter
        waiter = nil
        lock.unlock()
        if let error { w?.resume(throwing: error) } else { w?.resume() }
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let d = done {
                lock.unlock()
                if let e = d { c.resume(throwing: e) } else { c.resume() }
                return
            }
            waiter = c
            lock.unlock()
        }
    }
}

// MARK: - Shared helpers

enum CloudJSON {
    static func object(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

    static func body(_ obj: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data() }

    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        return plain.date(from: s) ?? fractional.date(from: s)
    }

    static func string(_ d: Date) -> String { plain.string(from: d) }
}

extension URL {
    var fileModificationDate: Date? { (try? resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
    var fileSize: Int64 { Int64((try? resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
}
