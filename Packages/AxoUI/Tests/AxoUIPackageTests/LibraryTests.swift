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

    // MARK: History

    @Test func theRailHasDownloadsSpacesAndHistory() {
        #expect(LibrarySection.allCases.map(\.title) == ["Downloads", "Spaces", "History"])
        #expect(LibraryState().section == .history)
        // Kept from when the archive was a section: it opens on the default.
        #expect(LibrarySection(rawValue: "archive") == nil)
    }

    @Test func openingAPageFromHistoryOpensATab() async throws {
        let (model, _) = try await makeModel()
        await model.openTab(url: url("a"))
        let count = model.tabs.count
        model.showLibrary(.history)
        #expect(model.library.isOpen && model.library.section == .history)
        let requests = model.pageFocusRequestCount
        let profileID = try #require(model.space?.profileID)
        await model.openFromHistory(HistoryVisit(page: HistoryItem(profileID: profileID, url: url("old"), title: "Old", visitCount: 1, lastVisitedAt: Date()), spaceID: nil))
        #expect(model.tabs.count == count + 1 && model.selectedTab?.url == url("old"))
        #expect(!model.library.isOpen && model.pageFocusRequestCount > requests)
    }

    /// A page of another profile opens in a Space of its own profile, the one it was visited in
    /// if that's there, never in the shown one; a page of the shown profile opens right here.
    @Test func aPageOfAnotherProfileOpensInItsOwnProfile() async throws {
        let (model, store) = try await makeModel()
        let home = try #require(model.space)
        let work = try await store.createProfile(name: "Work")
        let first = try await store.createSpace(name: "First", profileID: work.id)
        let second = try await store.createSpace(name: "Second", profileID: work.id)
        let sibling = try await store.createSpace(name: "Sibling", profileID: home.profileID)
        try await waitUntil { model.spaces.count == 4 }
        func visit(_ name: String, _ profileID: Profile.ID, _ spaceID: Space.ID?) -> HistoryVisit {
            HistoryVisit(page: HistoryItem(profileID: profileID, url: url(name), title: name, visitCount: 1, lastVisitedAt: Date()), spaceID: spaceID)
        }
        model.showLibrary(.history)
        await model.openFromHistory(visit("second", work.id, second.id))
        #expect(model.space?.id == second.id && model.selectedTab?.url == url("second"))
        #expect(!model.library.isOpen)
        await model.openFromHistory(visit("sibling", home.profileID, sibling.id))
        #expect(model.space?.id == sibling.id && model.selectedTab?.url == url("sibling"))
        await model.openFromHistory(visit("home", home.profileID, home.id))
        #expect(model.space?.id == sibling.id, "The same profile's opens here")
        await model.openFromHistory(visit("unknown", work.id, nil))
        #expect(model.space?.id == first.id, "Its profile's first Space, when where it was isn't known")
        // A profile no Space uses.
        let count = model.tabs.count
        await model.openFromHistory(visit("nowhere", UUID(), nil))
        #expect(model.space?.id == first.id && model.tabs.count == count && model.notice != nil)
    }

    /// The filter goes back to every Space when its own is deleted, and when it's the last one,
    /// which hides its button. Spaces of one name are told apart by their profiles.
    @Test func theHistoryFilterFollowsTheSpaces() async throws {
        let (model, store) = try await makeModel()
        let home = try #require(model.space)
        #expect(model.historyFilter(keeping: home.id) == nil, "The only Space")
        let work = try await store.createProfile(name: "Work")
        let twin = try await store.createSpace(name: home.name, profileID: work.id)
        let other = try await store.createSpace(name: "Other", profileID: work.id)
        try await waitUntil { model.spaces.count == 3 && model.allProfiles.count == 2 }
        #expect(model.historyFilter(keeping: twin.id) == twin.id)
        #expect(model.historyFilter(keeping: nil) == nil)
        #expect(model.historyFilter(keeping: UUID()) == nil)
        #expect(model.historyName(of: twin) == "\(home.name) (Work)")
        #expect(model.historyName(of: other) == "Other")
        await model.deleteSpace(twin.id)
        await model.deleteSpace(other.id)
        try await waitUntil { model.spaces.count == 1 }
        #expect(model.historyFilter(keeping: home.id) == nil)
        #expect(model.historyName(of: home) == home.name)
    }

    /// Visits go to the profile and Space of their page, whatever Space shows when it's saved.
    @Test func visitsBelongToTheirPagesSpace() async throws {
        let (model, store) = try await makeModel()
        let home = try #require(model.space)
        let work = try await store.createProfile(name: "Work")
        let office = try await store.createSpace(name: "Office", profileID: work.id)
        let garden = try await store.createSpace(name: "Garden", profileID: home.profileID)
        try await waitUntil { model.spaces.count == 3 }
        /// The pages in a Space's history, or every Space's with their profile and Space.
        func pages(_ spaceID: Space.ID? = nil) async throws -> [HistoryVisit] {
            for try await visits in store.history.observeVisits(in: spaceID, limit: 50) { return visits }
            return []
        }
        func expect(_ name: String, in space: Space, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await waitUntilAsync { try await pages().contains { $0.page.url == url(name) } }
            let visit = try #require(try await pages().first { $0.page.url == url(name) })
            #expect(visit.spaceID == space.id && visit.page.profileID == space.profileID, "\(name)", sourceLocation: sourceLocation)
        }
        let tab = try #require(await model.openTab(url: url("tab")))
        model.pool.onPageChange?(tab, url("tab"), "Tab")
        try await expect("tab", in: home)

        // A mini window and a favorite of Home's, then another profile's Space shows.
        model.openMiniWindow(url("mini"))
        let mini = try #require(model.miniWindows.first)
        model.pool.onPageChange?(mini.id, url("mini"), "Mini")
        try await expect("mini", in: home)
        await model.selectSpace(office.id)
        model.pool.onPageChange?(mini.id, url("mini-link"), "Mini")
        try await expect("mini-link", in: home)
        model.pool.onPageChange?(tab, url("tab-link"), "Tab")
        try await expect("tab-link", in: home)

        // A favorite is the Space's it shows in; its title changing in the background is no visit.
        await model.selectSpace(home.id)
        let favorite = try await store.favorites.add(url: url("mail"), title: "Mail", profileID: home.profileID)
        try await waitUntil { model.isFavorite(favorite.id) }
        model.select(favorite.id)
        try await waitUntil { model.selectedTabID == favorite.id }
        model.pool.onPageChange?(favorite.id, url("mail"), "Mail")
        try await expect("mail", in: home)
        await model.selectSpace(garden.id)
        await model.openTab(url: url("garden"))
        model.pool.onPageChange?(favorite.id, url("mail"), "Mail (4)")
        model.pool.onPageChange?(favorite.id, url("mail-later"), "Later")
        try await expect("mail-later", in: home)
        let mail = try #require(try await pages().first { $0.page.url == url("mail") })
        #expect(mail.page.title == "Mail (4)" && mail.page.visitCount == 1 && mail.spaceID == home.id)
        #expect(try await !pages(garden.id).contains { $0.page.url == url("mail") })
        model.select(favorite.id)
        try await waitUntil { model.selectedTabID == favorite.id }
        model.pool.onPageChange?(favorite.id, url("mail-garden"), "Garden")
        try await expect("mail-garden", in: garden)
    }

    @Test func historyIsGroupedByDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func visit(_ date: String) throws -> HistoryVisit {
            HistoryVisit(page: HistoryItem(profileID: UUID(), url: url("x"), title: "", visitCount: 1, lastVisitedAt: try Date(date, strategy: .iso8601)), spaceID: nil)
        }
        // One ahead of now, from a clock set back, then back through the days.
        let dates = ["2026-12-15T10:00:00Z", "2026-12-15T00:10:00Z", "2026-12-14T23:50:00Z", "2026-12-12T12:00:00Z",
                     "2026-12-12T08:00:00Z", "2025-12-15T12:00:00Z"]
        let days = HistoryDay.days(of: try dates.map(visit), now: try Date("2026-12-15T09:00:00Z", strategy: .iso8601),
                                   calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(days.map(\.title) == ["Today", "Yesterday", "Saturday, December 12", "Monday, December 15, 2025"])
        #expect(days.map(\.visits.count) == [2, 1, 2, 1])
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
