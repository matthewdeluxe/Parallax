import Foundation
import UniformTypeIdentifiers

/// What to search for. Encoded in a `search://results?...` URL so a results tab behaves like any other location
/// (history, tabs, workspaces, session restore).
struct SearchSpec: Hashable, Sendable {
    enum Match: String, CaseIterable, Identifiable, Sendable {
        case namesAndContents, names
        var id: String { rawValue }
        var title: String { self == .names ? "Names only" : "Names and contents" }
    }

    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case any, folders, documents, pdf, images, movies, music, apps, code
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: "Any kind"
            case .folders: "Folders"
            case .documents: "Documents"
            case .pdf: "PDFs"
            case .images: "Images"
            case .movies: "Movies"
            case .music: "Music"
            case .apps: "Applications"
            case .code: "Source code"
            }
        }
        /// Content types that count as this kind.
        var types: [UTType] {
            switch self {
            case .any: []
            case .folders: [.folder]
            case .documents: [.text, .pdf, .compositeContent, .spreadsheet, .presentation, .rtf]
            case .pdf: [.pdf]
            case .images: [.image]
            case .movies: [.movie]
            case .music: [.audio]
            case .apps: [.application]
            case .code: [.sourceCode]
            }
        }
    }

    enum Age: String, CaseIterable, Identifiable, Sendable {
        case any, today, week, month, year
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: "Any time"
            case .today: "Today"
            case .week: "Past 7 days"
            case .month: "Past 30 days"
            case .year: "Past year"
            }
        }
        var days: Int? {
            switch self {
            case .any: nil
            case .today: 0
            case .week: 7
            case .month: 30
            case .year: 365
            }
        }
        /// Earliest modification date that matches.
        var cutoff: Date? {
            guard let d = days else { return nil }
            let start = Calendar.current.startOfDay(for: Date())
            return Calendar.current.date(byAdding: .day, value: -d, to: start)
        }
    }

    var query: String
    /// Folder to search in; nil searches the whole Mac.
    var scope: URL?
    var match: Match = .namesAndContents
    var kind: Kind = .any
    var age: Age = .any
    /// Walk the folder instead of asking Spotlight (for places Spotlight doesn't index).
    var direct = false

    static let scheme = "search"

    var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "results"
        var q = [URLQueryItem(name: "q", value: query)]
        if let scope { q.append(.init(name: "in", value: scope.path)) }
        if match != .namesAndContents { q.append(.init(name: "match", value: match.rawValue)) }
        if kind != .any { q.append(.init(name: "kind", value: kind.rawValue)) }
        if age != .any { q.append(.init(name: "age", value: age.rawValue)) }
        if direct { q.append(.init(name: "direct", value: "1")) }
        c.queryItems = q
        return c.url!
    }

    init(query: String, scope: URL?, match: Match = .namesAndContents, kind: Kind = .any, age: Age = .any, direct: Bool = false) {
        self.query = query; self.scope = scope; self.match = match; self.kind = kind; self.age = age; self.direct = direct
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func v(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        query = v("q") ?? ""
        scope = v("in").map { URL(fileURLWithPath: $0) }
        match = v("match").flatMap(Match.init(rawValue:)) ?? .namesAndContents
        kind = v("kind").flatMap(Kind.init(rawValue:)) ?? .any
        age = v("age").flatMap(Age.init(rawValue:)) ?? .any
        direct = v("direct") == "1"
    }

    var scopeName: String { scope.map { FileManager.default.displayName(atPath: $0.path) } ?? "This Mac" }

    /// "“invoice” in Documents"
    var title: String { "“\(query)”" }
    var summary: String {
        var parts = [match.title]
        if kind != .any { parts.append(kind.title) }
        if age != .any { parts.append(age.title.lowercased()) }
        parts.append(direct ? "folder scan" : "Spotlight")
        return parts.joined(separator: " · ")
    }

    var words: [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }

    // MARK: Spotlight

    /// The Spotlight query: every word must appear in the name (or the text, when searching contents).
    var spotlightQuery: String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "*", with: "\\*")
        }
        var clauses = words.map { w -> String in
            let e = esc(w)
            let name = "kMDItemFSName == \"*\(e)*\"cd"
            return match == .names ? name : "(\(name) || kMDItemTextContent == \"\(e)*\"cdw)"
        }
        if !kind.types.isEmpty {
            clauses.append("(" + kind.types.map { "kMDItemContentTypeTree == \"\($0.identifier)\"" }.joined(separator: " || ") + ")")
        }
        if let d = age.days { clauses.append("kMDItemFSContentChangeDate >= $time.today(-\(d))") }
        return clauses.isEmpty ? "kMDItemFSName == \"*\"" : clauses.joined(separator: " && ")
    }

    // MARK: Direct scan

    /// Whether a file matches, judged from the file itself.
    func matches(_ url: URL, values: URLResourceValues, contents: () -> String?) -> Bool {
        if let cutoff = age.cutoff, (values.contentModificationDate ?? .distantPast) < cutoff { return false }
        if !kind.types.isEmpty {
            let t = values.contentType ?? .data
            if !kind.types.contains(where: { t.conforms(to: $0) }) { return false }
        }
        let name = url.lastPathComponent
        let missing = words.filter { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) == nil }
        if missing.isEmpty { return true }
        guard match == .namesAndContents, !(values.isDirectory ?? false), let text = contents() else { return false }
        return missing.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Readable text of a small file, for content matching in a direct scan.
    static func text(of url: URL, values: URLResourceValues) -> String? {
        guard (values.fileSize ?? 0) <= 8_000_000, let t = values.contentType, t.conforms(to: .text) || t.conforms(to: .sourceCode) else { return nil }
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
    }
}

