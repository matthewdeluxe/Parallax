import Foundation

/// Linked browsing: when one pane steps into a subfolder or up a level, the other pane does the same
/// if it has a folder of that name. Handy for comparing two copies of the same tree.
extension AppModel {
    func toggleLinkedPanes() {
        guard isDual || linkedPanes else { showToast("Linked browsing needs two panes", symbol: "rectangle.split.2x1"); return }
        linkedPanes.toggle()
        showToast(linkedPanes ? "Panes linked: folder moves are mirrored" : "Panes unlinked", symbol: linkedPanes ? "link" : "link.badge.plus")
    }

    /// Mirrors a move made in `tab` onto the other pane's active tab.
    func followLinked(_ tab: BrowserTab, to url: URL) {
        guard linkedPanes, isDual, !LinkGuard.mirroring, let old = tab.previousURL else { return }
        let source: Pane = left.tabs.contains { $0 === tab } ? left : right
        guard source.tab === tab else { return }
        let other = (source === left ? right : left).tab
        guard let move = LinkedMove(from: old, to: url) else { return }
        let target: URL
        switch move {
        case .into(let name):
            if let id = other.url.remoteServerID {
                target = RemoteURL.make(id, (other.url.remotePath as NSString).appendingPathComponent(name))
            } else {
                target = other.url.appendingPathComponent(name, isDirectory: true)
            }
            if target.isFileURL {
                var dir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: target.path, isDirectory: &dir), dir.boolValue else {
                    showToast("The other pane has no “\(name)” folder", symbol: "link")
                    return
                }
            }
        case .up:
            guard other.canGoUp else { return }
            target = other.url.parentURL
        }
        LinkGuard.mirroring = true
        defer { LinkGuard.mirroring = false }
        other.navigate(to: target, select: move.isUp ? other.url : nil)
    }
}

/// How one location relates to the previous one.
enum LinkedMove: Equatable {
    case into(String)
    case up

    var isUp: Bool { self == .up }

    init?(from old: URL, to new: URL) {
        guard !old.isSearch, !new.isSearch else { return nil }
        if new.parentURL.canonical == old.canonical, !new.lastPathComponent.isEmpty {
            self = .into(new.lastPathComponent)
        } else if old.parentURL.canonical == new.canonical {
            self = .up
        } else {
            return nil
        }
    }
}

@MainActor enum LinkGuard { static var mirroring = false }
