#if os(macOS)
import AppKit
import AxoCore
import AxoWeb
import AxoWebTestSupport
import SwiftUI
import Testing
@testable import AxoUI

/// The docked sidebar shows whenever the split view says it does, also when AppKit leaves the
/// view around it hidden (`SidebarRepair`). Each test has a window of its own, off screen.
@MainActor @Suite(.serialized) struct SidebarRepairTests {
    @MainActor private struct Browser {
        let model: BrowserModel
        let window: NSWindow
        let split: NSSplitViewController
        let sidebar: NSSplitViewItem

        var isDrawn: Bool {
            let isHidden = sidebar.viewController.view.isHiddenOrHasHiddenAncestor
            return !sidebar.isCollapsed && !isHidden
        }
    }

    private func makeBrowser() async throws -> Browser {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(engine: FakeEngine()))
        model.announce = { _ in }
        let settings = try #require(UserDefaults(suiteName: "SidebarRepairTests"))
        settings.removePersistentDomain(forName: "SidebarRepairTests")
        let frame = NSRect(x: -5000, y: -5000, width: 1024, height: 674)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: BrowserWindow(model: model).defaultAppStorage(settings))
        window.setFrame(frame, display: true)
        window.orderBack(nil)
        func split(in view: NSView?) -> NSSplitViewController? {
            guard let view else { return nil }
            if let found = (view as? NSSplitView)?.delegate as? NSSplitViewController { return found }
            return view.subviews.lazy.compactMap { split(in: $0) }.first
        }
        func hasRepair(_ view: NSView?) -> Bool {
            view.map { $0 is SidebarRepair.RepairView || $0.subviews.contains { hasRepair($0) } } ?? false
        }
        try await waitUntil { model.space != nil && split(in: window.contentView) != nil && hasRepair(window.contentView) }
        let controller = try #require(split(in: window.contentView))
        let item = try #require(controller.splitViewItems.first { $0.behavior == .sidebar })
        let browser = Browser(model: model, window: window, split: controller, sidebar: item)
        try await waitUntil { browser.isDrawn }
        return browser
    }

    /// Says it's shown, whatever its view does, until it's set again: how macOS 27.0 leaves the
    /// sidebar's item. Normally AppKit answers from whether the view around the sidebar is hidden,
    /// so the two can't be made to disagree on a real one.
    private final class StuckItem: NSSplitViewItem {
        private(set) var isStuck = false
        @objc func changeToStuck() {
            willChangeValue(for: \.isCollapsed)
            isStuck = true
            didChangeValue(for: \.isCollapsed)
        }
        private(set) var timesSet = 0
        /// Whether setting it changes nothing, as if it couldn't be put right.
        var staysStuck = false
        var changesFollow = false
        override var isCollapsed: Bool {
            get { isStuck ? false : super.isCollapsed }
            set {
                timesSet += 1
                if changesFollow { perform(#selector(changeToStuck), with: nil, afterDelay: 0.05) }
                if staysStuck { return }
                isStuck = false
                super.isCollapsed = newValue
            }
        }
    }

    /// A window with a split view whose sidebar holds only the repair.
    private func makeStuck() throws -> (window: NSWindow, split: NSSplitViewController, item: StuckItem, wrapper: NSView) {
        let sidebar = NSViewController(), page = NSViewController()
        sidebar.view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 400))
        page.view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        sidebar.view.addSubview(SidebarRepair.RepairView())
        let item = StuckItem(sidebarWithViewController: sidebar)
        let split = NSSplitViewController()
        split.addSplitViewItem(item)
        split.addSplitViewItem(NSSplitViewItem(viewController: page))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 800, height: 400),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        var wrapper = sidebar.view
        while let above = wrapper.superview, above !== split.splitView { wrapper = above }
        try #require(wrapper.superview === split.splitView && !item.isCollapsed && !sidebar.view.isHiddenOrHasHiddenAncestor)
        return (window, split, item, wrapper)
    }

    /// As in the bug: the view is hidden while the item says it's collapsed, and then only the
    /// item changes, so the repair hears of it from the item alone.
    @Test func aSidebarLeftHiddenShowsAgain() async throws {
        let (window, _, item, wrapper) = try makeStuck()
        defer { window.close() }
        wrapper.isHidden = true
        #expect(item.isCollapsed)
        // The check that hiding it started ends.
        try await Task.sleep(for: SidebarRepair.RepairView.settlingTime * 2)
        #expect(item.timesSet == 0)
        item.changeToStuck()
        #expect(!item.isCollapsed && item.viewController.view.isHiddenOrHasHiddenAncestor, "As macOS 27.0 leaves it")
        try await waitUntil { !item.viewController.view.isHiddenOrHasHiddenAncestor }
        #expect(!item.isCollapsed)
        #expect(item.timesSet == 2, "Hidden and shown once")
    }

    /// One that can't be shown isn't toggled forever, also when each try is followed by another
    /// change a moment later, as SwiftUI's are.
    @Test(arguments: [false, true]) func itStopsTryingWhenNothingHelps(changesFollow: Bool) async throws {
        let (window, _, item, wrapper) = try makeStuck()
        defer { window.close() }
        item.staysStuck = true
        item.changesFollow = changesFollow
        item.changeToStuck()
        wrapper.isHidden = true
        let most = SidebarRepair.RepairView.attempts * 2
        try await waitUntil { item.timesSet == most }
        try await Task.sleep(for: SidebarRepair.RepairView.settlingTime * 2)
        #expect(item.timesSet == most)
    }

    /// Hiding and showing the item in one turn, as the repair does, leaves a real window right:
    /// the sidebar on screen, and Axo knowing it is.
    @Test func theRepairsToggleLeavesTheWindowRight() async throws {
        let browser = try await makeBrowser()
        defer { browser.window.close() }
        for _ in 0..<3 {
            browser.sidebar.isCollapsed = true
            browser.sidebar.isCollapsed = false
            // Time for SwiftUI's own, later changes.
            try await Task.sleep(for: .milliseconds(700))
            #expect(browser.isDrawn && browser.model.isDockedSidebarShown)
        }
    }

    /// Hidden on purpose, it stays hidden, and showing it again still works.
    @Test func aCollapsedSidebarStaysHidden() async throws {
        let browser = try await makeBrowser()
        defer { browser.window.close() }
        browser.split.toggleSidebar(nil)
        try await waitUntil { browser.sidebar.isCollapsed && !browser.model.isDockedSidebarShown }
        // Longer than the repair waits.
        try await Task.sleep(for: SidebarRepair.RepairView.settlingTime * 2)
        #expect(browser.sidebar.isCollapsed)
        browser.split.toggleSidebar(nil)
        try await waitUntil { browser.isDrawn && browser.model.isDockedSidebarShown }
    }
}
#endif
