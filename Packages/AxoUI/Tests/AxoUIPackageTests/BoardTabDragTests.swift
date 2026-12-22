import AxoCore
import AxoWebTestSupport
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

/// Dragging tabs on the Library's Spaces board.
@MainActor
struct BoardTabDragTests {
    // MARK: Where a drop lands

    private let space = UUID(), p = UUID(), inFolder = UUID(), a = UUID(), b = UUID(), dragged = UUID()
    private let folder = UUID(), closed = UUID()

    /// p, an open folder holding one tab, a closed folder, the hairline, a, b.
    private var layout: BoardColumnLayout {
        BoardColumnLayout(spaceID: space, rows: [
            .init(item: .tab(p), isPinned: true),
            .init(item: .folder(folder), isPinned: true, isOpen: true),
            .init(item: .tab(inFolder), isPinned: true, parent: folder, depth: 1),
            .init(item: .folder(closed), isPinned: true),
            .init(item: .tab(a)),
            .init(item: .tab(b)),
        ])
    }

    private func place(_ pinned: Bool, _ position: TabPlace.Position, in folder: Folder.ID? = nil) -> TabPlace {
        TabPlace(spaceID: space, isPinned: pinned, folderID: folder, position: position)
    }

    @Test func aDropGoesBesideTheRowUnderIt() {
        func drop(_ y: CGFloat) -> BoardDrop? { layout.drop(at: y, dragging: dragged) }
        #expect(drop(-1) == BoardDrop(place: place(true, .start), mark: .line(y: 0, depth: 0)), "On the Space's name")
        #expect(drop(5) == BoardDrop(place: place(true, .start), mark: .line(y: 0, depth: 0)))
        #expect(drop(30) == BoardDrop(place: place(true, .after(.tab(p))), mark: .line(y: 36, depth: 0)))
        // The open folder: beside it, in it, and before its first row.
        #expect(drop(38)?.place == place(true, .after(.tab(p))))
        #expect(drop(54) == BoardDrop(place: place(true, .end, in: folder), mark: .folder(y: 36, depth: 0)))
        #expect(drop(70) == BoardDrop(place: place(true, .start, in: folder), mark: .line(y: 72, depth: 1)))
        #expect(drop(74)?.place == place(true, .start, in: folder))
        #expect(drop(100) == BoardDrop(place: place(true, .after(.tab(inFolder)), in: folder), mark: .line(y: 108, depth: 1)))
        // The closed one: beside it above and below, and in it.
        #expect(drop(110)?.place == place(true, .after(.folder(folder))), "After the folder, not the tab in it")
        #expect(drop(126)?.mark == .folder(y: 108, depth: 0))
        #expect(drop(140)?.place == place(true, .after(.folder(closed))))
        // The hairline: the end of the pinned tabs, then the start of the tabs.
        #expect(drop(148) == BoardDrop(place: place(true, .end), mark: .line(y: 144, depth: 0)))
        #expect(drop(156) == BoardDrop(place: place(false, .start), mark: .line(y: 160, depth: 0)))
        #expect(drop(180)?.place == place(false, .after(.tab(a))))
        #expect(drop(.infinity) == BoardDrop(place: place(false, .end), mark: .line(y: 232, depth: 0)))
    }

    @Test func aTabHasNowhereToGoWhereItIs() {
        #expect(layout.drop(at: 170, dragging: a) == nil, "On itself")
        #expect(layout.drop(at: 198, dragging: a) == nil, "Just after itself")
        #expect(layout.drop(at: 156, dragging: a) == nil, "First already")
        #expect(layout.drop(at: 185, dragging: b) == nil, "After a already")
        #expect(layout.drop(at: 900, dragging: b) == nil, "Last already")
        #expect(layout.drop(at: 225, dragging: a)?.place == place(false, .after(.tab(b))))
        #expect(layout.drop(at: 54, dragging: inFolder) == nil, "The folder's last already")
    }

