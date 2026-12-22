import CoreGraphics
import Foundation

/// A drag over, or from, the favorites grid: what's dragged, and the gap the other tiles have
/// opened for it. The dragged favorite's own tile (hidden, since it's under the pointer) is what
/// holds the gap, so once dropped it's already in its place.
nonisolated struct FavoritesDrag: Equatable {
    /// The favorite's ID, or the tab's, which it keeps as a favorite.
    let id: UUID
    /// The gap's place among the other favorites, or nil while the pointer is outside the grid.
    var gap: Int?

    /// The grid's tiles for `favorites` with the gap open: the dragged one at the gap, wherever
    /// it is in `favorites`, and a tab being dragged in as one more. Outside the grid, a dragged
    /// favorite stays in the list, for its view (which the drag belongs to), but takes no place
    /// (``collapsed``).
    func order(of favorites: [UUID]) -> [UUID] {
        guard let gap else { return favorites }
        var order = favorites.filter { $0 != id }
        order.insert(id, at: min(max(gap, 0), order.count))
        return order
    }

    /// The tile that takes no place: the dragged favorite, while it's outside the grid.
    var collapsed: UUID? { gap == nil ? id : nil }

    /// How many tiles the grid is laid out for. A favorite dragged out still counts until it's
    /// dropped, so the columns don't change under the pointer.
    func count(for favorites: [UUID]) -> Int {
        order(of: favorites).count
    }
}

#if os(macOS)
import AppKit
import AxoCore
import AxoWeb
import SwiftUI

/// How the favorites grid moves: tiles sliding and resizing to their places.
enum FavoritesMotion {
    /// The tiles' spring, or nothing with Reduce Motion.
    static func tiles(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)
    }

    /// The fade of a tile's fill as the pointer comes and goes, as long as Arc's.
    static let hover = Animation.easeOut(duration: 0.12)
}

/// A window's drag over its favorites grid, from entering (or being picked up) to landing.
@Observable
final class FavoritesDragSession {
    /// The drag, until it's dropped and settled, or gone.
    private(set) var drag: FavoritesDrag?
    /// The grid's width, for the dragged tile's size.
    @ObservationIgnored var width: CGFloat = 0
    @ObservationIgnored var reduceMotion = false
    /// What's left before a drop has landed: the image reaching its place, and the favorites
    /// changing. Nil unless a drop is landing.
    @ObservationIgnored private var landing: (image: Bool, model: Bool)?
    @ObservationIgnored private var clearing: Task<Void, Never>?
    /// Whether a mouse button is down, so a drag can still be going on (replaced in tests).
    @ObservationIgnored var isMouseDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    /// How long a favorite dropped elsewhere keeps its place open for the model to move it
    /// before it comes back, so one dropped in the list doesn't flash back first.
    static let returnDelay = Duration.milliseconds(250)

    /// What a drag's text stands for here: a favorite (`favorite:<id>`), or a tab's row that can
    /// become one (not one of a split's). Nil for anything else.
    static func dragged(_ text: String, in model: BrowserModel) -> UUID? {
        if case .tab(let id)? = SidebarDragPayload.item(from: text) {
            return model.tabs.contains { $0.id == id } && model.split(of: id) == nil ? id : nil
        }
        return SidebarDragPayload.favorite(from: text).flatMap { model.isFavorite($0) ? $0 : nil }
    }

    /// Opens the gap where `point` is, in the grid's coordinates from its top left. Answers
    /// whether a drop would land there.
    @discardableResult
    func move(_ id: UUID, to point: CGPoint, in model: BrowserModel) -> Bool {
        // A drop still landing keeps its place; a new drag waits for it.
        guard landing == nil else { return false }
        clearing?.cancel()
        let others = model.favorites.count { $0.id != id }
        let gap = FavoritesLayout.place(at: point, count: others + 1, width: width)
        let new = FavoritesDrag(id: id, gap: gap)
        if new != drag { animate { drag = new } }
        return true
    }

    /// The drag left the grid: the gap closes. A favorite's tile stays out of the grid until the
    /// drag ends. The tile the drag began on hears that, but it can be in another grid (another
    /// window's, or the one shown before a switch of Spaces), and AppKit doesn't promise to tell a
    /// view the drag has left, so the mouse button coming up counts too: a favorite never stays
    /// unseen.
    func exit(in model: BrowserModel) {
        guard landing == nil, let drag else { return }
        clearing?.cancel()
        guard model.isFavorite(drag.id) else { return animate { self.drag = nil } }
        animate { self.drag = FavoritesDrag(id: drag.id, gap: nil) }
        clearing = Task {
            repeat {
                try? await Task.sleep(for: Self.returnDelay)
                guard !Task.isCancelled else { return }
            } while isMouseDown()
            end()
        }
    }

    /// Where the gap is in the grid, for the image to land in.
    func gapFrame(in model: BrowserModel) -> CGRect? {
        guard let drag, let gap = drag.gap else { return nil }
        return FavoritesLayout.frame(at: gap, count: drag.count(for: model.favorites.map(\.id)), width: width)
    }

    /// The size of the grid's tiles with `id` among them.
    func tileSize(with id: UUID, in model: BrowserModel) -> CGSize {
        let count = model.favorites.count { $0.id != id } + 1
        return FavoritesLayout.frame(at: 0, count: count, width: width).size
    }