extension URL {
    var isSearch: Bool { scheme == SearchSpec.scheme }
    var searchSpec: SearchSpec? { SearchSpec(url: self) }
}

/// Runs one search and reports results as they arrive.
@MainActor
final class SearchRun {
    nonisolated static let limit = 5_000
    private var query: NSMetadataQuery?
    private var scan: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let spec: SearchSpec
    /// Called with every result so far, and whether the search is still running.
    private let update: ([URL], Bool) -> Void

    init(_ spec: SearchSpec, update: @escaping ([URL], Bool) -> Void) {
        self.spec = spec
        self.update = update
        if spec.direct, let scope = spec.scope { startScan(scope) } else { startSpotlight() }
    }

    func stop() {
        query?.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        query = nil
        scan?.cancel()
    }

    private func startSpotlight() {
        guard let predicate = NSPredicate(fromMetadataQueryString: spec.spotlightQuery) else { update([], false); return }
        let q = NSMetadataQuery()
        q.predicate = predicate
        q.searchScopes = spec.scope.map { [$0] } ?? [NSMetadataQueryLocalComputerScope]
        q.notificationBatchingInterval = 0.4
        let nc = NotificationCenter.default
        let report: (Bool) -> Void = { [weak self, weak q] running in
            guard let self, let q else { return }
            q.disableUpdates()
            let n = min(q.resultCount, Self.limit)
            var urls: [URL] = []
            urls.reserveCapacity(n)
            for i in 0..<n {
                if let item = q.result(at: i) as? NSMetadataItem, let p = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                    urls.append(URL(fileURLWithPath: p))
                }
            }
            q.enableUpdates()
            self.update(urls, running)
        }
        observers = [
            nc.addObserver(forName: .NSMetadataQueryGatheringProgress, object: q, queue: .main) { _ in MainActor.assumeIsolated { report(true) } },
            nc.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in MainActor.assumeIsolated { report(false) } },
            nc.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { _ in MainActor.assumeIsolated { report(false) } },
        ]
        query = q
        if !q.start() { update([], false) }
    }

    private func startScan(_ scope: URL) {
        let spec = self.spec
        scan = Task.detached(priority: .userInitiated) { [weak self] in
            let keys: [URLResourceKey] = [.isDirectoryKey, .contentTypeKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
            let fm = FileManager.default
            guard let e = fm.enumerator(at: scope, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else {
                await self?.update([], false); return
            }
            var found: [URL] = []
            var last = Date()
            while let u = e.nextObject() as? URL {
                if Task.isCancelled { return }
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
                if spec.matches(u, values: v, contents: { SearchSpec.text(of: u, values: v) }) {
                    found.append(u)
                    if found.count >= Self.limit { break }
                }
                if Date().timeIntervalSince(last) > 0.4 {
                    last = Date()
                    let snapshot = found
                    await self?.update(snapshot, true)
                }
            }
            let done = found
            await self?.update(done, false)
        }
    }
}
