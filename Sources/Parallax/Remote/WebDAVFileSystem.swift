import Foundation

/// WebDAV (RFC 4918) over HTTP(S): PROPFIND to list, GET/PUT to transfer, MKCOL/DELETE/MOVE to manage.
final class WebDAVFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let base: URL
    private let http: HTTPTransport

    private init(base: URL, http: HTTPTransport) {
        self.base = base
        self.http = http
    }

    static func connect(_ s: RemoteServer, password: String) async throws -> WebDAVFileSystem {
        var c = URLComponents()
        c.scheme = s.useTLS ? "https" : "http"
        c.host = s.host
        if s.port != (s.useTLS ? 443 : 80) { c.port = s.port }
        guard let base = c.url else { throw RemoteError.message("“\(s.host)” isn’t a valid host name.") }
        let fs = WebDAVFileSystem(base: base, http: HTTPTransport(user: s.user, password: password))
        // Fail early with a clear message if the address or login is wrong.
        _ = try await fs.propfind(RemoteURL.normalize(s.initialPath), depth: "0")
        return fs
    }

    private func url(_ path: String, trailingSlash: Bool = false) -> URL {
        var p = path.urlPathEncoded
        if trailingSlash && !p.hasSuffix("/") { p += "/" }
        return URL(string: p, relativeTo: base)!.absoluteURL
    }

    private func request(_ method: String, _ path: String, folder: Bool = false) -> URLRequest {
        var r = URLRequest(url: url(path, trailingSlash: folder))
        r.httpMethod = method
        return r
    }

    // MARK: Listing

    private static let propfindBody = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
    """

    private func propfind(_ path: String, depth: String) async throws -> [DAVResponse] {
        var r = request("PROPFIND", path, folder: path != "/")
        r.setValue(depth, forHTTPHeaderField: "Depth")
        r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(Self.propfindBody.utf8)
        let (data, _) = try await http.send(r, accept: [207, 200])
        return DAVParser.parse(data)
    }

    func list(_ path: String) async throws -> [RemoteEntry] {
        let self_ = RemoteURL.normalize(path)
        return try await propfind(path, depth: "1").compactMap { r in
            let p = RemoteURL.normalize(r.path)
            guard p != self_, !p.isEmpty else { return nil }
            let name = (p as NSString).lastPathComponent
            return RemoteEntry(name: name, isDirectory: r.isCollection, size: r.length, modified: r.modified)
        }.safeNames
    }

    // MARK: Transfers

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        try await http.download(request("GET", path), to: local, control: control, progress: progress)
    }

    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        var r = request("PUT", path)
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        try await http.upload(r, from: local, control: control, progress: progress)
    }

    // MARK: Management

    func makeDirectory(_ path: String) async throws {
        _ = try await http.send(request("MKCOL", path, folder: true))
    }

    func removeFile(_ path: String) async throws {
        _ = try await http.send(request("DELETE", path), accept: Set(200..<300).union([404]))
    }

    func removeDirectory(_ path: String) async throws {
        _ = try await http.send(request("DELETE", path, folder: true), accept: Set(200..<300).union([404]))
    }

    /// DELETE on a collection removes the whole tree in one request.
    func delete(_ path: String, isDirectory: Bool) async throws {
        isDirectory ? try await removeDirectory(path) : try await removeFile(path)
    }

    func rename(_ from: String, to: String) async throws {
        let isDir = (try? await propfind(from, depth: "0"))?.first?.isCollection ?? false
        var r = request("MOVE", from, folder: isDir)
        r.setValue(url(to, trailingSlash: isDir).absoluteString, forHTTPHeaderField: "Destination")
        r.setValue("F", forHTTPHeaderField: "Overwrite")
        _ = try await http.send(r)
    }

    func close() async { http.invalidate() }
}

// MARK: - Multistatus parsing

struct DAVResponse {
    var path = ""
    var isCollection = false
    var length: Int64 = 0
    var modified: Date?
}

/// Minimal namespace-aware parser for a PROPFIND 207 Multi-Status body.
final class DAVParser: NSObject, XMLParserDelegate {
    private var results: [DAVResponse] = []
    private var current: DAVResponse?
    private var text = ""

    static func parse(_ data: Data) -> [DAVResponse] {
        let d = DAVParser()
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = d
        p.parse()
        return d.results
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "response": current = DAVResponse()
        case "collection": current?.isCollection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href":
            // Hrefs may be absolute URLs or absolute paths, percent-encoded.
            // URL.path is already decoded, so a literal "%" in a name survives.
            current?.path = URL(string: value)?.path ?? (value.removingPercentEncoding ?? value)
            if value.hasSuffix("/") && !(current?.path.hasSuffix("/") ?? true) { current?.path += "/" }
        case "getcontentlength": current?.length = Int64(value) ?? 0
        case "getlastmodified": current?.modified = Self.dateFormatter.date(from: value)
        case "response":
            if let c = current { results.append(c) }
            current = nil
        default: break
        }
        text = ""
    }
}
