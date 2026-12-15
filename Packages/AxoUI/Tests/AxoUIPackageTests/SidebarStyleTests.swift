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
    /// sidebar and from a hovered row, by its fill or by its edge: the system draws its light
    /// sidebar at about 96% white, and pale themes' hovered rows are nearly white too.
    @MainActor
    @Test(arguments: [(nil, false), ("#9cba98", false), ("#ffd6e4", false), ("#fadcfa", false), ("#ffe9a0", false), ("#fdfbf7", false),
                      (nil, true), ("#7a3024", true), ("#2a6f97", true), ("#101418", true)] as [(String?, Bool)])
    func whatsShowingStandsOut(hex: String?, isDark: Bool) throws {
        let theme = try hex.map { hex in
            SpaceTheme(colors: [try #require(ThemeColor(hex: hex))], mode: isDark ? .dark : .light, transparency: 0).resolved(systemIsDark: isDark)
        }
        let tone = SurfaceTone(theme: theme, systemIsDark: isDark)
        let ground = theme == nil && !isDark ? Color(white: 0.96) : Color(themeColor: tone.backdrop)
        func shade<V: View>(_ surface: V, x: CGFloat) throws -> Double {
            let view = ZStack {
                ground
                surface.frame(width: 60, height: 40)
            }
            .frame(width: 80, height: 60)
            .environment(\.surfaceTone, tone)
            .environment(\.colorScheme, isDark ? .dark : .light)
            return try Self.shade(of: view, at: CGPoint(x: x, y: 30), size: CGSize(width: 80, height: 60))
        }
        let shape = RoundedRectangle(cornerRadius: 10)
        let middle = try shade(ActiveSurface(shape: shape), x: 40), edge = try shade(ActiveSurface(shape: shape), x: 10)
        let sidebar = try shade(Color.clear, x: 40)
        let hovered = try shade(SurfaceFill(shape: shape, level: SidebarFill.level(.rowHover), over: 0), x: 40)
        #expect(isDark ? middle < 0.2 : middle > 0.95, "White or dark: \(middle)")
        #expect(max(abs(middle - sidebar), abs(edge - sidebar)) > 0.05, "Against the sidebar: \(sidebar), \(middle), \(edge)")
        #expect(max(abs(middle - hovered), abs(edge - hovered)) > 0.08, "Against a hovered row: \(hovered), \(middle), \(edge)")
    }

    /// A dark icon gets a light plate on a dark sidebar only; others never do.
    @MainActor
    @Test func darkIconsGetAPlateOnDarkSidebars() throws {
        func icon(_ color: NSColor, over base: NSColor = .clear) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
                base.setFill()
                rect.fill()
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 8, dy: 8)).fill()
                return true
            }
        }
        let mark = icon(.black), navy = icon(NSColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1))
        let onBlack = icon(.white, over: .black), red = icon(NSColor(srgbRed: 1, green: 0.2, blue: 0.1, alpha: 1))
        #expect(FaviconColor.isDark(mark) && FaviconColor.isDark(navy))
        #expect(!FaviconColor.isDark(onBlack) && !FaviconColor.isDark(red) && !FaviconColor.isDark(icon(.clear)))
        // The icon's corner, which it leaves see-through, over the dark surface.
        func corner(_ image: NSImage, isDark: Bool) throws -> Double {
            let view = ZStack {
                Color(white: 0.07)
                SiteIcon(image: image)
            }
            .frame(width: 20, height: 20)
            .environment(\.colorScheme, isDark ? .dark : .light)
            return try Self.shade(of: view, at: CGPoint(x: 4, y: 4), size: CGSize(width: 20, height: 20))
        }
        #expect(try corner(mark, isDark: true) > 0.7)
        #expect(try corner(mark, isDark: false) < 0.1)
        #expect(try corner(red, isDark: true) < 0.1)
    }

    /// How light `view` is at a point, from 0 to 1.
    @MainActor
    private static func shade<V: View>(of view: V, at point: CGPoint, size: CGSize) throws -> Double {
        let image = try #require(ImageRenderer(content: view).cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(origin: CGPoint(x: -point.x, y: -point.y), size: size))
        return Double(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 765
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

    /// With nothing pinned a click still turns the caret, and a tab pinned or the last one gone
    /// opens it again, so it never says tabs are hidden when none are.
    @Test func theCaretTurnsWithNothingPinnedAndStartsAgainWithPins() {
        var caret = SpaceCaret()
        #expect(caret.isClosed(hasPinned: true, isCollapsed: true) && !caret.isClosed(hasPinned: true, isCollapsed: false))
        #expect(!caret.isClosed(hasPinned: false, isCollapsed: false))
        caret.toggleWhileEmpty()
        #expect(caret.isClosed(hasPinned: false, isCollapsed: false))
        #expect(!caret.isClosed(hasPinned: true, isCollapsed: false), "Pinned tabs that show")
        caret.pinnedCameOrWent()
        #expect(!caret.isClosed(hasPinned: false, isCollapsed: false))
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
