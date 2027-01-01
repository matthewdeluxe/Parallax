import AppKit

/// `PARALLAX_DRAGSELECT_SELFTEST=1`: drag to select in list and icon views, with real mouse events.
@MainActor
enum DragSelectSelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["PARALLAX_DRAGSELECT_SELFTEST"] != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            var failures = 0
            func check(_ ok: Bool, _ what: String) { print((ok ? "PASS  " : "FAIL  ") + what); if !ok { failures += 1 }; fflush(stdout) }
            @MainActor func wait(_ seconds: Double = 5, _ cond: () -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
                return cond()
            }
            guard let app = AppModel.current, let window = app.mainWindow else { print("no app"); exit(2) }
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("px-drag-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
            try? fm.createDirectory(at: work, withIntermediateDirectories: true)
            for i in 10..<18 { try? Data("x".utf8).write(to: work.appendingPathComponent("file\(i).txt")) }

            app.activeSide = .left
            let tab = app.left.tab
            tab.viewMode = .list
            tab.navigate(to: work)
            _ = await wait { tab.visible.count == 8 }
            try? await Task.sleep(for: .seconds(1))

            @MainActor func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
                guard let view else { return [] }
                return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
            }
            @MainActor func tracker() -> DragSelectView? {
                views(DragSelectView.self, in: window.contentView).first { $0.tab === tab }
            }
            @MainActor func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ flags: NSEvent.ModifierFlags) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            /// Queues a whole drag, so it's all there when the app reads the mouse-down.
            @MainActor func drag(_ a: NSPoint, _ b: NSPoint, _ flags: NSEvent.ModifierFlags = []) async {
                NSApp.postEvent(mouse(.leftMouseDown, a, flags), atStart: false)
                if a != b { NSApp.postEvent(mouse(.leftMouseDragged, b, flags), atStart: false) }
                NSApp.postEvent(mouse(.leftMouseUp, b, flags), atStart: false)
                try? await Task.sleep(for: .milliseconds(600))
            }
            @MainActor func names() -> [String] { tab.selection.map(\.lastPathComponent).sorted() }
            @MainActor func files(_ range: ClosedRange<Int>) -> [String] { range.map { "file\($0).txt" } }

            // --- List view
            guard let table = views(NSTableView.self, in: window.contentView).first(where: { t in
                guard let tr = tracker() else { return false }
                return tr.convert(tr.bounds, to: nil).intersects(t.convert(t.visibleRect, to: nil))
                    && t.numberOfRows == 8
            }), let nameColumn = table.tableColumns.firstIndex(where: { $0.title == "Name" }) else {
                check(false, "Found the list and its Name column"); print("\(failures) FAILED"); exit(1)
            }
            let other = table.tableColumns.indices.first { $0 != nameColumn && !table.tableColumns[$0].isHidden }!
            @MainActor func point(_ row: Int, _ column: Int, dx: CGFloat? = nil) -> NSPoint {
                let cell = table.frameOfCell(atColumn: column, row: row)
                return table.convert(NSPoint(x: cell.minX + (dx ?? cell.width / 2), y: cell.midY), to: nil)
            }
            let below = table.convert(NSPoint(x: 60, y: table.rect(ofRow: 7).maxY + 30), to: nil)

            tab.setSelection([])
            check(tracker()?.surface(at: point(0, nameColumn, dx: 8)) == nil, "A drag from an icon moves the file")
            check(tracker()?.surface(at: point(0, other)) != nil, "A drag from another column selects")
            await drag(point(1, other), point(4, other))
            check(names() == files(11...14), "Dragging down the list selects rows (\(names()))")
            check(tracker()?.surface(at: point(2, other)) == nil, "A drag from a selected row moves the files")
            await drag(point(6, other), point(7, other), .command)
            check(names() == files(11...14) + files(16...17), "⌘-drag adds rows (\(names()))")
            await drag(below, point(5, other))
            check(names() == files(15...17), "Dragging up from empty space selects rows (\(names()))")
            await drag(point(0, other), point(0, other))
            check(names() == files(10...10), "A plain click still selects one row (\(names()))")

            // --- Icon view
            tab.setSelection([])
            tab.viewMode = .icons
            try? await Task.sleep(for: .seconds(1.5))
            if let grid = tracker() {
                let corner = grid.convert(NSPoint(x: 3, y: 3), to: nil)
                let far = grid.convert(NSPoint(x: grid.bounds.maxX - 3, y: grid.bounds.maxY - 3), to: nil)
                check(grid.surface(at: corner) != nil, "A drag from the grid's margin selects")
                await drag(corner, far)
                check(names() == files(10...17), "Dragging across the icons selects them (\(names()))")
                await drag(far, far)
                check(tab.selection.isEmpty, "A click on empty space clears the selection (\(names()))")
            } else {
                check(false, "Found the icon grid")
            }

            tab.viewMode = .list
            try? fm.removeItem(at: work)
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
