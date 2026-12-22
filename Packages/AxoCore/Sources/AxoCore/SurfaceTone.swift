import Foundation

/// How surfaces stacked on the sidebar are filled (#137): the sidebar is level 0, a row on it
/// level 1, a button on the row level 2, and states are parts of a level (hover a half). What's
/// showing isn't a level but the active surface (``activeOpacity``). Levels rise in perceived lightness (OKLab's L) from the sidebar's backdrop along a
/// curve (``curve``) that gives the first levels, hover and resting tiles, a larger share, so they
/// show even where the text leaves little room, and reaches the same depth as even steps would:
/// ``referenceDepth`` levels are `step × referenceDepth` from the backdrop. Each is drawn as white
/// (or, where a backdrop is too pale for white to show, black) at the opacity that reaches it.
///
/// The step is worked out for the backdrop, not chosen by eye:
/// - It's at most ``largestStep``, and small enough that ``referenceDepth`` levels keep the
///   sidebar's text readable (4.5:1, or 7:1 with Increase Contrast) on every patch of the theme,
///   and stay below white.
/// - Where that leaves less than ``smallestStep`` going lighter (a pale theme), the levels go
///   darker instead, as far as the text allows. So do the plain light sidebar's, always: macOS
///   draws it nearly white, paler than the material color used here, so white barely shows.
/// - A theme's colors vary across the sidebar, so each level's opacity is worked out on the patch
///   where it shows least (the lightest one going lighter, the darkest going darker): elsewhere
///   it shows a little more, never less.
///
/// A surface on another one draws only the step between them
/// (``opacity(at:over:)``), so stacked translucent fills add up to exactly the level asked for.
nonisolated public struct SurfaceTone: Hashable, Sendable {
    /// Which way the levels go from the backdrop.
    public enum Direction: Hashable, Sendable {
        /// Lighter, with white.
        case lighter
        /// Darker, with black.
        case darker
    }

    /// Which way the levels go.
    public let direction: Direction
    /// How much each level changes OKLab's L, from 0 to 1.
    public let step: Double
    /// The backdrop each level's opacity is worked out on: where a fill shows least.
    public let backdrop: ThemeColor
    /// What the sidebar shows at each of the theme's patches (its colors over the material), or
    /// the material alone without a theme: what anything drawn on the sidebar must stand out from.
    public let backdrops: [ThemeColor]
    /// Whether the sidebar is dark: its active surface is dark, and white otherwise.
    public let isDark: Bool

    /// The most each level changes the lightness.
    public static let largestStep = 0.12
    /// The most each level darkens a pale backdrop: gray fills read heavier than white ones.
    public static let largestDarkeningStep = 0.06
    /// The least a level may change it and still be told from the one below. Below this going
    /// lighter, the levels go darker.
    public static let smallestStep = 0.015
    /// How many levels deep the sidebar's surfaces go, which the step leaves room for: a hovered
    /// button on a hovered row comes to 1.5, and the rest keeps the fills' lightness calm.
    public static let referenceDepth = 2.5
    /// The exponent of the levels' curve: below 1, early levels change the lightness more than
    /// even steps would (half a level goes about 48% of the way to `referenceDepth`, not 20%).
    public static let curve = 0.45
    /// The lightest a level goes, short of white.
    static let whitestLightness = 0.995

    /// The tone for the sidebar showing `theme`, or the system's sidebar without one.
    public init(theme: ResolvedSpaceTheme?, systemIsDark: Bool, increaseContrast: Bool = false) {
        let isDark = theme?.isDark ?? systemIsDark
        let material = isDark ? SpaceTheme.darkMaterial : SpaceTheme.lightMaterial
        let text = RGB(isDark ? SpaceTheme.darkText : SpaceTheme.lightText)
        let minimumContrast = increaseContrast ? 7.0 : 4.5
        // What the sidebar shows at each of the theme's patches: its color over the material.
        let patches: [ThemeColor] = theme.map { theme in
            (theme.mesh.isEmpty ? theme.colors : theme.mesh).map { material.mixed(with: $0, amount: theme.colorOpacity) }
        } ?? []
        let backdrops = patches.isEmpty ? [material] : patches
        self.backdrops = backdrops
        self.isDark = isDark
        let lightest = backdrops.max { RGB($0).lightness < RGB($1).lightness }!
        let darkest = backdrops.min { RGB($0).lightness < RGB($1).lightness }!

        // How far the levels may go each way, measured where they show least: short of white,
        // and only as far as the same fill keeps the text readable on every patch (which patch
        // reads worst isn't the lightest one by OKLab: a saturated blue is light there but dark
        // in luminance, which contrast goes by).
        let roomUp = Self.room(on: RGB(lightest), across: backdrops.map(RGB.init), toward: .white,
                               text: text, minimumContrast: minimumContrast)
        let roomDown = Self.room(on: RGB(darkest), across: backdrops.map(RGB.init), toward: .black,
                                 text: text, minimumContrast: minimumContrast)
        let upStep = min(Self.largestStep, roomUp / Self.referenceDepth)
        let downStep = min(Self.largestDarkeningStep, roomDown / Self.referenceDepth)
        // Fainter than any theme gets, a theme is one fading to or from a plain sidebar (a swipe
        // between Spaces), so the fills have turned gray by the time it lands.
        let isPlain = (theme?.colorOpacity ?? 0) < SpaceTheme.leastColorOpacity - 0.001
        let goesDarker = isPlain && !isDark && downStep >= Self.smallestStep
        if !goesDarker, upStep >= Self.smallestStep || upStep >= downStep {
            direction = .lighter
            step = max(0, upStep)
            backdrop = lightest
        } else {
            direction = .darker
            step = max(0, downStep)
            backdrop = darkest
        }
    }

    /// The lightness (OKLab's L) at `level` on the backdrop.
    public func lightness(at level: Double) -> Double {
        let start = RGB(backdrop).lightness
        let depth = step * Self.referenceDepth
        let change = depth * pow(max(0, level) / Self.referenceDepth, Self.curve)
        return direction == .lighter ? min(1, start + change) : max(0, start - change)
    }

    /// The opacity of white (going lighter) or black (darker) that brings the backdrop to
    /// `level`.
    public func opacity(at level: Double) -> Double {
        guard level > 0, step > 0 else { return 0 }
        let target = lightness(at: level)
        let base = RGB(backdrop), cover = self.cover
        // Lightness rises (or falls) steadily with the opacity, so halving finds it.
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            let reached = base.mixed(with: cover, amount: middle).lightness
            let short = direction == .lighter ? reached < target : reached > target
            if short { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    /// The opacity of white (or black) a surface at `level` draws over one at `parent`, so the
    /// two together come to `level`: covering with `a` and then `r` leaves `(1 − a)(1 − r)` of
    /// what was under, so `r = 1 − (1 − a(level)) / (1 − a(parent))`.
    public func opacity(at level: Double, over parent: Double) -> Double {
        guard level > parent else { return 0 }
        let below = opacity(at: parent)
        guard below < 1 else { return 0 }
        return max(0, min(1, 1 - (1 - opacity(at: level)) / (1 - below)))
    }

    /// The color a surface at `level` shows on the backdrop: what its fill looks like there.
    public func color(at level: Double) -> ThemeColor {
        RGB(backdrop).mixed(with: cover, amount: opacity(at: level)).themeColor
    }

    /// What an icon may stand on: each of the sidebar's patches, bare and under a fill at `level`.
    public func grounds(upTo level: Double) -> [ThemeColor] {
        let opacity = opacity(at: level)
        return backdrops + backdrops.map { RGB($0).mixed(with: cover, amount: opacity).themeColor }
    }

    /// How much of the active surface covers the sidebar: nearly all of a light one, in white, and
    /// enough of a dark one, in black, to sit clearly below it while its color still comes through.
    public var activeOpacity: Double { isDark ? 0.55 : 0.94 }

    /// What the active surface (the tab showing) looks like on each of the sidebar's patches.
    /// It goes away from the text's color, so the text reads better on it than on the sidebar.
    public var activeGrounds: [ThemeColor] {
        backdrops.map { RGB($0).mixed(with: isDark ? .black : .white, amount: activeOpacity).themeColor }
    }

    /// How strong the active surface's edge is: light on a dark sidebar, dark on a light one. On an
    /// almost black sidebar, where black shows least, the edge does most of the work; a light one's
    /// also tells it from a hovered row, which is nearly white itself on pale themes.
    public var activeEdgeOpacity: Double {
        guard isDark else { return 0.18 }
        return Self.lightness(of: backdrop) < Self.almostBlack ? 0.34 : 0.16
    }

    /// The lightness under which a dark sidebar counts as almost black.
    static let almostBlack = 0.25

    /// The lightness a surface at `level` shows on the backdrop, unrounded.
    func shownLightness(at level: Double) -> Double {
        RGB(backdrop).mixed(with: cover, amount: opacity(at: level)).lightness
    }

    /// The contrast of `text` on a surface at `level`, unrounded.
    func contrast(of text: ThemeColor, at level: Double) -> Double {
        RGB(backdrop).mixed(with: cover, amount: opacity(at: level)).contrast(with: RGB(text))
    }

    private var cover: RGB { direction == .lighter ? .white : .black }

    /// A color's perceived lightness, OKLab's L, from 0 (black) to 1 (white).
    public static func lightness(of color: ThemeColor) -> Double {
        RGB(color).lightness
    }

    /// How far, in lightness on `backdrop`, a fill of `cover` can go while the same fill keeps
    /// `text` readable on every one of `patches` (and short of white on each).
    static func room(on backdrop: RGB, across patches: [RGB], toward cover: RGB, text: RGB, minimumContrast: Double) -> Double {
        let opacity = patches.map { largestOpacity(on: $0, toward: cover, text: text, minimumContrast: minimumContrast) }.min() ?? 0
        return abs(backdrop.mixed(with: cover, amount: opacity).lightness - backdrop.lightness)
    }

    /// The most `cover` can be laid over `backdrop` with `text` still readable on it and short of
    /// white; none if the text isn't readable there to begin with.
    static func largestOpacity(on backdrop: RGB, toward cover: RGB, text: RGB, minimumContrast: Double) -> Double {
        guard backdrop.contrast(with: text) >= minimumContrast else { return 0 }
        // Contrast only falls one way, toward the text's own lightness: find the last opacity
        // that keeps it.
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            let color = backdrop.mixed(with: cover, amount: middle)
            if color.contrast(with: text) >= minimumContrast, color.lightness <= whitestLightness {
                low = middle
            } else {
                high = middle
            }
        }
        return low
    }

    /// A color in unrounded sRGB, since ``ThemeColor`` keeps 8 bits a channel, too coarse for
    /// the steps near black.
    struct RGB {
        var red, green, blue: Double

        static let white = RGB(red: 1, green: 1, blue: 1)
        static let black = RGB(red: 0, green: 0, blue: 0)

        init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        init(_ color: ThemeColor) {
            self.init(red: color.red, green: color.green, blue: color.blue)
        }

        var themeColor: ThemeColor { ThemeColor(red: red, green: green, blue: blue) }

        /// This color covered by `other` at `amount`, as a fill drawn over it composites.
        func mixed(with other: RGB, amount: Double) -> RGB {
            RGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
                blue: blue + (other.blue - blue) * amount)
        }

        private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }

        /// OKLab's L.
        var lightness: Double {
            let r = Self.linear(red), g = Self.linear(green), b = Self.linear(blue)
            let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        }

        /// WCAG's relative luminance.
        var luminance: Double {
            0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
        }

        /// WCAG's contrast ratio.
        func contrast(with other: RGB) -> Double {
            let a = luminance, b = other.luminance
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }
}

