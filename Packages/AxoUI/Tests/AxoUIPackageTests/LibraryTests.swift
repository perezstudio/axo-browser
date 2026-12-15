import AxoCore
import Foundation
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
        model.select(first)
        #expect(!model.library.isOpen)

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
        await model.restoreFromLibrary(tab)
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

    @Test func downloadsAreFoundByNameAndSite() {
        let texts = ["Café menu.pdf", "files.example.com"]
        #expect(LibrarySearch.matches("", in: texts))
        #expect(LibrarySearch.matches("cafe MENU", in: texts))
        #expect(LibrarySearch.matches("pdf example", in: texts))
        #expect(!LibrarySearch.matches("menu other", in: texts))
    }
}
