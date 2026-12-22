#if os(macOS)
import AppKit
#endif
import AxoCore
import AxoWeb
import AxoWebTestSupport
import Foundation
import Testing
@testable import AxoUI

/// Everything the sidebar's mouse gestures and context menus do also works from the keyboard
/// (and VoiceOver), and important changes are announced.
@MainActor
struct KeyboardAccessTests {
    let store: TabStore
    let model: BrowserModel
    let directory: URL
    /// What the model announced to VoiceOver, in order.
    let announcements = Announcements()

    final class Announcements {
        var messages: [String] = []
    }

    init() async throws {
        store = try TabStore.makeInMemory()
        model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        directory = FileManager.default.temporaryDirectory
            .appending(path: "AxoKeyboardTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await model.start()
        let announcements = announcements
        model.announce = { announcements.messages.append($0) }
    }

    /// Adds a tab that already has its title (so tests don't wait for pages to load) and,
    /// unless `select` is false, selects it.
    private func open(_ name: String, select: Bool = true) async throws -> AxoCore.Tab {
        let url = directory.appending(path: "\(name).html")
        try "<title>\(name)</title>".write(to: url, atomically: true, encoding: .utf8)
        let space = try #require(model.space)
        let tab = try await store.openTab(url: url, title: name, in: space.id)
        try await waitUntil { model.tabs.contains { $0.id == tab.id } }
        if select { model.select(tab.id) }
        return tab
    }

    private func name(_ id: AxoCore.Tab.ID?) -> String? {
        model.tabs.first { $0.id == id }?.url.deletingPathExtension().lastPathComponent
    }

    private func names(_ tabs: [AxoCore.Tab]) -> [String] {
        tabs.map { $0.url.deletingPathExtension().lastPathComponent }
    }

    // MARK: Page focus

    #if os(macOS)
    /// A page that isn't in the window yet when focus is asked for (a tab clicked whose page is
    /// made or woken, and mounted on SwiftUI's next update) gets focus once it's there.
    ///
    /// On a fake engine: with a real WebKit page loading under the parallel suite, this failed now
    /// and then in CI (the cause wasn't pinned down; if it fails again, its message says where
    /// focus went, what was selected, and whether the page was covered).
    @Test func aPageGetsFocusOnceItsInTheWindow() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(engine: FakeEngine()))
        model.announce = { _ in }
        await model.start()
        let tabID = try #require(await model.openTab(url: URL(string: "https://example.com/")!))
        #expect(model.selectedTabID == tabID)
        let view = try #require(model.pool.livePage(for: tabID)?.view)
        #expect(view.window == nil, "Not mounted yet")
        // The suite shares the main thread, so the wait is long here; the window comes at once.
        model.pageFocusWaitLimit = .seconds(30)
        model.focusPage()
        for _ in 0..<5 { await Task.yield() }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        func focused() -> Bool { (window.firstResponder as? NSView).map { $0 === view || $0.isDescendant(of: view) } == true }
        let deadline = ContinuousClock.now + .seconds(30)
        while !focused(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(focused(), """
            Focus went to \(String(describing: window.firstResponder)); \
            selected \(String(describing: model.selectedTabID)) (the tab \(tabID)), \
            covered \(model.pool.state(for: tabID)?.isCovered ?? false)
            """)
    }

    /// Only a click on a row hands keyboard focus to the page; the arrow keys, VoiceOver, and
    /// SwiftUI's own selection updates don't.
    @Test func onlyAClickOnARowFocusesThePage() {
        #expect(SidebarClick.isClick(.leftMouseDown))
        #expect(SidebarClick.isClick(.leftMouseUp))
        #expect(!SidebarClick.isClick(.keyDown), "The arrow keys")
        #expect(!SidebarClick.isClick(nil), "No event: VoiceOver's action, or SwiftUI writing back")
        #expect(!SidebarClick.isClick(.rightMouseDown), "A context menu")
    }

