import Foundation

/// URLSession wrapper shared by WebDAV and S3: answers auth challenges, streams downloads to disk,
/// reports upload progress, and stops when a transfer is cancelled.
final class HTTPTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!
    private let user: String
    private let password: String

    init(user: String = "", password: String = "") {
        self.user = user
        self.password = password
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    // MARK: Requests

    func send(_ req: URLRequest, accept: Set<Int> = Set(200..<300)) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw RemoteError.message("No HTTP response") }
        guard accept.contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw RemoteError.authentication(req.url?.host ?? "the server")
            }
            throw RemoteError.http(http.statusCode, req.url?.path ?? "")
        }
        return (data, http)
    }

    enum Body: Sendable { case none, data(Data), file(URL) }

    /// Sends a request and returns whatever the server answered, without judging the status code.
    /// Upload progress is reported when `progress` is given.
    func perform(_ req: URLRequest, body: Body = .none, control: TransferControl? = nil,
                 progress: ByteProgress? = nil) async throws -> (Data, HTTPURLResponse) {
        if let control { try await control.checkpoint() }
        let work: @Sendable () async throws -> (Data, URLResponse) = {
            let tracker = progress.map { UploadTracker(progress: $0) }
            switch body {
            case .none: return try await self.session.data(for: req, delegate: tracker)
            case .data(let d): return try await self.session.upload(for: req, from: d, delegate: tracker)
            case .file(let u): return try await self.session.upload(for: req, fromFile: u, delegate: tracker)
            }
        }
        let box = ResultBox()
        if let control {
            try await cancellable(control) { box.value = try await work() }
        } else {
            box.value = try await work()
        }
        guard let (data, resp) = box.value, let http = resp as? HTTPURLResponse else { throw RemoteError.message("No HTTP response") }
        return (data, http)
    }

    func download(_ req: URLRequest, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        try await cancellable(control) {
            let (bytes, resp) = try await self.session.bytes(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw RemoteError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, req.url?.path ?? "")
            }
            FileManager.default.createFile(atPath: local.path, contents: nil)
            let out = try FileHandle(forWritingTo: local)
            defer { try? out.close() }
            var buffer = [UInt8]()
            buffer.reserveCapacity(256 * 1024)
            for try await b in bytes {
                buffer.append(b)
                if buffer.count >= 256 * 1024 {
                    try await control.checkpoint()
                    try out.write(contentsOf: buffer)
                    progress(Int64(buffer.count))
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty {
                try out.write(contentsOf: buffer)
                progress(Int64(buffer.count))
            }
        }
    }

    func upload(_ req: URLRequest, from local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        try await control.checkpoint()
        let tracker = UploadTracker(progress: progress)
        try await cancellable(control) {
            let (_, resp) = try await self.session.upload(for: req, fromFile: local, delegate: tracker)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 { throw RemoteError.authentication(req.url?.host ?? "the server") }
                throw RemoteError.http(code, req.url?.path ?? "")
            }
        }
    }

    /// Runs `body`, cancelling it as soon as the transfer control is cancelled.
    private func cancellable(_ control: TransferControl, _ body: @escaping @Sendable () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await body() }
            group.addTask {
                while !control.isCancelled { try await Task.sleep(for: .milliseconds(200)) }
                throw CancellationError()
            }
            try await group.next()
            group.cancelAll()
        }
    }

    // MARK: Auth

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if (method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest),
           !user.isEmpty, challenge.previousFailureCount == 0 {
            completionHandler(.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

private final class ResultBox: @unchecked Sendable {
    var value: (Data, URLResponse)?
}

private final class UploadTracker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let progress: ByteProgress
    init(progress: @escaping ByteProgress) { self.progress = progress }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress(bytesSent)
    }
}

extension String {
    /// Percent-encodes a path for use in a URL, keeping "/" separators.
    var urlPathEncoded: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";?#[]@!$&'()*+,=")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
