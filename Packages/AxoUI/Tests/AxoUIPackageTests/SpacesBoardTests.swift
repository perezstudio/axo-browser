import AxoCore
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// The Library's Spaces board.
@MainActor
struct SpacesBoardTests {
    private func makeModel(_ names: [String]) async throws -> (BrowserModel, TabStore) {
        let store = try TabStore.makeInMemory()
        let model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        model.library.animates = { false }
        await model.start()
        for name in names { await model.createSpace(name: name) }
        return (model, store)
    }

    private func url(_ name: String) -> URL { URL(string: "http://127.0.0.1:9/\(name)")! }

    // MARK: Dragging columns

    @Test func theOthersMakeRoomForTheDraggedColumn() {
        var drag = BoardReorder(index: 1, count: 4, step: 262)
        #expect(drag.target == 1)
        drag.translation = 120
        #expect(drag.target == 1, "Not halfway yet")
        drag.translation = 400
        #expect(drag.target == 3)
        #expect((0..<4).map(drag.offset(of:)) == [0, 400, -262, -262])
        drag.translation = -200
        #expect(drag.target == 0)
        #expect((0..<4).map(drag.offset(of:)) == [262, -200, 0, 0])
        drag.translation = 9000
        #expect(drag.target == 3, "Never past the last")
    }

    @Test func aDroppedSpaceMovesAtOnceAndIsSaved() async throws {
        let (model, store) = try await makeModel(["B", "C"])
        let ids = model.spaces.map(\.id)
        let save = try #require(model.moveSpace(ids[2], to: 0))
        #expect(model.spaces.map(\.id) == [ids[2], ids[0], ids[1]], "Before it's saved")
        // Another before the first is saved.
        let next = try #require(model.moveSpace(ids[0], to: 2))
        await save.value
        await next.value
        #expect(model.spaces.map(\.id) == [ids[2], ids[1], ids[0]])
        #expect(try await store.spaces().map(\.id) == [ids[2], ids[1], ids[0]])
        #expect(model.moveSpace(ids[2], to: 0) == nil, "There already")
        #expect(model.moveSpace(UUID(), to: 0) == nil)
    }

    /// Reads of the Spaces while moves are being saved keep the order they come to.
    @Test func readsMidMoveKeepTheNewOrder() async throws {
        let (model, _) = try await makeModel(["B", "C"])
        let ids = model.spaces.map(\.id)
        let save = try #require(model.moveSpace(ids[2], to: 0))
        try await model.refreshSpaces()
        #expect(model.spaces.map(\.id) == [ids[2], ids[0], ids[1]])
        await save.value
        #expect(model.spaceMoves.count == 0)

        // One that arrived meanwhile keeps its place; a deleted one is gone.
        let spaces = model.spaces
        let mixed = BrowserModel.spaces(spaces, inOrder: [spaces[2].id, UUID(), spaces[0].id])
        #expect(mixed.map(\.id) == [spaces[2].id, spaces[1].id, spaces[0].id])
    }

    @Test func aDragEndsWhenTheSpacesChange() {
        let ids = (0..<3).map { _ in UUID() }
        let drag = BoardDrag(step: 100)
        drag.move(ids[0], by: 120, in: ids)
        #expect(ids.map(drag.offset(of:)) == [120, -100, 0])
        drag.ordersChanged(to: ids)
        #expect(drag.spaceID == ids[0], "Nothing changed")

        // The dragged Space's neighbor is deleted: everything goes back, and the rest of the
        // drag does nothing.
        let left = [ids[0], ids[2]]
        drag.ordersChanged(to: left)
        #expect(left.map(drag.offset(of:)) == [0, 0])
        drag.move(ids[0], by: 150, in: left)
        #expect(drag.spaceID == nil && drag.drop() == nil)

        // The next one works.
        drag.gestureEnded()
        drag.move(ids[0], by: 150, in: left)
        let drop = drag.drop()
        #expect(drop?.id == ids[0] && drop?.index == 1)
        #expect(drag.spaceID == nil && drag.offset(of: ids[0]) == 0)
    }

