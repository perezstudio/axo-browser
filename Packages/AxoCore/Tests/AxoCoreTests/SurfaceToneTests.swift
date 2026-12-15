import Foundation
import Testing
@testable import AxoCore

/// The sidebar's stacked surfaces (#137): rows, buttons on rows, tiles, each a level above what
/// it sits on.
struct SurfaceToneTests {
    /// Every look the sidebar has: the system's, light and dark, and every preset in each mode.
    static let tones: [(String, SurfaceTone, ThemeColor, Bool)] = {
        var tones: [(String, SurfaceTone, ThemeColor, Bool)] = []
        for isDark in [false, true] {
            tones.append(("System \(isDark ? "dark" : "light")", SurfaceTone(theme: nil, systemIsDark: isDark),
                          isDark ? SpaceTheme.darkText : SpaceTheme.lightText, false))
        }
        let palettes = [["#f2d7c9"], ["#2a6f97"], ["#c0392b", "#f1c40f"], ["#fdfbf7"], ["#101418"],
                        ["#a8e6cf", "#dcedc1", "#ffd3b6"], ["#6c5ce7", "#00cec9"],
                        // A saturated blue is light in OKLab but dark in luminance, so the patch
                        // the text reads worst on isn't the lightest one.
                        ["#3012f7", "#7a693d"], ["#1d3cf2", "#1aa39a"],
                        // Found by fuzzing: text on one patch fell to about 3.8:1 in dark mode.
                        ["#72841c", "#d70aed"]]
        for hexes in palettes {
            for mode in [SpaceTheme.Mode.light, .dark] {
                for transparency in [0.0, 0.4, 1.0] {
                    for increaseContrast in [false, true] {
                        let resolved = SpaceTheme(colors: hexes.map { ThemeColor(hex: $0)! }, mode: mode,
                                                  transparency: transparency)
                            .resolved(systemIsDark: false, increaseContrast: increaseContrast)
                        tones.append(("\(hexes) \(mode) \(transparency) \(increaseContrast)",
                                      SurfaceTone(theme: resolved, systemIsDark: false, increaseContrast: increaseContrast),
                                      resolved.isDark ? SpaceTheme.darkText : SpaceTheme.lightText, increaseContrast))
                    }
                }
            }
        }
        return tones
    }()

    static let levels = stride(from: 0.0, through: SurfaceTone.referenceDepth, by: 0.5).map { $0 }

    /// Levels follow the curve: the deepest level is as far as even steps would take it, early
    /// ones (hover, resting tiles) get more than an even share, and every level still changes
    /// from the one below, by less each time. The fill reaches each level as worked out.
    @Test func levelsFollowTheCurve() {
        for (name, tone, _, _) in Self.tones {
            #expect(tone.step >= 0.01, "\(name): step \(tone.step), too small to see")
            let start = tone.lightness(at: 0)
            let depth = abs(tone.lightness(at: SurfaceTone.referenceDepth) - start)
            #expect(abs(depth - tone.step * SurfaceTone.referenceDepth) < 0.001, "\(name): reaches the same depth")
            let hover = abs(tone.lightness(at: 0.5) - start)
            #expect(hover > tone.step * 0.5 * 1.5, "\(name): half a level shows more than an even step (\(hover))")
            var lastChange = Double.infinity
            for (below, level) in zip(Self.levels, Self.levels.dropFirst()) {
                let change = abs(tone.lightness(at: level) - tone.lightness(at: below))
                #expect(change > 0 && change < lastChange, "\(name): \(below) to \(level) changed \(change)")
                lastChange = change
                let shown = abs(tone.shownLightness(at: level) - tone.lightness(at: 0))
                let wanted = abs(tone.lightness(at: level) - tone.lightness(at: 0))
                #expect(abs(shown - wanted) < 0.001, "\(name): the fill reaches level \(level) (\(shown))")
            }
        }
    }

    /// On every patch of the theme, not only the one the step was sized on: the same fill shows
    /// differently on each.
    @Test func theSidebarsTextStaysReadableOnEveryLevel() {
        for (name, tone, text, increaseContrast) in Self.tones {
            let cover: SurfaceTone.RGB = tone.direction == .lighter ? .white : .black
            for level in Self.levels {
                for patch in tone.backdrops {
                    let fill = SurfaceTone.RGB(patch).mixed(with: cover, amount: tone.opacity(at: level))
                    let contrast = fill.contrast(with: SurfaceTone.RGB(text))
                    #expect(contrast >= (increaseContrast ? 7 : 4.5) - 0.05, "\(name), level \(level), \(patch): \(contrast)")
                }
            }
        }
    }

