import AxoCore
import AxoWeb
import SwiftUI

// Mac only for now; iPhone and iPad have their own chrome.
#if os(macOS)
/// The favorites grid at the top of the sidebar: one icon tile per favorite, shared by every
/// Space of the profile. Different from pinned tabs on purpose: no titles, no folders.
///
/// Tiles slide to their places as favorites come, go, and move. While one is dragged
/// (``FavoritesDragSession``), the others close up behind it and open a gap under the pointer,
/// and a tab's row dragged in from the list gets one too.
struct FavoritesGrid: View {
    let model: BrowserModel
    @State private var session = FavoritesDragSession()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ids = model.favorites.map(\.id)
        let drag = session.drag
        let order = drag?.order(of: ids) ?? ids
        if !order.isEmpty {
            let favorites = Dictionary(model.favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            FavoritesRowsLayout(count: drag?.count(for: ids) ?? ids.count) {
                ForEach(order, id: \.self) { id in
                    // One container per place, so a tab dropped in takes over its gap in place.
                    ZStack {
                        if let favorite = favorites[id] {
                            FavoriteTile(model: model, favorite: favorite, session: session, isDragged: drag?.id == id)
                                .transition(.identity)
                        } else {
                            Color.clear.accessibilityHidden(true)
                        }
                    }
                    .layoutValue(key: TakesNoPlace.self, value: drag?.collapsed == id)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(FavoritesMotion.tiles(reduceMotion: reduceMotion), value: order)
            // Another profile's favorites are another grid, shown at once.
            .id(model.favorites.first?.profileID)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Favorites")
            .accessibilityIdentifier("favoritesGrid")
            .overlay { FavoritesDropArea(model: model, session: session).accessibilityHidden(true) }
        }
    }
}

/// A kept Space's favorites, drawn as ``FavoritesGrid`` draws the shown Space's, for its page in
/// the sidebar's strip of Spaces (#84). It takes no clicks; the page turns live when shown.
struct PreviewFavoritesGrid: View {
    let model: BrowserModel
    let preview: SpaceSidebarPreview

    var body: some View {
        if !preview.favorites.isEmpty {
            FavoritesRowsLayout(count: preview.favorites.count) {
                ForEach(preview.favorites) { favorite in
                    FavoriteTileFace(favicon: model.favicon(for: favorite.tab(in: preview.space.id)),
                                     isSelected: preview.selectedTabID == favorite.id)
                }
            }
        }
    }
}

/// Marks a tile that stays in the grid's views but takes no place: a favorite being dragged
/// outside the grid.
nonisolated struct TakesNoPlace: LayoutValueKey {
    static let defaultValue = false
}

/// Lays tiles out as ``FavoritesLayout`` places them for `count` favorites, in one flat list, so a
/// tile keeps its identity when favorites are added, removed, or moved between rows.
struct FavoritesRowsLayout: Layout {
    /// How many tiles the grid has room for, which can be more than it shows during a drag.
    let count: Int
    /// ``count`` on its way from the last one while the tiles move, which the height follows, so
    /// the list under the grid slides with it: it takes its room from the grid's size, which
    /// otherwise changes at once.
    private var movingCount: CGFloat

    init(count: Int) {
        self.count = count
        movingCount = CGFloat(count)
    }

    var animatableData: CGFloat {
        get { movingCount }
        set { movingCount = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposed = proposal.width ?? 200
        let width = proposed.isFinite ? max(0, proposed) : 200
        return CGSize(width: width, height: FavoritesLayout.height(count: movingCount, width: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var place = 0
        for subview in subviews {
            let frame = FavoritesLayout.frame(at: place, count: count, width: bounds.width)
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
            if !subview[TakesNoPlace.self] { place += 1 }
        }
    }
}

/// A favorite's tile as Arc draws it: its site's icon on a soft tile a level above the Space's
/// theme (``SidebarFill``, ``SurfaceFill``), fading brighter under the pointer, and on
/// ``ActiveSurface`` while it's showing, in a ring of the site's color (``FaviconColor``). The live
/// grid and kept Spaces' previews both draw this, so a swipe's landing doesn't jump.
struct FavoriteTileFace: View {
    let favicon: PlatformImage?
    let isSelected: Bool
    var isHovering = false
    var hasLeftHome = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.surfaceTone) private var tone

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FavoritesLayout.tileCornerRadius, style: .continuous)
        icon
            .frame(maxWidth: .infinity)
            .frame(height: FavoritesLayout.tileHeight)
            .background {
                if isSelected {
                    ActiveSurface(shape: shape)
                } else {
                    SurfaceFill(shape: shape, level: SidebarFill.level(isHovering ? .tileHover : .tile), over: 0)
                        .animation(FavoritesMotion.hover, value: isHovering)
                }
            }
            .overlay {
                if isSelected { ring }
            }
            .overlay(alignment: .topTrailing) {
                if hasLeftHome {
                    Circle().fill(.secondary).frame(width: 5, height: 5).padding(5)
                }
            }
            .contentShape(.rect(cornerRadius: FavoritesLayout.tileCornerRadius))
    }

    /// The ring around the favorite showing: its site's color, changed only a little where it
    /// wouldn't show on the sidebar or the tile (the fill already tells the tile apart, so it needn't reach
    /// 3:1, which turned orange brown on pale themes), or gray for an icon without one.
    private var ring: some View {
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)
        let color = favicon.flatMap(FaviconColor.main(of:)).map { Color(themeColor: $0.marker(on: tone.backdrops + tone.activeGrounds, minimumContrast: 1.8)).opacity(0.85) }
        return RoundedRectangle(cornerRadius: FavoritesLayout.tileCornerRadius, style: .continuous)
            .strokeBorder(color ?? .primary.opacity(0.4), lineWidth: 2)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var icon: some View {
        if let favicon {
            SiteIcon(image: favicon)
                .accessibilityHidden(true)
        } else {
            Image(axoSymbol: "globe")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// One favorite: its site's icon on a rounded tile, highlighted while it's showing.
private struct FavoriteTile: View {
    let model: BrowserModel
    let favorite: Favorite
    let session: FavoritesDragSession
    /// Whether it's being dragged: the pointer has its picture, and it holds the gap unseen.
    let isDragged: Bool
    @State private var isHovering = false
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    private var isSelected: Bool { model.selectedTabID == favorite.id }
    private var title: String { BrowserModel.title(of: favorite) }

    var body: some View {
        let hasLeftHome = model.favoriteHasLeftHome(favorite)
        Button {
            model.clickFavorite(favorite.id, clickCount: SidebarClick.count(of: NSApp.currentEvent))
        } label: {
            FavoriteTileFace(favicon: model.favicon(for: favorite.tab(in: model.space?.id ?? favorite.id)),
                             // While a new tab is being chosen, New Tab's row is the active one.
                             isSelected: isSelected && !model.isChoosingNewTab, isHovering: isHovering, hasLeftHome: hasLeftHome)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(hasLeftHome ? "Away from favorite page" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("favoriteTile")
        .accessibilityAction(named: "Go to Favorite Page") { model.goToFavoriteHome(favorite.id) }
        .accessibilityAction(named: "Move Left") { Task { await model.moveFavorite(favorite.id, by: -1) } }
        .accessibilityAction(named: "Move Right") { Task { await model.moveFavorite(favorite.id, by: 1) } }
        .contextMenu {
            FavoriteContextMenu(model: model, favorite: favorite, hasLeftHome: hasLeftHome, isLive: model.pool.isLive(favorite.id))
        }
        .opacity(isDragged ? 0 : 1)
        // At once: the picture under the pointer covers it on the way out and back.
        .transaction(value: isDragged) { $0.animation = nil }
        // Its ID as text (`favorite:<id>`), which the sections, folders, and the Space's name
        // take too, and its page's address for other apps (#78), read when the drag starts.
        .onDrag {
            SidebarDragPayload.provider(for: SidebarDragPayload.text(forFavorite: favorite.id),
                                        address: model.dragAddress(forFavorite: favorite))
        } preview: {
            FavoriteDragPreview(model: model, favorite: favorite, session: session, tone: tone)
                .environment(\.colorScheme, colorScheme)
        }
        .onDragSessionUpdated { drag in
            if case .ended = drag.phase { session.end() }
        }
    }
}

/// A favorite's menu, on its tile in the sidebar and on the tab bar (#136).
struct FavoriteContextMenu: View {
    let model: BrowserModel
    let favorite: Favorite
    let hasLeftHome: Bool
    /// Whether its page is loaded, read by the caller's body, so the menu follows it: read
    /// here, the menu kept an old answer and Unload stayed enabled after unloading.
    let isLive: Bool

    var body: some View {
        // As a double-click on the tile does.
        Button("Go to Favorite Page") { model.goToFavoriteHome(favorite.id) }
            .disabled(!hasLeftHome)
        Button("Make This Page the Favorite") { Task { await model.setFavoriteHome(favorite.id) } }
            .disabled(!hasLeftHome)
        Button("Move to Pinned Tabs") { Task { await model.moveFavoriteToPinned(favorite.id) } }
        Divider()
        Button("Move Left") { Task { await model.moveFavorite(favorite.id, by: -1) } }
            .disabled(model.favorites.first?.id == favorite.id)
        Button("Move Right") { Task { await model.moveFavorite(favorite.id, by: 1) } }
            .disabled(model.favorites.last?.id == favorite.id)
        Divider()
        Button("Unload") { Task { await model.closeTab(favorite.id) } }
            .disabled(!isLive)
        Button("Remove from Favorites") { Task { await model.removeFavorite(favorite.id) } }
    }
}
#endif
