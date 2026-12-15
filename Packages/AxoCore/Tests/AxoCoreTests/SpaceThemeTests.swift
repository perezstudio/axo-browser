import Foundation
import Testing
@testable import AxoCore

/// Space themes (#137): storing them, and drawing them so the sidebar stays readable.
struct SpaceThemeTests {
    let blue = ThemeColor(hex: "#2a6f97")!

    @Test func colorsReadAndWriteAsHex() {
        #expect(ThemeColor(hex: "#336699") == ThemeColor(red: 0x33 / 255, green: 0x66 / 255, blue: 0x99 / 255))
        #expect(ThemeColor(hex: "FFCC00")?.hex == "#ffcc00")
        for text in ["", "#fff", "#12345", "#1234567", "#gg0000", "red", "#-12345"] {
            #expect(ThemeColor(hex: text) == nil, "\(text)")
        }
    }

    @Test func themesKeepOneToThreeColorsAndClampTheirNumbers() {
        let many = SpaceTheme(colors: Array(repeating: blue, count: 5), transparency: 2, grain: -1)
        #expect(many.colors.count == SpaceTheme.maxColors)
        #expect(many.transparency == 1 && many.grain == 0)
        #expect(SpaceTheme(colors: []).colors.count == 1, "A theme always has a color")
        var theme = SpaceTheme(colors: [blue])
        theme.transparency = .nan
        theme.grain = 7
        #expect(theme.transparency == 0 && theme.grain == 1)
    }

