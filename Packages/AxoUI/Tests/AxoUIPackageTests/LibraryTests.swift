import AxoCore
import Foundation
import Observation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// The Library: the area before the first Space.
@MainActor
struct LibraryTests {
    private func makeModel() async throws -> (BrowserModel, TabStore) {
        let store = try TabStore.makeInMemory()
        let model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        model.library.animates = { false }
        await model.start()
        return (model, store)
    }

    private func url(_ name: String) -> URL { URL(string: "http://127.0.0.1:9/\(name)")! }

    // MARK: Opening, closing, and the swipe

    @Test func itFollowsTheFingersAndSettles() {
        let library = LibraryState()
        library.animates = { false }
        library.drag(to: 0.4)
        #expect(library.progress == 0.4 && library.isPresented && !library.isOpen, "Not open until it lands")
        library.settle(open: false)
        #expect(library.progress == 0 && !library.isPresented)

        library.drag(to: 0.4)
        library.settle(open: true)
        #expect(library.progress == 1 && library.isPresented && library.isOpen)
        library.drag(to: 1.5)
        #expect(library.progress == 1)

        // Swiped most of the way out, then back.
        library.drag(to: 0.2)
        library.settle(open: true)
        #expect(library.progress == 1 && library.isOpen)
        library.drag(to: 0)
        library.settle(open: false)
        #expect(!library.isPresented && !library.isOpen)
    }

    /// Swiped in and all the way back out in one gesture: nothing is left over the sidebar.
    @Test func aSwipeBackAllTheWayLeavesNothing() {
        let library = LibraryState()
        library.drag(to: 0.5)
        library.drag(to: -0.2)
        #expect(library.progress == 0 && !library.isPresented)
    }

    /// A view that reads the progress as its change is announced (before it's stored) still hears
    /// of the new value.
    @Test func readingTheProgressMidChangeStillHearsOfIt() {
        let library = LibraryState()
        library.animates = { false }
        nonisolated(unsafe) var early: Double? // Read and written on the main actor only.
        nonisolated(unsafe) var heardAgain = false
        withObservationTracking { _ = library.progress } onChange: {
            MainActor.assumeIsolated {
                withObservationTracking { early = library.progress } onChange: { heardAgain = true }
            }
        }
        library.settle(open: true)
        #expect(early == 0, "Announced before it's stored")
        #expect(heardAgain)
        #expect(library.progress == 1)
    }

    @Test func itsWidthsLeaveThePageInView() {
        // Wider than the sidebar, so the page moves, by the difference.
        #expect(LibraryLayout.width(window: 1200, sidebar: 250) == 390)
        #expect(LibraryLayout.pageShift(window: 1200, sidebar: 250) == 140)
        #expect(LibraryLayout.width(window: 1600, sidebar: 400) == 448)
        // With no sidebar the page makes all the room.
        #expect(LibraryLayout.pageShift(window: 1200, sidebar: 0) == 390)
        // A narrow window keeps some of the page in view.
        #expect(LibraryLayout.width(window: 420, sidebar: 0) == 340)
        #expect(LibraryLayout.pageShift(window: 300, sidebar: 250) == 0)
        // The Spaces board takes all but a sliver of the page.
        #expect(LibraryLayout.width(window: 1200, sidebar: 250, section: .spaces) == 1120)
        #expect(LibraryLayout.pageShift(window: 1200, sidebar: 250, section: .spaces) == 870)
        #expect(LibraryLayout.width(window: 420, sidebar: 0, section: .spaces) == 340)
    }

    /// Whatever shows a page, or asks for a field beside it, closes the Library.
    @Test func goingToAPageClosesIt() async throws {
        let (model, _) = try await makeModel()
        await model.openTab(url: url("a"))
        let first = try #require(model.selectedTabID)
        model.showLibrary(.downloads)
        #expect(model.library.isOpen && model.library.section == .downloads && model.arePagesCovered)
        await model.openTab(url: url("b"))
        #expect(!model.library.isOpen)

        model.showLibrary()
        #expect(model.library.section == .downloads, "The one used last")
        let requests = model.pageFocusRequestCount
        model.select(first)
        #expect(!model.library.isOpen)
        #expect(model.pageFocusRequestCount == requests + 1, "The page gets the keyboard back")
        model.showLibrary()
        model.openPeek(url("peek"), from: first)
        #expect(!model.library.isOpen && model.peek != nil)
        model.showLibrary()
        #expect(model.library.isOpen && model.peek == nil)
        model.select(first)

        model.showLibrary()
        model.showFindBar()
        #expect(!model.library.isOpen)
        model.showLibrary()
        model.focusAddressField()
        #expect(!model.library.isOpen)

        await model.createSpace(name: "Second")
        model.showLibrary()
        await model.selectSpace(at: 0)
        #expect(!model.library.isOpen)
    }