extension ThemeColor {
    /// This color, changed as little as it takes to stand out from every one of `backdrops`: at
    /// least `minimumContrast` against each (3:1, WCAG's for marks that aren't text). It mixes
    /// toward black or white, whichever reaches the contrast with less change; where neither
    /// does, it takes the mix that comes closest. A Space's dot in the sidebar's footer uses it,
    /// so a theme's own color still shows on that theme.
    public func marker(on backdrops: [ThemeColor], minimumContrast: Double = 3) -> ThemeColor {
        let own = SurfaceTone.RGB(self)
        let grounds = backdrops.map(SurfaceTone.RGB.init)
        guard !grounds.isEmpty else { return self }
        func worst(_ color: SurfaceTone.RGB) -> Double { grounds.map { color.contrast(with: $0) }.min() ?? 0 }
        if worst(own) >= minimumContrast { return self }
        var best = (contrast: worst(own), color: own)
        for step in 1...40 {
            let amount = Double(step) / 40
            for cover in [SurfaceTone.RGB.black, .white] {
                let candidate = own.mixed(with: cover, amount: amount)
                let contrast = worst(candidate)
                if contrast >= minimumContrast { return candidate.themeColor }
                if contrast > best.contrast { best = (contrast, candidate) }
            }
        }
        return best.color.themeColor
    }

