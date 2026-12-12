import AppKit
import Crypto

/// SSH host-key bookkeeping: fingerprints, OpenSSH known_hosts lookups and the keys Parallax has accepted.
enum HostKeys {
    /// What a known_hosts file says about a presented key.
    enum Verdict: Equatable { case trusted, changed(old: String), revoked, unknown }

    static let defaultsKey = "knownHosts"

    /// The files OpenSSH reads, user file first.
    static var systemFiles: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/known_hosts"),
         URL(fileURLWithPath: "/etc/ssh/ssh_known_hosts")]
    }

    /// The name known_hosts uses for a host: `host` on port 22, `[host]:port` otherwise.
    static func hostName(_ host: String, _ port: Int) -> String {
        let h = host.lowercased()
        return port == 22 ? h : "[\(h)]:\(port)"
    }

    /// The key we store per server, always in bracket form so port 22 and others look alike.
    static func entry(_ host: String, _ port: Int) -> String { "[\(host.lowercased())]:\(port)" }

    /// "type base64" without any trailing comment, so keys compare reliably.
    static func normalize(_ key: String) -> String {
        key.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
    }

    /// OpenSSH-style fingerprint, e.g. "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s".
    static func fingerprint(_ key: String) -> String {
        let parts = key.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "unknown" }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }

    /// The key type shown to people, e.g. "ED25519" or "RSA".
    static func typeName(_ key: String) -> String {
        let t = key.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        switch t {
        case "ssh-ed25519": return "ED25519"
        case "ssh-rsa": return "RSA"
        case let s where s.hasPrefix("ecdsa-"): return "ECDSA"
        default: return t
        }
    }

    // MARK: known_hosts

    /// Checks `key` against known_hosts text the way OpenSSH does: a matching key trusts the host,
    /// a `@revoked` line refuses it, and a different key of the same type means the key changed.
    static func lookup(_ text: String, host: String, port: Int, key: String) -> Verdict {
        let name = hostName(host, port)
        let presented = normalize(key)
        let type = presented.split(separator: " ").first.map(String.init) ?? ""
        var old: String?
        var trusted = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            var fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            var marker: String?
            if fields.first?.hasPrefix("@") == true { marker = fields.removeFirst() }
            guard fields.count >= 3, matches(fields[0], name) else { continue }
            let listed = fields[1] + " " + fields[2]
            switch marker {
            case "@revoked": if listed == presented { return .revoked }
            case nil:
                if listed == presented { trusted = true }
                else if fields[1] == type, old == nil { old = listed }
            default: continue   // @cert-authority: certificates aren't supported, so ignore.
            }
        }
        if trusted { return .trusted }
        if let old { return .changed(old: old) }
        return .unknown
    }

    /// Whether a comma-separated pattern list (plain, wildcard, negated or hashed) names `host`.
    static func matches(_ list: String, _ host: String) -> Bool {
        var hit = false
        for p in list.split(separator: ",").map(String.init) {
            if p.hasPrefix("!") {
                if glob(String(p.dropFirst()).lowercased(), host) { return false }
            } else if p.hasPrefix("|1|") {
                if hashed(p, host) { hit = true }
            } else if glob(p.lowercased(), host) {
                hit = true
            }
        }
        return hit
    }

    /// `|1|salt|hash`: HMAC-SHA1 of the host name keyed with the salt (HashKnownHosts yes).
    private static func hashed(_ p: String, _ host: String) -> Bool {
        let parts = p.split(separator: "|", omittingEmptySubsequences: true)
        guard parts.count == 3, let salt = Data(base64Encoded: String(parts[1])),
              let want = Data(base64Encoded: String(parts[2])) else { return false }
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(host.utf8), using: SymmetricKey(data: salt))
        return Data(mac) == want
    }

    /// `*` and `?` wildcards, as in ssh_config patterns.
    static func glob(_ pattern: String, _ s: String) -> Bool {
        let p = Array(pattern), t = Array(s)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "?" || p[pi] == t[ti] { pi += 1; ti += 1 }
            else if pi < p.count, p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// Looks the key up in the system's known_hosts files; the first file with an opinion wins.
    static func systemVerdict(host: String, port: Int, key: String) -> Verdict {
        for f in systemFiles {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            let v = lookup(text, host: host, port: port, key: key)
            if v != .unknown { return v }
        }
        return .unknown
    }

    // MARK: Accepted keys

    static func saved(_ host: String, _ port: Int) -> String? {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String])?[entry(host, port)].map(normalize)
    }

    static func save(_ key: String?, host: String, port: Int) {
        let d = UserDefaults.standard
        var known = d.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        known[entry(host, port)] = key.map(normalize)
        d.set(known, forKey: defaultsKey)
    }
}

// MARK: - Asking

/// Asks the person to trust a new or changed host key. One question per host and key at a time.
@MainActor
enum HostKeyPrompt {
    enum Question: Sendable { case new, changed(old: String) }

    private static var pending: [String: Task<Bool, Never>] = [:]
    private(set) static var asking = 0
    /// When the last question was answered, so connection timeouts can allow for the time spent reading it.
    private(set) static var answeredAt: ContinuousClock.Instant?

    /// Replaced by the self-test; returns whether to trust the key.
    static var decide: @MainActor (Question, String, String) async -> Bool = { q, host, key in alert(q, host: host, key: key) }

    static func ask(_ q: Question, host: String, port: Int, key: String) async -> Bool {
        let id = HostKeys.entry(host, port) + " " + HostKeys.normalize(key)
        if let t = pending[id] { return await t.value }
        let label = port == 22 ? host : "\(host):\(port)"
        let t = Task { @MainActor in
            asking += 1
            defer { asking -= 1; answeredAt = .now }
            return await decide(q, label, key)
        }
        pending[id] = t
        defer { pending[id] = nil }
        return await t.value
    }

    private static func alert(_ q: Question, host: String, key: String) -> Bool {
        let a = NSAlert()
        let shown = "\(HostKeys.typeName(key)) key fingerprint:\n\(HostKeys.fingerprint(key))"
        switch q {
        case .new:
            a.messageText = "Trust “\(host)”?"
            a.informativeText = "Parallax hasn’t connected to this server before. Check that this fingerprint matches the one your server administrator gave you.\n\n\(shown)"
            a.addButton(withTitle: "Trust and Connect")
            a.addButton(withTitle: "Cancel")
        case .changed(let old):
            a.alertStyle = .critical
            a.messageText = "The identity of “\(host)” has changed"
            a.informativeText = "This can mean someone is intercepting the connection. Only continue if you know the server was reinstalled or its key was replaced.\n\nNew \(shown)\n\nPreviously: \(HostKeys.fingerprint(old))"
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Trust New Key")
        }
        NSApp.activate()
        let r = a.runModal()
        if case .new = q { return r == .alertFirstButtonReturn }
        return r == .alertSecondButtonReturn
    }

    /// For connection timeouts: true while a question is open or was answered less than `grace` ago.
    static func holdsTimeout(grace: Duration) -> Bool {
        if asking > 0 { return true }
        guard let t = answeredAt else { return false }
        return ContinuousClock.now - t < grace
    }
}
