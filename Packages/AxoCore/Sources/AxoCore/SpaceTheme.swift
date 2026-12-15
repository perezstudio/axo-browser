import Foundation

/// A Space's theme for the window's background, like Arc's Space themes (#137): one color or a
/// gradient of up to three, a light, dark, or automatic mode, how see-through it is, and how
/// much grain lies over it. A Space with no theme (`Space.theme == nil`) uses the system's
/// sidebar material.
///
/// Stored on the Space as JSON (GRDB encodes nested `Codable` values that way), and synced with
/// it. Decoding is forgiving, since a theme can come from another device or a newer Axo: unknown
/// modes become automatic, out-of-range numbers are clamped, and colors that don't parse are
/// dropped. A theme with no readable color doesn't decode at all, and the Space reads as having
/// none.
nonisolated public struct SpaceTheme: Codable, Hashable, Sendable {
    /// Whether the theme looks light or dark.
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Light or dark with the system's appearance.
        case automatic
        /// Always light, with dark text.
        case light
        /// Always dark, with light text.
        case dark
    }

    /// The most colors a gradient has.
    public static let maxColors = 3

    /// The theme's colors, top to bottom: one, or a gradient of up to ``maxColors``. Never empty.
    public private(set) var colors: [ThemeColor]
    /// Whether the theme looks light or dark.
    public var mode: Mode
    /// How see-through the background is, from 0 (solid color) to 1 (the desktop shows through
    /// the system's blur, with a little of the color left).
    public var transparency: Double {
        didSet { transparency = Self.unit(transparency) }
    }
    /// How much grain lies over the color, from 0 (none) to 1 (Arc's strongest).
    public var grain: Double {
        didSet { grain = Self.unit(grain) }
    }

    /// A theme. Colors past ``maxColors`` are dropped, an empty list becomes a neutral gray, and
    /// the numbers are clamped to 0...1.
    public init(colors: [ThemeColor], mode: Mode = .automatic, transparency: Double = 0, grain: Double = 0) {
        self.colors = colors.isEmpty ? [ThemeColor(red: 0.6, green: 0.6, blue: 0.62)] : Array(colors.prefix(Self.maxColors))
        self.mode = mode
        self.transparency = Self.unit(transparency)
        self.grain = Self.unit(grain)
    }

    /// Replaces the colors, with the same rules as ``init(colors:mode:transparency:grain:)``.
    public mutating func setColors(_ colors: [ThemeColor]) {
        self = SpaceTheme(colors: colors, mode: mode, transparency: transparency, grain: grain)
    }

    private enum CodingKeys: String, CodingKey {
        case colors, mode, transparency, grain
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hexes = (try? container.decodeIfPresent([String].self, forKey: .colors)) ?? []
        let colors = hexes.compactMap(ThemeColor.init(hex:))
        guard !colors.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .colors, in: container, debugDescription: "A theme needs a color")
        }
        let mode = (try? container.decodeIfPresent(String.self, forKey: .mode)).flatMap { $0 }.flatMap(Mode.init(rawValue:))
        self.init(
            colors: colors,
            mode: mode ?? .automatic,
            transparency: (try? container.decodeIfPresent(Double.self, forKey: .transparency)).flatMap { $0 } ?? 0,
            grain: (try? container.decodeIfPresent(Double.self, forKey: .grain)).flatMap { $0 } ?? 0
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(colors.map(\.hex), forKey: .colors)
        try container.encode(mode.rawValue, forKey: .mode)
        try container.encode(transparency, forKey: .transparency)
        try container.encode(grain, forKey: .grain)
    }

    /// A number clamped to 0...1, with NaN as 0.
    static func unit(_ value: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), 1)
    }
}

