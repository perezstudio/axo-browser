import AxoCore
import AxoWebTestSupport
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// Deleting history (#59): one page from the Library, and Clear History.
@MainActor
struct HistoryDeletionTests {
    let engine = FakeEngine()
    let store: TabStore
    let model: BrowserModel
    let home: Profile.ID
    let work: Profile.ID

    init() async throws {
        store = try TabStore.makeInMemory()
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        model = BrowserModel(store: store, pool: pool)
        model.announce = { _ in }
        await model.start()
        home = try #require(model.space?.profileID)
        work = try await store.createProfile(name: "Work").id
    }

    private func url(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

    private func visit(_ name: String, in profileID: Profile.ID, at date: Date = Date()) async throws {
        try await store.history.recordVisit(to: url(name), title: name, profileID: profileID, at: date)
    }

    private func pages(_ profileID: Profile.ID) async throws -> [String] {
        try await store.history.recent(profileID: profileID).map(\.title)
    }

    @Test func deletingAPageDeletesTheEnginesCopyToo() async throws {
        try await visit("one", in: work)
        try await visit("two", in: work)
        try await visit("one", in: home)
        var spoken: [String] = []
        model.announce = { spoken.append($0) }
        let page = try #require(try await store.history.recent(profileID: work).first { $0.title == "one" })
        await model.deleteFromHistory(HistoryVisit(page: page, spaceID: nil))

        #expect(try await pages(work) == ["two"])
        #expect(try await pages(home) == ["one"], "Only the page's own profile")
        #expect(engine.deletedPages.map(\.urls) == [[url("one")]])
        #expect(engine.deletedPages.map(\.profileID) == [work])
        #expect(spoken == ["Deleted one from history"])
    }

    @Test func clearingARangeDeletesItInTheEngineWithPagesSeenEarlierToo() async throws {
        try await visit("old", in: home, at: Date() - 90_000)
        try await visit("new", in: home, at: Date() - 60)
        try await visit("new", in: work, at: Date() - 60)
        await model.clearHistory(.lastHour, profileID: home)

        #expect(try await pages(home) == ["old"])
        #expect(try await pages(work) == ["new"])
        let range = try #require(engine.deletedRanges.first)
        #expect(engine.deletedRanges.count == 1 && range.profileID == home)
        #expect(try #require(range.end).timeIntervalSince(try #require(range.start)) == 3600)
        #expect(engine.deletedPages.map(\.urls) == [[url("new")]], "Axo forgets the page whole, so the engine does")
        #expect(model.notice?.message == "History cleared")
        #expect(model.notice?.undo == nil)
    }

    @Test func clearingEverythingCoversEveryProfile() async throws {
        try await visit("old", in: home, at: .distantPast)
        try await visit("new", in: work)
        await model.clearHistory(.all, profileID: nil)
        #expect(try await pages(home).isEmpty)
        #expect(try await pages(work).isEmpty)
        #expect(Set(engine.deletedRanges.map(\.profileID)) == [home, work])
        #expect(engine.deletedRanges.allSatisfy { $0.start == nil && $0.end == nil }, "The engine's quickest, most thorough way")
        #expect(engine.deletedPages.isEmpty)
    }

    /// A profile deleted while the sheet was open isn't brought back in the engine.
    @Test func aProfileThatIsGoneIsLeftAlone() async throws {
        await model.clearHistory(.all, profileID: UUID())
        #expect(engine.deletedRanges.isEmpty)
        #expect(model.notice == nil, "Nothing was cleared")
    }

    /// An extension's visit from just before is recorded only once the engine's changes are
    /// applied, after Axo's rows went.
    @Test func aVisitOnItsWayIsDeletedToo() async throws {
        let late = Date() - 1
        model.engineHistoryChangesApplied = { [store, home] in
            try? await store.history.recordVisit(to: URL(string: "https://late.example/")!, title: "late", profileID: home, at: late)
        }
        await model.clearHistory(.lastHour, profileID: home)
        #expect(try await pages(home).isEmpty)
    }

    @Test func aPageVisitedWhileClearingStays() async throws {
        engine.whileDeletingHistory = { [store, home] in
            try? await store.history.recordVisit(to: URL(string: "https://next.example/")!, title: "next", profileID: home, at: Date() + 1)
        }
        await model.clearHistory(.all, profileID: home)
        #expect(try await pages(home) == ["next"])
    }

    @Test func undoAndReopenBringNothingBackAfterClearing() async throws {
        await model.openTab(url: url("closed"))
        await model.openTab(url: url("open"))
        let closed = try #require(model.tabs.first { $0.url == url("closed") })
        await model.closeTab(closed.id, byPerson: true)
        #expect(model.organizingUndoName != nil)
        await model.clearHistory(.lastHour, profileID: nil)
        #expect(model.organizingUndoName == nil)
        #expect(try await store.history.unfinishedDeletions().isEmpty)
        let spaceID = try #require(model.space?.id)
        #expect(try await store.archivedTabs(in: spaceID).isEmpty)
        #expect(model.tabs.map(\.url) == [url("open")])
    }

    /// Undoing the deletion of a Space brings back its closed tabs too, but not one on a page the
    /// person has deleted since.
    @Test func undoNeverBringsBackAClosedTabOnADeletedPage() async throws {
        let home = try #require(model.space)
        await model.createSpace(name: "Pond")
        let pond = try #require(model.space)
        await model.openTab(url: url("secret"))
        await model.closeTab(try #require(model.selectedTabID), byPerson: true)
        try await visit("secret", in: pond.profileID)
        await model.selectSpace(home.id)
        await model.deleteSpace(pond.id)
        #expect(model.organizingUndoName != nil)

        let page = try #require(try await store.history.recent(profileID: pond.profileID).first { $0.title == "secret" })
        await model.deleteFromHistory(HistoryVisit(page: page, spaceID: nil))
        await model.undoOrganizing()
        #expect(try await store.archivedTabs(in: pond.id).isEmpty)
    }

    @Test func undoStepsWithoutADeletedPageStay() async throws {
        await model.openTab(url: url("kept"))
        await model.closeTab(try #require(model.selectedTabID), byPerson: true)
        #expect(model.organizingUndoName != nil)
        try await visit("other", in: home)
        let page = try #require(try await store.history.recent(profileID: home).first { $0.title == "other" })
        await model.deleteFromHistory(HistoryVisit(page: page, spaceID: nil))
        #expect(model.organizingUndoName != nil)
        await model.clearHistory(.all, profileID: work)
        #expect(model.organizingUndoName != nil, "Another profile's closed tabs")
    }

    /// An engine that failed, or Axo quitting first: the rest is deleted at the next launch, and
    /// only up to when the person asked.
    @Test func whatTheEngineCouldntDeleteGoesAtTheNextLaunch() async throws {
        try await visit("one", in: home)
        engine.deletesHistory = false
        await model.clearHistory(.all, profileID: home)
        #expect(try await pages(home).isEmpty)
        #expect(model.notice?.message != "History cleared")
        let left = try #require(try await store.history.unfinishedDeletions().first)

        let engine = FakeEngine()
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        let relaunched = BrowserModel(store: store, pool: pool)
        relaunched.announce = { _ in }
        try await visit("since", in: home, at: Date() + 1)
        await relaunched.finishHistoryDeletions()
        #expect(engine.deletedRanges.map(\.end) == [left.end])
        #expect(try await store.history.unfinishedDeletions().isEmpty)
        #expect(try await pages(home) == ["since"])
    }

    @Test func spotlightHearsOnceAxosHistoryIsGone() async throws {
        try await visit("one", in: home)
        var left: [Int] = []
        model.historyWasDeleted = { [store, home] in left.append((try? await store.history.recent(profileID: home).count) ?? -1) }
        await model.clearHistory(.all, profileID: home)
        #expect(left == [0])
    }

    #if os(macOS) // The sheet is the Mac's.
    @Test func theSheetSaysWhoseHistoryGoes() {
        #expect(!ClearHistorySheet.message(for: .today, in: .oneSpace).contains("profile"))
        #expect(ClearHistorySheet.message(for: .today, in: .severalSpaces).contains("in any of the profile's Spaces"))
        #expect(ClearHistorySheet.message(for: .all, in: .everyProfile).contains("in any profile is deleted"))
    }
    #endif

    @Test func theSheetStartsOnTheFilteredSpacesProfile() async throws {
        model.askToClearHistory()
        #expect(model.historyClear != nil && model.historyClear?.profileID == nil)
        model.askToClearHistory(ofSpace: model.space?.id)
        #expect(model.historyClear?.profileID == home)
    }

    @Test func rangesStartWhereTheySay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        // The day after clocks changed, so yesterday had 23 hours.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 15)))
        func date(_ day: Int) -> Date? { calendar.date(from: DateComponents(year: 2026, month: 3, day: day)) }
        #expect(HistoryClearRange.lastHour.start(now: now, calendar: calendar) == now - 3600)
        #expect(HistoryClearRange.today.start(now: now, calendar: calendar) == date(9))
        #expect(HistoryClearRange.todayAndYesterday.start(now: now, calendar: calendar) == date(8))
        #expect(HistoryClearRange.all.start(now: now, calendar: calendar) == nil)
    }
}