    @Test func decodingForgivesWhatAnotherDeviceSends() throws {
        func decode(_ json: String) -> SpaceTheme? {
            try? JSONDecoder().decode(SpaceTheme.self, from: Data(json.utf8))
        }
        let theme = try #require(decode(##"{"colors":["#2a6f97","nope","#ffffff"],"mode":"sepia","transparency":3,"grain":0.5,"future":true}"##))
        #expect(theme.colors.map(\.hex) == ["#2a6f97", "#ffffff"], "Unreadable colors are dropped")
        #expect(theme.mode == .automatic, "Unknown modes are automatic")
        #expect(theme.transparency == 1 && theme.grain == 0.5)
        #expect(decode(##"{"colors":["#2a6f97"]}"##) == SpaceTheme(colors: [blue]), "Missing values take their defaults")
        #expect(decode(##"{"colors":[]}"##) == nil, "No color, no theme")

        let original = SpaceTheme(colors: [blue, .white], mode: .dark, transparency: 0.25, grain: 0.75)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(SpaceTheme.self, from: data) == original)
    }

    @Test func automaticFollowsTheSystemAndTheOtherModesDont() {
        let theme = SpaceTheme(colors: [blue], mode: .automatic)
        #expect(theme.resolved(systemIsDark: true).isDark)
        #expect(!theme.resolved(systemIsDark: false).isDark)
        #expect(SpaceTheme(colors: [blue], mode: .dark).resolved(systemIsDark: false).isDark)
        #expect(!SpaceTheme(colors: [blue], mode: .light).resolved(systemIsDark: true).isDark)
    }

    /// The contrast the sidebar's text has over a resolved color, as drawn over the material.
    private func textContrast(_ resolved: ResolvedSpaceTheme, _ index: Int = 0) -> Double {
        let material = resolved.isDark ? SpaceTheme.darkMaterial : SpaceTheme.lightMaterial
        let text = resolved.isDark ? SpaceTheme.darkText : SpaceTheme.lightText
        return text.contrast(with: material.mixed(with: resolved.colors[index], amount: resolved.colorOpacity))
    }

    @Test func readableColorsAreLeftAsChosen() {
        let pale = ThemeColor(hex: "#e8f1f8")!
        #expect(SpaceTheme(colors: [pale], mode: .light).resolved(systemIsDark: false).colors == [pale])
        let deep = ThemeColor(hex: "#14213d")!
        #expect(SpaceTheme(colors: [deep], mode: .dark).resolved(systemIsDark: false).colors == [deep])
    }

    @Test func midLuminanceColorsAreAdjustedJustEnoughForTheText() {
        // Mid-luminance colors read poorly with either black or white text.
        for hex in ["#808080", "#2a6f97", "#e07a5f", "#3d9970", "#ff00ff", "#ffff00", "#000080"] {
            let color = ThemeColor(hex: hex)!
            for mode in [SpaceTheme.Mode.light, .dark] {
                let resolved = SpaceTheme(colors: [color], mode: mode).resolved(systemIsDark: false)
                #expect(textContrast(resolved) >= 4.5, "\(hex) \(mode)")
                #expect(textContrast(resolved) < 4.8 || resolved.colors[0] == color, "\(hex) \(mode): adjusted no further than needed")
                let strict = SpaceTheme(colors: [color], mode: mode).resolved(systemIsDark: false, increaseContrast: true)
                #expect(textContrast(strict) >= 7, "\(hex) \(mode) with Increase Contrast")
            }
        }
    }

    @Test func aGradientIsReadableAllTheWayDown() {
        // Red to green dips through an olive darker than both; white to black passes mid-gray.
        let gradients = [
            [ThemeColor(hex: "#ff0000")!, ThemeColor(hex: "#00ff00")!],
            [ThemeColor(hex: "#ffffff")!, ThemeColor(hex: "#777777")!, ThemeColor(hex: "#000000")!],
        ]
        for colors in gradients {
            for mode in [SpaceTheme.Mode.light, .dark] {
                let resolved = SpaceTheme(colors: colors, mode: mode).resolved(systemIsDark: false)
                #expect(resolved.colors.count == (colors.count - 1) * SpaceTheme.gradientSteps + 1)
                for index in resolved.colors.indices { #expect(textContrast(resolved, index) >= 4.5, "\(mode) stop \(index)") }
                // Between the stops, as the gradient draws it (each pair mixed in sRGB).
                var weakest = Double.infinity
                for (from, to) in zip(resolved.colors, resolved.colors.dropFirst()) {
                    for step in 0...8 {
                        var between = resolved
                        between.colors = [from.mixed(with: to, amount: Double(step) / 8)]
                        weakest = min(weakest, textContrast(between))
                    }
                }
                #expect(weakest >= 4.5, "\(mode): \(weakest) between stops")
            }
        }
    }

    @Test func colorsRoundToWhatTheyStore() throws {
        let picked = ThemeColor(red: 0.123456, green: 0.5, blue: 0.987654)
        #expect(ThemeColor(hex: picked.hex) == picked, "A color equals itself read back")
        let theme = SpaceTheme(colors: [picked])
        #expect(try JSONDecoder().decode(SpaceTheme.self, from: JSONEncoder().encode(theme)) == theme)
    }

    @Test func transparencyShowsTheMaterialUnlessReduceTransparencyIsOn() {
        let theme = SpaceTheme(colors: [blue], transparency: 1)
        #expect(abs(theme.resolved(systemIsDark: false).colorOpacity - SpaceTheme.leastColorOpacity) < 1e-9, "A little color stays")
        #expect(SpaceTheme(colors: [blue], transparency: 0).resolved(systemIsDark: false).colorOpacity == 1)
        #expect(theme.resolved(systemIsDark: false, reduceTransparency: true).colorOpacity == 1)
        for mode in [SpaceTheme.Mode.light, .dark] {
            let seeThrough = SpaceTheme(colors: [ThemeColor(hex: "#808080")!], mode: mode, transparency: 0.5).resolved(systemIsDark: false)
            #expect(textContrast(seeThrough) >= 4.5, "\(mode)")
        }
    }

    @Test func increaseContrastHalvesTheGrain() {
        let theme = SpaceTheme(colors: [blue], grain: 1)
        #expect(theme.resolved(systemIsDark: false).grainOpacity == SpaceTheme.mostGrainOpacity)
        #expect(theme.resolved(systemIsDark: false, increaseContrast: true).grainOpacity == SpaceTheme.mostGrainOpacity / 2)
        #expect(SpaceTheme(colors: [blue]).resolved(systemIsDark: false).grainOpacity == 0)
    }

    @Test func anInactiveWindowsColorsFadeTowardTheSystems() {
        let theme = SpaceTheme(colors: [ThemeColor(hex: "#e63946")!], mode: .light)
        let active = theme.resolved(systemIsDark: false)
        let inactive = theme.resolved(systemIsDark: false, isActive: false)
        let material = SpaceTheme.lightMaterial
        #expect(inactive.colors[0].contrast(with: material) < active.colors[0].contrast(with: material))
        #expect(textContrast(inactive) >= 4.5)
    }

    /// Hue, saturation, and brightness round-trip through the 8-bit color the theme stores.
    @Test func colorsConvertToAndFromHueSaturationAndBrightness() {
        for hex in ["#ff0000", "#00ff00", "#0000ff", "#2a6f97", "#a8432f", "#e1dcf2", "#808080", "#000000", "#ffffff"] {
            let color = ThemeColor(hex: hex)!
            let (hue, saturation, brightness) = color.hsb
            #expect(ThemeColor(hue: hue, saturation: saturation, brightness: brightness) == color, "\(hex)")
        }
        #expect(ThemeColor(hue: 0, saturation: 1, brightness: 1).hex == "#ff0000")
        #expect(ThemeColor(hue: 1.0 / 3, saturation: 1, brightness: 1).hex == "#00ff00")
        #expect(ThemeColor(hue: 1, saturation: 1, brightness: 1).hex == "#ff0000", "Hue wraps around")
        #expect(ThemeColor(hue: -1.0 / 3, saturation: 1, brightness: 1).hex == "#0000ff", "Below 0 too")
        #expect(ThemeColor(hex: "#808080")!.hsb.saturation == 0, "Grays have no saturation")
    }

    /// The background's mesh: nine points, one theme color in each corner it takes, and every
    /// point readable, in light and dark and at full transparency.
    @Test func theMeshBlendsTheColorsAndStaysReadable() {
        let red = ThemeColor(hex: "#e5484d")!, green = ThemeColor(hex: "#30a46c")!
        for colors in [[blue], [blue, red], [blue, red, green]] {
            for mode in [SpaceTheme.Mode.light, .dark] {
                for transparency in [0.0, 1.0] {
                    let resolved = SpaceTheme(colors: colors, mode: mode, transparency: transparency).resolved(systemIsDark: false)
                    #expect(resolved.mesh.count == 9)
                    let material = resolved.isDark ? SpaceTheme.darkMaterial : SpaceTheme.lightMaterial
                    let text = resolved.isDark ? SpaceTheme.darkText : SpaceTheme.lightText
                    for point in resolved.mesh {
                        let contrast = text.contrast(with: material.mixed(with: point, amount: resolved.colorOpacity))
                        #expect(contrast >= 4.5, "\(colors.map(\.hex)) \(mode) \(transparency): \(point.hex)")
                    }
                }
            }
        }
        let layout = SpaceTheme.meshLayout([blue, red, green], isDark: false)
        #expect(layout[0] == blue && layout[2] == red && layout[6] == green, "Top left, right, bottom left")
        let two = SpaceTheme.meshLayout([blue, red], isDark: false)
        #expect(two[0] == blue && two[8] == red && two[4] == blue.mixed(with: red, amount: 0.5))
        let one = SpaceTheme.meshLayout([blue], isDark: false)
        #expect(one[0].luminance > blue.luminance && one[8].luminance < blue.luminance, "Lighter top left, deeper bottom right")
    }
}