    /// The active surface goes away from the text's color, so text reads on it at least as well.
    @Test func textReadsOnTheActiveSurface() {
        for (name, tone, text, increaseContrast) in Self.tones {
            for ground in tone.activeGrounds {
                #expect(SurfaceTone.RGB(ground).contrast(with: SurfaceTone.RGB(text)) >= (increaseContrast ? 7 : 4.5), "\(name)")
            }
        }
    }

    @Test func darkSidebarsGoLighterAndPaleOnesDarker() {
        #expect(SurfaceTone(theme: nil, systemIsDark: true).direction == .lighter)
        let plain = SurfaceTone(theme: nil, systemIsDark: false)
        #expect(plain.direction == .darker, "macOS's light sidebar is nearly white")
        #expect(plain.lightness(at: 0) - plain.lightness(at: 1) > 0.05, "A selected row shows plainly")
        #expect(SurfaceTone(theme: nil, systemIsDark: false, increaseContrast: true).direction == .darker)
        let paper = SpaceTheme(colors: [ThemeColor(hex: "#ffffff")!], mode: .light).resolved(systemIsDark: false)
        #expect(SurfaceTone(theme: paper, systemIsDark: false).direction == .darker, "No room for white on white")
    }

    /// A light theme keeps its white fills, however see-through, and one fading to a plain sidebar
    /// takes the plain one's gray before it's gone, so nothing changes as a swipe lands.
    @Test func onlyAPlainLightSidebarTurnsGray() throws {
        let clear = SpaceTheme(colors: [ThemeColor(hex: "#2a6f97")!], mode: .light, transparency: 1).resolved(systemIsDark: false)
        #expect(SurfaceTone(theme: clear, systemIsDark: false).direction == .lighter)
        func direction(at progress: Double) throws -> SurfaceTone.Direction {
            let theme = try #require(ResolvedSpaceTheme.blended(from: clear, to: nil, progress: progress, systemIsDark: false))
            return SurfaceTone(theme: theme, systemIsDark: false).direction
        }
        #expect(try direction(at: 0) == .lighter)
        #expect(try direction(at: 0.99) == .darker)
    }

    @Test func aStackedSurfaceComesToItsOwnLevel() {
        for (name, tone, _, _) in Self.tones {
            let cover: SurfaceTone.RGB = tone.direction == .lighter ? .white : .black
            func shown(_ opacity: Double, over color: SurfaceTone.RGB) -> SurfaceTone.RGB { color.mixed(with: cover, amount: opacity) }
            for (parent, level) in [(0.5, 1.0), (1, 2), (1, 2.5), (0, 1.75)] {
                let backdrop = SurfaceTone.RGB(tone.backdrop)
                let stacked = shown(tone.opacity(at: level, over: parent), over: shown(tone.opacity(at: parent), over: backdrop))
                let direct = shown(tone.opacity(at: level), over: backdrop)
                #expect(abs(stacked.lightness - direct.lightness) < 0.0005, "\(name): \(level) over \(parent)")
            }
            #expect(tone.opacity(at: 1, over: 1) == 0 && tone.opacity(at: 0) == 0)
        }
    }

    @Test func theStepIsSizedWhereItShowsLeast() throws {
        // Deep blue and pale yellow: a fill shows least on one of them, and the step is sized there.
        let theme = SpaceTheme(colors: [ThemeColor(hex: "#1f3a5f")!, ThemeColor(hex: "#f7e9a0")!], mode: .dark)
            .resolved(systemIsDark: true)
        let tone = SurfaceTone(theme: theme, systemIsDark: true)
        let patches = theme.mesh.map { SurfaceTone.RGB(SpaceTheme.darkMaterial.mixed(with: $0, amount: theme.colorOpacity)) }
        let opacity = tone.opacity(at: 1)
        let cover: SurfaceTone.RGB = tone.direction == .lighter ? .white : .black
        #expect(tone.step > 0)
        for patch in patches {
            let change = abs(patch.mixed(with: cover, amount: opacity).lightness - patch.lightness)
            #expect(change >= tone.step - 0.0005, "Every patch moves at least a step")
        }
    }

    @Test func lightnessIsOKLabs() {
        #expect(abs(SurfaceTone.lightness(of: .white) - 1) < 0.001)
        #expect(abs(SurfaceTone.lightness(of: .black)) < 0.001)
        #expect(abs(SurfaceTone.lightness(of: ThemeColor(red: 0.5, green: 0.5, blue: 0.5)) - 0.5987) < 0.002)
    }
}

