import SwiftUI
import AppKit

/// Drag to select, as in Finder. SwiftUI's `Table` starts a file drag from anywhere in a row and `LazyVGrid`
/// has no selection rectangle at all, so a mouse-down that isn't on something draggable is taken over here.
/// Dragging an item's icon or name, or any part of a selected row, still drags the files.
struct DragSelectTracker: NSViewRepresentable {
    enum Mode {
        /// Behind a `Table`: rows come from the `NSTableView` under the pointer.
        case list(density: RowDensity)
        /// Behind the grid's content: cell frames are reported in this view's coordinates.
        case grid(CellFrames)
    }

    let tab: BrowserTab
    let mode: Mode
    /// Called when a drag or a click starts here: makes the pane active and gives it the keyboard.
    var activate: () -> Void
    var enabled: () -> Bool

    func makeNSView(context: Context) -> DragSelectView {
        let v = DragSelectView()
        update(v)
        return v
    }

    func updateNSView(_ v: DragSelectView, context: Context) { update(v) }

    static func dismantleNSView(_ v: DragSelectView, coordinator: ()) { v.removeMonitor() }

    private func update(_ v: DragSelectView) {
        v.tab = tab
        v.mode = mode
        v.activate = activate
        v.enabled = enabled
    }
}

/// Where the grid's cells are. A plain class, so that reporting a frame doesn't redraw anything.
final class CellFrames {
    /// Cells that currently exist; `LazyVGrid` drops the ones scrolled far away.
    private(set) var live: [URL: CGRect] = [:]
    /// Every cell seen since the drag began, so ones scrolled out of view stay selected.
    private var seen: [URL: CGRect] = [:]

    func set(_ url: URL, _ frame: CGRect) { live[url] = frame; seen[url] = frame }
    func remove(_ url: URL) { live[url] = nil }
    func beginDrag() { seen = live }
    func contains(_ point: CGPoint) -> Bool { live.values.contains { $0.contains(point) } }
    func urls(intersecting rect: CGRect) -> Set<URL> { Set(seen.filter { $0.value.intersects(rect) }.keys) }
}

/// The selection arithmetic, separate from the views so it can be tested.
enum DragSelection {
    /// ⌘ toggles what the rectangle covers, ⇧ adds to it, otherwise it replaces the selection.
    static func combine(base: Set<URL>, hit: Set<URL>, command: Bool, shift: Bool) -> Set<URL> {
        if command { return base.symmetricDifference(hit) }
        if shift { return base.union(hit) }
        return hit
    }

    /// A rectangle between two corners. Never empty, so a straight horizontal or vertical drag still hits.
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(abs(a.x - b.x), 1), height: max(abs(a.y - b.y), 1))
    }

    /// How far into the name column an item's icon, name, link arrow and tag dots reach.
    static func nameWidth(name: String, iconSize: CGFloat, fontSize: CGFloat, symlink: Bool, tags: Int) -> CGFloat {
        let text = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width
        var width = iconSize + 6 + ceil(text)
        if symlink { width += 15 }
        if tags > 0 { width += 6 + 8 + CGFloat(min(tags, 3) - 1) * 5 }
        return width + 6
    }
}

/// An invisible view that watches for mouse-downs over its own area.
final class DragSelectView: NSView {
    var tab: BrowserTab?
    var mode: DragSelectTracker.Mode?
    var activate: () -> Void = {}
    var enabled: () -> Bool = { true }
    private var monitor: Any?

    /// Flipped to match SwiftUI's coordinates, which the grid's cell frames use.
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    // MARK: What was clicked