/// Switching Spaces fades from one theme to the next (#137).
struct SpaceThemeBlendTests {
    let red = SpaceTheme(colors: [ThemeColor(hex: "#c0392b")!]).resolved(systemIsDark: false)
    let blue = SpaceTheme(colors: [ThemeColor(hex: "#2a6f97")!], transparency: 1, grain: 1).resolved(systemIsDark: true)

    @Test func theProgressEasesInAndOut() {
        #expect(ResolvedSpaceTheme.easedProgress(-1) == 0 && ResolvedSpaceTheme.easedProgress(2) == 1)
        #expect(ResolvedSpaceTheme.easedProgress(0.5) == 0.5)
        #expect(ResolvedSpaceTheme.easedProgress(0.1) < 0.1, "Gentle at the start")
        #expect(ResolvedSpaceTheme.easedProgress(0.9) > 0.9, "And at the end")
    }

    @Test func theEndsAreTheThemesThemselves() {
        #expect(ResolvedSpaceTheme.blended(from: red, to: blue, progress: 0, systemIsDark: false) == red)
        #expect(ResolvedSpaceTheme.blended(from: red, to: blue, progress: 1, systemIsDark: false) == blue)
        #expect(ResolvedSpaceTheme.blended(from: nil, to: nil, progress: 0.5, systemIsDark: false) == nil)
    }