    /// Closing the Library cancels a drag: letting go afterwards moves nothing.
    @Test func aCancelledDragMovesNothing() {
        let ids = (0..<3).map { _ in UUID() }
        let drag = BoardDrag(step: 100)
        drag.cancel()
        drag.move(ids[0], by: 120, in: ids)
        #expect(drag.spaceID == ids[0], "With no drag there's nothing to cancel")
        drag.cancel()
        #expect(ids.map(drag.offset(of:)) == [0, 0, 0])
        drag.move(ids[0], by: 150, in: ids)
        #expect(drag.drop() == nil)
        drag.gestureEnded()
        drag.move(ids[0], by: 150, in: ids)
        #expect(drag.drop()?.index == 2)
    }

    /// The board hears of the deletion first, then the dragged column's handle goes, with no end
    /// of its gesture.
    @Test func deletingTheDraggedSpaceLeavesTheNextDragWorking() {
        let ids = (0..<3).map { _ in UUID() }
        let drag = BoardDrag(step: 100)
        drag.move(ids[0], by: 120, in: ids)
        let left = [ids[1], ids[2]]
        drag.ordersChanged(to: left)
        drag.handleDisappeared(of: ids[0])
        drag.move(ids[1], by: 100, in: left)
        #expect(drag.drop()?.index == 1)
        // Another column's handle going doesn't end a drag.
        drag.move(ids[1], by: 100, in: left)
        drag.handleDisappeared(of: ids[2])
        #expect(drag.spaceID == ids[1])
    }

    /// Deleting a Space while a move is being saved keeps the others where they were moved.
    @Test func deletingMidMoveKeepsTheNewOrder() async throws {
        let (model, _) = try await makeModel(["B", "C", "D"])
        let ids = model.spaces.map(\.id)
        let save = try #require(model.moveSpace(ids[2], to: 0))
        // As read before the move is saved.
        let read = model.spaces.sorted { ids.firstIndex(of: $0.id)! < ids.firstIndex(of: $1.id)! }.filter { $0.id != ids[3] }
        #expect(model.inMovedOrder(read).map(\.id) == [ids[2], ids[0], ids[1]])
        await model.deleteSpace(ids[3])
        await save.value
        #expect(model.spaces.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(model.inMovedOrder(read) == read, "Nothing being saved")
    }

    // MARK: Going to tabs

    @Test func aSplitOpensOnItsLastFocusedPane() async throws {
        let (model, _) = try await makeModel([])
        let split = UUID(), space = UUID()
        let panes = ["a", "b"].map { AxoCore.Tab(spaceID: space, url: url($0), title: $0, sortKey: $0, splitID: split) }
        #expect(model.boardPane(of: panes, row: panes[0]).id == panes[0].id)
        model.focusedPaneBySplit[split] = panes[1].id
        #expect(model.boardPane(of: panes, row: panes[0]).id == panes[1].id)
        model.focusedPaneBySplit[split] = UUID()
        #expect(model.boardPane(of: panes, row: panes[0]).id == panes[0].id, "Closed since")
    }

    @Test func aTabOfAnotherSpaceOpensThere() async throws {
        let (model, _) = try await makeModel([])
        let home = try #require(model.space).id
        await model.openTab(url: url("a"))
        let first = try #require(model.selectedTabID)
        await model.openTab(url: url("b"))
        await model.createSpace(name: "Second")
        await model.openTab(url: url("c"))

        model.showLibrary(.spaces)
        await model.openFromBoard(first, in: home)
        #expect(model.space?.id == home && model.selectedTabID == first, "Not the tab it showed last")
        #expect(!model.library.isOpen)

        // The tab showing already: only the Library goes.
        model.showLibrary(.spaces)
        await model.openFromBoard(first, in: home)
        #expect(model.selectedTabID == first && !model.library.isOpen)
    }

    @Test func aTabClosedMeanwhileOpensItsSpaceAsItWas() async throws {
        let (model, _) = try await makeModel([])
        let home = try #require(model.space).id
        await model.openTab(url: url("a"))
        await model.openTab(url: url("b"))
        let last = model.selectedTabID
        await model.createSpace(name: "Second")
        await model.openFromBoard(UUID(), in: home)
        #expect(model.space?.id == home && model.selectedTabID == last)
    }

