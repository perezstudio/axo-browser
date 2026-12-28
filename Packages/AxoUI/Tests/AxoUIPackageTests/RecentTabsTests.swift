import AxoCore
import AxoWebTestSupport
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// ⌃⇥ through recently used tabs (#101).
@MainActor
struct RecentTabsTests {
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
        model.noticeSleep = { _ in }
        model.isControlHeld = { true }
        await model.start()
    }

    private func open(_ path: String) async throws -> AxoCore.Tab.ID {
        let url = URL(string: "https://example.com/\(path)")!
        await model.openTab(url: url)
        let id = try #require(model.selectedTabID)
        (model.pool.livePage(for: id) as? FakePage)?.navigate(to: url, title: path)
        try await waitUntil { model.tabs.first { $0.id == id }?.title == path }
        return id
    }

    private var listed: [String] { model.recentTabItems().map(\.title) }

    // MARK: Order

    @Test func theOrderIsMostRecentlyUsedFirst() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.select(a)
        #expect(listed == ["a", "c", "b"])
        model.select(b)
        #expect(listed == ["b", "a", "c"])
    }

    @Test func tabsNotUsedThisLaunchFollowByWhenTheyWereLastShown() {
        let now = Date()
        let space = UUID()
        func tab(_ minutes: Double) -> AxoCore.Tab {
            AxoCore.Tab(spaceID: space, url: URL(string: "https://e.com")!, sortKey: "a", lastActiveAt: now.addingTimeInterval(-60 * minutes))
        }
        let old = tab(30), recent = tab(1), middle = tab(10), used = tab(60)
        let favorite = Favorite(profileID: UUID(), url: URL(string: "https://f.com")!, sortKey: "a")
        let order = RecentTabOrder.order(recentlyUsed: [used.id, UUID()], shown: nil, rows: [old, recent, middle, used],
                                         favorites: [favorite]) { id in [old, recent, middle, used].contains { $0.id == id } || id == favorite.id ? id : nil }
        #expect(order.map(\.row) == [used.id, recent.id, middle.id, old.id, favorite.id],
                "Used this launch first, then by last shown, then favorites; unknown IDs dropped")
    }

    @Test func aSplitIsOnePlaceThatGoesBackToItsPaneUsedLast() async throws {
        let a = try await open("a")
        let b = try await open("b")
        model.select(a)
        await model.addToSplit(b)
        try await waitUntil { model.split(of: a) != nil && model.split(of: b) != nil }
        model.select(b)
        _ = try await open("c")
        let items = model.recentTabItems()
        #expect(items.count == 2, "The split's panes are one row")
        let split = try #require(items.last)
        #expect(split.title.contains("a") && split.title.contains("b"))
        #expect(split.target == b, "Choosing it shows the pane used last")
    }

    @Test func favoritesAreListedToo() async throws {
        let a = try await open("a")
        await model.addToFavorites(a)
        try await waitUntil { model.favorites.contains { $0.id == a } }
        _ = try await open("b")
        #expect(model.recentTabItems().contains { $0.isFavorite && $0.id == a })
    }

    // MARK: Switching

    @Test func aQuickControlTabTogglesBetweenTheTwoMostRecent() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.select(a)

        model.switchToRecentTab()
        #expect(model.recentSwitcher?.highlightedItem.title == "c")
        model.commitRecentTabSwitch()
        #expect(model.selectedTabID != a && model.tabs.first { $0.id == model.selectedTabID }?.title == "c")
        #expect(model.recentSwitcher == nil)

        model.switchToRecentTab()
        model.commitRecentTabSwitch()
        #expect(model.selectedTabID == a, "And back")
        _ = b
    }

    @Test func tabAgainMovesDownAndShiftMovesUp() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.select(a)
        model.switchToRecentTab()
        model.switchToRecentTab()
        #expect(model.recentSwitcher?.highlightedItem.id == b)
        model.switchToRecentTab()
        #expect(model.recentSwitcher?.highlightedItem.id == a, "Round to the start")
        model.switchToRecentTab(backward: true)
        #expect(model.recentSwitcher?.highlightedItem.id == b)
        #expect(recorder.messages.suffix(2) == ["a", "b"], "VoiceOver hears where the highlight is")
        model.commitRecentTabSwitch()
        #expect(model.selectedTabID == b)
    }

    @Test func controlShiftTabStartsAtTheOldest() async throws {
        let a = try await open("a")
        _ = try await open("b")
        _ = try await open("c")
        model.switchToRecentTab(backward: true)
        #expect(model.recentSwitcher?.highlightedItem.id == a)
        model.cancelRecentTabSwitch()
    }

    @Test func escapeClosesWithoutSwitching() async throws {
        _ = try await open("a")
        let b = try await open("b")
        model.switchToRecentTab()
        model.cancelRecentTabSwitch()
        #expect(model.recentSwitcher == nil && model.selectedTabID == b)
    }

    @Test func theMenuWithoutControlHeldSwitchesAtOnce() async throws {
        let a = try await open("a")
        _ = try await open("b")
        model.isControlHeld = { false }
        model.switchToRecentTab()
        #expect(model.recentSwitcher == nil && model.selectedTabID == a)
    }

    // The switcher's keys are the Mac's.
    #if os(macOS)
    /// The Testing menu's Hold the Recent Tab Switcher Open: UI tests can't hold ⌃ where the app
    /// sees it, so it opens as if ⌃ stayed down, and ⌃⇥ and ⌃↩ (as the UI test types them) work it.
    @Test func theTestingMenuHoldsTheSwitcherOpenWithoutControl() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.isControlHeld = { false }
        model.openRecentTabSwitcherHeld()
        #expect(model.recentSwitcher?.highlightedItem.id == b, "Open, on the place used before")
        #expect(model.handleRecentTabKey(isFlagsChange: false, code: 48, flags: .control), "⌃⇥")
        #expect(model.recentSwitcher?.highlightedItem.id == a)
        #expect(model.handleRecentTabKey(isFlagsChange: false, code: 36, flags: .control), "⌃↩")
        #expect(model.recentSwitcher == nil && model.selectedTabID == a)
    }
    #endif

    @Test func oneTabHasNothingToSwitchTo() async throws {
        _ = try await open("a")
        model.switchToRecentTab()
        #expect(model.recentSwitcher == nil)
    }

    @Test func aPlaceClosedMeanwhileIsSkipped() async throws {
        _ = try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        model.switchToRecentTab()
        let highlighted = try #require(model.recentSwitcher?.highlightedItem.id)
        #expect(highlighted == b)
        await model.closeTab(b, byPerson: false)
        let afterClose = model.selectedTabID
        #expect(afterClose == c, "Closing a tab that isn't showing keeps the selection")
        model.commitRecentTabSwitch()
        #expect(model.recentSwitcher == nil)
        #expect(model.selectedTabID == afterClose, "Nothing is selected in the gone tab's place")
    }

    @Test func thePanelWaitsAMomentSoAQuickSwitchNeverFlashesIt() async throws {
        _ = try await open("a")
        _ = try await open("b")
        model.switchToRecentTab()
        #expect(model.recentSwitcher?.isShown == false)
        try await waitUntil { model.recentSwitcher?.isShown == true }
        model.cancelRecentTabSwitch()
    }

    #if os(macOS)
    @Test func theSwitchersKeys() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.switchToRecentTab()
        #expect(model.handleRecentTabKey(code: 125, shift: false), "Down")
        #expect(model.recentSwitcher?.highlightedItem.id == a)
        #expect(model.handleRecentTabKey(code: 48, shift: true), "⇧⇥")
        #expect(model.recentSwitcher?.highlightedItem.id == b)
        #expect(!model.handleRecentTabKey(code: 0, shift: false), "Other keys go on to the page")
        #expect(model.handleRecentTabKey(code: 36, shift: false), "Return")
        #expect(model.selectedTabID == b)
        #expect(!model.handleRecentTabKey(code: 53, shift: false), "Closed: Esc is the page's again")
    }

    @Test func releasingControlSwitches() async throws {
        let a = try await open("a")
        _ = try await open("b")
        model.switchToRecentTab()
        #expect(!model.handleRecentTabKey(isFlagsChange: true, code: 0, flags: [.control, .shift]), "Still held")
        #expect(model.recentSwitcher != nil)
        #expect(!model.handleRecentTabKey(isFlagsChange: true, code: 0, flags: []), "The release goes on to the page")
        #expect(model.recentSwitcher == nil && model.selectedTabID == a)
    }

    /// A menu tracking the mouse swallows ⌃'s release: the next key, pressed without ⌃, closes
    /// the switcher without switching and goes on, so Return in a field isn't taken.
    @Test func aKeyWithoutControlMeansItsReleaseWasMissed() async throws {
        _ = try await open("a")
        let b = try await open("b")
        model.switchToRecentTab()
        #expect(!model.handleRecentTabKey(isFlagsChange: false, code: 36, flags: []))
        #expect(model.recentSwitcher == nil && model.selectedTabID == b)
    }

    @Test func aRightClickOrControlClickClosesIt() async throws {
        _ = try await open("a")
        let b = try await open("b")
        model.switchToRecentTab()
        #expect(!model.handleRecentTabMouseDown(isRightButton: false, flags: []), "A plain click goes on")
        #expect(model.recentSwitcher != nil)
        #expect(!model.handleRecentTabMouseDown(isRightButton: false, flags: .control))
        #expect(model.recentSwitcher == nil && model.selectedTabID == b)
        model.switchToRecentTab()
        _ = model.handleRecentTabMouseDown(isRightButton: true, flags: .control)
        #expect(model.recentSwitcher == nil)
    }
    #endif

    @Test func choosingSomethingElseClosesIt() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.switchToRecentTab()
        model.select(a)
        #expect(model.recentSwitcher == nil && model.selectedTabID == a)
        _ = b
    }

    #if os(macOS)
    /// Mac only: the switcher starts from where the mouse is, which iOS has no way to ask.
    @Test func thePointerHighlightsOnlyOnceItMoves() async throws {
        let a = try await open("a")
        let b = try await open("b")
        _ = try await open("c")
        model.switchToRecentTab()
        let resting = try #require(model.recentSwitcher).pointerLocation ?? .zero
        model.pointerOverRecentTab(a, at: resting)
        #expect(model.recentSwitcher?.highlightedItem.id == b, "The panel appearing under the pointer changes nothing")
        let moved = CGPoint(x: resting.x + 5, y: resting.y)
        model.pointerOverRecentTab(a, at: moved)
        #expect(model.recentSwitcher?.highlightedItem.id == a)
        model.moveRecentTabHighlight(by: 1)
        model.pointerOverRecentTab(b, at: moved)
        #expect(model.recentSwitcher?.highlightedItem.id != b, "Rows scrolling under a resting pointer don't take it")
        model.cancelRecentTabSwitch()
    }
    #endif

    @Test func aSplitIsOneRowForTheMenusToo() async throws {
        let a = try await open("a")
        let b = try await open("b")
        #expect(model.hasRecentTabsToSwitchTo)
        await model.addToSplit(a, with: b)
        try await waitUntil { model.split(of: a) != nil }
        #expect(!model.hasRecentTabsToSwitchTo, "Two tabs in one split are one row")
    }

    #if os(macOS)
    /// ⌃⇥ pressed while a page has the keyboard is taken before the page can keep it from the
    /// menu; other keys, and ⌃⇥ with ⌥ or ⌘, go on.
    @Test func controlTabIsTakenBeforeThePage() async throws {
        _ = try await open("a")
        _ = try await open("b")
        #expect(!model.handleRecentTabShortcut(code: 48, flags: []), "A plain ⇥ is the page's")
        #expect(!model.handleRecentTabShortcut(code: 48, flags: [.control, .option]))
        #expect(!model.handleRecentTabShortcut(code: 0, flags: .control), "⌃A is the page's")
        #expect(model.recentSwitcher == nil)
        #expect(model.handleRecentTabShortcut(code: 48, flags: [.control, .capsLock]))
        #expect(model.recentSwitcher?.highlightedItem.title == "a")
        #expect(!model.handleRecentTabShortcut(code: 48, flags: .control), "The open switcher reads its own keys")
        model.cancelRecentTabSwitch()
        #expect(model.handleRecentTabShortcut(code: 48, flags: [.control, .shift]), "⌃⇧⇥ too")
    }
    #endif
}
