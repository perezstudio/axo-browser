import AxoPersistence
import Foundation
import GRDB
import Testing
@testable import AxoCore

/// Undo and Redo for organizing the sidebar (#118): steps recorded as the rows an action
/// changed, written back exactly, and forgotten once what they act on has gone another way.
struct OrganizingUndoTests {
    let store: TabStore
    let space: Space

    init() async throws {
        store = try TabStore.makeInMemory()
        space = try await store.bootstrap()
    }

    private var scope: OrganizingScope {
        OrganizingScope(spaceIDs: [space.id], profileIDs: [space.profileID])
    }

    private func pinnedTab(_ name: String, in spaceID: Space.ID? = nil) async throws -> Tab {
        let tab = try await store.openTab(url: URL(string: "https://example.com/\(name)")!, title: name, in: spaceID ?? space.id)
        try await store.setPinned(true, tabID: tab.id)
        return try #require(try await store.tab(id: tab.id))
    }

    /// Records `action` over `scope` as a step.
    private func record(_ name: String, scope: OrganizingScope? = nil, _ action: () async throws -> Void) async throws -> OrganizingStep {
        let scope = scope ?? self.scope
        let before = try await store.organizingSnapshot(of: scope)
        try await action()
        let after = try await store.organizingSnapshot(of: scope)
        let focus = OrganizingStep.Focus(spaceID: space.id, tabID: nil)
        return OrganizingStep(name: name, change: OrganizingChange(from: before, to: after), before: focus, after: focus)
    }

