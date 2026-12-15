#if os(macOS)
import AppKit
import AxoCore
import AxoWeb
import AxoWebTestSupport
import SwiftUI
import Testing
@testable import AxoUI

/// Opening and closing folders from the sidebar's own list (its caret and the arrow keys), in a
/// real window off screen: a collapsed folder keeping a loaded tab in sight is open as far as the
/// list knows, so what the list asks for isn't what the folder should do.
@MainActor
struct FolderDisclosureTests {
    @MainActor
    private struct Sidebar {
        let model: BrowserModel
        let window: NSWindow
        let list: NSOutlineView

        /// A folder, in order: the only rows that open, but for the empty last one.
        func folderItem(_ index: Int = 0) -> Any? {
            (0..<list.numberOfRows - 1).map { list.item(atRow: $0) }
                .filter { list.isExpandable($0) }.dropFirst(index).first ?? nil
        }

        func press(_ key: Int, code: UInt16) throws {
            let text = String(UnicodeScalar(key)!)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
            // Through the window, so SwiftUI's own key presses get it as they would in use.
            window.makeKey()
            window.makeFirstResponder(list)
            window.sendEvent(event)
        }
    }

    private func makeSidebar() async throws -> Sidebar {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(engine: FakeEngine()))
        model.announce = { _ in }
        await model.start()
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 280, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: SidebarView(model: model).frame(width: 280, height: 700))
        window.contentView = content
        window.orderBack(nil)
        func outline(in view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(outline(in:)).first
        }
        try await waitUntil { outline(in: content) != nil }
        return Sidebar(model: model, window: window, list: try #require(outline(in: content)))
    }

    /// Time for a change that shouldn't come.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

    @Test func theArrowKeysOpenAndCloseAFolderKeepingATab() async throws {
        let sidebar = try await makeSidebar()
        defer { sidebar.window.close() }
        let model = sidebar.model
        let tab = try #require(await model.openTab(url: URL(string: "https://a.example/")!))
        await model.createFolder(named: "Box", moving: .tab(tab))
        let folder = try #require(model.folders.first).id
        func isExpanded() -> Bool? { model.folders.first { $0.id == folder }?.isExpanded }
        await model.setFolderExpanded(false, id: folder)
        model.selectSidebarItem(.folder(folder))
        try await waitUntil { isExpanded() == false && sidebar.list.isItemExpanded(sidebar.folderItem()) && sidebar.list.selectedRow >= 0 }

        for _ in 0..<3 {
            try sidebar.press(NSLeftArrowFunctionKey, code: 123)
            try await settle()
            #expect(isExpanded() == false, "Left never opens it")
        }
        try sidebar.press(NSRightArrowFunctionKey, code: 124)
        try await waitUntil { isExpanded() == true }
        try await settle()
        try sidebar.press(NSLeftArrowFunctionKey, code: 123)
        try await waitUntil { isExpanded() == false }
    }

    /// An ⌥-click on a caret closes a folder and every one inside it.
    @Test func closingAFolderWithThoseInsideOpensNone() async throws {
        let sidebar = try await makeSidebar()
        defer { sidebar.window.close() }
        let model = sidebar.model
        let tab = try #require(await model.openTab(url: URL(string: "https://a.example/")!))
        await model.createFolder(named: "Outer")
        let outer = try #require(model.folders.first).id
        await model.createFolder(named: "Inner", parent: outer, moving: .tab(tab))
        let inner = try #require(model.folders.first { $0.name == "Inner" }).id
        await model.setFolderExpanded(true, id: outer)
        await model.setFolderExpanded(false, id: inner)
        try await waitUntil { sidebar.folderItem(1) != nil && sidebar.list.isItemExpanded(sidebar.folderItem(1)) }

        sidebar.list.collapseItem(sidebar.folderItem(), collapseChildren: true)
        try await waitUntil { model.folders.first { $0.id == outer }?.isExpanded == false }
        try await settle()
        #expect(model.folders.first { $0.id == inner }?.isExpanded == false)
    }

    @Test func onlyAPlainClickOpensAFolderKeepingTabs() {
        #expect(FolderDisclosure.answer(to: false, keepsTabs: true, isPlainClick: true) == true)
        #expect(FolderDisclosure.answer(to: false, keepsTabs: true, isPlainClick: false) == nil)
        #expect(FolderDisclosure.answer(to: false, keepsTabs: false, isPlainClick: false) == false)
        #expect(FolderDisclosure.answer(to: true, keepsTabs: false, isPlainClick: false) == true)
    }

    /// A split stays in sight for any of its panes, and a tab nested two collapsed folders deep
    /// stays too.
    @Test func splitsAndNestedTabsStayInSight() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(engine: FakeEngine()))
        let leader = AxoCore.Tab.ID(), pane = AxoCore.Tab.ID()
        await model.start()
        let a = try #require(await model.openTab(url: URL(string: "https://a.example/")!))
        await model.createFolder(named: "Outer")
        let outer = try #require(model.folders.first).id
        await model.createFolder(named: "Inner", parent: outer, moving: .tab(a))
        try await waitUntil { model.pinnedTabs.count == 1 && model.folders.count == 2 }
        #expect(KeptPinnedTabs.tabs(in: model.pinnedTree, model: model, splitPanes: [:], selectedTabID: nil).map(\.id) == [a])
        await model.closeTab(a)
        #expect(KeptPinnedTabs.tabs(in: model.pinnedTree, model: model, splitPanes: [:], selectedTabID: pane).isEmpty)
        var tab = try #require(model.pinnedTabs.first), other = tab
        tab.id = leader
        other.id = pane
        #expect(model.staysWhenCollapsed(tab, panes: [tab, other], selected: pane), "The other pane is showing")
        #expect(!model.staysWhenCollapsed(tab, panes: [tab], selected: pane))
    }
}
#endif
