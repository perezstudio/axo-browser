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

    /// Rows keep the favorites' order, and only the last is shorter, so its tiles fill its width.
    @Test func favoritesSplitIntoRowsInOrder() {
        #expect(FavoritesLayout.rows(of: [1, 2, 3, 4, 5], columns: 3) == [[1, 2, 3], [4, 5]])
        #expect(FavoritesLayout.rows(of: [1, 2, 3, 4], columns: 4) == [[1, 2, 3, 4]])
        #expect(FavoritesLayout.rows(of: [Int](), columns: 3).isEmpty)
        #expect(FavoritesLayout.rows(of: [1, 2], columns: 0) == [[1], [2]], "At least one column")
    }

    // The favorites' Layout is part of the Mac's chrome.
    #if os(macOS)
    /// A row's tiles share its width after the spaces between them.
    @Test func tilesShareTheirRowsWidth() {
        #expect(FavoritesRowsLayout.tileWidth(in: 216, count: 3, spacing: 8) == 66.66666666666667)
        #expect(FavoritesRowsLayout.tileWidth(in: 216, count: 2, spacing: 8) == 104)
        #expect(FavoritesRowsLayout.tileWidth(in: 10, count: 3, spacing: 8) == 0, "Never negative")
    }
    #endif

    @Test func narrowSidebarsGetFewerColumns() {
        // 44 pt tiles with 6 pt between them: 3 fit in 144 pt, 2 in 100 pt, and always at least 1.
        #expect(FavoritesLayout.columns(count: 8, width: 144) == 3)
        #expect(FavoritesLayout.columns(count: 8, width: 100) == 2)
        #expect(FavoritesLayout.columns(count: 8, width: 10) == 1)
        #expect(FavoritesLayout.columns(count: 2, width: 144) == 2, "The count still caps it")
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
