import AxoCore
import AxoWebTestSupport
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// Choosing several sidebar rows at once (#79).
@MainActor
struct MultiSelectionTests {
    let engine = FakeEngine()
    let model: BrowserModel
    private let recorder = Recorder()

    @MainActor final class Recorder { var messages: [String] = [] }

    init() async throws {
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        model = BrowserModel(store: try TabStore.makeInMemory(), pool: pool)
        let recorder = recorder
        model.announce = { recorder.messages.append($0) }
        await model.start()
    }

    @discardableResult
    private func open(_ path: String) async throws -> AxoCore.Tab.ID {
        let url = URL(string: "https://example.com/\(path)")!
        await model.openTab(url: url)
        let id = try #require(model.selectedTabID)
        (model.pool.livePage(for: id) as? FakePage)?.navigate(to: url, title: path)
        try await waitUntil { model.tabs.first { $0.id == id }?.title == path }
        return id
    }

    private var paths: [String] { model.tabs.filter { !$0.isPinned }.map(\.url.lastPathComponent) }

    /// A ⌘-click: the list's set is the row showing plus the one clicked.
    private func commandClick(_ id: AxoCore.Tab.ID) {
        var items = model.sidebarSelection
        if items.contains(.tab(id)) { items.remove(.tab(id)) } else { items.insert(.tab(id)) }
        model.setSidebarSelection(items, extending: true)
    }

    @Test func aPlainClickIsTheOrdinarySelection() async throws {
        let a = try await open("a")
        try await open("b")
        model.setSidebarSelection([.tab(a)])
        #expect(!model.hasMultipleSelection)
        #expect(model.selectedTabID == a)
        #expect(model.sidebarSelection == [.tab(a)])
    }