/// An opaque sRGB color in a Space theme, stored as `#rrggbb`.
nonisolated public struct ThemeColor: Hashable, Sendable {
    /// The red component, from 0 to 1.
    public var red: Double
    /// The green component, from 0 to 1.
    public var green: Double
    /// The blue component, from 0 to 1.
    public var blue: Double

    /// A color from components, clamped to 0...1 and rounded to the 8 bits per channel it's
    /// stored with, so a color equals itself read back (the editor compares them).
    public init(red: Double, green: Double, blue: Double) {
        func channel(_ value: Double) -> Double { (SpaceTheme.unit(value) * 255).rounded() / 255 }
        self.red = channel(red)
        self.green = channel(green)
        self.blue = channel(blue)
    }

    /// A color from `#rrggbb` (the `#` is optional), or `nil` for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// The color as `#rrggbb`, lowercase.
    public var hex: String {
        let parts = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return "#" + parts.map { String(format: "%02x", $0) }.joined()
    }

    /// The color's relative luminance, as WCAG defines it: 0 for black, 1 for white.
    public var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG contrast ratio between two colors, from 1 (the same) to 21 (black and white).
    public func contrast(with other: ThemeColor) -> Double {
        let (lighter, darker) = luminance > other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The color mixed with another: `amount` 0 is this color, 1 the other.
    public func mixed(with other: ThemeColor, amount: Double) -> ThemeColor {
        let amount = SpaceTheme.unit(amount)
        return ThemeColor(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
                          blue: blue + (other.blue - blue) * amount)
    }

    /// A color from hue, saturation, and brightness, each from 0 to 1 (hue wraps around).
    public init(hue: Double, saturation: Double, brightness: Double) {
        // A hue that isn't a number (a drag over a zero-size pad) counts as red rather than trap.
        let hue = hue.isFinite ? (hue - hue.rounded(.down)) * 6 : 0
        let saturation = SpaceTheme.unit(saturation), brightness = SpaceTheme.unit(brightness)
        let chroma = brightness * saturation
        let x = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double) = switch Int(hue) % 6 {
        case 0: (chroma, x, 0)
        case 1: (x, chroma, 0)
        case 2: (0, chroma, x)
        case 3: (0, x, chroma)
        case 4: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        let m = brightness - chroma
        self.init(red: r + m, green: g + m, blue: b + m)
    }

    /// The color's hue, saturation, and brightness, each from 0 to 1. A gray's hue is 0.
    public var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let high = max(red, green, blue), low = min(red, green, blue), chroma = high - low
        guard chroma > 0 else { return (0, 0, high) }
        var hue = switch high {
        case red: ((green - blue) / chroma).truncatingRemainder(dividingBy: 6)
        case green: (blue - red) / chroma + 2
        default: (red - green) / chroma + 4
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, chroma / high, high)
    }

    /// White.
    public static let white = ThemeColor(red: 1, green: 1, blue: 1)
    /// Black.
    public static let black = ThemeColor(red: 0, green: 0, blue: 0)
}

extension ThemeColor: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let color = ThemeColor(hex: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a #rrggbb color: \(text)")
        }
        self = color
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

/// How a theme is drawn for the window's current conditions: whether it's light or dark, its
/// colors adjusted so the sidebar's text stays readable, and how strong the color and grain
/// layers are.
nonisolated public struct ResolvedSpaceTheme: Hashable, Sendable {
    /// Whether the sidebar is drawn dark, with light text.
    public var isDark: Bool
    /// The colors to draw, top to bottom and evenly spaced: the theme's colors, and for a
    /// gradient, readable stops between them.
    public var colors: [ThemeColor]
    /// The color layer's opacity over the system material, from 0 to 1.
    public var colorOpacity: Double
    /// The grain layer's opacity, from 0 to 1.
    public var grainOpacity: Double
    /// The colors of a 3 × 3 mesh, row by row from the top left, that blends the theme's colors
    /// as soft patches, as Arc's backgrounds do; each point is readable as ``colors`` are.
    public var mesh: [ThemeColor] = []
}