    @Test func closingItGivesThePageFocus() async throws {
        let (model, _) = try await makeModel()
        await model.openTab(url: url("a"))
        model.showLibrary()
        let requests = model.pageFocusRequestCount
        model.hideLibrary()
        #expect(model.pageFocusRequestCount == requests + 1)
        model.hideLibrary()
        #expect(model.pageFocusRequestCount == requests + 1, "Closed already")
    }

    /// A popover over the sidebar doesn't stay open over the Library.
    @Test func openingItClosesPopovers() async throws {
        let (model, _) = try await makeModel()
        model.isShowingDownloads = true
        model.showLibrary()
        #expect(!model.isShowingDownloads)
    }

    @Test func itStaysAwayDuringFirstRun() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        model.firstRunRecord = NewPerson()
        await model.start()
        #expect(model.firstRun != nil)
        model.showLibrary()
        #expect(!model.library.isOpen && !model.library.isPresented)
    }

    // MARK: Archived tabs

    @Test func restoringATabOfAnotherSpaceGoesThere() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        await model.openTab(url: url("kept"))
        await model.openTab(url: url("archived"))
        await model.closeTab(try #require(model.selectedTabID))
        await model.createSpace(name: "Second")
        #expect(model.space?.id != home.id)

        model.showLibrary(.archive)
        #expect(await model.archivedTabs(matching: "", in: model.space?.id).isEmpty)
        let found = await model.archivedTabs(matching: "archived", in: nil)
        let tab = try #require(found.first)
        #expect(found.count == 1)
        let requests = model.pageFocusRequestCount
        await model.restoreFromLibrary(tab)
        #expect(model.pageFocusRequestCount > requests, "Its page takes what's typed next")
        #expect(model.space?.id == home.id)
        #expect(model.selectedTabID == tab.id)
        #expect(!model.library.isOpen)
        #expect(await model.archivedTabs(matching: "", in: nil).isEmpty)
    }

    @Test func archivedTabsAreGroupedByAge() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try Date("2026-12-15T09:00:00Z", strategy: .iso8601)
        func tab(_ date: String) throws -> AxoCore.Tab {
            var tab = AxoCore.Tab(id: UUID(), spaceID: UUID(), url: url("x"), title: date, sortKey: "a")
            tab.archivedAt = try Date(date, strategy: .iso8601)
            return tab
        }
        let dates = ["2026-12-15T08:00:00Z", "2026-12-15T00:10:00Z", "2026-12-14T23:50:00Z", "2026-12-12T12:00:00Z",
                     "2026-12-05T12:00:00Z", "2026-11-03T12:00:00Z", "2024-11-03T12:00:00Z"]
        let groups = ArchiveGroup.groups(of: try dates.map(tab), now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(groups.map(\.title) == ["Today", "Yesterday", "3 days ago", "Last week", "Last month", "2 years ago"])
        #expect(groups.map(\.tabs.count) == [2, 1, 1, 1, 1, 1])
    }

    // MARK: History

    /// The archive and history share a place in the rail, which goes back to the one used last.
    @Test func historySharesTheArchivesPlace() {
        let library = LibraryState()
        library.animates = { false }
        library.choosePlace(of: .archive)
        #expect(library.section == .archive)
        library.choose(.history)
        #expect(library.isInPlace(of: .archive) && !library.isInPlace(of: .downloads))
        library.choosePlace(of: .downloads)
        #expect(library.section == .downloads && !library.isInPlace(of: .archive))
        library.choosePlace(of: .archive)
        #expect(library.section == .history)
        #expect(LibrarySection.rail.map(\.railTitle) == ["Downloads", "Spaces", "History"])
    }

    @Test func openingAPageFromHistoryOpensATab() async throws {
        let (model, _) = try await makeModel()
        await model.openTab(url: url("a"))
        let count = model.tabs.count
        model.showLibrary(.history)
        #expect(model.library.isOpen && model.library.section == .history)
        let requests = model.pageFocusRequestCount
        await model.openFromHistory(HistoryItem(profileID: UUID(), url: url("old"), title: "Old", visitCount: 1, lastVisitedAt: Date()))
        #expect(model.tabs.count == count + 1 && model.selectedTab?.url == url("old"))
        #expect(!model.library.isOpen && model.pageFocusRequestCount > requests)
    }

    @Test func historyIsGroupedByDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func page(_ date: String) throws -> HistoryItem {
            HistoryItem(profileID: UUID(), url: url("x"), title: "", visitCount: 1, lastVisitedAt: try Date(date, strategy: .iso8601))
        }
        // One ahead of now, from a clock set back, then back through the days.
        let dates = ["2026-12-15T10:00:00Z", "2026-12-15T00:10:00Z", "2026-12-14T23:50:00Z", "2026-12-12T12:00:00Z",
                     "2026-12-12T08:00:00Z", "2025-12-15T12:00:00Z"]
        let days = HistoryDay.days(of: try dates.map(page), now: try Date("2026-12-15T09:00:00Z", strategy: .iso8601),
                                   calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(days.map(\.title) == ["Today", "Yesterday", "Saturday, December 12", "Monday, December 15, 2025"])
        #expect(days.map(\.pages.count) == [2, 1, 2, 1])
    }

    @Test func downloadsAreFoundByNameAndSite() {
        let texts = ["Café menu.pdf", "files.example.com"]
        #expect(LibrarySearch.matches("", in: texts))
        #expect(LibrarySearch.matches("cafe MENU", in: texts))
        #expect(LibrarySearch.matches("pdf example", in: texts))
        #expect(!LibrarySearch.matches("menu other", in: texts))
    }
}