    @Test func anEmptyColumnTakesTabsAndItsNamePins() {
        let empty = BoardColumnLayout(spaceID: space, rows: [])
        #expect(!empty.hasDivider)
        #expect(empty.drop(at: 40, dragging: a)?.place == place(false, .end))
        #expect(empty.drop(at: -1, dragging: a)?.place == place(true, .start))
        // Only pinned tabs: under them are the tabs.
        let pinned = BoardColumnLayout(spaceID: space, rows: [.init(item: .tab(p), isPinned: true)])
        #expect(pinned.drop(at: 50, dragging: a)?.place == place(false, .end))
    }

    // MARK: The drag

    /// Two columns side by side, their lists from 44 to 444 on a 600 pt board.
    private func makeDrag(second: UUID, split: Bool = false) -> BoardTabDrag {
        let drag = BoardTabDrag()
        drag.boardSize = CGSize(width: 600, height: 500)
        drag.setLayout(BoardColumnLayout(spaceID: space, rows: [.init(item: .tab(a), isSplit: split), .init(item: .tab(b))]))
        drag.setLayout(BoardColumnLayout(spaceID: second, rows: [.init(item: .tab(p))]))
        for (id, x) in [(space, CGFloat(40)), (second, 302)] {
            drag.setList(CGRect(x: x, y: 44, width: 250, height: 400), of: id)
            drag.setContentTop(44, of: id)
        }
        return drag
    }