extension SpaceTheme {
    /// How many parts each step of a gradient is split into for its contrast stops.
    static let gradientSteps = 8
    /// How much higher than the target a gradient's stops' contrast is.
    static let gradientMargin = 1.05
    /// The color layer's opacity at full transparency: a little color stays, so the theme still
    /// shows over the desktop.
    static let leastColorOpacity = 0.15
    /// The grain layer's opacity at full grain: subtle, like Arc's strongest.
    static let mostGrainOpacity = 0.3
    /// The system material's color behind the theme, roughly, in the light and dark appearances,
    /// for working out contrast where the color is see-through.
    static let lightMaterial = ThemeColor(red: 0.93, green: 0.93, blue: 0.93)
    static let darkMaterial = ThemeColor(red: 0.16, green: 0.16, blue: 0.16)
    /// The sidebar's text color, roughly, in the light and dark appearances.
    static let lightText = ThemeColor(red: 0.1, green: 0.1, blue: 0.1)
    static let darkText = ThemeColor(red: 0.95, green: 0.95, blue: 0.95)

    /// How to draw the theme.
    ///
    /// - Parameters:
    ///   - systemIsDark: Whether the system appearance is dark, for the automatic mode.
    ///   - reduceTransparency: Accessibility's Reduce Transparency, which makes the theme solid.
    ///   - increaseContrast: Accessibility's Increase Contrast, which halves the grain and raises
    ///     the text contrast the colors must leave from 4.5:1 to 7:1.
    ///   - isActive: Whether the window is the active one; an inactive window's colors fade
    ///     toward the system's, like other Mac windows.
    public func resolved(systemIsDark: Bool, reduceTransparency: Bool = false, increaseContrast: Bool = false,
                         isActive: Bool = true) -> ResolvedSpaceTheme {
        let isDark = switch mode {
        case .automatic: systemIsDark
        case .light: false
        case .dark: true
        }
        let colorOpacity = reduceTransparency ? 1 : 1 - transparency * (1 - Self.leastColorOpacity)
        let material = isDark ? Self.darkMaterial : Self.lightMaterial
        let text = isDark ? Self.darkText : Self.lightText
        let target = increaseContrast ? 7.0 : 4.5
        // A gradient's stops aim a little higher, since the colors drawn between two stops can
        // dip slightly below both.
        let stopTarget = colors.count > 1 ? target * Self.gradientMargin : target
        func readable(_ color: ThemeColor) -> ThemeColor {
            Self.readable(color, over: material, opacity: colorOpacity, text: text, toward: isDark ? .black : .white, target: stopTarget)
        }
        let stops = colors.map { readable(isActive ? $0 : $0.mixed(with: material, amount: 0.3)) }
        // Between two colors a gradient can be darker or lighter than both (red to green dips
        // through a dull olive), so stops every eighth of the way are made readable too.
        var drawn = [stops[0]]
        for (from, to) in zip(stops, stops.dropFirst()) {
            for step in 1..<Self.gradientSteps {
                drawn.append(readable(from.mixed(with: to, amount: Double(step) / Double(Self.gradientSteps))))
            }
            drawn.append(to)
        }
        return ResolvedSpaceTheme(
            isDark: isDark,
            colors: drawn,
            colorOpacity: colorOpacity,
            grainOpacity: grain * Self.mostGrainOpacity * (increaseContrast ? 0.5 : 1),
            mesh: Self.meshLayout(stops, isDark: isDark).map(readable)
        )
    }

    /// The mesh's points for the theme's colors, before they're made readable: one color is
    /// lighter at the top left and deeper at the bottom right; two meet along a diagonal; three
    /// take the top left, the right, and the bottom left, blending in the middle.
    static func meshLayout(_ colors: [ThemeColor], isDark: Bool) -> [ThemeColor] {
        func mix(_ a: ThemeColor, _ b: ThemeColor) -> ThemeColor { a.mixed(with: b, amount: 0.5) }
        switch colors.count {
        case 0:
            return []
        case 1:
            let base = colors[0]
            let light = base.mixed(with: .white, amount: isDark ? 0.12 : 0.3)
            let deep = base.mixed(with: .black, amount: isDark ? 0.2 : 0.08)
            return [light, light, base,
                    light, base, base,
                    base, base, deep]
        case 2:
            let (a, b) = (colors[0], colors[1])
            return [a, a, mix(a, b),
                    a, mix(a, b), b,
                    mix(a, b), b, b]
        default:
            let (a, b, c) = (colors[0], colors[1], colors[2])
            return [a, a, b,
                    a, mix(mix(a, b), c), b,
                    c, c, b]
        }
    }

