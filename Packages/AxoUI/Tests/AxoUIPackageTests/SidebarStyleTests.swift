#if os(macOS)
import AppKit
import AxoCore
import Testing
@testable import AxoUI

/// The sidebar's Arc-style fills and the list highlight they replace.
struct SidebarStyleTests {
    /// Each state sits a level higher than the one before it, so it reads stronger on any theme.
    @Test func eachStateSitsHigher() {
        #expect(SidebarFill.level(.tile) < SidebarFill.level(.tileHover))
        #expect(SidebarFill.level(.tileHover) < SidebarFill.level(.tileSelected))
        #expect(SidebarFill.level(.rowHover) < SidebarFill.level(.rowSelected))
        #expect(SidebarFill.buttonStep(isHovering: false) < SidebarFill.buttonStep(isHovering: true))
    }

    /// The deepest stack, a hovered close button on a selected row, stays within the depth the
    /// tone leaves room for, so it shows and the text on it reads.
    @Test func theDeepestStackFitsTheTone() {
        let deepest = SidebarRowBackground.level(isSelected: true, isHovering: true) + SidebarFill.buttonStep(isHovering: true)
        #expect(deepest <= SurfaceTone.referenceDepth)
        #expect(SidebarFill.level(.tileSelected) <= SurfaceTone.referenceDepth)
    }

    /// Without a theme, fills are gray on the light sidebar, which is nearly white, and white on
    /// the dark one.
    @Test func plainSidebarsFillAwayFromTheirOwnColor() {
        let light = SurfaceTone(theme: nil, systemIsDark: false), dark = SurfaceTone(theme: nil, systemIsDark: true)
        #expect(light.direction == .darker && dark.direction == .lighter)
        for tone in [light, dark] {
            for kind in [SidebarFill.Kind.tile, .tileHover, .tileSelected, .rowHover, .rowSelected] {
                #expect(tone.opacity(at: SidebarFill.level(kind)) > 0.04, "\(kind) shows")
            }
        }
    }

    /// A row's buttons stand on the row: the button's fill is only the step from the row's level.
    @Test func aButtonOnARowDrawsOnlyItsOwnStep() {
        let tone = SurfaceTone(theme: nil, systemIsDark: true)
        let row = SidebarRowBackground.level(isSelected: true, isHovering: false)
        let button = row + SidebarFill.buttonStep(isHovering: false)
        #expect(tone.opacity(at: button, over: row) < tone.opacity(at: button), "Less than drawing it from the sidebar")
        #expect(tone.opacity(at: button, over: row) > 0)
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
