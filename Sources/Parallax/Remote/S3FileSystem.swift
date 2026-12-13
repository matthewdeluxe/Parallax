import Foundation
import Crypto

/// Amazon S3 and S3-compatible storage (MinIO, Cloudflare R2, Backblaze B2, Wasabi…), signed with AWS Signature V4.
/// The first path component is the bucket: "/" lists buckets, "/photos/2024" lists inside the "photos" bucket.
final class S3FileSystem: RemoteFileSystem, @unchecked Sendable {
    private let endpointHost: String
    private let port: Int?
    private let scheme: String
    private let region: String
    private let accessKey: String
    private let secretKey: String
    private let virtualHosted: Bool
    private let http = HTTPTransport()

    private init(_ s: RemoteServer, secret: String) {
        let host = s.host.trimmingCharacters(in: .whitespaces)
        let region = s.region.isEmpty ? "us-east-1" : s.region
        self.region = region
        self.endpointHost = host.isEmpty ? "s3.\(region).amazonaws.com" : host
        self.scheme = s.useTLS ? "https" : "http"
        self.port = s.port == (s.useTLS ? 443 : 80) ? nil : s.port
        self.accessKey = s.user
        self.secretKey = secret
        self.virtualHosted = endpointHost.hasSuffix("amazonaws.com")
    }

    static func connect(_ s: RemoteServer, secret: String) async throws -> S3FileSystem {
        let fs = S3FileSystem(s, secret: secret)
        let start = RemoteURL.normalize(s.initialPath)
        _ = try await fs.list(start == "/" ? "/" : "/" + fs.split(start).bucket)
        return fs
    }

    // MARK: Paths

