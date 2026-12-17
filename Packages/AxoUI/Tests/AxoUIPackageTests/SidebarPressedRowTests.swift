#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import AxoUI

/// A quick drag takes the pressed row (``PressedRowDrag``).
@MainActor
struct SidebarPressedRowTests {
    @Test func movementsThatLeftTheRowStayInIt() throws {
        let row = CGRect(x: 8, y: 400, width: 230, height: 40)
        func place(from point: CGPoint, to location: CGPoint) -> CGPoint? { SidebarPress(point: point, row: row).place(for: location) }
        let middle = CGPoint(x: 100, y: 420)
        #expect(place(from: middle, to: CGPoint(x: 101, y: 405)) == nil, "Still in the row")
        #expect(place(from: middle, to: CGPoint(x: 101, y: 380)) == CGPoint(x: 112, y: 420))
        #expect(place(from: middle, to: CGPoint(x: 60, y: 500)) == CGPoint(x: 88, y: 420))
        // Wherever it's pressed, also in a corner, it's in the row and far enough to be a drag.
        for x in stride(from: row.minX, to: row.maxX, by: 1) {
            for target in [CGPoint(x: x, y: 300), CGPoint(x: x + 300, y: 300), CGPoint(x: x - 300, y: 500)] {
                let point = CGPoint(x: x, y: 401)
                let found = try #require(place(from: point, to: target))
                #expect(row.contains(found) && abs(found.x - point.x) == SidebarPress.nudge)
            }
        }
    }

    /// A click on a row's edge that wobbles out of it stays a click, where it was pressed.
    @Test func aWobbleOverARowsEdgeIsNoDrag() {
        let row = CGRect(x: 8, y: 400, width: 230, height: 40)
        for (y, out) in [(row.minY + 1, -1.0), (row.maxY - 1, 1.0), (row.maxY, 1.0), (row.minY, -1.0)] {
            let point = CGPoint(x: 100, y: y), press = SidebarPress(point: point, row: row)
            #expect(press.place(for: point) == nil, "No movement changes nothing")
            for distance in [2.0, 4.0] {
                #expect(press.place(for: CGPoint(x: 100, y: y + out * distance)) == point)
            }
            #expect(press.place(for: CGPoint(x: 100, y: y + out * 6)) == CGPoint(x: 112, y: y), "Far enough to be one")
        }
    }

    /// In a table in a window: only a press on a row of the list counts, until the button is up.
    @Test func onlyAPressOnTheListsRowsCounts() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        window.contentView = content
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        table.style = .plain
        table.rowHeight = 40
        table.intercellSpacing = .zero
        table.headerView = nil
        let column = NSTableColumn(identifier: .init("row"))
        column.width = 240
        table.addTableColumn(column)
        let rows = Rows()
        table.dataSource = rows
        content.addSubview(table)
        table.reloadData()
        let cover = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 300))
        content.addSubview(cover)
        let monitor = PressedRowDrag.MonitorView()
        content.addSubview(monitor)
        monitor.isEnabled = true

        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 7, clickCount: 1, pressure: 1))
        }
        let first = table.convert(table.rect(ofRow: 0), to: nil), second = table.convert(table.rect(ofRow: 1), to: nil)
        let press = NSPoint(x: first.midX, y: first.midY), next = NSPoint(x: second.midX, y: second.midY)
        func drag(to point: NSPoint) throws -> NSPoint { monitor.handled(try event(.leftMouseDragged, point)).locationInWindow }

        _ = monitor.handled(try event(.leftMouseDown, press))
        #expect(first.contains(try drag(to: next)), "The row pressed, not the next one")
        #expect(try drag(to: NSPoint(x: press.x + 3, y: press.y)) == NSPoint(x: press.x + 3, y: press.y))
        _ = monitor.handled(try event(.leftMouseUp, next))
        #expect(try drag(to: next) == next, "The press is over")

        // On what covers the list, below its rows, and in a Space that isn't shown.
        _ = monitor.handled(try event(.leftMouseDown, NSPoint(x: 20, y: press.y)))
        #expect(try drag(to: next) == next)
        let below = table.convert(NSPoint(x: 120, y: 290), to: nil)
        _ = monitor.handled(try event(.leftMouseDown, below))
        #expect(try drag(to: next) == next)
        monitor.isEnabled = false
        _ = monitor.handled(try event(.leftMouseDown, press))
        #expect(try drag(to: next) == next)
    }

    private final class Rows: NSObject, NSTableViewDataSource {
        func numberOfRows(in tableView: NSTableView) -> Int { 3 }
    }
}
#endif