    /// The color mixed toward `base` (white for a light theme, black for a dark one) only as
    /// far as needed for `text` to reach `target` contrast over it, where the color lies at
    /// `opacity` over `material`.
    static func readable(_ color: ThemeColor, over material: ThemeColor, opacity: Double, text: ThemeColor,
                         toward base: ThemeColor, target: Double) -> ThemeColor {
        func shown(_ color: ThemeColor) -> ThemeColor { material.mixed(with: color, amount: opacity) }
        if text.contrast(with: shown(color)) >= target { return color }
        // Contrast only grows as the color nears the base, so search for the least mix that's enough.
        var low = 0.0, high = 1.0
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if text.contrast(with: shown(color.mixed(with: base, amount: middle))) >= target { high = middle } else { low = middle }
        }
        return color.mixed(with: base, amount: high)
    }
}

extension ResolvedSpaceTheme {
    /// How far a switch between two Spaces has gone, eased so the color changes gently at
    /// either end and fastest in the middle, as the pages pass each other: smoothstep,
    /// `3t² − 2t³`, of `progress` clamped to 0…1.
    public static func easedProgress(_ progress: Double) -> Double {
        let t = min(1, max(0, progress))
        return t * t * (3 - 2 * t)
    }

    /// The theme partway from `from` to `to`, for a Space switch (#137): at `progress` 0 it's
    /// `from`, at 1 it's `to`, and between, the eased progress (``easedProgress(_:)``) blends
    /// each mesh point in linear light, so the colors pass through a bright middle instead of a
    /// muddy one, with the color and grain layers' opacity in step. The light or dark appearance
    /// changes halfway. A Space without a theme (`nil`) fades as its neighbor's colors with no
    /// opacity, in the system's appearance (`systemIsDark`), so it never takes its neighbor's
    /// light or dark look before halfway; with no theme on either side, there's nothing to draw.
    public static func blended(from: ResolvedSpaceTheme?, to: ResolvedSpaceTheme?, progress: Double,
                               systemIsDark: Bool) -> ResolvedSpaceTheme? {
        guard let start = from ?? to?.cleared(isDark: systemIsDark),
              let end = to ?? from?.cleared(isDark: systemIsDark) else { return nil }
        let t = easedProgress(progress)
        if t == 0 { return from ?? start }
        if t == 1 { return to ?? end }
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        let mesh: [ThemeColor] = start.mesh.count == end.mesh.count
            ? zip(start.mesh, end.mesh).map { $0.linearlyMixed(with: $1, amount: t) }
            : (t < 0.5 ? start.mesh : end.mesh)
        let colors: [ThemeColor] = start.colors.count == end.colors.count
            ? zip(start.colors, end.colors).map { $0.linearlyMixed(with: $1, amount: t) }
            : (t < 0.5 ? start.colors : end.colors)
        return ResolvedSpaceTheme(
            isDark: t < 0.5 ? start.isDark : end.isDark, colors: colors,
            colorOpacity: lerp(start.colorOpacity, end.colorOpacity),
            grainOpacity: lerp(start.grainOpacity, end.grainOpacity), mesh: mesh)
    }

    /// This theme's colors with nothing showing, in the system's appearance: what a Space
    /// without a theme fades from or to.
    func cleared(isDark: Bool) -> ResolvedSpaceTheme {
        var theme = self
        theme.isDark = isDark
        theme.colorOpacity = 0
        theme.grainOpacity = 0
        return theme
    }
}

extension ThemeColor {
    /// The color `amount` of the way to `other`, mixed in linear light (sRGB decoded, mixed,
    /// encoded again), which keeps a blend between two colors as bright as they are.
    public func linearlyMixed(with other: ThemeColor, amount: Double) -> ThemeColor {
        func decode(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encode(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        func mix(_ a: Double, _ b: Double) -> Double {
            min(1, max(0, encode(decode(a) + (decode(b) - decode(a)) * amount)))
        }
        return ThemeColor(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
    }
}
