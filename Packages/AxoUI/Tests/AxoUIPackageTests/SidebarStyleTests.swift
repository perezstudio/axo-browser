#if os(macOS)
import AppKit
import Testing
@testable import AxoUI

/// The sidebar's Arc-style fills and the list highlight they replace.
struct SidebarStyleTests {
    /// Each state reads stronger than the one before it, on dark and light themes alike, and a
    /// light theme gets more white than a dark one, where faint white wouldn't show.
    @Test(arguments: [true, false])
    func fillsGrowWithEachState(isDark: Bool) {
        let tile = SidebarFill.opacity(.tile, isDark: isDark)
        let tileHover = SidebarFill.opacity(.tileHover, isDark: isDark)
        let tileSelected = SidebarFill.opacity(.tileSelected, isDark: isDark)
        #expect(tile < tileHover && tileHover < tileSelected)
        #expect(SidebarFill.opacity(.rowHover, isDark: isDark) < SidebarFill.opacity(.rowSelected, isDark: isDark))
    }

    @Test(arguments: [SidebarFill.Kind.tile, .tileHover, .tileSelected, .rowHover, .rowSelected])
    func lightThemesGetMoreWhite(kind: SidebarFill.Kind) {
        #expect(SidebarFill.opacity(kind, isDark: false) > SidebarFill.opacity(kind, isDark: true))
    }

    /// The remover turns off the highlight of the list it sits beside, and only that list: a
    /// table elsewhere in the window (another list) keeps its own.
    @MainActor
    @Test func theRemoverTurnsOffOnlyItsOwnListsHighlight() {
        let window = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        let sidebar = NSView(frame: window.bounds)
        let list = NSScrollView(frame: sidebar.bounds)
        let table = NSTableView(frame: list.bounds)
        list.documentView = table
        let remover = ListHighlightRemover.RemoverView()
        sidebar.addSubview(list)
        sidebar.addSubview(remover)
        let elsewhere = NSScrollView(frame: window.bounds)
        let otherTable = NSTableView(frame: elsewhere.bounds)
        elsewhere.documentView = otherTable
        window.addSubview(sidebar)
        window.addSubview(elsewhere)
        #expect(table.selectionHighlightStyle == .regular)

        #expect(remover.removeHighlights() == 1, "It finds its own list's table")
        #expect(table.selectionHighlightStyle == .none)
        #expect(otherTable.selectionHighlightStyle == .regular, "Another list keeps its highlight")
    }

    /// With no list nearby, it finds nothing and changes nothing.
    @MainActor
    @Test func theRemoverWithNoListDoesNothing() {
        let container = NSView()
        let remover = ListHighlightRemover.RemoverView()
        container.addSubview(remover)
        #expect(remover.removeHighlights() == 0)
    }

    /// The remover takes no clicks, so the list beneath gets them all.
    @MainActor
    @Test func theRemoverTakesNoClicks() {
        let remover = ListHighlightRemover.RemoverView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(remover.hitTest(CGPoint(x: 50, y: 50)) == nil)
    }
}
#endif