    /// Drops what's dragged into the gap. The gap stays, holding the place, until both the image
    /// has landed (``imageLanded()``) and the favorites have changed.
    @discardableResult
    func drop(in model: BrowserModel) -> Task<Void, Never>? {
        guard landing == nil, let drag, let gap = drag.gap else { return nil }
        landing = (image: false, model: false)
        let ids = model.favorites.map(\.id)
        let others = ids.filter { $0 != drag.id }
        let place = min(gap, others.count)
        return Task {
            if !ids.contains(drag.id) {
                await model.dropTabOnFavorites(drag.id, before: place < others.count ? others[place] : nil)
            } else if drag.order(of: ids) != ids {
                await model.moveFavorite(drag.id, after: place > 0 ? others[place - 1] : nil)
            }
            landing?.model = true
            finishLanding()
        }
    }

    /// The dragged image reached the gap.
    func imageLanded() {
        landing?.image = true
        finishLanding()
    }

    private func finishLanding() {
        guard let landing, landing.image, landing.model else { return }
        self.landing = nil
        // Where it was held is where it is now, unless the change failed, so there's nothing to
        // animate otherwise.
        animate { drag = nil }
    }

    /// The drag ended, here or anywhere else. A favorite that wasn't moved comes back.
    func end() {
        if landing != nil { return imageLanded() }
        guard drag != nil else { return }
        clearing?.cancel()
        clearing = Task {
            try? await Task.sleep(for: Self.returnDelay)
            guard !Task.isCancelled, landing == nil else { return }
            animate { drag = nil }
        }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(FavoritesMotion.tiles(reduceMotion: reduceMotion), change)
    }
}

/// The favorites grid as one drop target, over the tiles: the gap follows the pointer, a row
/// dragged in turns into a tile, and a drop settles into the gap. AppKit's, since SwiftUI's drop
/// targets can't change the dragged image or say where it lands, and one on the grid wrapped the
/// tiles in an accessibility element with no name. It takes no clicks or pointer moves.
struct FavoritesDropArea: NSViewRepresentable {
    let model: BrowserModel
    let session: FavoritesDragSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.registerForDraggedTypes([.string])
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: DropView, context: Context) {
        view.model = model
        view.session = session
        view.tone = tone
        view.colorScheme = colorScheme
        session.reduceMotion = reduceMotion
    }

    final class DropView: NSView {
        var model: BrowserModel?
        var session: FavoritesDragSession?
        var tone: SurfaceTone?
        var colorScheme = ColorScheme.light
        /// What's being dragged over the grid.
        private var dragged: UUID?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            session?.width = newSize.width
        }

        private func move(_ info: any NSDraggingInfo) -> NSDragOperation {
            guard let model, let session, let dragged else { return [] }
            session.width = bounds.width
            return session.move(dragged, to: convert(info.draggingLocation, from: nil), in: model) ? .move : []
        }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            dragged = model.flatMap { model in
                sender.draggingPasteboard.string(forType: .string).flatMap { FavoritesDragSession.dragged($0, in: model) }
            }
            return move(sender)
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            move(sender)
        }

        /// Turns a tab's row into the tile it would become. Leaving the grid turns it back
        /// (AppKit's doing). A favorite's image is a tile already.
        override func updateDraggingItemsForDrag(_ sender: (any NSDraggingInfo)?) {
            guard let sender, let model, let session, let dragged, !model.isFavorite(dragged),
                  let tab = model.tabs.first(where: { $0.id == dragged }) else { return }
            let size = session.tileSize(with: dragged, in: model)
            let tile = FavoriteDragTile(favicon: model.favicon(for: tab), size: size, tone: tone)
                .environment(\.colorScheme, colorScheme)
            let renderer = ImageRenderer(content: tile)
            renderer.scale = window?.backingScaleFactor ?? 2
            guard let image = renderer.nsImage else { return }
            let point = convert(sender.draggingLocation, from: nil)
            let frame = NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
            eachItem(of: sender) { $0.setDraggingFrame(frame, contents: image) }
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            dragged = nil
            if let model { session?.exit(in: model) }
        }

        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard move(sender) != [] else { return false }
            // Read before `performDragOperation`, which says where the image goes.
            sender.animatesToDestination = true
            return true
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard let model, let session, let frame = session.gapFrame(in: model), session.drop(in: model) != nil else { return false }
            eachItem(of: sender) { $0.draggingFrame = frame }
            return true
        }

        override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
            session?.imageLanded()
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) {
            dragged = nil
            session?.end()
        }

        private func eachItem(of info: any NSDraggingInfo, _ change: @escaping (NSDraggingItem) -> Void) {
            info.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                change(item)
            }
        }
    }
}

/// A favorite's dragged picture. A view of its own so the tile's size is read when the picture is
/// drawn, as the drag begins: the tile builds its preview each time it's drawn itself, the first
/// time before the grid has a width.
struct FavoriteDragPreview: View {
    let model: BrowserModel
    let favorite: Favorite
    let session: FavoritesDragSession
    let tone: SurfaceTone?

    var body: some View {
        FavoriteDragTile(favicon: model.favicon(for: favorite.tab(in: model.space?.id ?? favorite.id)),
                         size: session.tileSize(with: favorite.id, in: model), tone: tone)
    }
}

/// A favorite's tile under the pointer: drawn as the one showing, but solid, since it's over
/// whatever it's dragged across.
struct FavoriteDragTile: View {
    let favicon: PlatformImage?
    let size: CGSize
    let tone: SurfaceTone?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)
        FavoriteTileFace(favicon: favicon, isSelected: true)
            .background(Color(themeColor: tone.backdrop),
                        in: .rect(cornerRadius: FavoritesLayout.tileCornerRadius, style: .continuous))
            .environment(\.surfaceTone, tone)
            .frame(width: size.width, height: size.height)
    }
}
#endif
