import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// What Parallax's own drags carry: the item's URL as text. Unlike a plain file URL, a drop in the same
    /// process can read it without the system handing over a sandbox extension (which macOS 27 no longer does
    /// for `NSURL` providers, so `dropDestination(for: URL.self)` silently received nothing).
    static let parallaxItem = UTType(exportedAs: "app.parallax.filemanager.drag-item", conformingTo: .data)
}

/// Drag and drop of files and remote items, between panes, onto tabs, the sidebar and from other apps.
enum DragItems {
    /// A provider for one dragged item. Other apps get the file URL; Parallax's own drops read the private type.
    static func provider(for url: URL) -> NSItemProvider {
        let p = NSItemProvider(object: url as NSURL)
        let data = Data(url.absoluteString.utf8)
        p.registerDataRepresentation(forTypeIdentifier: UTType.parallaxItem.identifier, visibility: .ownProcess) { done in
            done(data, nil)
            return nil
        }
        return p
    }

    static let acceptedTypes: [UTType] = [.parallaxItem, .fileURL]

    /// Reads the dropped providers and hands their URLs to `handle` on the main actor. Returns whether
    /// there was anything to read; the drop itself is finished asynchronously.
    static func receive(_ providers: [NSItemProvider], _ handle: @escaping @MainActor ([URL]) -> Bool) -> Bool {
        let usable = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.parallaxItem.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !usable.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for p in usable { if let u = await load(p) { urls.append(u) } }
            if !urls.isEmpty { _ = handle(urls) }
        }
        return true
    }

    private static func load(_ p: NSItemProvider) async -> URL? {
        if p.hasItemConformingToTypeIdentifier(UTType.parallaxItem.identifier) {
            let own: URL? = await withCheckedContinuation { c in
                p.loadDataRepresentation(forTypeIdentifier: UTType.parallaxItem.identifier) { data, _ in
                    c.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) }.flatMap { URL(string: $0) })
                }
            }
            if let own { return own }
        }
        return await withCheckedContinuation { c in
            _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) }
        }
    }
}

extension View {
    /// Accepts dragged files and server items. `handle` gets their URLs; `enabled: false` refuses the drop.
    func itemDrop(targeted: Binding<Bool>? = nil, enabled: Bool = true,
                  _ handle: @escaping @MainActor ([URL]) -> Bool) -> some View {
        onDrop(of: DragItems.acceptedTypes, isTargeted: targeted) { providers in
            enabled && DragItems.receive(providers, handle)
        }
    }
}