    /// Every organizing row in the database, to compare whole states.
    private func everything() async throws -> [String] {
        try await store.database.writer.read { db in
            try OrganizingTable.allCases.flatMap { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table.rawValue)").map { "\(table.rawValue): \($0)" }
            }.sorted()
        }
    }

    @Test func undoingADeletedFolderBringsItAndItsTabsBackInPlace() async throws {
        let mail = try await pinnedTab("Mail")
        let folder = try await store.createFolder(named: "Work", in: space.id)
        let docs = try await pinnedTab("Docs")
        try await store.movePinnedItem(.tab(docs.id), into: folder.id, after: nil)
        let state = try await everything()

        let step = try await record("Delete Folder") { try await store.deleteFolder(id: folder.id) }
        #expect(try await store.folders(in: space.id).isEmpty)
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)

        #expect(try await store.applyOrganizing(step.change, undoing: false))
        #expect(try await store.folders(in: space.id).isEmpty)
        #expect(try await store.tab(id: docs.id)?.folderID == nil)
        #expect(try await store.tab(id: mail.id)?.isPinned == true)
    }

    /// Deleting a folder moves its folders and tabs up a level; undoing and redoing it must
    /// never let the database's cascades delete them or take them out of their folders.
    @Test func nestedFoldersSurviveUndoAndRedo() async throws {
        let outer = try await store.createFolder(named: "Outer", in: space.id)
        let middle = try await store.createFolder(named: "Middle", in: space.id, parent: outer.id)
        let inner = try await store.createFolder(named: "Inner", in: space.id, parent: middle.id)
        let tab = try await pinnedTab("Docs")
        try await store.movePinnedItem(.tab(tab.id), into: middle.id, after: nil)
        let state = try await everything()

        let step = try await record("Delete Folder") { try await store.deleteFolder(id: outer.id) }
        let deleted = try await everything()
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
        #expect(try await store.applyOrganizing(step.change, undoing: false))
        #expect(try await everything() == deleted)
        let folders = try await store.folders(in: space.id)
        #expect(folders.first { $0.id == inner.id }?.parentID == middle.id)
        #expect(folders.first { $0.id == middle.id }?.parentID == nil)
        #expect(try await store.tab(id: tab.id)?.folderID == middle.id)
    }

    /// Undoing a new folder that a folder was moved into takes the folder back out first.
    @Test func undoingANewFolderKeepsTheFolderMovedIntoIt() async throws {
        let moved = try await store.createFolder(named: "Moved", in: space.id)
        let inside = try await store.createFolder(named: "Inside", in: space.id, parent: moved.id)
        let state = try await everything()

        let step = try await record("New Folder") {
            let made = try await store.createFolder(named: "New", in: space.id)
            try await store.movePinnedItem(.folder(moved.id), into: made.id, after: nil)
        }
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
        #expect(try await store.folders(in: space.id).contains { $0.id == inside.id })
    }

    /// A new Space with tabs opened in it since isn't deleted by Undo: it would take them along.
    @Test func undoingANewSpaceWithTabsOpenedSinceWritesNothing() async throws {
        var made: Space?
        let step = try await record("New Space", scope: OrganizingScope()) {
            made = try await store.createSpace(name: "Work", profileID: space.profileID)
        }
        let work = try #require(made)
        let tab = try await store.openTab(url: URL(string: "https://example.com/w")!, title: "w", in: work.id)
        let state = try await everything()

        #expect(try await store.applyOrganizing(step.change, undoing: true) == false)
        #expect(try await everything() == state)
        #expect(try await store.tab(id: tab.id) != nil)
    }

    /// Asking whether a step would apply writes nothing.
    @Test func checkingAStepWritesNothing() async throws {
        let tab = try await pinnedTab("Mail")
        let step = try await record("Unpin Tab") { try await store.setPinned(false, tabID: tab.id) }
        let state = try await everything()
        #expect(try await store.canApplyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
        try await store.archiveTab(id: tab.id)
        #expect(try await store.canApplyOrganizing(step.change, undoing: true) == false)
    }

    /// Undo never puts a folder inside itself, however the folders moved since.
    @Test func anUndoThatWouldMakeAFolderCycleWritesNothing() async throws {
        let parent = try await store.createFolder(named: "B", in: space.id)
        let child = try await store.createFolder(named: "A", in: space.id, parent: parent.id)
        let step = try await record("Move") { try await store.movePinnedItem(.folder(child.id), into: nil, after: nil) }
        // Elsewhere (another device, an extension), B goes into A.
        try await store.movePinnedItem(.folder(parent.id), into: child.id, after: nil)
        let state = try await everything()

        #expect(try await store.applyOrganizing(step.change, undoing: true) == false)
        #expect(try await everything() == state)
    }

    /// Undo never leaves a split with one tab.
    @Test func anUndoThatWouldLeaveASplitWithOneTabWritesNothing() async throws {
        let first = try await store.openTab(url: URL(string: "https://example.com/1")!, title: "1", in: space.id)
        let second = try await store.openTab(url: URL(string: "https://example.com/2")!, title: "2", in: space.id)
        let split = try await store.addToSplit(second.id, with: first.id)
        let step = try await record("Separate Split View") { try await store.separateSplit(split.id) }
        try await store.archiveTab(id: second.id)
        let state = try await everything()

        #expect(try await store.applyOrganizing(step.change, undoing: true) == false)
        #expect(try await everything() == state)
    }

    @Test func undoKeepsWhatPagesChangedSince() async throws {
        let tab = try await pinnedTab("Mail")
        let step = try await record("Unpin Tab") { try await store.setPinned(false, tabID: tab.id) }
        // The page goes elsewhere after the action; undo pins it again without taking it back.
        let elsewhere = URL(string: "https://example.com/inbox")!
        try await store.updateTab(id: tab.id, url: elsewhere, title: "Inbox")

        #expect(try await store.applyOrganizing(step.change, undoing: true))
        let restored = try #require(try await store.tab(id: tab.id))
        #expect(restored.isPinned)
        #expect(restored.sortKey == tab.sortKey)
        #expect(restored.url == elsewhere)
        #expect(restored.title == "Inbox")
    }

    @Test func anActionThatOnlyTouchesPagesIsNoStep() async throws {
        let tab = try await pinnedTab("Mail")
        let step = try await record("Nothing") {
            try await store.updateTab(id: tab.id, url: URL(string: "https://example.com/other")!, title: "Other")
            try await store.markActive(id: tab.id)
        }
        #expect(step.change.isEmpty)
    }

    @Test func aClosedTabComesBackToItsPlaceAndItsSplit() async throws {
        let first = try await store.openTab(url: URL(string: "https://example.com/1")!, title: "1", in: space.id)
        let second = try await store.openTab(url: URL(string: "https://example.com/2")!, title: "2", in: space.id)
        _ = try await store.addToSplit(second.id, with: first.id)
        let state = try await everything()

        let step = try await record("Close Tab") { try await store.archiveTab(id: second.id) }
        #expect(step.change.presence(undone: false)[OrganizingRowKey(.tab, id: second.id)] == .archived)
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
    }

    @Test func undoingADeletedSpaceBringsBackItsRowsAndHistory() async throws {
        let other = try await store.createSpace(name: "Work", profileID: space.profileID)
        let tab = try await pinnedTab("Mail", in: other.id)
        let folder = try await store.createFolder(named: "Docs", in: other.id)
        try await store.movePinnedItem(.tab(tab.id), into: folder.id, after: nil)
        _ = try await LinkRouteStore(database: store.database).add(.domain, value: "example.com", spaceID: other.id)
        let history = HistoryStore(database: store.database)
        try await history.recordVisit(to: URL(string: "https://example.com/a")!, title: "A", profileID: space.profileID, spaceID: other.id)
        try await history.recordVisit(to: URL(string: "https://example.com/b")!, title: "B", profileID: space.profileID, spaceID: other.id)
        let state = try await everything()

        let deleting = OrganizingScope(spaceIDs: [other.id], profileIDs: [space.profileID], includesHistory: true)
        let step = try await record("Delete Space", scope: deleting) { try await store.deleteSpace(id: other.id) }
        // One page leaves the history meanwhile: its visit can't come back.
        try await store.database.writer.write { db in
            try db.execute(sql: "DELETE FROM historyItem WHERE url = ?", arguments: ["https://example.com/b"])
        }
        #expect(try await store.applyOrganizing(step.change, undoing: true))

        #expect(try await store.spaces().map(\.id).contains(other.id))
        #expect(try await store.tab(id: tab.id)?.folderID == folder.id)
        let visits = try await store.database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM historyVisit WHERE spaceID = ?", arguments: [other.id])
        }
        #expect(visits == 1)
        #expect(try await everything().filter { !$0.hasPrefix("historyVisit") }
            == state.filter { !$0.hasPrefix("historyVisit") })
    }

    @Test func movingAcrossSpacesUndoesAndRedoes() async throws {
        let other = try await store.createSpace(name: "Work", profileID: space.profileID)
        let tab = try await pinnedTab("Mail")
        let state = try await everything()
        let both = OrganizingScope(spaceIDs: [space.id, other.id], profileIDs: [space.profileID])

        let step = try await record("Move to Space", scope: both) { try await store.moveTab(id: tab.id, toSpace: other.id) }
        let moved = try await everything()
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
        #expect(try await store.applyOrganizing(step.change, undoing: false))
        #expect(try await everything() == moved)
    }

    @Test func aTabMadeAFavoriteComesBackAsTheTab() async throws {
        let tab = try await store.openTab(url: URL(string: "https://example.com/mail")!, title: "Mail", in: space.id)
        let state = try await everything()
        let step = try await record("Add to Favorites") { _ = try await store.favorites.add(fromTab: tab.id) }

        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await everything() == state)
        #expect(try await store.favorites.favorites(for: space.profileID).isEmpty)
    }

    @Test func rowsThatMovedOnSinceAreLeftAlone() async throws {
        let tabs = [try await pinnedTab("A"), try await pinnedTab("B")]
        let step = try await record("Close Tabs") { try await store.archiveTabs(ids: tabs.map(\.id)) }
        // One is reopened meanwhile, at the end: Undo brings back the other, in its place.
        let reopened = try await store.restoreTab(id: tabs[1].id)

        #expect(try await store.applyOrganizing(step.change, undoing: true))
        #expect(try await store.tab(id: tabs[0].id)?.archivedAt == nil)
        #expect(try await store.tab(id: tabs[0].id)?.sortKey == tabs[0].sortKey)
        #expect(try await store.tab(id: tabs[1].id)?.sortKey == reopened.sortKey)
    }

    @Test func whatCantStandOnItsOwnWritesNothing() async throws {
        // A move into a folder, undone, and then the folder deleted: the tab can't move back
        // into a folder that's gone, so Redo writes nothing.
        let tab = try await pinnedTab("Mail")
        let folder = try await store.createFolder(named: "Work", in: space.id)
        let step = try await record("Move to Folder") { try await store.movePinnedItem(.tab(tab.id), into: folder.id, after: nil) }
        #expect(try await store.applyOrganizing(step.change, undoing: true))
        try await store.deleteFolder(id: folder.id)
        let state = try await everything()

        #expect(try await store.applyOrganizing(step.change, undoing: false) == false)
        #expect(try await everything() == state)
    }

    @Test func aStepWhoseTabWasClosedSinceIsStaleAndWritesNothing() async throws {
        let tab = try await pinnedTab("Mail")
        let step = try await record("Unpin Tab") { try await store.setPinned(false, tabID: tab.id) }
        try await store.archiveTab(id: tab.id)
        let state = try await everything()

        #expect(try await store.applyOrganizing(step.change, undoing: true) == false)
        #expect(try await everything() == state)
    }

    // MARK: The history

    private func step(_ name: String, _ action: () async throws -> Void) async throws -> OrganizingStep {
        try await record(name, action)
    }

    @Test func recordingANewStepClearsRedo() async throws {
        var history = OrganizingHistory()
        let tab = try await pinnedTab("Mail")
        let unpin = try await step("Unpin Tab") { try await store.setPinned(false, tabID: tab.id) }
        history.record(unpin)
        history.didUndo(unpin)
        #expect(history.nextRedo?.id == unpin.id)
        #expect(history.nextUndo == nil)

        let rename = try await step("Rename Tab") { try await store.renameTab(id: tab.id, to: "Inbox") }
        history.record(rename)
        #expect(history.nextRedo == nil)
        #expect(history.nextUndo?.name == "Rename Tab")
    }

    @Test func stepsAreForgottenWhenWhatTheyActOnIsGone() async throws {
        var history = OrganizingHistory()
        let kept = try await pinnedTab("Kept")
        let closed = try await pinnedTab("Closed")
        let unpinKept = try await step("Unpin Tab") { try await store.setPinned(false, tabID: kept.id) }
        let unpinClosed = try await step("Unpin Tab") { try await store.setPinned(false, tabID: closed.id) }
        history.record(unpinKept)
        history.record(unpinClosed)

        // Closed by other means (Close Idle Tabs, an extension, another device).
        try await store.archiveTab(id: closed.id)
        let forgotten = history.prune(current: try await store.organizingPresence(of: history.keys))
        #expect(forgotten.map(\.id) == [unpinClosed.id])
        #expect(history.undoSteps.map(\.id) == [unpinKept.id])
    }

    @Test func aStepThatOnlyWorksAfterTheOnesAboveItIsKept() async throws {
        // A tab made a favorite, then the favorite moved back to the sidebar: the tab row is
        // there now and the favorite isn't, which is right for the first step once the second
        // is undone.
        var history = OrganizingHistory()
        let tab = try await store.openTab(url: URL(string: "https://example.com/mail")!, title: "Mail", in: space.id)
        let favorite = try await step("Add to Favorites") { _ = try await store.favorites.add(fromTab: tab.id) }
        let back = try await step("Move to Sidebar") { _ = try await store.favorites.moveToTab(tab.id, in: space.id, pinned: false) }
        history.record(favorite)
        history.record(back)

        #expect(history.prune(current: try await store.organizingPresence(of: history.keys)).isEmpty)
        #expect(history.undoSteps.count == 2)
    }

    @Test func theHistoryKeepsItsLatestSteps() async throws {
        var history = OrganizingHistory()
        let tab = try await pinnedTab("Mail")
        let rename = try await step("Rename Tab") { try await store.renameTab(id: tab.id, to: "Inbox") }
        for _ in 0..<(OrganizingHistory.limit + 5) {
            history.record(OrganizingStep(name: rename.name, change: rename.change, before: rename.before, after: rename.after))
        }
        #expect(history.undoSteps.count == OrganizingHistory.limit)
    }
}
