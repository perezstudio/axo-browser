import CoreGraphics
import Testing
@testable import AxoUI

struct FavoritesLayoutTests {
    /// One column per favorite up to four, then the fewest rows, filled evenly, as in Arc: five
    /// are rows of three and two, never four and a lone one.
    @Test(arguments: [(0, 0), (1, 1), (2, 2), (3, 3), (4, 4), (5, 3), (6, 3), (7, 4), (8, 4), (9, 3), (10, 4), (12, 4), (13, 4)])
    func columnsBalanceTheRows(count: Int, columns: Int) {
        #expect(FavoritesLayout.columns(count: count, width: 400) == columns)
    }

    /// Every tile is the same width, so a shorter last row leaves room at its end, as in Arc.
    @Test func aShorterLastRowKeepsTheTilesWidth() {
        let width = (216.0 - 16) / 3
        let tiles = (0..<5).map { FavoritesLayout.frame(at: $0, count: 5, width: 216) }
        #expect(tiles.allSatisfy { abs($0.width - width) < 0.001 && $0.height == FavoritesLayout.tileHeight })
        #expect(tiles[3].minX == 0 && tiles[3].minY == 54, "The fourth starts the second row")
        #expect(abs(tiles[4].minX - (width + 8)) < 0.001)
        #expect(abs(tiles[2].maxX - 216) < 0.001, "A full row fills the width")
        #expect(FavoritesLayout.height(count: 5, width: 216) == 100)
        #expect(FavoritesLayout.height(count: 0, width: 216) == 0)
        #expect(FavoritesLayout.height(count: CGFloat(4.5), width: 216) == 73, "Halfway from one row to two")
        #expect(FavoritesLayout.frame(at: 0, count: 3, width: 0).width == 0, "Never negative")
    }

    /// The pointer's place is the tile under it, counting half the space around each, and the
    /// nearest one outside the grid or past the last tile.
    @Test func aPointFindsTheTileUnderIt() {
        for count in 1...9 {
            for index in 0..<count {
                let frame = FavoritesLayout.frame(at: index, count: count, width: 216)
                #expect(FavoritesLayout.place(at: CGPoint(x: frame.midX, y: frame.midY), count: count, width: 216) == index)
                #expect(FavoritesLayout.place(at: CGPoint(x: frame.maxX - 1, y: frame.maxY - 1), count: count, width: 216) == index)
            }
        }
        #expect(FavoritesLayout.place(at: CGPoint(x: 210, y: 80), count: 5, width: 216) == 4, "The room after the last")
        #expect(FavoritesLayout.place(at: CGPoint(x: -50, y: -50), count: 5, width: 216) == 0)
        #expect(FavoritesLayout.place(at: CGPoint(x: 1e300, y: 1e300), count: 5, width: 216) == 4)
        #expect(FavoritesLayout.place(at: CGPoint(x: CGFloat.nan, y: 0), count: 5, width: 216) == 0)
        #expect(FavoritesLayout.place(at: .zero, count: 0, width: 216) == 0)
        #expect(FavoritesLayout.place(at: .zero, count: 3, width: 0) == 0)
    }

    @Test func narrowSidebarsGetFewerColumns() {
        // 44 pt tiles with 8 pt between them: 3 fit in 148 pt, 2 in 100 pt, and always at least 1.
        #expect(FavoritesLayout.columns(count: 8, width: 148) == 3)
        #expect(FavoritesLayout.columns(count: 8, width: 100) == 2)
        #expect(FavoritesLayout.columns(count: 8, width: 10) == 1)
        #expect(FavoritesLayout.columns(count: 2, width: 148) == 2, "The count still caps it")
    }

    @Test func anUnmeasuredWidthDoesntCrash() {
        // A layout pass can measure with an unbounded width; converting it to a column count
        // trapped (#84's favorites strip).
        #expect(FavoritesLayout.columns(count: 8, width: .infinity) == FavoritesLayout.maximumColumns)
        #expect(FavoritesLayout.columns(count: 6, width: .infinity) == 3, "Balanced rows still")
        #expect(FavoritesLayout.columns(count: 2, width: .nan) == 2)
        #expect(FavoritesLayout.columns(count: 3, width: -10) == 1)
        #expect(FavoritesLayout.columns(count: 8, width: .greatestFiniteMagnitude) == FavoritesLayout.maximumColumns)
    }
}
