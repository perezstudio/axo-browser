import AxoCore
import SwiftUI

#if os(macOS)
import AppKit

/// Draws the shown Space's theme behind the sidebar (#137) and gives the sidebar's content the
/// theme's light or dark appearance, so its text, icons, and selection read on any theme. With
/// no theme, the sidebar keeps the system's material and the window's own appearance.
///
/// The theme is resolved here, from the window's appearance (before this view overrides it for
/// the sidebar), Reduce Transparency, Increase Contrast, and whether the window is active.
struct SpaceThemeModifier: ViewModifier {
    /// The model, read here rather than by the window, so a theme change (each tick of a
    /// slider) redraws only the sidebar.
    let model: BrowserModel
    /// Whether this is the floating sidebar's card (#67), drawn as the board's tinted glass over
    /// the page rather than the window's background.
    var isFloating = false
    /// Whether it draws the theme, or only gives the content the theme's appearance, for a bar
    /// over a background that already draws it (the tab bar over the page card's margin).
    var drawsBackground = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.sidebarSwipe) private var swipe

    func body(content: Content) -> some View {
        let resolved = shownTheme
        content
            .environment(\.colorScheme, resolved.map { $0.isDark ? .dark : .light } ?? colorScheme)
            // Rows, tiles, and buttons on them are filled for this theme.
            .environment(\.surfaceTone, SurfaceTone(theme: resolved, systemIsDark: colorScheme == .dark,
                                                     increaseContrast: contrast == .increased))
            // For windows that open from the sidebar (the theme editor's popover), which follow
            // the window's appearance, not the theme's.
            .environment(\.windowColorScheme, colorScheme)
            .background {
                ZStack {
                    if !drawsBackground {
                        EmptyView()
                    } else if isFloating {
                        FloatingThemeGlass(theme: resolved, reduceTransparency: reduceTransparency)
                    } else if let resolved {
                        WindowAlignedThemeBackground(theme: resolved)
                    }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    /// The theme to draw. At rest, the theme of the Space the sidebar's pages rest on (the
    /// editor's draft for the shown Space). While the pages move, between that Space's theme and
    /// the next one's, as far as they've moved (``SpaceThemeBlend``,
    /// ``ResolvedSpaceTheme/blended(from:to:progress:systemIsDark:)``): a swipe's colors follow
    /// the fingers and its landing. A switch from the dots or the menus sets the new page at
    /// once, so it doesn't blend: the mesh's colors animate there with the pages' spring (SwiftUI
    /// mixing them as it animates), while the light or dark appearance changes at its start.
    private var shownTheme: ResolvedSpaceTheme? {
        let spaces = model.spaces
        func theme(at index: Int) -> SpaceTheme? {
            guard spaces.indices.contains(index), spaces[index].id != model.space?.id else { return model.shownTheme }
            return spaces[index].theme
        }
        func resolve(_ theme: SpaceTheme?) -> ResolvedSpaceTheme? {
            theme?.resolved(systemIsDark: colorScheme == .dark, reduceTransparency: reduceTransparency,
                            increaseContrast: contrast == .increased, isActive: appearsActive)
        }
        guard let swipe else { return resolve(model.shownTheme) }
        if let blend = SpaceThemeBlend.of(resting: swipe.pageIndex, offset: swipe.offset, width: swipe.width, count: spaces.count) {
            return ResolvedSpaceTheme.blended(from: resolve(theme(at: blend.from)), to: resolve(theme(at: blend.to)),
                                              progress: blend.progress, systemIsDark: colorScheme == .dark)
        }
        return resolve(theme(at: swipe.pageIndex))
    }
}

/// The window's area, in window coordinates, kept by the browser window. Each place that draws
/// the theme (the sidebar, the page card's margin) draws it the window's size and shows its own
/// part, so the mesh and the grain run on across them as one surface. A class, so a resize
/// redraws only the backgrounds that read it.
@Observable
final class ThemeCanvas {
    var frame: CGRect = .zero
}

/// A theme's background drawn the size of the window (``ThemeCanvas``) and placed so this view
/// shows its own part of it; without a window's area yet, the view's own size.
struct WindowAlignedThemeBackground: View {
    let theme: ResolvedSpaceTheme
    @Environment(\.themeCanvas) private var canvas

    var body: some View {
        if let canvas, !canvas.frame.isEmpty {
            GeometryReader { proxy in
                let own = proxy.frame(in: .global)
                SpaceThemeBackground(theme: theme)
                    .frame(width: canvas.frame.width, height: canvas.frame.height)
                    .offset(x: canvas.frame.minX - own.minX, y: canvas.frame.minY - own.minY)
            }
            .clipped()
        } else {
            SpaceThemeBackground(theme: theme)
        }
    }
}

extension EnvironmentValues {
    /// The browser window's area, for backgrounds that line up across it.
    @Entry var themeCanvas: ThemeCanvas?
    /// The window's own color scheme, which the sidebar's themed content keeps for popovers and
    /// other windows it opens.
    @Entry var windowColorScheme: ColorScheme?
}

/// Puts a sheet's or popover's content back in the window's appearance. Anything presented from
/// inside the sidebar inherits the Space theme's light or dark appearance, while its window
/// (the sheet, the popover) follows the browser window's, which made white text on light
/// panels. Every presentation from inside the sidebar uses this.
struct WindowAppearance: ViewModifier {
    @Environment(\.windowColorScheme) private var windowColorScheme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, windowColorScheme ?? colorScheme)
    }
}

