import CoreGraphics

/// How the favorites grid lays out, like Arc: one column per favorite up to four, then as few
/// rows as four columns need, filled evenly (five favorites are rows of three and two, eight
/// are two rows of four), with fewer columns when the sidebar is too narrow for them. Every tile is
/// the same width, so a shorter last row leaves room at its end.
nonisolated public enum FavoritesLayout {
    /// The most columns the grid uses.
    public static let maximumColumns = 4
    /// The narrowest a tile gets.
    public static let minimumTileWidth: CGFloat = 44
    /// The space between tiles.
    public static let spacing: CGFloat = 8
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

    /// The frame of tile number `index` (0-based) of `count` in a grid `width` points wide, from
    /// the grid's top left.
    static func frame(at index: Int, count: Int, width: CGFloat) -> CGRect {
        let columns = max(1, columns(count: count, width: width))
        let tileWidth = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        return CGRect(x: CGFloat(index % columns) * (tileWidth + spacing), y: CGFloat(index / columns) * (tileHeight + spacing),
                      width: tileWidth, height: tileHeight)
    }

    /// The height of a grid of `count` tiles.
    static func height(count: Int, width: CGFloat) -> CGFloat {
        count > 0 ? frame(at: count - 1, count: count, width: width).maxY : 0
    }

    /// The height between two counts, for a grid on its way from one to the other.
    static func height(count: CGFloat, width: CGFloat) -> CGFloat {
        let count = max(0, count)
        let lower = count.rounded(.down), part = count - lower
        let from = height(count: Int(lower), width: width)
        return part == 0 ? from : from + (height(count: Int(lower) + 1, width: width) - from) * part
    }

    /// The place (0-based) of the tile at `point` in a grid of `count`, each tile reaching half
    /// the space around it: the nearest one for a point past the last, or outside the grid.
    static func place(at point: CGPoint, count: Int, width: CGFloat) -> Int {
        guard count > 0, width > 0, point.x.isFinite, point.y.isFinite else { return 0 }
        let columns = max(1, columns(count: count, width: width))
        let rows = (count + columns - 1) / columns
        // Kept in range before converting, so a far-off point can't overflow Int.
        let across = (point.x + spacing / 2) / (width + spacing) * CGFloat(columns)
        let down = (point.y + spacing / 2) / (tileHeight + spacing)
        let column = Int(min(max(across, 0), CGFloat(columns - 1)))
        let row = Int(min(max(down, 0), CGFloat(rows - 1)))
        return min(row * columns + column, count - 1)
    }
}
