#if os(macOS)
import AppKit
import AxoCore
import Foundation
import SwiftUI
import Testing
@testable import AxoUI
@testable import AxoWeb

/// Where the favorites' tiles go while one is dragged, or a tab is dragged in.
struct FavoritesDragTests {
    private let ids = (0..<5).map { _ in UUID() }

    @Test func theGapTakesTheDraggedTilesPlace() {
        #expect(FavoritesDrag(id: ids[0], gap: 2).order(of: ids) == [ids[1], ids[2], ids[0], ids[3], ids[4]])
        #expect(FavoritesDrag(id: ids[4], gap: 0).order(of: ids) == [ids[4], ids[0], ids[1], ids[2], ids[3]])
        #expect(FavoritesDrag(id: ids[1], gap: 1).order(of: ids) == ids, "Its own place")
        #expect(FavoritesDrag(id: ids[0], gap: 99).order(of: ids).last == ids[0], "Favorites removed meanwhile")
    }

    @Test func aTabDraggedInIsOneMore() {
        let tab = UUID()
        let drag = FavoritesDrag(id: tab, gap: 1)
        #expect(drag.order(of: ids) == [ids[0], tab] + ids.dropFirst())
        #expect(drag.count(for: ids) == 6)
        #expect(drag.order(of: ids + [tab]) == drag.order(of: ids), "The same once it's a favorite, added at the end")
    }

    /// Dragged out, a favorite takes no place, but the columns stay until it's dropped.
    @Test func outsideTheGridTheColumnsStay() {
        let drag = FavoritesDrag(id: ids[1], gap: nil)
        #expect(drag.collapsed == ids[1])
        #expect(drag.count(for: ids) == 5)
        #expect(drag.count(for: ids.filter { $0 != ids[1] }) == 4, "Dropped in the list, it's gone")
        #expect(FavoritesDrag(id: ids[1], gap: 0).collapsed == nil)
    }
}

/// Dragging over the grid, from picking up to landing, on a real model.
@MainActor
struct FavoritesDragSessionTests {
    let store: TabStore
    let model: BrowserModel
    let session = FavoritesDragSession()

    init() async throws {
        store = try TabStore.makeInMemory()
        model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
        session.width = 216
    }

    private func openTab(_ path: String) async throws -> AxoCore.Tab.ID {
        await model.openTab(url: URL(string: "http://127.0.0.1:9/\(path)")!)
        return try #require(model.selectedTabID)
    }

    private func addFavorites(_ count: Int) async throws -> [Favorite.ID] {
        var ids: [Favorite.ID] = []
        for index in 0..<count {
            let id = try await openTab("favorite\(index)")
            await model.addToFavorites(id)
            ids.append(id)
        }
        try await waitUntil { model.favorites.map(\.id) == ids }
        return ids
    }