    /// A bright version of this color for icons on `backdrops`: its hue at full brightness and
    /// vivid (a gray stays gray), then lighter on a dark sidebar or deeper on a light one, only
    /// as far as it takes to show against every backdrop (at least `minimumContrast`, as
    /// ``marker(on:minimumContrast:)``, which it falls back to where that way doesn't get there).
    public func brightIcon(on backdrops: [ThemeColor], isDark: Bool, minimumContrast: Double = 3) -> ThemeColor {
        let parts = hsb
        // Below this a color reads as gray, and its hue is noise.
        let isGray = parts.saturation < 0.08
        let saturation = isGray ? parts.saturation : max(parts.saturation, Self.vividSaturation)
        let bright = SurfaceTone.RGB(ThemeColor(hue: parts.hue, saturation: saturation, brightness: 1))
        let grounds = backdrops.map(SurfaceTone.RGB.init)
        for step in 0...40 {
            let candidate = bright.mixed(with: isDark ? .white : .black, amount: Double(step) / 40)
            if grounds.allSatisfy({ candidate.contrast(with: $0) >= minimumContrast }) { return candidate.themeColor }
        }
        return bright.themeColor.marker(on: backdrops, minimumContrast: minimumContrast)
    }

    /// The least saturation ``brightIcon(on:isDark:minimumContrast:)`` gives a color with a hue.
    static let vividSaturation = 0.65
}
