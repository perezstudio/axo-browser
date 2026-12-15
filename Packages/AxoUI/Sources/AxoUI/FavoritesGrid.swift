import AxoCore
import AxoWeb
import SwiftUI

// Mac only for now; iPhone and iPad have their own chrome.
#if os(macOS)
/// The favorites grid at the top of the sidebar: one icon tile per favorite, shared by every
/// Space of the profile. Different from pinned tabs on purpose: no titles, no folders.
struct FavoritesGrid: View {
    let model: BrowserModel
    @State private var width: CGFloat = 0

    var body: some View {
        if !model.favorites.isEmpty {
            let columns = FavoritesLayout.columns(count: model.favorites.count, width: width)
            FavoritesRows(items: model.favorites, columns: columns) { favorite in
                FavoriteTile(model: model, favorite: favorite)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Favorites")
            .accessibilityIdentifier("favoritesGrid")
        }
    }
}

/// A kept Space's favorites, drawn as ``FavoritesGrid`` draws the shown Space's, for its page in
/// the sidebar's strip of Spaces (#84). It takes no clicks; the page turns live when shown.
struct PreviewFavoritesGrid: View {
    let model: BrowserModel
    let preview: SpaceSidebarPreview
    @State private var width: CGFloat = 0

    var body: some View {
        if !preview.favorites.isEmpty {
            let columns = FavoritesLayout.columns(count: preview.favorites.count, width: width)
            FavoritesRows(items: preview.favorites, columns: columns) { favorite in
                FavoriteTileFace(favicon: model.favicon(for: favorite.tab(in: preview.space.id)),
                                 isSelected: preview.selectedTabID == favorite.id)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

/// Favorites in rows of `columns`, each row's tiles sharing its whole width, so a shorter last
/// row (five favorites are three and two) fills the width rather than leaving a gap, as in Arc.
/// One flat list laid out in rows (``FavoritesRowsLayout``), so a tile keeps its identity, and
/// its hover state, when favorites are added, removed, or moved between rows.
struct FavoritesRows<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let columns: Int
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        FavoritesRowsLayout(columns: columns, spacing: FavoritesLayout.spacing) {
            ForEach(items) { tile($0) }
        }
    }
}

/// Lays tiles out in rows of `columns` (``FavoritesLayout/rows(of:columns:)``), each row's tiles
/// sharing its width, rows as tall as their tallest tile.
struct FavoritesRowsLayout: Layout {
    let columns: Int
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 200
        let rows = FavoritesLayout.rows(of: Array(subviews.indices), columns: columns)
        let height = rows.reduce(CGFloat(0)) { total, row in
            total + rowHeight(row, width: width, subviews: subviews)
        } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in FavoritesLayout.rows(of: Array(subviews.indices), columns: columns) {
            let tileWidth = Self.tileWidth(in: bounds.width, count: row.count, spacing: spacing)
            let height = rowHeight(row, width: bounds.width, subviews: subviews)
            for (place, index) in row.enumerated() {
                let x = bounds.minX + CGFloat(place) * (tileWidth + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: tileWidth, height: height))
            }
            y += height + spacing
        }
    }

    /// Each tile's width in a row of `count` tiles across `width`.
    static func tileWidth(in width: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
        max(0, (width - spacing * CGFloat(max(0, count - 1))) / CGFloat(max(1, count)))
    }

    private func rowHeight(_ row: [Int], width: CGFloat, subviews: Subviews) -> CGFloat {
        let tileWidth = Self.tileWidth(in: width, count: row.count, spacing: spacing)
        return row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: tileWidth, height: nil)).height }.max() ?? 0
    }
}

/// A favorite's tile as Arc draws it: its site's icon on a soft tile a level above the Space's
/// theme (``SidebarFill``, ``SurfaceFill``), brighter under the pointer and brightest while it's showing, with a faint
/// shadow on a light theme. The live grid and kept Spaces' previews both draw this, so a swipe's
/// landing doesn't jump.
struct FavoriteTileFace: View {
    let favicon: PlatformImage?
    let isSelected: Bool
    var isHovering = false
    var hasLeftHome = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let kind: SidebarFill.Kind = isSelected ? .tileSelected : isHovering ? .tileHover : .tile
        icon
            .frame(maxWidth: .infinity)
            .frame(height: FavoritesLayout.tileHeight)
            .background {
                SurfaceFill(shape: RoundedRectangle(cornerRadius: FavoritesLayout.tileCornerRadius, style: .continuous),
                            level: SidebarFill.level(kind), over: 0)
                    .shadow(color: .black.opacity(isSelected && !isDark ? 0.10 : 0), radius: 2, y: 1)
            }
            .overlay(alignment: .topTrailing) {
                if hasLeftHome {
                    Circle().fill(.secondary).frame(width: 5, height: 5).padding(5)
                }
            }
            .contentShape(.rect(cornerRadius: FavoritesLayout.tileCornerRadius))
    }

    @ViewBuilder
    private var icon: some View {
        if let favicon {
            Image(platformImage: favicon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                .clipShape(.rect(cornerRadius: 3))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "globe")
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
    @State private var isHovering = false

    private var isSelected: Bool { model.selectedTabID == favorite.id }
    private var title: String { BrowserModel.title(of: favorite) }

    var body: some View {
        let hasLeftHome = model.favoriteHasLeftHome(favorite)
        Button {
            model.select(favorite.id)
        } label: {
            FavoriteTileFace(favicon: model.favicon(for: favorite.tab(in: model.space?.id ?? favorite.id)),
                             isSelected: isSelected, isHovering: isHovering, hasLeftHome: hasLeftHome)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(hasLeftHome ? "Away from favorite page" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("favoriteTile")
        .accessibilityAction(named: "Move Left") { Task { await model.moveFavorite(favorite.id, by: -1) } }
        .accessibilityAction(named: "Move Right") { Task { await model.moveFavorite(favorite.id, by: 1) } }
        .contextMenu {
            FavoriteContextMenu(model: model, favorite: favorite, hasLeftHome: hasLeftHome, isLive: model.pool.isLive(favorite.id))
        }
        .draggable(favorite.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let text = items.first else { return false }
            // A sidebar row (#77): its tab becomes a favorite in this tile's place.
            if case .tab(let tabID)? = SidebarDragPayload.item(from: text) {
                Task { await model.dropTabOnFavorites(tabID, before: favorite.id) }
                return true
            }
            guard let dragged = UUID(uuidString: text), dragged != favorite.id else { return false }
            Task { await drop(dragged) }
            return true
        }
    }

    /// Drops another favorite onto this one: it takes this tile's place.
    private func drop(_ dragged: Favorite.ID) async {
        let order = model.favorites.map(\.id)
        guard let from = order.firstIndex(of: dragged), let to = order.firstIndex(of: favorite.id) else { return }
        if from < to {
            await model.moveFavorite(dragged, after: favorite.id)
        } else {
            await model.moveFavorite(dragged, after: to > 0 ? order[to - 1] : nil)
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