    /// Asking a key press for its click count raises an exception.
    @Test func onlyClicksAreCounted() throws {
        let click = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 100, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 2, pressure: 0)
        #expect(SidebarClick.count(of: click, now: 100.1) == 2)
        #expect(SidebarClick.count(of: click, now: 102) == nil, "The last event still, when VoiceOver presses later")
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 100, windowNumber: 0,
                                   context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
        #expect(SidebarClick.count(of: try #require(key), now: 100) == nil)
        #expect(SidebarClick.count(of: nil) == nil)
    }
    #endif

    // MARK: Selection

    @Test func foldersCanBeSelectedWhileTheTabKeepsShowing() async throws {
        let tab = try await open("one")
        await model.createFolder(named: "Work")
        let folder = try #require(model.folders.first)

        model.selectSidebarItem(.folder(folder.id))
        #expect(model.selectedSidebarItem == .folder(folder.id))
        #expect(model.selectedFolder == folder)
        #expect(model.selectedTabID == tab.id, "The page stays on screen")

        model.selectSidebarItem(.tab(tab.id))
        #expect(model.selectedFolderID == nil)
        #expect(model.selectedSidebarItem == .tab(tab.id))
    }

    @Test func nextAndPreviousTabFollowTheSidebarAndSkipCollapsedFolders() async throws {
        let a = try await open("a"), b = try await open("b"), c = try await open("c"), d = try await open("d")
        await model.setPinned(true, tabID: a.id)
        await model.createFolder(named: "Closed", moving: .tab(b.id))
        let closed = try #require(model.folders.first)
        await model.setFolderExpanded(false, id: closed.id)
        model.select(d.id)
        #expect(model.visibleTabOrder.map(name) == ["a", "b", "c", "d"], "A loaded tab stays in sight")
        await model.closeTab(b.id) // Pinned, so it unloads.
        #expect(model.visibleTabOrder.map(name) == ["a", "c", "d"])

        model.select(c.id)
        model.selectTab(offsetBy: 1)
        #expect(name(model.selectedTabID) == "d")
        model.selectTab(offsetBy: 1)
        #expect(name(model.selectedTabID) == "a", "Wraps around")
        model.selectTab(offsetBy: -1)
        #expect(name(model.selectedTabID) == "d")
        _ = d
    }

    /// The Space's name hides its pinned tabs and shows them again, telling VoiceOver; another
    /// Space's are untouched. The tab order keeps them, so ⌃Tab and the tab chosen after closing
    /// one still reach them.
    @Test func hidingPinnedTabsKeepsThemInTheOrder() async throws {
        let a = try await open("a"), b = try await open("b")
        await model.setPinned(true, tabID: a.id)
        let space = try #require(model.space)

        model.togglePinnedCollapsed(space.id)
        #expect(model.isPinnedCollapsed(space.id))
        #expect(announcements.messages.last == "Pinned tabs hidden")
        #expect(!model.isPinnedCollapsed(UUID()), "Only that Space's are hidden")
        #expect(model.visibleTabOrder.map(name) == ["a", "b"])

        model.togglePinnedCollapsed(space.id)
        #expect(!model.isPinnedCollapsed(space.id))
        #expect(announcements.messages.last == "Pinned tabs shown")
        _ = b
    }

    /// With nothing pinned there's nothing to hide, so a tab pinned later doesn't vanish.
    @Test func aSpaceWithNothingPinnedHidesNothing() async throws {
        let a = try await open("a")
        let space = try #require(model.space)
        model.togglePinnedCollapsed(space.id)
        #expect(!model.isPinnedCollapsed(space.id))
        #expect(announcements.messages.isEmpty || announcements.messages.last != "Pinned tabs hidden")
        _ = a
    }

    /// A collapsed folder, or a Space hiding its pinned tabs, keeps the tab showing and the ones
    /// with a loaded page in sight, in order and whatever folder they're in, as in Arc.
    @Test func activeAndLoadedTabsStayInSightWhenCollapsed() async throws {
        let a = try await open("a"), b = try await open("b"), c = try await open("c")
        await model.setPinned(true, tabID: a.id)
        await model.createFolder(named: "Box", moving: .tab(b.id))
        await model.move(.tab(c.id), toFolder: try #require(model.folders.first).id)
        try await waitUntil { model.pinnedTabs.count == 3 }
        func kept(selected: AxoCore.Tab.ID?) -> [String] {
            KeptPinnedTabs.tabs(in: model.pinnedTree, model: model, splitPanes: [:], selectedTabID: selected)
                .compactMap { name($0.id) }
        }
        #expect(kept(selected: c.id) == ["a", "b", "c"], "All are loaded")
        await model.closeTab(a.id)
        await model.closeTab(b.id)
        #expect(kept(selected: c.id) == ["c"], "Unloaded ones go")
        #expect(kept(selected: a.id) == ["a", "c"], "The tab showing stays, loaded or not")
    }

    /// Pinning a tab shows the pinned tabs again, so the tab never goes out of sight. Selecting a
    /// hidden one leaves the rest hidden: its own row comes back.
    @Test func pinningATabShowsThemAndSelectingOneDoesNot() async throws {
        let a = try await open("a"), b = try await open("b"), c = try await open("c")
        await model.setPinned(true, tabID: a.id)
        let space = try #require(model.space)

        model.togglePinnedCollapsed(space.id)
        await model.setPinned(true, tabID: b.id)
        #expect(!model.isPinnedCollapsed(space.id), "Pinning shows them")

        model.select(c.id)
        model.togglePinnedCollapsed(space.id)
        model.select(a.id)
        #expect(model.isPinnedCollapsed(space.id), "Selecting a hidden one doesn't show the rest")
        let tab = try #require(model.tabs.first { $0.id == a.id })
        #expect(model.staysWhenCollapsed(tab, panes: nil, selected: model.selectedTabID), "Its own row shows")

        model.select(c.id)
        #expect(model.isPinnedCollapsed(space.id), "Selecting another tab leaves them hidden")
    }

    /// Pinning by any other way (here Move to Folder, which pins an unpinned tab) shows hidden
    /// pinned tabs too, since the model notices what's newly pinned rather than each path.
    @Test func pinningByAnyPathShowsHiddenPinnedTabs() async throws {
        let a = try await open("a"), b = try await open("b")
        await model.setPinned(true, tabID: a.id)
        let space = try #require(model.space)
        model.togglePinnedCollapsed(space.id)
        await model.move(.tab(b.id), toFolder: nil)
        try await waitUntil { model.tabs.first { $0.id == b.id }?.isPinned == true }
        #expect(!model.isPinnedCollapsed(space.id), "The newly pinned tab isn't hidden")
    }

    /// Unpinning the last pinned tab of a hidden section leaves nothing hidden, so a tab pinned
    /// later starts in sight.
    @Test func unpinningTheLastPinnedTabEndsHiding() async throws {
        let a = try await open("a"), b = try await open("b")
        await model.setPinned(true, tabID: a.id)
        let space = try #require(model.space)
        model.togglePinnedCollapsed(space.id)
        await model.setPinned(false, tabID: a.id)
        try await waitUntil { model.pinnedTree.isEmpty }
        #expect(!model.isPinnedCollapsed(space.id))
        _ = b
    }

    /// Switching Spaces and back keeps a Space's pinned tabs hidden: the other Space's rows
    /// aren't something newly pinned.
    @Test func hiddenPinnedTabsStayHiddenAcrossSpaceSwitches() async throws {
        let a = try await open("a"), c = try await open("c")
        await model.setPinned(true, tabID: a.id)
        let space = try #require(model.space)
        // The Space comes back to an unpinned tab: selecting a hidden pinned one would show them.
        model.select(c.id)
        model.togglePinnedCollapsed(space.id)
        await model.createSpace(name: "Other")
        try await waitUntil { model.space?.id != space.id }
        let other = try #require(model.space)
        let b = try await open("b")
        await model.setPinned(true, tabID: b.id)
        await model.selectSpace(space.id)
        try await waitUntil { model.space?.id == space.id && model.tabs.contains { $0.id == a.id } }
        #expect(model.isPinnedCollapsed(space.id))
        _ = other
    }

    // MARK: Acting on the selection

    @Test func pinningTheSelectedTabToggles() async throws {
        let tab = try await open("Mail")
        await model.togglePinSelectedTab()
        #expect(model.tabs.first { $0.id == tab.id }?.isPinned == true)
        await model.togglePinSelectedTab()
        #expect(model.tabs.first { $0.id == tab.id }?.isPinned == false)
    }

    @Test func pinningIsAnnounced() async throws {
        // Not selected, so no page load changes the title mid-test.
        let tab = try await open("Mail", select: false)
        await model.setPinned(true, tabID: tab.id)
        await model.setPinned(false, tabID: tab.id)
        #expect(announcements.messages == ["Pinned Mail", "Unpinned Mail"])
    }

    @Test func movingUpAndDownReordersWithinTheLevel() async throws {
        _ = try await open("a")
        _ = try await open("b")
        let c = try await open("c")
        #expect(model.canMoveSelectedItem(by: -1) && !model.canMoveSelectedItem(by: 1))

        await model.moveSelectedItem(by: -1)
        #expect(names(model.unpinnedTabs) == ["a", "c", "b"])
        await model.moveSelectedItem(by: -1)
        #expect(names(model.unpinnedTabs) == ["c", "a", "b"])
        #expect(!model.canMoveSelectedItem(by: -1))
        await model.moveSelectedItem(by: 1)
        #expect(names(model.unpinnedTabs) == ["a", "c", "b"])
        #expect(model.selectedTabID == c.id)
        #expect(announcements.messages.suffix(3) == ["Moved up", "Moved up", "Moved down"])
    }

    @Test func pinnedTabsAndFoldersMoveWithinTheirLevel() async throws {
        let a = try await open("a")
        await model.setPinned(true, tabID: a.id)
        await model.createFolder(named: "Work")
        let work = try #require(model.folders.first)
        let topLevel = { PinnedNode.items(at: nil, in: model.pinnedTree) }
        #expect(topLevel() == [.tab(a.id), .folder(work.id)])

        model.selectSidebarItem(.folder(work.id))
        await model.moveSelectedItem(by: -1)
        #expect(topLevel() == [.folder(work.id), .tab(a.id)])
        #expect(model.selectedSidebarItem == .folder(work.id), "The folder stays selected")
    }

    @Test func theSelectionMovesIntoFoldersAndFoldersRenameAndDelete() async throws {
        let tab = try await open("Docs")
        await model.createFolder(named: "Work")
        let work = try #require(model.folders.first)

        model.select(tab.id)
        await model.moveSelectedItem(toFolder: work.id)
        #expect(model.tabs.first { $0.id == tab.id }?.folderID == work.id, "Moving into a folder pins the tab")
        #expect(announcements.messages.last == "Moved to Work")

        model.selectSidebarItem(.folder(work.id))
        model.renameSelectedFolder()
        #expect(model.namingRequest == .renameFolder(work))
        model.namingRequest = nil
        model.beginNewFolder()
        #expect(model.namingRequest == .newFolder(parent: work.id, moving: nil), "New Folder goes inside the selected folder")
        model.namingRequest = nil

        await model.deleteSelectedFolder()
        #expect(model.folders.isEmpty)
        #expect(model.selectedFolderID == nil)
        #expect(model.tabs.first { $0.id == tab.id }?.folderID == nil, "Its tab moves up a level")
        #expect(announcements.messages.last == "Deleted Work")
    }

    @Test func folderCommandsAreOnlyOfferedWithAFolderSelected() async throws {
        #expect(!model.availableActions.contains(.renameFolder))
        await model.createFolder(named: "Work")
        model.selectSidebarItem(.folder(try #require(model.folders.first).id))
        #expect(model.availableActions.contains(.renameFolder) && model.availableActions.contains(.deleteFolder))
    }

    // MARK: Spaces

    @Test func spacesCanBeRenamedAndDeletedFromCommands() async throws {
        model.beginDeleteSpace()
        #expect(model.spaceToDelete == nil, "The last Space can't be deleted")
        #expect(!model.availableActions.contains(.deleteSpace))

        await model.createSpace(name: "Work")
        model.beginRenameSpace()
        #expect(model.spaceToRename?.name == "Work")
        model.beginDeleteSpace()
        #expect(model.spaceToDelete?.name == "Work")

        await model.deleteSpace(try #require(model.spaceToDelete).id)
        #expect(announcements.messages.last == "Deleted Work")
    }

    // MARK: Announcements

    @Test func closingAndReopeningTabsIsAnnounced() async throws {
        let tab = try await open("Recipes", select: false)
        await model.closeTab(tab.id)
        await model.reopenLastClosedTab()
        #expect(announcements.messages == ["Closed Recipes", "Reopened Recipes"])
    }

    @Test func movingTheCommandBarHighlightSaysWhichRow() async throws {
        model.showCommandBar()
        model.setCommandQuery("downloads")
        model.moveCommandSelection(by: 1)
        let highlighted = model.commandResults[model.commandSelection]
        #expect(announcements.messages.last == "\(highlighted.title), \(highlighted.hint)")
    }

    @Test func findingNothingIsAnnouncedOnce() async throws {
        let url = directory.appending(path: "pond.html")
        try "<title>Pond</title><p>Axolotls live in lakes.</p>".write(to: url, atomically: true, encoding: .utf8)
        await model.openTab(url: url)
        try await waitUntil { model.selectedPage?.title == "Pond" && model.selectedPage?.isLoading == false }

        model.findText = "ocean"
        await model.findNext()
        await model.findNext()
        #expect(announcements.messages.filter { $0 == "No matches" }.count == 1)
    }
}
