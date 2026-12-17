// Mac only: the sidebar's list is an AppKit table there.
#if os(macOS)
import AppKit
import SwiftUI

/// Makes a drag in the sidebar's list take the row that was pressed. The list picks the row under
/// the first movement it hears of after the press, and on a quick drag, or when Axo is busy,
/// macOS merges the first movements into one that's already over another row, which then moved
/// instead. So until the list starts its drag, movements that left the pressed row are handed on
/// as movements inside it (``SidebarPress``).
struct PressedRowDrag: NSViewRepresentable {
    /// Whether this is the shown Space's list, whose rows drag.
    let isEnabled: Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.isEnabled = isEnabled }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var isEnabled = false { didSet { if !isEnabled { press = nil } } }
        private var monitor: Any?
        private var press: SidebarPress?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            // Local monitors run on the main thread, for events of this app.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { @MainActor [weak self] event in
                self?.handled(event) ?? event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            press = nil
        }

        /// The event to hand on in `event`'s place.
        func handled(_ event: NSEvent) -> NSEvent {
            switch event.type {
            case .leftMouseDown:
                press = isEnabled && event.window === window ? pressedRow(at: event.locationInWindow) : nil
                return event
            case .leftMouseDragged:
                guard let press, event.window === window, let place = press.place(for: event.locationInWindow) else { return event }
                return NSEvent.mouseEvent(with: .leftMouseDragged, location: place, modifierFlags: event.modifierFlags,
                                          timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                          eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) ?? event
            default:
                press = nil
                return event
            }
        }

        /// The list's row at `point` in the window, if that's what a press there lands on rather
        /// than something over the list (the favorites, the footer).
        func pressedRow(at point: NSPoint) -> SidebarPress? {
            guard let content = window?.contentView,
                  let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return nil }
            for table in ListHighlightRemover.RemoverView.nearestTables(from: self) where hit.isDescendant(of: table) {
                let row = table.row(at: table.convert(point, from: nil))
                guard row >= 0 else { return nil }
                return SidebarPress(point: point, row: table.convert(table.rect(ofRow: row), to: nil))
            }
            return nil
        }
    }
}

/// A press on a row of the sidebar's list, in the window's coordinates.
nonisolated struct SidebarPress: Equatable {
    let point: CGPoint
    let row: CGRect

    /// How far sideways a movement that left the row is put from the press: far enough for the
    /// list to take it as a drag rather than a click's wobble.
    static let nudge: CGFloat = 12
    /// How far the pointer really goes before it's a drag: a click on a row's edge can wobble out
    /// of the row.
    static let threshold: CGFloat = 5

    /// Where in the pressed row to say the pointer is while it's really at `location`, or nil when
    /// that's in the row already.
    func place(for location: CGPoint) -> CGPoint? {
        // The table counts a row's far edges as the row's, which `contains` doesn't.
        guard location.x < row.minX || location.x > row.maxX || location.y < row.minY || location.y > row.maxY else { return nil }
        guard hypot(location.x - point.x, location.y - point.y) >= Self.threshold else { return point }
        let wantsRight = location.x >= point.x
        let fitsRight = point.x + Self.nudge < row.maxX, fitsLeft = point.x - Self.nudge > row.minX
        let isRight = wantsRight ? fitsRight || !fitsLeft : !fitsLeft
        return CGPoint(x: point.x + (isRight ? Self.nudge : -Self.nudge), y: point.y)
    }
}
#endif