    @Test func aSpacesNameGoesThereAndTheShownOnesClosesTheLibrary() async throws {
        let (model, _) = try await makeModel(["Second"])
        let spaces = model.spaces.map(\.id)
        model.showLibrary(.spaces)
        await model.openFromBoard(spaces[0])
        #expect(model.space?.id == spaces[0] && !model.library.isOpen)
        model.showLibrary(.spaces)
        await model.openFromBoard(spaces[0])
        #expect(!model.library.isOpen)
    }

    // MARK: What it shows

    @Test func everySpaceHasItsRows() async throws {
        let (model, _) = try await makeModel([])
        await model.openTab(url: url("a"))
        await model.createSpace(name: "Second")
        await model.openTab(url: url("b"))
        await model.openTab(url: url("c"))
        await model.loadSpacePreviews()
        #expect(model.boardRows.map(\.space.id) == model.spaces.map(\.id))
        #expect(model.boardRows.map { $0.rows?.rows.count } == [1, 2])
    }

    /// Any Space's column takes its theme as it's edited, not only the shown one's.
    @Test func aColumnShowsTheThemeBeingEdited() async throws {
        let (model, _) = try await makeModel(["Second"])
        let home = model.spaces[0]
        let theme = SpaceTheme(colors: [ThemeColor(red: 0.2, green: 0.4, blue: 0.8)])
        #expect(model.sidebarTheme(of: home) == nil)
        model.beginEditingTheme(for: home.id, in: .board)
        model.previewTheme(theme)
        #expect(model.sidebarTheme(of: home) == theme)
        #expect(model.sidebarTheme(of: model.spaces[1]) == nil)
        model.closeThemeEditor(save: false)
        #expect(model.sidebarTheme(of: home) == nil)
    }

    @Test func theBoardsThemeEditorIsLostWithItsColumn() async throws {
        let (model, _) = try await makeModel(["Second"])
        let home = model.spaces[0].id
        model.showLibrary(.spaces)
        model.beginEditingTheme(for: home, in: .board)
        #expect(!model.hasLostBoardThemeEditor)
        // Leaving the board closes it at once, with no window to notice.
        model.showLibrary(.history)
        #expect(model.themeEditing == nil)
        model.showLibrary(.spaces)
        model.beginEditingTheme(for: home, in: .board)
        model.hideLibrary()
        #expect(model.themeEditing == nil)
        // Nothing else's editor does.
        model.showLibrary(.spaces)
        model.beginEditingTheme(for: home, in: .window)
        model.showLibrary(.history)
        #expect(model.themeEditing?.isOpen == true)
        model.closeThemeEditor(save: false)

        model.showLibrary(.spaces)
        model.beginEditingTheme(for: home, in: .board)
        #expect(!model.hasLostBoardThemeEditor)
        await model.deleteSpace(home)
        #expect(model.hasLostBoardThemeEditor)
        model.closeThemeEditor(save: true)
        #expect(model.themeEditing == nil)
    }

    /// Deleting the shown Space from its column leaves the board open on the others.
    @Test func deletingTheShownSpaceKeepsTheBoard() async throws {
        let (model, _) = try await makeModel(["Second"])
        let shown = try #require(model.space).id
        model.showLibrary(.spaces)
        await model.deleteSpace(shown)
        #expect(model.space?.id != shown && model.library.isOpen)
    }

    #if os(macOS)
    /// The Library gives way to popovers of what it covers, not to sheets or the board's own.
    @Test func onlyTheSidebarsPopoversCloseTheLibrary() async throws {
        let (model, _) = try await makeModel([])
        let home = try #require(model.space).id
        #expect(!FloatingSidebar.hangsFromSidebar(model))
        model.isCreatingSpace = true
        model.beginEditingTheme(for: home, in: .board)
        #expect(!FloatingSidebar.hangsFromSidebar(model))
        model.beginEditingTheme(for: home, in: .spaceName)
        #expect(FloatingSidebar.hangsFromSidebar(model))
        model.closeThemeEditor(save: false)
        model.isShowingSiteSettings = true
        #expect(FloatingSidebar.hangsFromSidebar(model))
    }
    #endif
}