/// Someone who hasn't seen first run.
@MainActor
private final class NewPerson: FirstRunRecord {
    var isComplete = false
}

#if os(macOS)
import AppKit

/// Trackpad swipes to and from the Library, as the events a trackpad sends.
@MainActor
struct LibrarySwipeTests {
    /// A trackpad's scroll event, which AppKit has no way to make with a window.
    private final class Scroll: NSEvent {
        var source: NSWindow?
        var fingers: NSEvent.Phase = []
        var x: CGFloat = 0
        override var window: NSWindow? { source }
        override var locationInWindow: NSPoint { NSPoint(x: 100, y: 100) }
        override var phase: NSEvent.Phase { fingers }
        override var momentumPhase: NSEvent.Phase { [] }
        override var scrollingDeltaX: CGFloat { x }
        override var scrollingDeltaY: CGFloat { 0 }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var isDirectionInvertedFromDevice: Bool { true }
    }

    let model: BrowserModel
    let window: NSWindow
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 400))

    init() async throws {
        model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        model.library.animates = { false }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
    }

    private func catcher(_ state: SidebarSwipeState?) -> SidebarSwipeCatcher.Coordinator {
        let coordinator = SidebarSwipeCatcher.Coordinator(model: model, state: state)
        coordinator.opensLibrary = state != nil
        coordinator.start(in: view)
        return coordinator
    }

    private func send(_ phase: NSEvent.Phase, _ x: CGFloat = 0, to coordinator: SidebarSwipeCatcher.Coordinator) {
        let event = Scroll()
        event.source = window
        event.fingers = phase
        event.x = x
        _ = coordinator.handle(event)
    }

    @Test func aSwipePastTheFirstSpaceOpensItAndOneBackClosesIt() async throws {
        await model.start()
        let state = SidebarSwipeState()
        let sidebar = catcher(state), library = catcher(nil)
        defer { sidebar.stop(); library.stop() }

        send(.began, 10, to: sidebar)
        for _ in 0..<10 { send(.changed, 15, to: sidebar) }
        #expect(model.library.progress > 0.5 && model.library.progress < 1, "Under the fingers")
        #expect(state.offset == 0, "The Spaces' pages stay put")
        #expect(!model.library.isOpen)
        send(.ended, to: sidebar)
        #expect(model.library.isOpen && model.library.progress == 1)

        // Open, the sidebar's catcher under it does nothing.
        send(.began, 10, to: sidebar)
        for _ in 0..<10 { send(.changed, -15, to: sidebar) }
        #expect(model.library.progress == 1 && state.offset == 0)

        send(.began, -10, to: library)
        for _ in 0..<10 { send(.changed, -15, to: library) }
        #expect(model.library.progress > 0 && model.library.progress < 0.5)
        send(.ended, to: library)
        #expect(!model.library.isOpen && model.library.progress == 0)
    }

    @Test func aShortSwipeSpringsBack() async throws {
        await model.start()
        let sidebar = catcher(SidebarSwipeState())
        defer { sidebar.stop() }
        send(.began, 5, to: sidebar)
        for _ in 0..<3 { send(.changed, 5, to: sidebar) }
        #expect(model.library.progress > 0)
        // Resting before the lift, so it isn't a flick.
        for _ in 0..<5 { send(.changed, 0, to: sidebar) }
        send(.ended, to: sidebar)
        #expect(!model.library.isOpen && model.library.progress == 0 && !model.library.isPresented)
    }

    /// The sidebar goes away mid-swipe: the Library doesn't stay partway in.
    @Test func aSwipeCutShortLeavesNothing() async throws {
        await model.start()
        let sidebar = catcher(SidebarSwipeState())
        send(.began, 10, to: sidebar)
        for _ in 0..<5 { send(.changed, 15, to: sidebar) }
        #expect(model.library.progress > 0)
        sidebar.stop()
        try await waitUntil { model.library.progress == 0 && !model.library.isPresented }
        #expect(!model.library.isOpen)
    }

    @Test func noSwipeDuringFirstRun() async throws {
        model.firstRunRecord = NewPerson()
        await model.start()
        #expect(model.firstRun != nil)
        let sidebar = catcher(SidebarSwipeState())
        defer { sidebar.stop() }
        send(.began, 10, to: sidebar)
        for _ in 0..<10 { send(.changed, 15, to: sidebar) }
        #expect(model.library.progress == 0 && !model.library.isPresented)
    }
}
#endif