/// A Space's dot in the sidebar's footer: its theme's color, adjusted to show on the sidebar.
struct SpaceMarkerTests {
    let gray = SurfaceTone(theme: nil, systemIsDark: false).backdrops

    @Test func aColorThatAlreadyShowsIsKept() {
        let blue = ThemeColor(hex: "#1f5fbf")!
        #expect(blue.marker(on: gray) == blue)
    }

    @Test func aThemesOwnColorStillShowsOnThatTheme() {
        for (hex, mode) in [("#2a6f97", SpaceTheme.Mode.dark), ("#f2d7c9", .light), ("#c0392b", .light), ("#a8e6cf", .dark)] {
            let color = ThemeColor(hex: hex)!
            let theme = SpaceTheme(colors: [color], mode: mode).resolved(systemIsDark: false)
            let backdrops = SurfaceTone(theme: theme, systemIsDark: false).backdrops
            let marker = color.marker(on: backdrops)
            for backdrop in backdrops {
                #expect(SurfaceTone.RGB(marker).contrast(with: SurfaceTone.RGB(backdrop)) >= 3, "\(hex) on its own \(mode) theme")
            }
        }
    }

    @Test func itChangesAsLittleAsItCan() {
        // A pale pink on the light gray needs darkening, not turning black.
        let pink = ThemeColor(hex: "#ffc0d0")!
        let marker = pink.marker(on: gray)
        #expect(marker != pink && marker != .black)
        #expect(marker.red > marker.blue, "Still reads as its hue")
    }

    @Test func aBrightIconShowsOnItsOwnThemeInEitherMode() {
        for hex in ["#2a6f97", "#f2d7c9", "#c0392b", "#a8e6cf", "#3b2a5c", "#f5d547", "#808080"] {
            for mode in [SpaceTheme.Mode.light, .dark] {
                let color = ThemeColor(hex: hex)!
                let theme = SpaceTheme(colors: [color], mode: mode).resolved(systemIsDark: false)
                let backdrops = SurfaceTone(theme: theme, systemIsDark: false).backdrops
                let icon = color.brightIcon(on: backdrops, isDark: mode == .dark)
                for backdrop in backdrops {
                    // Rounding to 8 bits can take a hair off.
                    #expect(icon.contrast(with: backdrop) >= 2.95, "\(hex) on its own \(mode) theme")
                }
            }
        }
    }

    /// On the plain sidebar too, and on a hovered or selected row's fill, which moves toward the
    /// icon's own color on some sidebars.
    @Test func aBrightIconShowsOnHoveredAndSelectedRows() {
        for hex in ["#2a6f97", "#f2d7c9", "#c0392b", "#a8e6cf", "#3b2a5c", "#f5d547", "#808080", "#ff9ec2"] {
            let color = ThemeColor(hex: hex)!
            for isDark in [false, true] {
                let own = SpaceTheme(colors: [color], mode: isDark ? .dark : .light).resolved(systemIsDark: isDark)
                for theme in [nil, own] {
                    let tone = SurfaceTone(theme: theme, systemIsDark: isDark)
                    let icon = color.brightIcon(on: tone.grounds(upTo: 0.5) + tone.activeGrounds, isDark: isDark)
                    for ground in tone.grounds(upTo: 0.25) + tone.grounds(upTo: 0.5) + tone.activeGrounds {
                        #expect(icon.contrast(with: ground) >= 2.9,
                                "\(hex), \(isDark ? "dark" : "light"), \(theme == nil ? "plain" : "own theme")")
                    }
                }
            }
        }
    }

    @Test func aBrightIconIsBrighterAndKeepsItsHue() {
        let navy = ThemeColor(hex: "#1f3a5f")!
        let dark = SurfaceTone(theme: nil, systemIsDark: true).backdrops
        let icon = navy.brightIcon(on: dark, isDark: true)
        #expect(icon.luminance > navy.luminance * 3)
        #expect(abs(icon.hsb.hue - navy.hsb.hue) < 0.03)
    }

    @Test func aGraysBrightIconStaysGray() {
        let gray = ThemeColor(hex: "#777777")!
        for isDark in [true, false] {
            let icon = gray.brightIcon(on: SurfaceTone(theme: nil, systemIsDark: isDark).backdrops, isDark: isDark)
            #expect(icon.hsb.saturation < 0.02)
        }
    }
}
