import CoreGraphics

/// How the favorites grid lays out, like Arc: one column per favorite up to four, then as few
/// rows as four columns need, filled evenly (five favorites are rows of three and two, eight
/// are two rows of four), with fewer columns when the sidebar is too narrow for them.
nonisolated public enum FavoritesLayout {
    /// Splits favorites into rows of `columns` (at least one), in order; the last row may be shorter.
    public static func rows<Item>(of items: [Item], columns: Int) -> [[Item]] {
        let size = max(columns, 1)
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    /// The most columns the grid uses.
    public static let maximumColumns = 4
    /// The narrowest a tile gets.
    public static let minimumTileWidth: CGFloat = 44
    /// The space between tiles.
    public static let spacing: CGFloat = 6
    /// A tile's height: taller than the address bar above it, as Arc's tiles are.
    public static let tileHeight: CGFloat = 46
    /// The sidebar's address bar's height.
    public static let addressBarHeight: CGFloat = 40
    /// A tile's corner radius, which the sidebar's address bar shares too.
    public static let tileCornerRadius: CGFloat = 10

    /// The number of columns for `count` favorites in a grid `width` points wide. A width that
    /// isn't a finite size yet (a layout pass that measures with an unbounded width) gets the
    /// most columns.
    public static func columns(count: Int, width: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        guard width.isFinite else { return balanced(count) }
        // Capped before converting, so a huge width can't overflow Int.
        let fits = min((max(width, 0) + spacing) / (minimumTileWidth + spacing), CGFloat(maximumColumns))
        let fitting = max(1, Int(fits))
        return min(balanced(count), fitting)
    }

    /// The columns for `count` favorites with room for the most: the fewest rows that fit them
    /// in ``maximumColumns`` columns, as evenly filled as they can be.
    static func balanced(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        let rows = (count + maximumColumns - 1) / maximumColumns
        return (count + rows - 1) / rows
    }
}