extension View {
    /// Shows the view in the browser window's appearance rather than the sidebar's theme's; see
    /// ``WindowAppearance``.
    func windowAppearance() -> some View {
        modifier(WindowAppearance())
    }
}

/// A resolved theme's layers: the system's behind-window material in the theme's appearance,
/// the colors over it as soft patches (``ThemeMesh``) as solid as the transparency allows, and a
/// tiled grain texture, pre-rendered once, so it costs nothing while scrolling or resizing.
struct SpaceThemeBackground: View {
    let theme: ResolvedSpaceTheme

    var body: some View {
        ThemeLayers(theme: theme) { ThemeMesh(theme: theme) }
    }
}

/// A theme's material, a color layer as solid as its transparency allows, and its grain, with any
/// colors: the theme's mesh in the background, the color wheel in the editor's pad, so the pad
/// shows its colors as the window will.
struct ThemeLayers<Colors: View>: View {
    let theme: ResolvedSpaceTheme
    @ViewBuilder let colors: Colors

    var body: some View {
        ZStack {
            // The clearer under-window material, so turning transparency up shows the desktop
            // through a light blur, as Arc does; the sidebar material is frosted nearly gray.
            ThemeMaterial(isDark: theme.isDark, material: .underWindowBackground)
            colors.opacity(theme.colorOpacity)
            if theme.grainOpacity > 0 {
                Image(decorative: ThemeGrain.image, scale: 2)
                    .resizable(resizingMode: .tile)
                    // Overlay leaves mid-gray neutral, so grain adds texture without graying the color.
                    .blendMode(.overlay)
                    .opacity(theme.grainOpacity)
            }
        }
    }
}

/// A theme's colors blended as soft patches, as Arc's backgrounds are: a 3 × 3 mesh gradient of
/// ``ResolvedSpaceTheme/mesh``, its inner points a little off the grid so the patches don't line
/// up. A mesh is drawn once and scaled, like any gradient, so it costs nothing per frame.
struct ThemeMesh: View {
    let theme: ResolvedSpaceTheme

    /// Where the mesh's points sit, row by row from the top left.
    static let points: [SIMD2<Float>] = [
        [0, 0], [0.55, 0], [1, 0],
        [0, 0.42], [0.58, 0.46], [1, 0.55],
        [0, 1], [0.45, 1], [1, 1],
    ]

    var body: some View {
        let colors = theme.mesh.map(Color.init(themeColor:))
        if colors.count == Self.points.count {
            MeshGradient(width: 3, height: 3, points: Self.points, colors: colors, smoothsColors: true)
        } else {
            (colors.first ?? .clear)
        }
    }
}

/// The floating sidebar's card as the board draws it (#67): the Space's theme colors at 58% over
/// a blur of the page beneath, or the sidebar's material alone without a theme. It blends within
/// the window, since the card floats over the page rather than at the window's edge.
struct FloatingThemeGlass: View {
    let theme: ResolvedSpaceTheme?
    let reduceTransparency: Bool

    /// The theme colors' opacity over the blur, the board's 58%.
    static let tintOpacity = 0.58

    var body: some View {
        ZStack {
            WithinWindowMaterial(isDark: theme?.isDark)
            if let theme {
                ThemeMesh(theme: theme)
                    .opacity(reduceTransparency ? 1 : Self.tintOpacity)
            }
        }
    }
}

/// The system's sidebar material, blurring what's beneath it in the window.
private struct WithinWindowMaterial: NSViewRepresentable {
    let isDark: Bool?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = isDark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
    }
}

/// The system's sidebar material, blending with what's behind the window, in a light or dark
/// appearance of its own (or the window's, when `isDark` is nil). It dims with the window, as
/// other Mac windows' sidebars do.
struct ThemeMaterial: NSViewRepresentable {
    let isDark: Bool?
    /// The material: the sidebar's without a theme, to match the split view's; a theme's own is
    /// clearer (``SpaceThemeBackground``).
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.appearance = isDark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
    }
}

/// The grain texture: gray noise, made once from a fixed seed so it never shimmers, and tiled.
enum ThemeGrain {
    /// The tile's size in pixels.
    static let size = 128

    /// The tile: gray pixels spread evenly from black to white, averaging mid-gray.
    static let image: CGImage = makeImage()

    private static func makeImage() -> CGImage {
        var state: UInt32 = 0x2545_F491
        var pixels = [UInt8](repeating: 0, count: size * size)
        for index in pixels.indices {
            // xorshift: cheap, and the same every launch.
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            pixels[index] = UInt8(truncatingIfNeeded: state % 256)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}
#endif
