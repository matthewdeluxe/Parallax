import Foundation
import UniformTypeIdentifiers
import SwiftUI

/// One file or folder in a disk usage scan. Sizes are space used on disk.
final class UsageNode: Identifiable, @unchecked Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    var size: Int64
    var children: [UsageNode]
    weak var parent: UsageNode?
    var fileCount: Int

    init(url: URL, isDirectory: Bool, size: Int64 = 0, children: [UsageNode] = [], fileCount: Int = 0) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = isDirectory
        self.size = size
        self.children = children
        self.fileCount = fileCount
    }

    var id: URL { url }

    /// Ancestors from the scan root down to this node.
    var lineage: [UsageNode] {
        var out: [UsageNode] = [self]
        var p = parent
        while let n = p { out.insert(n, at: 0); p = n.parent }
        return out
    }

    /// Removes a child (after it was trashed) and shrinks every ancestor.
    func remove(_ child: UsageNode) {
        children.removeAll { $0 === child }
        var n: UsageNode? = self
        while let x = n { x.size -= child.size; x.fileCount -= max(child.fileCount, 1); n = x.parent }
    }

    var category: UsageCategory { isDirectory ? .folder : UsageCategory(url) }
}

/// Colour groups for the map.
enum UsageCategory: String, CaseIterable {
    case folder, image, video, audio, archive, app, document, code, other

    init(_ url: URL) {
        let t = UTType(filenameExtension: url.pathExtension.lowercased()) ?? .data
        if t.conforms(to: .image) { self = .image }
        else if t.conforms(to: .movie) || t.conforms(to: .video) { self = .video }
        else if t.conforms(to: .audio) { self = .audio }
        else if t.conforms(to: .archive) || t.conforms(to: .diskImage) || ["dmg", "pkg", "iso"].contains(url.pathExtension.lowercased()) { self = .archive }
        else if t.conforms(to: .application) || t.conforms(to: .applicationBundle) { self = .app }
        else if t.conforms(to: .sourceCode) || t.conforms(to: .script) { self = .code }
        else if t.conforms(to: .pdf) || t.conforms(to: .text) || t.conforms(to: .compositeContent) || t.conforms(to: .spreadsheet) || t.conforms(to: .presentation) { self = .document }
        else { self = .other }
    }

    var title: String {
        switch self {
        case .folder: "Folders"
        case .image: "Images"
        case .video: "Video"
        case .audio: "Audio"
        case .archive: "Archives & disk images"
        case .app: "Apps"
        case .document: "Documents"
        case .code: "Code"
        case .other: "Other"
        }
    }

    var color: Color {
        switch self {
        case .folder: Color(red: 0.33, green: 0.56, blue: 0.93)
        case .image: Color(red: 0.30, green: 0.72, blue: 0.47)
        case .video: Color(red: 0.62, green: 0.42, blue: 0.86)
        case .audio: Color(red: 0.90, green: 0.40, blue: 0.62)
        case .archive: Color(red: 0.95, green: 0.60, blue: 0.25)
        case .app: Color(red: 0.25, green: 0.70, blue: 0.85)
        case .document: Color(red: 0.85, green: 0.75, blue: 0.30)
        case .code: Color(red: 0.55, green: 0.65, blue: 0.40)
        case .other: Color(red: 0.55, green: 0.57, blue: 0.62)
        }
    }
}

/// Scans a folder tree for sizes, off the main thread, with progress and cancel.
@Observable @MainActor
final class UsageScan {
    private(set) var root: UsageNode?
    private(set) var scanned = 0
    private(set) var bytes: Int64 = 0
    private(set) var current = ""
    private(set) var finished = false
    private(set) var skipped = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ url: URL) {
        task?.cancel()
        finished = false
        root = nil
        let progress = ScanProgress()
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let p = progress.snapshot()
                    self?.scanned = p.files; self?.bytes = p.bytes; self?.current = p.current; self?.skipped = p.skipped
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
            let tree = UsageScan.scan(url, progress: progress)
            ticker.cancel()
            let p = progress.snapshot()
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.root = tree
                self.scanned = p.files; self.bytes = p.bytes; self.skipped = p.skipped
                self.finished = true
            }
        }
    }

    func cancel() { task?.cancel() }

    final class ScanProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var files = 0, bytes: Int64 = 0, current = "", skipped = 0
        func add(_ size: Int64) { lock.withLock { files += 1; bytes += size } }
        func enter(_ dir: String) { lock.withLock { current = dir } }
        func skip() { lock.withLock { skipped += 1 } }
        func snapshot() -> (files: Int, bytes: Int64, current: String, skipped: Int) { lock.withLock { (files, bytes, current, skipped) } }
    }

    nonisolated static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    /// Builds the size tree. Symbolic links aren't followed; unreadable folders count as empty.
    nonisolated static func scan(_ url: URL, progress: ScanProgress) -> UsageNode {
        let node = UsageNode(url: url, isDirectory: true)
        progress.enter(url.path)
        guard let list = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: []) else {
            progress.skip()
            return node
        }
        for u in list {
            if Task.isCancelled { break }
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true {
                let child = scan(u, progress: progress)
                child.parent = node
                node.children.append(child)
                node.size += child.size
                node.fileCount += child.fileCount
            } else {
                let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                let child = UsageNode(url: u, isDirectory: false, size: size, fileCount: 1)
                child.parent = node
                node.children.append(child)
                node.size += size
                node.fileCount += 1
                progress.add(size)
            }
        }
        node.children.sort { $0.size > $1.size }
        return node
    }
}

