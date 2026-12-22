import AxoCore
import AxoWebTestSupport
import Foundation
import GRDB
import Testing
@testable import AxoUI
@testable import AxoWeb

/// Edit › Undo and Redo for organizing the sidebar (#118): each action undone puts the
/// database back exactly as it was, redoing does it again, and steps whose rows went another
/// way are forgotten.
@MainActor
struct OrganizingUndoTests {
    let engine = FakeEngine()
    let model: BrowserModel
    var announcements: [String] { recorded.messages }
    private let recorded = Recorded()

    private final class Recorded {
        var messages: [String] = []
    }

    init() async throws {
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        model = BrowserModel(store: try TabStore.makeInMemory(), pool: pool)
        let recorded = self.recorded
        model.announce = { recorded.messages.append($0) }
        model.noticeSleep = { _ in try? await Task.sleep(for: .seconds(600)) }
        await model.start()
    }

    @discardableResult
    private func open(_ path: String) async throws -> AxoCore.Tab.ID {
        let url = URL(string: "https://example.com/\(path)")!
        await model.openTab(url: url)
        let id = try #require(model.selectedTabID)
        (model.pool.livePage(for: id) as? FakePage)?.navigate(to: url, title: path)
        return id
    }

    private var paths: [String] { model.tabs.filter { !$0.isPinned }.map { $0.url.lastPathComponent } }

    /// The organizing rows, except what pages change on their own (addresses, titles, when a
    /// tab was last shown), to compare whole states.
    private func state() async throws -> [String] {
        try await model.store.database.writer.read { db in
            try ["space", "tabSplit", "folder", "favorite", "linkRoute"].flatMap { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { "\(table): \($0)" }
            } + Row.fetchAll(db, sql: "SELECT id, spaceID, sortKey, isPinned, archivedAt, homeURL, folderID, splitID, splitSortKey, customTitle FROM tab")
                .map { "tab: \($0)" }
        }.sorted()
    }

    /// Runs `action`, then checks Undo puts every row back and Redo does it again.
    private func checkUndoAndRedo(_ name: String, _ action: () async throws -> Void) async throws {
        let before = try await state()
        try await action()
        let after = try await state()
        #expect(after != before, "\(name) changed something")
        #expect(model.organizingUndoName == name)

        await model.undoOrganizing()
        #expect(try await state() == before, "Undo \(name)")
        #expect(model.organizingRedoName == name)
        #expect(announcements.last == "Undid \(name)")

        await model.redoOrganizing()
        #expect(try await state() == after, "Redo \(name)")
        #expect(model.organizingUndoName == name)
        #expect(announcements.last == "Redid \(name)")
    }

    @Test func closingATabUndoesBackToItsPlaceAndSelection() async throws {
        try await open("a")
        let b = try await open("b")
        try await open("c")
        model.select(b)
        try await checkUndoAndRedo("Close Tab") { await model.closeTab(b, byPerson: true) }
        #expect(paths == ["a", "c"])
        await model.undoOrganizing()
        #expect(paths == ["a", "b", "c"])
        #expect(model.selectedTabID == b, "Selected again, as it was")
    }

    @Test func closesTheEngineAsksForAreNotSteps() async throws {
        let a = try await open("a")
        try await open("b")
        await model.closeTab(a)
        #expect(model.organizingUndoName == nil)
    }

    @Test func pinningAndUnpinning() async throws {
        let a = try await open("a")
        try await checkUndoAndRedo("Pin Tab") { await model.setPinned(true, tabID: a) }
        try await checkUndoAndRedo("Unpin Tab") { await model.setPinned(false, tabID: a) }
    }

    @Test func renamingATab() async throws {
        let a = try await open("a")
        try await checkUndoAndRedo("Rename Tab") { await model.renameTab(a, to: "Inbox") }
        try await checkUndoAndRedo("Reset Name") { await model.renameTab(a, to: nil) }
    }

    @Test func foldersAreMadeRenamedMovedIntoAndDeleted() async throws {
        let a = try await open("a")
        await model.setPinned(true, tabID: a)
        try await checkUndoAndRedo("New Folder") { await model.createFolder(named: "Work", moving: .tab(a)) }
        let folder = try #require(model.folders.first)
        try await checkUndoAndRedo("Rename Folder") { await model.renameFolder(folder.id, to: "Jobs") }
        try await checkUndoAndRedo("Move to Folder") { await model.move(.tab(a), toFolder: nil) }
        await model.move(.tab(a), toFolder: folder.id)
        try await checkUndoAndRedo("Delete Folder") { await model.deleteFolder(folder.id) }
    }