    @Test func aFirstCommandClickChoosesOnlyTheRowClickedAndKeepsThePageShowing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        #expect(model.multiSelection == [.tab(b)], "The tab showing isn't chosen with it")
        #expect(model.selectedTabID == a, "The tab showing stays")
        #expect(recorder.messages.last == "1 tab chosen")
        commandClick(c)
        #expect(model.multiSelection == [.tab(b), .tab(c)])
        #expect(model.selectedTabID == a)
        #expect(model.selectedRowTabs.map(\.id) == [b, c], "In sidebar order")
        #expect(recorder.messages.last == "2 tabs chosen")
        commandClick(b)
        #expect(model.multiSelection == [.tab(c)], "⌘-click again takes a row out")
        commandClick(c)
        #expect(!model.hasMultipleSelection, "Nothing chosen: back to the tab showing")
        #expect(model.selectedTabID == a)
    }

    @Test func aShiftClickChoosesTheRangeFromTheRowShowing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b), .tab(c)], extending: true, isRange: true)
        #expect(model.multiSelection == [.tab(a), .tab(b), .tab(c)])
        #expect(model.selectedTabID == a)
    }

    @Test func foldersArentChosen() async throws {
        let a = try await open("a")
        let b = try await open("b")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b), .folder(UUID())], extending: true)
        #expect(model.multiSelection == [.tab(b)])
    }

    @Test func choosingAnythingElseStopsChoosing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        model.select(c)
        #expect(!model.hasMultipleSelection && model.selectedTabID == c)
    }

    @Test func escapeOrAPlainClickStopsChoosing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        model.collapseMultipleSelection()
        #expect(!model.hasMultipleSelection && model.selectedTabID == a)
        #expect(recorder.messages.last == "Stopped choosing tabs")
        commandClick(b)
        model.setSidebarSelection([.tab(c)])
        #expect(!model.hasMultipleSelection && model.selectedTabID == c)
        #expect(recorder.messages.last == "Stopped choosing tabs")
    }

    @Test func closingSeveralUndoesTogether() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        commandClick(a)
        await model.closeSelectedTabs()
        #expect(paths == ["c"])
        #expect(model.selectedTabID == c)
        #expect(!model.hasMultipleSelection)
        #expect(model.pageNotice?.message == "Closed 2 tabs")
        await model.undoNotice()
        try await waitUntil { Set(paths) == ["a", "b", "c"] }
    }

    @Test func pinningSeveralPinsAllThenUnpinsAll() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(c)
        commandClick(a)
        commandClick(b)
        await model.togglePinSelectedTabs()
        let pinned = Set(model.tabs.filter(\.isPinned).map(\.id))
        #expect(pinned == [a, b])
        #expect(model.hasMultipleSelection, "They stay chosen")
        await model.togglePinSelectedTabs()
        #expect(model.tabs.allSatisfy { !$0.isPinned })
    }

    @Test func movingSeveralToASpaceUndoesTogether() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await open("c")
        let home = try #require(model.space)
        await model.createSpace(name: "Work")
        await model.selectSpace(home.id)
        let work = try #require(model.spacesToMoveTabsTo.first)
        model.select(a)
        commandClick(b)
        commandClick(a)
        await model.moveSelectedTabs(toSpace: work.id)
        #expect(paths == ["c"])
        #expect(model.pageNotice?.message == "Moved 2 tabs to Work")
        await model.undoNotice()
        try await waitUntil { paths == ["a", "b", "c"] }
    }

    @Test func closingWithAPinnedRowShowingKeepsItShowing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await open("c")
        await model.setPinned(true, tabID: a)
        model.select(a)
        commandClick(b)
        commandClick(a)
        await model.closeSelectedTabs()
        #expect(paths == ["c"])
        #expect(model.tabs.contains { $0.id == a && $0.isPinned }, "A pinned row unloads, staying pinned")
        #expect(model.selectedTabID == a)
    }

    @Test func closingChosenRowsKeepsThePageShowing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        commandClick(c)
        await model.closeSelectedTabs()
        #expect(paths == ["a"])
        #expect(model.selectedTabID == a)
    }

    @Test func movingSeveralToAFolderPostsOneNotice() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(c)
        commandClick(a)
        commandClick(b)
        await model.moveSelectedTabs(toFolder: nil)
        #expect(model.pageNotice?.message == "Moved 2 tabs to Pinned")
        #expect(Set(model.tabs.filter(\.isPinned).map(\.id)) == [a, b])
    }

    @Test func closedRowsDropOut() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        commandClick(b)
        commandClick(c)
        await model.closeTab(b, byPerson: false)
        #expect(model.multiSelection == [.tab(c)])
        await model.closeTab(c, byPerson: false)
        #expect(!model.hasMultipleSelection)
    }

    /// A chosen row is filled in the outline's color, more than hovering fills a row, so the
    /// rows chosen stand out (#79).
    @Test func chosenRowsAreFilledMoreThanHoveredOnes() {
        let chosen = SidebarRowBackground.level(isHovering: false, isChosen: true)
        #expect(chosen == SidebarFill.level(.rowOutline))
        #expect(chosen > SidebarRowBackground.level(isHovering: true))
        #expect(SidebarRowBackground.level(isHovering: true, isChosen: true) == chosen)
        #expect(SidebarRowBackground.level(isHovering: false, isChosen: false) == 0)
    }

    /// After switching tabs, a ⌘-click chooses only the row clicked, whatever the list's own set
    /// still holds; ⇧-click chooses from the row showing.
    @Test func aRowsOwnClickChoosesItAfterSwitchingTabs() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        model.select(b)
        model.toggleChosen(c)
        #expect(model.multiSelection == [.tab(c)])
        #expect(model.selectedTabID == b)
        model.toggleChosen(b)
        #expect(model.multiSelection == [.tab(b), .tab(c)], "The tab showing only by a click of its own")
        model.toggleChosen(c)
        model.toggleChosen(b)
        #expect(!model.hasMultipleSelection)
        model.chooseRange(to: a)
        #expect(model.multiSelection == [.tab(a), .tab(b)])
        #expect(model.selectedTabID == b)
    }
}