    func split(_ path: String) -> (bucket: String, key: String) {
        let parts = RemoteURL.normalize(path).split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    // MARK: Signing

    private static func uriEncode(_ s: String, slash: Bool) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        if !slash { allowed.insert("/") }
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private static func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
    private static func hmac(_ key: Data, _ s: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: key)))
    }

    private static let amzDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    /// Host and canonical URI for a bucket/key, honouring virtual-hosted style on AWS.
    private func location(_ bucket: String, _ key: String) -> (host: String, uri: String) {
        let hostPort = endpointHost + (port.map { ":\($0)" } ?? "")
        if bucket.isEmpty { return (hostPort, "/") }
        if virtualHosted && !bucket.contains(".") {
            return ("\(bucket).\(hostPort)", "/" + Self.uriEncode(key, slash: false))
        }
        return (hostPort, "/" + Self.uriEncode(bucket, slash: true) + (key.isEmpty ? "" : "/" + Self.uriEncode(key, slash: false)))
    }

    private func signingKey(_ date: String) -> Data {
        let k1 = Self.hmac(Data(("AWS4" + secretKey).utf8), date)
        let k2 = Self.hmac(k1, region)
        let k3 = Self.hmac(k2, "s3")
        return Self.hmac(k3, "aws4_request")
    }

    private func canonicalQuery(_ q: [String: String]) -> String {
        q.map { (Self.uriEncode($0.key, slash: true), Self.uriEncode($0.value, slash: true)) }
            .sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// Builds and signs a request (header-based signature).
    private func signed(_ method: String, bucket: String, key: String, query: [String: String] = [:],
                        headers: [String: String] = [:], body: Data? = nil, unsignedPayload: Bool = false,
                        now: Date = Date()) -> URLRequest {
        let (host, uri) = location(bucket, key)
        let qs = canonicalQuery(query)
        let url = URL(string: "\(scheme)://\(host)\(uri)\(qs.isEmpty ? "" : "?" + qs)")!
        let stamp = Self.amzDate.string(from: now)
        let date = String(stamp.prefix(8))
        let payload = unsignedPayload ? "UNSIGNED-PAYLOAD" : Self.sha256(body ?? Data())

        var all = headers
        all["host"] = host
        all["x-amz-date"] = stamp
        all["x-amz-content-sha256"] = payload
        let names = all.keys.map { $0.lowercased() }.sorted()
        let lower = Dictionary(all.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespaces)) }, uniquingKeysWith: { a, _ in a })
        let canonicalHeaders = names.map { "\($0):\(lower[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        let canonical = [method, uri, qs, canonicalHeaders, signedHeaders, payload].joined(separator: "\n")
        let scope = "\(date)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", stamp, scope, Self.sha256(Data(canonical.utf8))].joined(separator: "\n")
        let signature = Self.hex(Self.hmac(signingKey(date), toSign))
        if ProcessInfo.processInfo.environment["PARALLAX_S3_DEBUG"] != nil { print("CANONICAL<<\(canonical)>>\nTOSIGN<<\(toSign)>>") }

        var r = URLRequest(url: url)
        r.httpMethod = method
        for (k, v) in all where k != "host" { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                   forHTTPHeaderField: "Authorization")
        r.httpBody = body
        return r
    }

    /// A time-limited link anyone can open, like Transmit's "Copy URL".
    func presignedURL(_ path: String, expires: TimeInterval, now: Date = Date()) -> URL? {
        let (bucket, key) = split(path)
        guard !bucket.isEmpty, !key.isEmpty else { return nil }
        let (host, uri) = location(bucket, key)
        let stamp = Self.amzDate.string(from: now)
        let date = String(stamp.prefix(8))
        let scope = "\(date)/\(region)/s3/aws4_request"
        let q: [String: String] = [
            "X-Amz-Algorithm": "AWS4-HMAC-SHA256",
            "X-Amz-Credential": "\(accessKey)/\(scope)",
            "X-Amz-Date": stamp,
            "X-Amz-Expires": String(Int(min(max(expires, 1), 604_800))),
            "X-Amz-SignedHeaders": "host",
        ]
        let qs = canonicalQuery(q)
        let canonical = ["GET", uri, qs, "host:\(host)\n", "host", "UNSIGNED-PAYLOAD"].joined(separator: "\n")
        let toSign = ["AWS4-HMAC-SHA256", stamp, scope, Self.sha256(Data(canonical.utf8))].joined(separator: "\n")
        let sig = Self.hex(Self.hmac(signingKey(date), toSign))
        return URL(string: "\(scheme)://\(host)\(uri)?\(qs)&X-Amz-Signature=\(sig)")
    }

    // MARK: Requests

    @discardableResult
    private func perform(_ r: URLRequest, okay: Set<Int> = Set(200..<300)) async throws -> Data {
        let (data, resp) = try await http.send(r, accept: Set(100..<600))
        guard okay.contains(resp.statusCode) else {
            let err = S3XML.parse(data, records: ["Error"]).records.first ?? [:]
            let code = err["Code"] ?? ""
            if ["SignatureDoesNotMatch", "InvalidAccessKeyId", "AccessDenied"].contains(code) {
                throw RemoteError.message("\(endpointHost): \(err["Message"] ?? code)")
            }
            if let msg = err["Message"] { throw RemoteError.message(msg) }
            throw RemoteError.http(resp.statusCode, r.url?.path ?? "")
        }
        return data
    }

    // MARK: RemoteFileSystem

    func list(_ path: String) async throws -> [RemoteEntry] {
        let (bucket, key) = split(path)
        if bucket.isEmpty {
            let data = try await perform(signed("GET", bucket: "", key: ""))
            return S3XML.parse(data, records: ["Bucket"]).records.compactMap { b in
                guard let name = b["Name"] else { return nil }
                return RemoteEntry(name: name, isDirectory: true, size: 0, modified: S3XML.date(b["CreationDate"]))
            }
        }
        let prefix = key.isEmpty ? "" : key + "/"
        var out: [RemoteEntry] = []
        var token: String?
        repeat {
            var q = ["list-type": "2", "delimiter": "/", "prefix": prefix]
            if let token { q["continuation-token"] = token }
            let data = try await perform(signed("GET", bucket: bucket, key: "", query: q))
            let x = S3XML.parse(data, records: ["Contents", "CommonPrefixes"])
            for r in x.records {
                if let p = r["Prefix"], r["Key"] == nil {
                    let name = String(p.dropFirst(prefix.count).dropLast())
                    if !name.isEmpty { out.append(RemoteEntry(name: name, isDirectory: true, size: 0, modified: nil)) }
                } else if let k = r["Key"], k != prefix {
                    let name = String(k.dropFirst(prefix.count))
                    out.append(RemoteEntry(name: name, isDirectory: false, size: Int64(r["Size"] ?? "") ?? 0, modified: S3XML.date(r["LastModified"])))
                }
            }
            token = x.fields["IsTruncated"] == "true" ? x.fields["NextContinuationToken"] : nil
        } while token != nil
        // Keys like "a/../b" or "a//b" are legal in S3 but can't be shown as folders or downloaded safely.
        return out.safeNames
    }

    func download(_ path: String, to local: URL, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let (bucket, key) = split(path)
        try await http.download(signed("GET", bucket: bucket, key: key), to: local, control: control, progress: progress)
    }

    func upload(_ local: URL, to path: String, control: TransferControl, progress: @escaping ByteProgress) async throws {
        let (bucket, key) = split(path)
        guard !key.isEmpty else { throw RemoteError.unsupported("Uploading files outside a bucket") }
        let size = (try? local.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size < 5_000_000_000 else { throw RemoteError.unsupported("Uploading files over 5 GB") }
        let r = signed("PUT", bucket: bucket, key: key, headers: ["content-type": "application/octet-stream"], unsignedPayload: true)
        try await http.upload(r, from: local, control: control, progress: progress)
    }

    func makeDirectory(_ path: String) async throws {
        let (bucket, key) = split(path)
        if key.isEmpty {
            var body: Data?
            if region != "us-east-1" {
                body = Data("<CreateBucketConfiguration xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><LocationConstraint>\(region)</LocationConstraint></CreateBucketConfiguration>".utf8)
            }
            try await perform(signed("PUT", bucket: bucket, key: "", body: body))
        } else {
            try await perform(signed("PUT", bucket: bucket, key: key + "/", body: Data()))
        }
    }

    func removeFile(_ path: String) async throws {
        let (bucket, key) = split(path)
        try await perform(signed("DELETE", bucket: bucket, key: key), okay: Set(200..<300).union([404]))
    }

    func removeDirectory(_ path: String) async throws {
        let (bucket, key) = split(path)
        if key.isEmpty {
            try await perform(signed("DELETE", bucket: bucket, key: ""))
        } else {
            try await perform(signed("DELETE", bucket: bucket, key: key + "/"), okay: Set(200..<300).union([404]))
        }
    }

    /// S3 has no rename: copy each object to its new key, then delete the old one.
    func rename(_ from: String, to: String) async throws {
        let (sb, sk) = split(from), (db, dk) = split(to)
        guard !sk.isEmpty, !dk.isEmpty else { throw RemoteError.unsupported("Renaming a bucket") }
        let parent = (from as NSString).deletingLastPathComponent
        let isDir = (try await list(parent.isEmpty ? "/" : parent)).first { $0.name == (from as NSString).lastPathComponent }?.isDirectory ?? false
        if !isDir {
            try await copyObject(sb, sk, db, dk)
            try await removeFile(from)
            return
        }
        for (rel, e) in try await walk(from) where !e.isDirectory {
            try await copyObject(sb, sk + "/" + rel, db, dk + "/" + rel)
        }
        try? await copyObject(sb, sk + "/", db, dk + "/")
        try await delete(from, isDirectory: true)
    }

    private func copyObject(_ sb: String, _ sk: String, _ db: String, _ dk: String) async throws {
        let source = "/" + Self.uriEncode(sb, slash: true) + "/" + Self.uriEncode(sk, slash: false)
        let data = try await perform(signed("PUT", bucket: db, key: dk, headers: ["x-amz-copy-source": source]))
        if let failure = Self.copyFailure(data, name: (sk as NSString).lastPathComponent) { throw failure }
    }

    /// CopyObject can answer 200 OK and still fail: S3 reports errors that happen during the copy in the body.
    /// Rename deletes the original afterwards, so anything but a CopyObjectResult counts as a failure.
    static func copyFailure(_ body: Data, name: String) -> RemoteError? {
        if let err = S3XML.parse(body, records: ["Error"]).records.first {
            return .message("Couldn’t copy “\(name)”: \(err["Message"] ?? err["Code"] ?? "the server reported an error"). The original was kept.")
        }
        if S3XML.parse(body, records: ["CopyObjectResult"]).records.isEmpty {
            return .message("The server didn’t confirm the copy of “\(name)”, so the original was kept.")
        }
        return nil
    }

    func close() async { http.invalidate() }
}