    @Test func reorderingTabs() async throws {
        try await open("a")
        try await open("b")
        try await open("c")
        try await checkUndoAndRedo("Move Tab") { await model.moveTabs(fromOffsets: [0], toOffset: 3, pinned: false) }
        await model.undoOrganizing()
        #expect(paths == ["a", "b", "c"])
    }

    @Test func movingToAnotherSpaceAndBack() async throws {
        try await open("a")
        let b = try await open("b")
        let home = try #require(model.space)
        await model.createSpace(name: "Work")
        await model.selectSpace(home.id)
        let work = try #require(model.spacesToMoveTabsTo.first)
        model.select(b)
        try await checkUndoAndRedo("Move to Space") { await model.moveTab(b, toSpace: work.id) }
        await model.undoOrganizing()
        #expect(paths == ["a", "b"])
        #expect(model.selectedTabID == b)
    }

    @Test func favoritesAddedMovedAndRemoved() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await checkUndoAndRedo("Add to Favorites") { await model.addToFavorites(a) }
        await model.addToFavorites(b)
        try await checkUndoAndRedo("Move Favorite") { await model.moveFavorite(b, after: nil) }
        try await checkUndoAndRedo("Remove from Favorites") { await model.removeFavorite(a) }
        try await checkUndoAndRedo("Move to Sidebar") { await model.moveFavoriteToPinned(b, pinned: false) }
    }

    @Test func undoingAFavoriteMadeFromTheShownTabKeepsItsPage() async throws {
        let a = try await open("a")
        let page = try #require(model.pool.livePage(for: a))
        await model.addToFavorites(a)
        await model.undoOrganizing()
        #expect(model.tabs.contains { $0.id == a })
        #expect(model.selectedTabID == a)
        #expect(model.pool.livePage(for: a) === page, "The same page, as when it became a favorite")
    }

    @Test func splitsMadeAndSeparated() async throws {
        let a = try await open("a")
        let b = try await open("b")
        model.select(a)
        try await checkUndoAndRedo("Split View") { await model.addToSplit(b) }
        try await checkUndoAndRedo("Separate Split View") { await model.separateSelectedSplit() }
    }

    @Test func spacesMadeRenamedAndDeleted() async throws {
        let home = try #require(model.space)
        try await open("a")
        try await checkUndoAndRedo("Rename Space") { await model.renameSpace(home.id, to: "Personal") }
        try await checkUndoAndRedo("New Space") { await model.createSpace(name: "Work") }
        #expect(model.space?.name == "Work", "Redo shows the Space again")
        let work = try #require(model.space)
        try await open("w")
        await model.selectSpace(home.id)
        try await checkUndoAndRedo("Delete Space") { await model.deleteSpace(work.id) }
        await model.undoOrganizing()
        await model.selectSpace(work.id)
        #expect(paths == ["w"])
    }

    @Test func undoingTheShownSpacesCreationShowsTheOneBefore() async throws {
        let home = try #require(model.space)
        await model.createSpace(name: "Work")
        await model.undoOrganizing()
        #expect(model.space?.id == home.id)
        #expect(model.spaces.map(\.id) == [home.id])
    }

    @Test func undoingADeletedShownSpaceShowsItAgain() async throws {
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        try await open("w")
        await model.deleteSpace(work.id)
        #expect(model.space?.id != work.id)
        await model.undoOrganizing()
        #expect(model.space?.id == work.id)
        #expect(paths == ["w"])
    }

    @Test func aNewActionClearsRedo() async throws {
        let a = try await open("a")
        await model.setPinned(true, tabID: a)
        await model.undoOrganizing()
        #expect(model.organizingRedoName == "Pin Tab")
        await model.renameTab(a, to: "Inbox")
        #expect(model.organizingRedoName == nil)
    }

    @Test func aStepIsForgottenWhenItsTabIsClosedByOtherMeans() async throws {
        let a = try await open("a")
        try await open("b")
        await model.setPinned(true, tabID: a)
        await model.setPinned(false, tabID: a)
        #expect(model.organizingUndoName == "Unpin Tab")
        // Closed by the engine (an extension), which records nothing itself.
        await model.closeTab(a)
        await model.pruneOrganizingHistory()
        #expect(model.organizingUndoName == nil)
        #expect(model.organizingHistory.undoSteps.isEmpty)
    }

    @Test func theNoticesUndoIsEditUndo() async throws {
        try await open("a")
        let b = try await open("b")
        await model.closeTab(b, byPerson: true)
        await model.undoNotice()
        #expect(paths == ["a", "b"])
        #expect(model.organizingRedoName == "Close Tab", "Redo can close it again")
    }

    @Test func anOlderStepsNoticeUndoesItAlone() async throws {
        try await open("a")
        let b = try await open("b")
        let c = try await open("c")
        await model.closeTab(b, byPerson: true)
        let undo = try #require(model.notice?.undo)
        await model.setPinned(true, tabID: c)
        await undo()
        #expect(model.tabs.contains { $0.id == b })
        #expect(model.organizingUndoName == "Pin Tab", "The later step is still there")
        #expect(model.organizingRedoName == nil)
    }

    @Test func aStepWhoseRowsAreAllGoneIsForgotten() async throws {
        let a = try await open("a")
        try await open("b")
        await model.setPinned(true, tabID: a)
        // Closed by other means (an extension), which isn't a step.
        try await model.store.archiveTab(id: a)
        await model.pruneOrganizingHistory()
        #expect(model.organizingUndoName == nil)
        #expect(try await model.store.tab(id: a)?.archivedAt != nil)
    }

    /// Undoing a new Space that has tabs opened in it since would delete them too, so it says
    /// it can't, and leaves the Space and its tabs.
    @Test func undoingANewSpaceWithTabsOpenedSinceSaysItCant() async throws {
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        try await open("w")
        await model.undoOrganizing()
        #expect(model.notice?.message == "Can't undo New Space")
        #expect(model.space?.id == work.id)
        #expect(paths == ["w"])
        #expect(model.organizingUndoName == nil)
    }

    /// Two actions at once (⌘W pressed twice quickly) are two steps, each its own notice's.
    @Test func actionsAtOnceAreStepsOfTheirOwn() async throws {
        let a = try await open("a")
        let b = try await open("b")
        try await open("c")
        let first = Task { await model.closeTab(a, byPerson: true) }
        let second = Task { await model.closeTab(b, byPerson: true) }
        await first.value
        await second.value
        #expect(model.organizingHistory.undoSteps.map(\.name) == ["Close Tab", "Close Tab"])
        #expect(paths == ["c"])
        await model.undoNotice()
        #expect(paths == ["b", "c"], "The notice says b closed, and its Undo brings back only b")
        await model.undoOrganizing()
        #expect(paths == ["a", "b", "c"])
    }

    /// Undo pressed while an action is still being saved waits for it, and undoes it.
    @Test func undoDuringAnActionWaitsForIt() async throws {
        let a = try await open("a")
        let b = try await open("b")
        await model.setPinned(true, tabID: a)
        let closing = Task { await model.closeTab(b, byPerson: true) }
        let undoing = Task { await model.undoOrganizing() }
        await closing.value
        await undoing.value
        #expect(model.organizingUndoName == "Pin Tab")
        #expect(model.organizingRedoName == "Close Tab")
        #expect(model.tabs.contains { $0.id == b && $0.archivedAt == nil })
        #expect(model.tabs.first { $0.id == a }?.isPinned == true)
    }

    /// A page keeps its profile (hard rule 6): a favorite that comes back as a tab of a Space
    /// that has moved to another profile since doesn't keep its page.
    @Test func aPageNeverComesBackUnderAnotherProfile() async throws {
        let a = try await open("a")
        try await open("b")
        model.select(a)
        let home = try #require(model.space)
        await model.addToFavorites(a)
        let other = try await model.store.createProfile(name: "Work")
        await model.moveSpace(home.id, toProfile: other.id)
        try await waitUntil { model.space?.profileID == other.id }
        await model.undoOrganizing()
        #expect(model.tabs.contains { $0.id == a })
        #expect(model.pool.liveProfileID(for: a) != home.profileID)
    }
}