    /// The list or the grid's scroll content that a drag starting at `location` (window coordinates) would
    /// select in, or nil if the click belongs to someone else: another view, a header, a scroller, or an item to drag.
    func surface(at location: NSPoint) -> NSView? {
        guard let window, let content = window.contentView, let tab, let mode else { return nil }
        let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
        guard let hit else { return nil }
        switch mode {
        case .list(let density):
            guard bounds.contains(convert(location, from: nil)), let table = Self.table(containing: hit) else { return nil }
            let point = table.convert(location, from: nil)
            let row = table.row(at: point)
            if row >= 0 {
                guard row < tab.visible.count else { return nil }
                let item = tab.visible[row]
                if tab.selection.contains(item.url) { return nil }
                let column = table.column(at: point)
                if column >= 0, table.tableColumns[column].title == "Name" {
                    let width = DragSelection.nameWidth(name: tab.showsPaths ? item.relativePath : item.name,
                                                        iconSize: density.iconSize, fontSize: density.fontSize,
                                                        symlink: item.isSymlink, tags: item.tags.count)
                    if point.x < table.frameOfCell(atColumn: column, row: row).minX + width { return nil }
                }
            }
            return table
        case .grid(let frames):
            guard let clip = enclosingScrollView?.contentView, hit.isDescendant(of: clip),
                  clip.bounds.contains(clip.convert(location, from: nil)),
                  !frames.contains(convert(location, from: nil)) else { return nil }
            return self
        }
    }

    private static func table(containing view: NSView) -> NSTableView? {
        if let clip = view as? NSClipView, let table = clip.documentView as? NSTableView { return table }
        var v: NSView? = view
        while let current = v {
            if let table = current as? NSTableView { return table }
            v = current.superview
        }
        return nil
    }

    // MARK: Tracking

    private func handle(_ down: NSEvent) -> NSEvent? {
        guard let window, down.window === window, window.attachedSheet == nil, down.clickCount == 1,
              !down.modifierFlags.contains(.control), enabled(), let surface = surface(at: down.locationInWindow) else { return down }

        // Wait to see whether this is a click or a drag. A click carries on to the view as usual.
        let start = down.locationInWindow
        var drag: NSEvent?
        while drag == nil {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { return down }
            if next.type == .leftMouseUp {
                NSApp.postEvent(next, atStart: true)
                // A click on the grid's empty space deselects. A list handles its own clicks.
                if case .grid = mode, down.modifierFlags.isDisjoint(with: [.command, .shift]) {
                    activate()
                    tab?.setSelection([])
                }
                return down
            }
            if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) >= 4 { drag = next }
        }
        if let drag { track(from: down, first: drag, in: surface) }
        return nil
    }

    private func track(from down: NSEvent, first: NSEvent, in surface: NSView) {
        guard let window, let tab, let mode else { return }
        activate()
        if surface is NSTableView { window.makeFirstResponder(surface) }
        if case .grid(let frames) = mode { frames.beginDrag() }

        let anchor = surface.convert(down.locationInWindow, from: nil)
        let base = tab.selection
        let command = down.modifierFlags.contains(.command), shift = down.modifierFlags.contains(.shift)
        let box = SelectionBox()
        let scroll = surface.enclosingScrollView
        scroll?.addSubview(box)
        // Periodic events keep the list scrolling while the pointer is held still past an edge.
        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.05)
        defer {
            NSEvent.stopPeriodicEvents()
            box.removeFromSuperview()
        }

        var last = first
        while true {
            let rect = DragSelection.rect(anchor, surface.convert(last.locationInWindow, from: nil))
            var hit: Set<URL> = []
            if let table = surface as? NSTableView {
                let rows = table.rows(in: CGRect(x: 0, y: rect.minY, width: table.bounds.width, height: rect.height))
                if let range = Range(rows)?.clamped(to: 0..<tab.visible.count) {
                    hit = Set(tab.visible[range].map(\.url))
                }
            } else if case .grid(let frames) = mode {
                hit = frames.urls(intersecting: rect).intersection(tab.visible.map(\.url))
            }
            let selection = DragSelection.combine(base: base, hit: hit, command: command, shift: shift)
            if selection != tab.selection { tab.setSelection(selection) }
            if let scroll { box.frame = scroll.convert(rect, from: surface).intersection(scroll.contentView.frame) }

            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]),
                  next.type != .leftMouseUp else { break }
            if next.type == .leftMouseDragged { last = next }
            surface.autoscroll(with: last)
        }
    }
}

/// The translucent selection rectangle.
private final class SelectionBox: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        bounds.fill(using: .sourceOver)
        NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
