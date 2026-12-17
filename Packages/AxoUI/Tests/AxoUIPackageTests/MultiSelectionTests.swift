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

    @Test func oneRowIsTheOrdinarySelection() async throws {
        let a = try await open("a")
        try await open("b")
        model.setSidebarSelection([.tab(a)])
        #expect(!model.hasMultipleSelection)
        #expect(model.selectedTabID == a)
        #expect(model.sidebarSelection == [.tab(a)])
    }

    @Test func addingARowShowsItAndKeepsBoth() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await open("c")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b)])
        #expect(model.hasMultipleSelection)
        #expect(model.selectedTabID == b, "The row just added shows")
        #expect(model.sidebarSelection == [.tab(a), .tab(b)])
        #expect(model.selectedRowTabs.map(\.id) == [a, b], "In sidebar order")
        #expect(recorder.messages.last == "2 tabs selected")
    }

    @Test func removingTheRowShowingShowsTheFirstLeft() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b), .tab(c)])
        #expect(model.selectedTabID == c, "⇧-click: the far end of the range shows")
        model.setSidebarSelection([.tab(a), .tab(b)])
        #expect(model.selectedTabID == a, "The first left in sidebar order")
        #expect(model.multiSelection == [.tab(a), .tab(b)])
    }

    @Test func foldersDontJoinSeveralRows() async throws {
        let a = try await open("a")
        let b = try await open("b")
        model.setSidebarSelection([.tab(a), .tab(b), .folder(UUID())])
        #expect(model.multiSelection == [.tab(a), .tab(b)])
    }

    @Test func choosingAnythingElseGoesBackToOneRow() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.setSidebarSelection([.tab(a), .tab(b)])
        model.select(c)
        #expect(!model.hasMultipleSelection && model.selectedTabID == c)
    }

    @Test func escapeOrAPlainClickGoesBackToOneRow() async throws {
        let a = try await open("a")
        let b = try await open("b")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b)])
        model.collapseMultipleSelection()
        #expect(!model.hasMultipleSelection && model.selectedTabID == b)
        #expect(recorder.messages.last == "1 tab selected")
        model.setSidebarSelection([.tab(a), .tab(b)])
        model.setSidebarSelection([.tab(a)])
        #expect(!model.hasMultipleSelection && model.selectedTabID == a)
        #expect(recorder.messages.last == "1 tab selected")
    }

    @Test func closingSeveralUndoesTogether() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b)])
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
        try await open("c")
        model.setSidebarSelection([.tab(a), .tab(b)])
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
        model.setSidebarSelection([.tab(a), .tab(b)])
        await model.moveSelectedTabs(toSpace: work.id)
        #expect(paths == ["c"])
        #expect(model.pageNotice?.message == "Moved 2 tabs to Work")
        await model.undoNotice()
        try await waitUntil { paths == ["a", "b", "c"] }
    }

    @Test func closingWithAPinnedRowShowingKeepsItShowing() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        await model.setPinned(true, tabID: a)
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b)])
        model.select(a)
        model.isExtendingSelection = true
        model.setSidebarSelection([.tab(a), .tab(b)])
        model.isExtendingSelection = false
        await model.closeSelectedTabs()
        #expect(paths == ["c"])
        #expect(model.tabs.contains { $0.id == a && $0.isPinned }, "A pinned row unloads, staying pinned")
        _ = c
    }

    @Test func movingSeveralToAFolderPostsOneNotice() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await open("c")
        model.setSidebarSelection([.tab(a), .tab(b)])
        await model.moveSelectedTabs(toFolder: nil)
        #expect(model.pageNotice?.message == "Moved 2 tabs to Pinned")
        #expect(Set(model.tabs.filter(\.isPinned).map(\.id)) == [a, b])
    }

    @Test func closedRowsDropOut() async throws {
        let a = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.select(a)
        model.setSidebarSelection([.tab(a), .tab(b), .tab(c)])
        let showing = try #require(model.selectedTabID)
        let others = [a, b, c].filter { $0 != showing }
        #expect(showing == c)
        await model.closeTab(others[0], byPerson: false)
        #expect(model.multiSelection == [.tab(showing), .tab(others[1])])
        await model.closeTab(others[1], byPerson: false)
        #expect(!model.hasMultipleSelection, "One row left is the ordinary selection")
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
}