// MARK: - Treemap layout

/// Squarified treemap (Bruls, Huizing & van Wijk): lays out sizes in a rectangle with near-square tiles.
enum Treemap {
    static func layout(_ sizes: [Double], in rect: CGRect) -> [CGRect] {
        let total = sizes.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return sizes.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / total
        let areas = sizes.map { $0 * scale }
        var out = [CGRect](repeating: .zero, count: sizes.count)
        var free = rect
        var i = 0
        while i < areas.count {
            let side = Double(min(free.width, free.height))
            var row = [i]
            var best = worst(row.map { areas[$0] }, side)
            var j = i + 1
            while j < areas.count {
                let w = worst((row + [j]).map { areas[$0] }, side)
                if w > best { break }
                row.append(j); best = w; j += 1
            }
            let rowArea = row.reduce(0.0) { $0 + areas[$1] }
            if free.width >= free.height {
                // Column on the left.
                let w = CGFloat(rowArea / Double(free.height))
                var y = free.minY
                for k in row {
                    let h = CGFloat(areas[k]) / max(w, 0.0001)
                    out[k] = CGRect(x: free.minX, y: y, width: w, height: h)
                    y += h
                }
                free = CGRect(x: free.minX + w, y: free.minY, width: max(0, free.width - w), height: free.height)
            } else {
                // Row along the top.
                let h = CGFloat(rowArea / Double(free.width))
                var x = free.minX
                for k in row {
                    let w = CGFloat(areas[k]) / max(h, 0.0001)
                    out[k] = CGRect(x: x, y: free.minY, width: w, height: h)
                    x += w
                }
                free = CGRect(x: free.minX, y: free.minY + h, width: free.width, height: max(0, free.height - h))
            }
            i = j
        }
        return out
    }

    /// Worst aspect ratio in a row laid along a side of length `side`.
    private static func worst(_ row: [Double], _ side: Double) -> Double {
        let s = row.reduce(0, +)
        guard s > 0, side > 0, let mx = row.max(), let mn = row.min(), mn > 0 else { return .infinity }
        return max(side * side * mx / (s * s), (s * s) / (side * side * mn))
    }

    struct Tile: Identifiable {
        let node: UsageNode
        let rect: CGRect
        let depth: Int
        /// The top-level item this tile belongs to (for colouring).
        let group: Int
        var id: URL { node.url }
    }

    /// Tiles for `root`'s children, and one more level inside folders that are big enough.
    static func tiles(_ root: UsageNode, in rect: CGRect, maxTiles: Int = 600) -> [Tile] {
        var out: [Tile] = []
        let kids = visible(root.children, total: root.size, area: rect.width * rect.height)
        for (g, (child, r)) in zip(kids, layout(kids.map { Double($0.size) }, in: rect)).enumerated() {
            out.append(Tile(node: child, rect: r, depth: 0, group: g))
            guard child.isDirectory, r.width > 60, r.height > 44, out.count < maxTiles else { continue }
            let inner = r.insetBy(dx: 3, dy: 3).offsetBy(dx: 0, dy: 8).insetBy(dx: 0, dy: 8)
            let grand = visible(child.children, total: child.size, area: inner.width * inner.height)
            for (gc, gr) in zip(grand, layout(grand.map { Double($0.size) }, in: inner)) where gr.width >= 2 && gr.height >= 2 {
                out.append(Tile(node: gc, rect: gr, depth: 1, group: g))
            }
        }
        return out
    }

    /// Children worth drawing: drops tiles that would be under about 4×4 points.
    private static func visible(_ nodes: [UsageNode], total: Int64, area: CGFloat) -> [UsageNode] {
        guard total > 0 else { return [] }
        let minFraction = 16 / max(Double(area), 1)
        return nodes.filter { $0.size > 0 && Double($0.size) / Double(total) >= minFraction }
    }
}