    private func middle(of place: Int, count: Int) -> CGPoint {
        let frame = FavoritesLayout.frame(at: place, count: count, width: 216)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func savedOrder() async throws -> [Favorite.ID] {
        try await store.favorites.favorites(for: #require(model.space).profileID).map(\.id)
    }

    @Test func aDroppedFavoriteKeepsItsGapUntilItHasLanded() async throws {
        let ids = try await addFavorites(3)
        #expect(session.move(ids[0], to: middle(of: 2, count: 3), in: model))
        #expect(session.drag == FavoritesDrag(id: ids[0], gap: 2))
        #expect(model.favorites.map(\.id) == ids, "Nothing changes before the drop")

        let moved = [ids[1], ids[2], ids[0]]
        let drop = try #require(session.drop(in: model))
        await drop.value
        #expect(session.drag?.gap == 2, "The image is still on its way")
        #expect(try await savedOrder() == moved)
        #expect(!session.move(ids[1], to: .zero, in: model), "No new drag meanwhile")
        session.imageLanded()
        #expect(session.drag == nil)
        #expect(model.favorites.map(\.id) == moved)
    }

    @Test func aTabDropsIntoTheGap() async throws {
        let ids = try await addFavorites(2)
        let tab = try await openTab("tab")
        #expect(FavoritesDragSession.dragged(SidebarDragPayload.text(for: .tab(tab)), in: model) == tab)
        session.move(tab, to: middle(of: 1, count: 3), in: model)
        #expect(session.gapFrame(in: model) == FavoritesLayout.frame(at: 1, count: 3, width: 216))

        let drop = try #require(session.drop(in: model))
        // The image lands before the store has finished: the gap waits.
        session.imageLanded()
        #expect(session.drag != nil)
        await drop.value
        #expect(session.drag == nil)
        #expect(try await savedOrder() == [ids[0], tab, ids[1]])
        try await waitUntil { model.favorites.map(\.id) == [ids[0], tab, ids[1]] }
    }

    @Test func leavingClosesTheGapAndCancellingBringsTheFavoriteBack() async throws {
        let ids = try await addFavorites(2)
        let tab = try await openTab("tab")
        session.move(tab, to: .zero, in: model)
        session.exit(in: model)
        #expect(session.drag == nil, "A tab leaves no trace")

        session.move(ids[0], to: .zero, in: model)
        session.exit(in: model)
        #expect(session.drag == FavoritesDrag(id: ids[0], gap: nil), "A favorite stays out while it's dragged")
        session.end()
        #expect(session.drag != nil, "Not at once: a drop in the list is still moving it")
        try await waitUntil { session.drag == nil }
        #expect(try await savedOrder() == ids)
    }

    @Test func dragsThatCantBecomeFavoritesAreRefused() async throws {
        _ = try await addFavorites(1)
        let left = try await openTab("left"), right = try await openTab("right")
        await model.addToSplit(left)
        try await waitUntil { model.split(of: right) != nil }
        #expect(FavoritesDragSession.dragged("tab:\(left)", in: model) == nil, "A split's row")
        #expect(FavoritesDragSession.dragged("tab:\(UUID())", in: model) == nil)
        #expect(FavoritesDragSession.dragged("folder:\(UUID())", in: model) == nil)
        #expect(FavoritesDragSession.dragged(UUID().uuidString, in: model) == nil)
        #expect(FavoritesDragSession.dragged("some text", in: model) == nil)
    }

    /// The order changes at once, not when the saved list comes back, and goes back if the move
    /// can't be saved.
    @Test func movingAFavoriteShowsAtOnce() async throws {
        let ids = try await addFavorites(3)
        let move = Task { await model.moveFavorite(ids[2], after: nil) }
        await Task.yield()
        #expect(model.favorites.map(\.id) == [ids[2], ids[0], ids[1]])
        await move.value
        #expect(try await savedOrder() == [ids[2], ids[0], ids[1]])
    }
}

/// The grid's AppKit drop target, given a stand-in for AppKit's drag.
@MainActor
struct FavoritesDropViewTests {
    /// A drag over the grid: where it is, what it carries, and what the grid does to its image.
    private final class FakeDrag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingLocation = NSPoint.zero
        var animatesToDestination = false
        let item = NSDraggingItem(pasteboardWriter: "drag" as NSString)
        var draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation = .every
        var draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        let draggingSource: Any? = nil
        let draggingSequenceNumber = 1
        var draggingFormation = NSDraggingFormation.default
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight = NSSpringLoadingHighlight.none

        @MainActor static func carrying(_ text: String) -> FakeDrag {
            let drag = FakeDrag()
            drag.draggingPasteboard.clearContents()
            drag.draggingPasteboard.setString(text, forType: .string)
            return drag
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            var stop = ObjCBool(false)
            block(item, 0, &stop)
        }
    }

    @Test func aRowTurnsIntoATileAndLandsInTheGap() async throws {
        let store = try TabStore.makeInMemory()
        let model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
        await model.openTab(url: URL(string: "http://127.0.0.1:9/favorite")!)
        let favorite = try #require(model.selectedTabID)
        await model.addToFavorites(favorite)
        await model.openTab(url: URL(string: "http://127.0.0.1:9/tab")!)
        let tab = try #require(model.selectedTabID)

        let session = FavoritesDragSession()
        let view = FavoritesDropArea.DropView(frame: NSRect(x: 0, y: 0, width: 208, height: 46))
        view.model = model
        view.session = session
        #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil, "The tiles keep their clicks")

        let text = FakeDrag.carrying("some text")
        #expect(view.draggingEntered(text) == [])
        #expect(!view.prepareForDragOperation(text))
        #expect(session.drag == nil)
        view.draggingExited(text)

        let drag = FakeDrag.carrying("tab:\(tab)")
        drag.draggingLocation = NSPoint(x: 150, y: 20)
        #expect(view.draggingEntered(drag) == .move)
        #expect(session.drag == FavoritesDrag(id: tab, gap: 1))
        view.updateDraggingItemsForDrag(drag)
        #expect(drag.item.draggingFrame.size == CGSize(width: 100, height: 46), "The size of one of two tiles")
        #expect(drag.item.draggingFrame.midX == 150)

        #expect(view.prepareForDragOperation(drag))
        #expect(drag.animatesToDestination)
        #expect(view.performDragOperation(drag))
        #expect(drag.item.draggingFrame == NSRect(x: 108, y: 0, width: 100, height: 46), "It lands in the gap")
        view.concludeDragOperation(drag)
        view.draggingEnded(drag)
        try await waitUntil { session.drag == nil }
        #expect(model.favorites.map(\.id) == [favorite, tab])
    }
}

/// A site icon's main color, for the ring around the favorite showing.
@MainActor
struct FaviconColorTests {
    /// An icon with `color` over `share` of its height and `base` over the rest.
    private func icon(_ color: NSColor, share: CGFloat = 1, base: NSColor = .black) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            base.setFill()
            rect.fill()
            color.setFill()
            NSRect(x: 0, y: 0, width: 32, height: 32 * share).fill()
            return true
        }
    }

    @Test func aColorfulIconGivesItsColor() throws {
        let orange = try #require(FaviconColor.main(of: icon(NSColor(srgbRed: 1, green: 0.27, blue: 0, alpha: 1), share: 0.5, base: .white)))
        #expect(abs(orange.red - 1) < 0.05 && abs(orange.green - 0.27) < 0.05 && orange.blue < 0.05)
        let red = try #require(FaviconColor.main(of: icon(NSColor(srgbRed: 1, green: 0, blue: 0.05, alpha: 1))))
        #expect(red.red > 0.95 && red.green < 0.05, "Hues just under red count as red")
    }

    @Test func aGrayIconHasNone() {
        #expect(FaviconColor.main(of: icon(.black)) == nil)
        #expect(FaviconColor.main(of: icon(.white, share: 0.5)) == nil)
        #expect(FaviconColor.main(of: icon(NSColor(srgbRed: 1, green: 0.3, blue: 0, alpha: 1), share: 0.1, base: .gray)) == nil,
                "A touch of color isn't the icon's")
        #expect(FaviconColor.main(of: icon(.clear, base: .clear)) == nil)
    }
}
#endif