    @Test func halfwayIsBetweenTheTwo() throws {
        let middle = try #require(ResolvedSpaceTheme.blended(from: red, to: blue, progress: 0.5, systemIsDark: false))
        #expect(middle.mesh.count == red.mesh.count)
        #expect(middle.colorOpacity > min(red.colorOpacity, blue.colorOpacity) - 0.0001)
        #expect(middle.colorOpacity < max(red.colorOpacity, blue.colorOpacity) + 0.0001)
        #expect(middle.grainOpacity > red.grainOpacity && middle.grainOpacity < blue.grainOpacity)
        let a = red.mesh[4], b = blue.mesh[4], m = middle.mesh[4]
        #expect(m.red <= max(a.red, b.red) + 0.001 && m.red >= min(a.red, b.red) - 0.001)
        #expect(m.blue <= max(a.blue, b.blue) + 0.001 && m.blue >= min(a.blue, b.blue) - 0.001)
        #expect(ResolvedSpaceTheme.blended(from: red, to: blue, progress: 0.4, systemIsDark: false)?.isDark == false)
        #expect(ResolvedSpaceTheme.blended(from: red, to: blue, progress: 0.6, systemIsDark: false)?.isDark == true, "Appearance changes halfway")
    }

    @Test func aSpaceWithoutAThemeFadesTheColorsOut() throws {
        let fading = try #require(ResolvedSpaceTheme.blended(from: red, to: nil, progress: 0.5, systemIsDark: false))
        #expect(fading.mesh == red.mesh, "Same colors, fading")
        #expect(fading.colorOpacity < red.colorOpacity && fading.colorOpacity > 0)
        let gone = try #require(ResolvedSpaceTheme.blended(from: red, to: nil, progress: 1, systemIsDark: false))
        #expect(gone.colorOpacity == 0 && gone.grainOpacity == 0)
    }

    /// A Space without a theme stays in the system's appearance until halfway, rather than
    /// taking its neighbor's light or dark look for the whole swipe.
    @Test func aSpaceWithoutAThemeKeepsTheSystemsAppearanceUntilHalfway() throws {
        #expect(blue.isDark, "The neighbor is dark")
        let early = try #require(ResolvedSpaceTheme.blended(from: nil, to: blue, progress: 0.1, systemIsDark: false))
        #expect(!early.isDark, "Still the light system appearance")
        let late = try #require(ResolvedSpaceTheme.blended(from: nil, to: blue, progress: 0.9, systemIsDark: false))
        #expect(late.isDark, "The dark theme's past halfway")
        let leaving = try #require(ResolvedSpaceTheme.blended(from: blue, to: nil, progress: 0.9, systemIsDark: false))
        #expect(!leaving.isDark, "Light again before landing on the unthemed Space")
    }

    @Test func aHueThatIsntANumberDoesntCrash() {
        #expect(ThemeColor(hue: .nan, saturation: 1, brightness: 1) == ThemeColor(hue: 0, saturation: 1, brightness: 1))
        #expect(ThemeColor(hue: .infinity, saturation: 1, brightness: 1) == ThemeColor(hue: 0, saturation: 1, brightness: 1))
    }

    @Test func linearMixingKeepsTheMiddleBright() {
        let mixed = ThemeColor(red: 1, green: 0, blue: 0).linearlyMixed(with: ThemeColor(red: 0, green: 1, blue: 0), amount: 0.5)
        #expect(mixed.red > 0.7 && mixed.green > 0.7, "Not the dark 0.5, 0.5 of mixing the coded values")
    }
}
