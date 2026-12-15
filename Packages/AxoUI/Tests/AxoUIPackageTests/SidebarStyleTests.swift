#if os(macOS)
import AppKit
import AxoCore
import SwiftUI
import Testing
@testable import AxoUI

/// The sidebar's Arc-style fills and the list highlight they replace.
struct SidebarStyleTests {
    /// Each state sits a level higher than the one before it, so it reads stronger on any theme.
    @Test func eachStateSitsHigher() {
        #expect(SidebarFill.level(.tile) < SidebarFill.level(.tileHover))
        #expect(SidebarFill.buttonStep(isHovering: false) < SidebarFill.buttonStep(isHovering: true))
    }

    /// The deepest stack, a hovered close button on a hovered row, stays within the depth the
    /// tone leaves room for, so it shows and the text on it reads.
    @Test func theDeepestStackFitsTheTone() {
        let deepest = SidebarRowBackground.level(isHovering: true) + SidebarFill.buttonStep(isHovering: true)
        #expect(deepest <= SurfaceTone.referenceDepth)
        #expect(SidebarFill.level(.tileHover) <= SurfaceTone.referenceDepth)
    }

    /// Without a theme, fills are gray on the light sidebar, which is nearly white, and white on
    /// the dark one.
    @Test func plainSidebarsFillAwayFromTheirOwnColor() {
        let light = SurfaceTone(theme: nil, systemIsDark: false), dark = SurfaceTone(theme: nil, systemIsDark: true)
        #expect(light.direction == .darker && dark.direction == .lighter)
        for tone in [light, dark] {
            for kind in [SidebarFill.Kind.tile, .tileHover, .rowHover, .rowOutline] {
                #expect(tone.opacity(at: SidebarFill.level(kind)) > 0.04, "\(kind) shows")
            }
        }
    }

    /// A row's buttons stand on the row: the button's fill is only the step from the row's level.
    @Test func aButtonOnARowDrawsOnlyItsOwnStep() {
        let tone = SurfaceTone(theme: nil, systemIsDark: true)
        let row = SidebarRowBackground.level(isHovering: true)
        let button = row + SidebarFill.buttonStep(isHovering: false)
        #expect(tone.opacity(at: button, over: row) < tone.opacity(at: button), "Less than drawing it from the sidebar")
        #expect(tone.opacity(at: button, over: row) > 0)
    }

    /// What's showing is white on light sidebars and dark on dark ones, and stands out from the
    /// sidebar and from a hovered row: by its fill, or, where the sidebar is nearly its color
    /// already (the system draws its light one at about 96% white), by its edge.
    @MainActor
    @Test(arguments: [("#f5f5f5", false), ("#9cba98", false), ("#ffd6e4", false), ("#292929", true), ("#7a3024", true), ("#101418", true)])
    func whatsShowingStandsOut(hex: String, isDark: Bool) throws {
        let ground = try #require(ThemeColor(hex: hex))
        func shade<V: View>(_ surface: V, x: CGFloat) throws -> Double {
            let view = ZStack {
                Color(themeColor: ground)
                surface.frame(width: 60, height: 40)
            }
            .frame(width: 80, height: 60)
            .environment(\.colorScheme, isDark ? .dark : .light)
            let image = try #require(ImageRenderer(content: view).cgImage)
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: -x, y: -30, width: 80, height: 60))
            return Double(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 765
        }
        let shape = RoundedRectangle(cornerRadius: 10)
        let middle = try shade(ActiveSurface(shape: shape), x: 40), edge = try shade(ActiveSurface(shape: shape), x: 10)
        let sidebar = try shade(Color.clear, x: 40)
        let hovered = try shade(SurfaceFill(shape: shape, level: SidebarFill.level(.rowHover), over: 0), x: 40)
        #expect(isDark ? middle < 0.2 : middle > 0.95, "White or dark: \(middle)")
        #expect(max(abs(middle - sidebar), abs(edge - sidebar)) > 0.05, "Against the sidebar: \(sidebar), \(middle), \(edge)")
        #expect(abs(middle - hovered) > 0.03, "Against a hovered row: \(hovered), \(middle)")
    }

    /// Under the pointer a Space's icon gives way to the caret, which points another way once the
    /// Space's pinned tabs are hidden, all in the icon's own room so the name never moves.
    @MainActor
    @Test func theSpacesIconGivesWayToACaretThatTurns() throws {
        func pixels(showsCaret: Bool, isClosed: Bool) throws -> Data {
            let renderer = ImageRenderer(content: SpaceNameIcon(symbol: "star", showsCaret: showsCaret, isClosed: isClosed)
                .environment(\.colorScheme, .light))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == 32 && image.height == 32, "It keeps the icons' size")
            return try #require(image.dataProvider?.data as Data?)
        }
        let icon = try pixels(showsCaret: false, isClosed: false)
        let open = try pixels(showsCaret: true, isClosed: false), closed = try pixels(showsCaret: true, isClosed: true)
        #expect(try pixels(showsCaret: false, isClosed: true) == icon, "The Space's own icon never turns")
        #expect(open != icon && closed != icon && open != closed)
        #expect(open.contains { $0 != 0 }, "The caret draws")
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