// MARK: - XML

/// Flat parser for S3 responses: collects the child elements of each record element (e.g. every <Contents>),
/// plus top-level fields such as IsTruncated.
final class S3XML: NSObject, XMLParserDelegate {
    private let recordNames: Set<String>
    private(set) var records: [[String: String]] = []
    private(set) var fields: [String: String] = [:]
    private var current: [String: String]?
    private var text = ""

    private init(_ names: Set<String>) { recordNames = names }

    static func parse(_ data: Data, records: Set<String>) -> S3XML {
        let x = S3XML(records)
        let p = XMLParser(data: data)
        p.delegate = x
        p.parse()
        return x
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if recordNames.contains(name) { current = [:] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if recordNames.contains(name), let c = current {
            records.append(c); current = nil
        } else if current != nil {
            current?[name] = text
        } else {
            fields[name] = text
        }
        text = ""
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }
}

extension S3FileSystem {
    /// Signs AWS's documented examples (Signature V4 for S3, "GET Object" and "presigned URL") and
    /// returns (computed, expected) signature pairs. Used by the self-test hook.
    static func signatureVectors() -> [(String, String, String)] {
        var s = RemoteServer()
        s.kind = .s3; s.host = "s3.amazonaws.com"; s.port = 443; s.region = "us-east-1"; s.user = "AKIAIOSFODNN7EXAMPLE"
        let fs = S3FileSystem(s, secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        let when = ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!
        let r = fs.signed("GET", bucket: "examplebucket", key: "test.txt", headers: ["range": "bytes=0-9"], now: when)
        let auth = r.value(forHTTPHeaderField: "Authorization") ?? ""
        let headerSig = auth.components(separatedBy: "Signature=").last ?? ""
        let url = fs.presignedURL("/examplebucket/test.txt", expires: 86400, now: when)?.absoluteString ?? ""
        let presig = url.components(separatedBy: "X-Amz-Signature=").last ?? ""
        return [
            ("GET Object (header)", headerSig, "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"),
            ("Presigned URL", presig, "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"),
        ]
    }
}
