#if os(macOS)
import AppKit
import AxoCore
import Testing
@testable import AxoUI
@testable import AxoWeb

/// The page's split drop layer handing drags that aren't its own to the view under it.
@MainActor
struct PageSplitDropViewTests {
    /// A view that takes drags but has no `draggingEnded`, as AppKit's plain view doesn't.
    private final class Beneath: NSView {
        var entered = 0, exited = 0
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { exited += 1 }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            entered += 1
            return .copy
        }
        // AppKit's own asks the drag for something only a real one has.
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    }

    /// `draggingEnded` is optional, and a plain view doesn't have it: calling it crashed
    /// Axo when a favorite's drag over the floating sidebar, which is over the page, ended.
    @Test func aDragOverAViewWithoutDraggingEndedEndsSafely() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        let beneath = Beneath(frame: content.bounds)
        beneath.registerForDraggedTypes([.string])
        let catcher = PageSplitDrop.CatcherView(frame: content.bounds)
        content.addSubview(beneath)
        content.addSubview(catcher)

        let drag = FakeDrag.carrying(UUID().uuidString)
        drag.draggingLocation = NSPoint(x: 20, y: 20)
        #expect(catcher.draggingEntered(drag) == .copy)
        #expect(beneath.entered == 1)
        #expect(catcher.draggingUpdated(drag) == .copy)
        #expect(catcher.wantsPeriodicDraggingUpdates())
        _ = catcher.prepareForDragOperation(drag)
        _ = catcher.performDragOperation(drag)
        catcher.concludeDragOperation(drag)
        catcher.draggingEnded(drag)

        #expect(catcher.draggingEntered(drag) == .copy)
        catcher.draggingExited(drag)
        catcher.draggingEnded(drag)
        #expect(beneath.exited == 1)
    }

    /// Over the floating sidebar, which is over the page, a tab's row belongs to the sidebar:
    /// it makes no split there, and does once it's past the sidebar's edge.
    @Test func aRowOverTheFloatingSidebarMakesNoSplit() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
        await model.openTab(url: URL(string: "http://127.0.0.1:9/row")!)
        let row = try #require(model.selectedTabID)
        await model.openTab(url: URL(string: "http://127.0.0.1:9/shown")!)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        let sidebar = Beneath(frame: NSRect(x: 0, y: 0, width: 276, height: 200))
        sidebar.registerForDraggedTypes([.string])
        let catcher = PageSplitDrop.CatcherView(frame: content.bounds)
        content.addSubview(sidebar)
        content.addSubview(catcher)
        catcher.model = model
        var side: PageSplitDropSide?
        catcher.onSideChange = { side = $0 }

        let drag = FakeDrag.carrying("tab:\(row)")
        drag.draggingLocation = NSPoint(x: 100, y: 20)
        #expect(catcher.draggingEntered(drag) == .move)
        #expect(side == .leading, "With no floating sidebar, that's the page's left third")
        model.isFloatingSidebarShown = true
        #expect(catcher.draggingUpdated(drag) == .copy, "The sidebar's answer")
        #expect(side == nil && sidebar.entered == 1)
        drag.draggingLocation = NSPoint(x: 300, y: 20)
        #expect(catcher.draggingUpdated(drag) == .move)
        #expect(side == .leading && sidebar.exited == 1)
        catcher.draggingEnded(drag)
    }
}
#endif