    @Test func aTabFollowsThePointerToAnotherColumn() throws {
        let second = UUID()
        let drag = makeDrag(second: second)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 64, y: 54), in: space) { _ in "A" }
        let item = try #require(drag.item)
        #expect(item.id == a && item.title == "A" && item.grab == CGSize(width: 20 - SidebarFill.rowInset, height: 10))
        #expect(drag.drop == nil, "Still on itself")
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        let target = TabPlace(spaceID: second, isPinned: false, position: .after(.tab(p)))
        #expect(drag.drop?.place == target)
        let mark = try #require(drag.markFrame)
        #expect(mark.midY == 80 && mark.height == 2 && mark.minX > 302 && mark.maxX < 552, "Under the row, inside the column")
        // Between columns there's nowhere to go.
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 296, y: 75), in: space) { _ in "" }
        #expect(drag.drop == nil)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        let released = try #require(drag.release())
        #expect(released.tab == item && released.place == target)
        drag.gestureEnded()
        #expect(drag.item == item, "Its copy waits for the move")
        drag.landed(item)
        #expect(drag.item == nil && drag.drop == nil && drag.markFrame == nil)
    }

    /// SwiftUI reports where a column is before its rows.
    @Test func aColumnsPlaceCanComeBeforeItsRows() {
        let drag = BoardTabDrag()
        drag.boardSize = CGSize(width: 600, height: 500)
        drag.setContentTop(44, of: space)
        drag.setList(CGRect(x: 40, y: 44, width: 250, height: 400), of: space)
        drag.setLayout(BoardColumnLayout(spaceID: space, rows: [.init(item: .tab(a)), .init(item: .tab(b))]))
        drag.move(from: CGPoint(x: 60, y: 90), to: CGPoint(x: 60, y: 50), in: space) { _ in "" }
        #expect(drag.item?.id == b && drag.item?.grab == CGSize(width: 20 - SidebarFill.rowInset, height: 10))
        #expect(drag.drop?.place == TabPlace(spaceID: space, isPinned: false, position: .start))
    }

    @Test func aListScrollingUnderTheTabMovesTheDrop() {
        let second = UUID()
        let drag = makeDrag(second: second)
        drag.setLayout(BoardColumnLayout(spaceID: second, rows: (0..<30).map { _ in .init(item: .tab(UUID())) }))
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 400, y: 430), in: space) { _ in "" }
        #expect(drag.listScroll == 1 && drag.listScrollSpaceID == second && drag.boardScroll == 0)
        let before = drag.drop
        drag.setContentTop(-316, of: second)
        #expect(drag.drop != nil && drag.drop != before)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 590, y: 200), in: space) { _ in "" }
        #expect(drag.listScroll == 0 && drag.boardScroll == 1)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 5, y: 200), in: space) { _ in "" }
        #expect(drag.boardScroll == -1)
        #expect(drag.release() == nil, "No column there")
        #expect(drag.item == nil && drag.boardScroll == 0)
    }

    /// A column can be scrolled out from under the board's edges, over the rail or the page.
    @Test func aTabLetGoOutsideTheBoardGoesBack() {
        let second = UUID()
        let drag = makeDrag(second: second)
        drag.setList(CGRect(x: -230, y: 44, width: 250, height: 400), of: second)
        let start = CGPoint(x: 60, y: 54)
        drag.move(from: start, to: CGPoint(x: 10, y: 75), in: space) { _ in "" }
        #expect(drag.drop?.place.spaceID == second, "The part in sight takes it")
        for point in [CGPoint(x: -30, y: 75), CGPoint(x: 60, y: -20), CGPoint(x: 60, y: 520)] {
            drag.move(from: start, to: point, in: space) { _ in "" }
            #expect(drag.item != nil && drag.drop == nil)
        }
        drag.setList(CGRect(x: 590, y: 44, width: 250, height: 400), of: second)
        drag.move(from: start, to: CGPoint(x: 620, y: 75), in: space) { _ in "" }
        #expect(drag.boardScroll == 1, "It still scrolls")
        #expect(drag.release() == nil && drag.item == nil)
    }

    /// Over a long column's name or footer, the line is at the edge of what's in sight.
    @Test func theLineStaysInSight() {
        let second = UUID()
        let drag = makeDrag(second: second)
        drag.setLayout(BoardColumnLayout(spaceID: second, rows: (0..<30).map { _ in .init(item: .tab(UUID())) }))
        drag.setContentTop(-56, of: second)
        let start = CGPoint(x: 60, y: 54)
        drag.move(from: start, to: CGPoint(x: 400, y: 20), in: space) { _ in "" }
        #expect(drag.drop == BoardDrop(place: TabPlace(spaceID: second, isPinned: true, position: .start), mark: .line(y: 100, depth: 0)))
        drag.move(from: start, to: CGPoint(x: 400, y: 470), in: space) { _ in "" }
        #expect(drag.drop == BoardDrop(place: TabPlace(spaceID: second, isPinned: false), mark: .line(y: 499, depth: 0)))
    }

    @Test func aMenuMovesATabOneRow() {
        #expect(layout.place(moving: p, down: false) == nil && layout.place(moving: b, down: true) == nil)
        #expect(layout.place(moving: p, down: true) == place(true, .after(.folder(folder))))
        #expect(layout.place(moving: b, down: false) == place(false, .start))
        #expect(layout.place(moving: inFolder, down: true) == nil, "Alone in its folder")
        let three = BoardColumnLayout(spaceID: space, rows: [a, b, p].map { .init(item: .tab($0)) })
        #expect(three.place(moving: p, down: false) == place(false, .after(.tab(a))))
    }

    @Test func aSplitStaysInItsSpace() {
        let second = UUID()
        let drag = makeDrag(second: second, split: true)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        #expect(drag.item?.isSplit == true && drag.drop == nil)
        drag.move(from: CGPoint(x: 60, y: 54), to: CGPoint(x: 60, y: 300), in: space) { _ in "" }
        #expect(drag.drop?.place == TabPlace(spaceID: space, isPinned: false))
    }

    @Test func aCancelledDragDoesNothingMore() {
        let drag = makeDrag(second: UUID())
        let start = CGPoint(x: 60, y: 54)
        drag.move(from: start, to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        drag.cancel()
        drag.move(from: start, to: CGPoint(x: 410, y: 75), in: space) { _ in "" }
        #expect(drag.item == nil && drag.release() == nil)
        drag.gestureEnded()
        drag.move(from: start, to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        #expect(drag.item != nil, "The next one works")
        // Its Space goes away, and the gesture with it.
        drag.removeColumn(space)
        #expect(drag.item == nil)
    }

    @Test func aDragFromNoTabDoesNothing() {
        let drag = makeDrag(second: UUID())
        drag.move(from: CGPoint(x: 60, y: 300), to: CGPoint(x: 400, y: 75), in: space) { _ in "" }
        drag.move(from: CGPoint(x: 60, y: 300), to: CGPoint(x: 60, y: 54), in: space) { _ in "" }
        #expect(drag.item == nil && drag.release() == nil)
    }

    // MARK: Moving

    private func makeModel() async throws -> (BrowserModel, FakeEngine) {
        let engine = FakeEngine()
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: pool)
        model.announce = { _ in }
        model.library.animates = { false }
        await model.start()
        return (model, engine)
    }

    private func open(_ path: String, in model: BrowserModel) async throws -> AxoCore.Tab.ID {
        await model.openTab(url: URL(string: "https://example.com/\(path)")!)
        return try #require(model.selectedTabID)
    }

    private func paths(_ spaceID: Space.ID, _ model: BrowserModel) async throws -> [String] {
        try await model.store.tabs(in: spaceID).map(\.url.lastPathComponent)
    }

    /// The rows a Space's column shows.
    private func shown(_ spaceID: Space.ID, _ model: BrowserModel) -> [AxoCore.Tab.ID] {
        model.boardRows.first { $0.space.id == spaceID }?.rows?.rows.map(\.id) ?? []
    }

    @Test func movingTheShownTabAwayKeepsTheBoardOpen() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        let w = try await open("w", in: model)
        await model.selectSpace(home.id)
        let first = try await open("a", in: model), second = try await open("b", in: model)
        let page = try #require(model.pool.livePage(for: second))
        model.showLibrary(.spaces)

        await model.moveBoardTab(second, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false, position: .start))
        #expect(model.library.isOpen)
        #expect(model.selectedTabID == first, "The tab next to it")
        #expect(shown(home.id, model) == [first] && shown(work.id, model) == [second, w])
        #expect(model.pool.livePage(for: second) === page)
        #expect(model.notice?.message.hasSuffix(" to Work") == true)
        await model.undoNotice()
        #expect(try await paths(home.id, model) == ["a", "b"])
        #expect(model.selectedTabID == second && model.library.isOpen)
        #expect(shown(work.id, model) == [w])
        // The only tab can go too.
        await model.moveBoardTab(first, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false))
        await model.moveBoardTab(second, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false))
        #expect(model.tabs.isEmpty && model.selectedTabID == nil && model.library.isOpen)
    }

    @Test func aTabMovesBetweenTwoSpacesNeitherShown() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model), u = try await open("b", in: model)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        await model.createSpace(name: "Third")
        let third = try #require(model.space)
        let own = try await open("c", in: model)
        await model.loadSpacePreviews()

        await model.moveBoardTab(u, from: home.id, to: TabPlace(spaceID: work.id, isPinned: true))
        #expect(shown(home.id, model) == [t])
        #expect(model.boardRows.first { $0.space.id == work.id }?.rows?.pinnedTree.map(\.item) == [.tab(u)])
        #expect(model.selectedTabID == own && model.tabs.map(\.id) == [own])
        // Undo works from the Space shown as it moved, and unpins it again.
        await model.undoNotice()
        #expect(shown(home.id, model) == [t, u])
        #expect(try await model.store.tab(id: u)?.isPinned == false)
        #expect(model.selectedTabID == own && model.space?.id == third.id)
        await model.selectSpace(home.id)
        #expect(model.selectedTabID == u, "The one it showed last")
    }

    @Test func aTabJoinsTheShownSpace() async throws {
        let (model, engine) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        let w = try await open("w", in: model)
        var opened: [AxoCore.Tab.ID] = []
        model.onTabEvent = { if case .opened(let id) = $0 { opened.append(id) } }

        await model.moveBoardTab(t, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false, position: .start))
        #expect(model.tabs.map(\.id) == [t, w] && model.selectedTabID == w)
        #expect(opened == [t])
        let page = try #require(model.pool.livePage(for: t))
        #expect(engine.windowPages[home.profileID]?.pages.contains { $0 === page } == true, "Extensions see it in the window")
        await model.undoNotice()
        #expect(model.tabs.map(\.id) == [w])
        #expect(try await paths(home.id, model) == ["a"])
    }

    /// Hard rule 6: a page never takes one profile's website data into another's Space, also for
    /// a tab of a Space that isn't shown.
    @Test func movingToAnotherProfileClosesThePage() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model)
        let page = try #require(model.pool.livePage(for: t) as? FakePage)
        page.navigate(to: URL(string: "https://example.com/a2")!, title: "A2")
        await model.createSpace(name: "Personal", newProfileName: "Personal")
        let personal = try #require(model.space)

        await model.moveBoardTab(t, from: home.id, to: TabPlace(spaceID: personal.id, isPinned: false))
        #expect(page.isClosed)
        #expect(model.tabs.map(\.url.lastPathComponent) == ["a2"], "At the address it was on")
        #expect(model.notice?.message == "Moved A2 to Personal in the Personal profile")
        model.select(t)
        let theirs = try #require(model.pool.livePage(for: t) as? FakePage)
        #expect(theirs.profileID == personal.profileID)
        await model.undoNotice()
        #expect(theirs.isClosed && model.selectedTabID == nil)
        #expect(try await paths(home.id, model) == ["a2"])
    }

    @Test func rowsReorderInAnySpace() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model), u = try await open("b", in: model)
        let toStart = TabPlace(spaceID: home.id, isPinned: false, position: .start)
        await model.moveBoardTab(u, from: home.id, to: toStart)
        #expect(model.tabs.map(\.id) == [u, t] && model.notice == nil)
        await model.createSpace(name: "Work")
        await model.moveBoardTab(t, from: home.id, to: toStart)
        #expect(shown(home.id, model) == [t, u])
        #expect(try await paths(home.id, model) == ["a", "b"])
    }

    @Test func aTabThatLeftOrIsSplitStays() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model), u = try await open("b", in: model)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        _ = try await model.store.addToSplit(u, with: t)
        await model.moveBoardTab(t, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false))
        #expect(try await paths(work.id, model).isEmpty)
        // A drop from a Space the tab isn't in anymore.
        await model.moveBoardTab(t, from: work.id, to: TabPlace(spaceID: work.id, isPinned: true))
        #expect(try await model.store.tab(id: t)?.isPinned == false)
    }

    /// iCloud moving one of a split's tabs to another Space leaves the other alone in it.
    @Test func aTabAloneInItsSplitMovesFromAnySpace() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model), u = try await open("b", in: model)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        _ = try await model.store.addToSplit(u, with: t)
        try await model.store.database.writer.write { db in
            try db.execute(sql: "UPDATE tab SET splitID = NULL, spaceID = ? WHERE id = ?", arguments: [work.id, u])
        }
        #expect(try await model.store.tab(id: t)?.splitID != nil)
        await model.moveBoardTab(t, from: home.id, to: TabPlace(spaceID: work.id, isPinned: false, position: .start))
        #expect(try await paths(work.id, model) == ["a", "b"])
    }

    @Test func movesWithinASpaceAreAnnounced() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model)
        var said: [String] = []
        model.announce = { said.append($0) }
        await model.moveBoardTab(t, from: home.id, to: TabPlace(spaceID: home.id, isPinned: true), saying: "Pinned a")
        #expect(said == ["Pinned a"] && model.pinnedTree.map(\.item) == [.tab(t)])
    }

    @Test func moveToSpaceOffersEveryOtherSpaceFromItsColumn() async throws {
        let (model, _) = try await makeModel()
        let home = try #require(model.space)
        let t = try await open("a", in: model)
        await model.createSpace(name: "Work")
        let work = try #require(model.space)
        await model.createSpace(name: "Personal", newProfileName: "Personal")
        #expect(model.moveToSpaceGroups(from: work).map { $0.spaces.map(\.name) } == [[home.name], ["Personal"]])
        try await model.store.setPinned(true, tabID: t)
        await model.moveBoardTab(t, from: home.id, toEndOf: work.id)
        let moved = try #require(try await model.store.tab(id: t))
        #expect(moved.spaceID == work.id && moved.isPinned, "Still pinned, as from the sidebar's menu")
    }
}

