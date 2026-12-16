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

    // MARK: Going to tabs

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
        let first = model.selectedTabID
        await model.createSpace(name: "Second")
        await model.openFromBoard(UUID(), in: home)
        #expect(model.space?.id == home && model.selectedTabID == first)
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
        #expect(model.boardTheme(of: home) == nil)
        model.beginEditingTheme(for: home.id, in: .board)
        model.previewTheme(theme)
        #expect(model.boardTheme(of: home) == theme)
        #expect(model.boardTheme(of: model.spaces[1]) == nil)
        model.closeThemeEditor(save: false)
        #expect(model.boardTheme(of: home) == nil)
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
