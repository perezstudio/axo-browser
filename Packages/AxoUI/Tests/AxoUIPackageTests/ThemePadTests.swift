#if os(macOS)
import AxoCore
import Foundation
import Testing
@testable import AxoUI

/// The theme editor's color pad (#137, Arc's picker): where a color's dot sits, the color at a
/// place on the pad, and the keyboard's and VoiceOver's steps.
struct ThemePadTests {
    @Test func aDotSitsWhereItsColorIs() {
        let middle = ThemePadGeometry.point(for: ThemeColor(hex: "#808080")!)
        #expect(abs(middle.x - 0.5) < 0.001 && abs(middle.y - 0.5) < 0.001, "Gray sits in the middle")
        let red = ThemePadGeometry.point(for: ThemeColor(hex: "#ff0000")!)
        #expect(abs(red.x - (0.5 + ThemePadGeometry.reach / 2)) < 0.001 && abs(red.y - 0.5) < 0.001, "Red at the right")
        let green = ThemePadGeometry.point(for: ThemeColor(hex: "#00ff00")!)
        #expect(green.x < 0.5 && green.y < 0.5, "Green up and to the left (counterclockwise)")
        let blue = ThemePadGeometry.point(for: ThemeColor(hex: "#0000ff")!)
        #expect(blue.x < 0.5 && blue.y > 0.5, "Blue down and to the left")
    }

    @Test func theColorAtADotsPlaceIsItsColor() {
        for hex in ["#2a6f97", "#a8432f", "#e1dcf2", "#3e6b4c", "#ff9ec2"] {
            let color = ThemeColor(hex: hex)!
            let back = ThemePadGeometry.color(at: ThemePadGeometry.point(for: color), keeping: color)
            #expect(abs(back.red - color.red) < 0.02 && abs(back.green - color.green) < 0.02 && abs(back.blue - color.blue) < 0.02,
                    "\(hex) came back as \(back.hex)")
        }
    }

    @Test func draggingKeepsBrightnessAndClampsAtTheEdge() {
        let deep = ThemeColor(hex: "#1f3a5f")!
        let dragged = ThemePadGeometry.color(at: CGPoint(x: 1, y: 0.5), keeping: deep)
        #expect(abs(dragged.hsb.brightness - deep.hsb.brightness) < 0.01, "Keeps how deep it was")
        #expect(dragged.hsb.saturation == 1, "Past the edge is fully saturated")
        let fromBlack = ThemePadGeometry.color(at: CGPoint(x: 0.9, y: 0.5), keeping: .black)
        #expect(fromBlack.hsb.brightness >= ThemePadGeometry.leastBrightness - 1.0 / 255, "A dark color dragged out shows its hue")
    }

    @Test func addingAColorTurnsTheHueAThirdAround() {
        #expect(ThemePadGeometry.adding(to: []).count == 1, "System starts with one")
        let red = ThemeColor(hex: "#ff0000")!
        let colors = ThemePadGeometry.adding(to: [red])
        #expect(colors.count == 2 && colors[0] == red)
        #expect(abs(colors[1].hsb.hue - 1.0 / 3) < 0.01, "Green, a third around")
    }

    @Test func theKeyboardTurnsTheHueAndChangesTheSaturation() {
        let red = ThemeColor(hex: "#ff0000")!
        #expect(abs(ThemePadGeometry.turningHue(red, by: 1).hsb.hue - 1.0 / 24) < 0.01)
        #expect(abs(ThemePadGeometry.turningHue(red, by: -1).hsb.hue - 23.0 / 24) < 0.01, "Wraps around")
        #expect(abs(ThemePadGeometry.changingSaturation(red, by: -1).hsb.saturation - 0.9) < 0.01)
        #expect(ThemePadGeometry.changingSaturation(red, by: 1).hsb.saturation == 1, "Stops at full")
    }

    @MainActor
    @Test func choosingAPresetKeepsTheRestOfTheTheme() {
        let current = SpaceTheme(colors: [ThemeColor(hex: "#336699")!], mode: .dark, transparency: 0.4, grain: 0.6)
        let chosen = ThemePreset.chosen(.ember, keeping: current)
        #expect(chosen.colors == ThemePreset.ember.theme.colors)
        #expect(chosen.mode == .dark && chosen.transparency == 0.4 && chosen.grain == 0.6)
        #expect(ThemePreset.chosen(.ember, keeping: nil) == ThemePreset.ember.theme, "From System, the preset as it is")
    }

    /// While the sidebar's pages move, the theme blends from the page they rest on toward the
    /// one they're moving to, as far as they've moved; at rest or past either end, no blend.
    @Test func theThemeBlendsTowardThePageTheSidebarMovesTo() {
        #expect(SpaceThemeBlend.of(resting: 1, offset: 0, width: 300, count: 3) == nil, "At rest")
        #expect(SpaceThemeBlend.of(resting: 1, offset: -75, width: 300, count: 3) == SpaceThemeBlend(from: 1, to: 2, progress: 0.25),
                "Moving left goes toward the next Space")
        #expect(SpaceThemeBlend.of(resting: 1, offset: 150, width: 300, count: 3) == SpaceThemeBlend(from: 1, to: 0, progress: 0.5))
        #expect(SpaceThemeBlend.of(resting: 1, offset: -400, width: 300, count: 3)?.progress == 1, "Never past the next page")
        #expect(SpaceThemeBlend.of(resting: 0, offset: 40, width: 300, count: 3) == nil, "Rubber-banding at the first")
        #expect(SpaceThemeBlend.of(resting: 2, offset: -40, width: 300, count: 3) == nil, "And the last")
        #expect(SpaceThemeBlend.of(resting: 0, offset: -40, width: 0, count: 3) == nil, "No width yet")
    }

    /// The grain knob follows the pointer around its middle, from the lower left (none) to the
    /// lower right (most), and the gap at the bottom holds the nearer end.
    @Test func theKnobFollowsThePointerAroundItsMiddle() {
        let center = CGPoint(x: 26, y: 26)
        #expect(abs(ThemeKnobGeometry.value(at: CGPoint(x: 26, y: 0), around: center, current: 0) - 0.5) < 0.001, "Top is halfway")
        #expect(ThemeKnobGeometry.value(at: CGPoint(x: 52, y: 26), around: center, current: 0) > 0.5, "Right is more")
        #expect(ThemeKnobGeometry.value(at: CGPoint(x: 0, y: 26), around: center, current: 1) < 0.5, "Left is less")
        #expect(ThemeKnobGeometry.value(at: CGPoint(x: 26, y: 52), around: center, current: 0.9) == 1, "The gap keeps the near end")
        #expect(ThemeKnobGeometry.value(at: CGPoint(x: 26, y: 52), around: center, current: 0.1) == 0)
        #expect(ThemeKnobGeometry.value(at: CGPoint(x: 27, y: 26), around: center, current: 0.3) == 0.3, "The middle keeps its value")
        #expect(ThemeKnobGeometry.angle(for: 0) == -135 && ThemeKnobGeometry.angle(for: 1) == 135)
    }

    /// Fewer colors (a preset, or System and a click) move the selection to the last dot.
    @Test func theSelectionStaysOnADot() {
        #expect(ThemePadGeometry.selection(2, count: 1) == 0)
        #expect(ThemePadGeometry.selection(1, count: 3) == 1)
        #expect(ThemePadGeometry.selection(4, count: 3) == 2)
        #expect(ThemePadGeometry.selection(2, count: 0) == 0)
    }
}
#endif
