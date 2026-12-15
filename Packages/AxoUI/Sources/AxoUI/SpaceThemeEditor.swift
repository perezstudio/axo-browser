import AxoCore
import SwiftUI

#if os(macOS)
/// Edits the Space theme in ``BrowserModel/themeEditing`` (#137), as Arc's color picker does:
/// the appearance (Automatic, Light, Dark) as three icons, a pad showing the theme where each
/// color is a dot to drag (around the pad changes its hue, out from the middle its saturation),
/// − and + for one to three colors, the presets in a row, a wavy transparency slider whose waves
/// grow with it, and a knob for grain. The window shows each change at once; Done keeps
/// it and Cancel (or Esc) puts the old theme back.
struct SpaceThemeEditor: View {
    let model: BrowserModel
    /// The dot last touched, which a click on the pad moves and − removes.
    @State private var selectedColor = 0
    @Environment(\.colorScheme) private var colorScheme

    private var draft: SpaceTheme? { model.themeEditing?.draft }

    var body: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            ThemeModeButtons(mode: draft?.mode, isEnabled: draft != nil) { mode in update { $0.mode = mode } }
            ThemeColorPad(theme: draft, selected: $selectedColor, systemIsDark: colorScheme == .dark) { colors in
                if var theme = draft {
                    theme.setColors(colors)
                    model.previewTheme(theme)
                } else {
                    model.previewTheme(SpaceTheme(colors: colors))
                }
            }
            // A preset or System can leave fewer colors than the selected dot's place: the last
            // dot is then selected, so one always shows as selected.
            .onChange(of: draft?.colors.count ?? 0) { _, count in
                selectedColor = ThemePadGeometry.selection(selectedColor, count: count)
            }
            colorCountButtons
            ThemePresetRow(selection: draft) { model.previewTheme($0) }
            if let draft {
                HStack(spacing: 16) {
                    WavySlider(title: "Transparency", identifier: "themeTransparencySlider",
                               value: Binding(get: { draft.transparency }, set: { value in update { $0.transparency = value } }))
                    ThemeKnob(title: "Grain", identifier: "themeGrainSlider",
                              value: Binding(get: { draft.grain }, set: { value in update { $0.grain = value } }))
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { finish(save: false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("themeCancelButton")
                Button("Done") { finish(save: true) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("themeDoneButton")
            }
        }
        .padding(16)
        .frame(width: 320)
        .onExitCommand { finish(save: false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spaceThemeEditor")
    }

    private var title: String {
        let name = model.spaces.first { $0.id == model.themeEditing?.spaceID }?.name
        return name.map { "Theme for \($0)" } ?? "Space Theme"
    }

    private func update(_ change: (inout SpaceTheme) -> Void) {
        guard var theme = draft else { return }
        change(&theme)
        model.previewTheme(theme)
    }

    private func finish(save: Bool) {
        model.closeThemeEditor(save: save)
    }

    /// − and +, centered under the pad, as Arc has them: + adds a color a third of the way
    /// around the hue circle from the last (or the first color, for the system's material), and
    /// − removes the dot last touched.
    private var colorCountButtons: some View {
        HStack(spacing: 24) {
            Button {
                guard let theme = draft, theme.colors.count > 1 else { return }
                var colors = theme.colors
                colors.remove(at: min(selectedColor, colors.count - 1))
                selectedColor = min(selectedColor, colors.count - 1)
                update { $0.setColors(colors) }
            } label: {
                Image(systemName: "minus").frame(width: 24, height: 24).contentShape(.rect)
            }
            .disabled((draft?.colors.count ?? 0) <= 1)
            .help("Remove Color")
            .accessibilityLabel("Remove Color")
            .accessibilityIdentifier("themeRemoveColorButton")
            Button {
                let colors = ThemePadGeometry.adding(to: draft?.colors ?? [])
                selectedColor = colors.count - 1
                if draft == nil { model.previewTheme(SpaceTheme(colors: colors)) } else { update { $0.setColors(colors) } }
            } label: {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(.rect)
            }
            .disabled((draft?.colors.count ?? 0) >= SpaceTheme.maxColors)
            .help("Add Color")
            .accessibilityLabel("Add Color")
            .accessibilityIdentifier("themeAddColorButton")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

/// Where a theme color sits on the pad, and the color at a place on it: the hue goes around the
/// pad's middle (red at the right, then counterclockwise, as the color wheel does) and the
/// saturation out from it. A color's brightness doesn't change by dragging, so a dragged color
/// keeps how light or deep it was.
nonisolated enum ThemePadGeometry {
    /// How far from the middle a fully saturated color sits, as a share of half the pad's side.
    static let reach = 0.82
    /// The brightness a color dragged out of gray takes, if it had too little to show a hue.
    static let leastBrightness = 0.35

    /// The dot's place for `color`, from 0 to 1 across and down the pad.
    static func point(for color: ThemeColor) -> CGPoint {
        let (hue, saturation, _) = color.hsb
        let angle = hue * 2 * .pi, radius = saturation * reach / 2
        return CGPoint(x: 0.5 + cos(angle) * radius, y: 0.5 - sin(angle) * radius)
    }

    /// The color at `point` (0 to 1 across and down), keeping `color`'s brightness.
    static func color(at point: CGPoint, keeping color: ThemeColor) -> ThemeColor {
        let dx = point.x - 0.5, dy = 0.5 - point.y
        var hue = atan2(dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(1, (dx * dx + dy * dy).squareRoot() / (reach / 2))
        let brightness = max(color.hsb.brightness, saturation > 0.05 ? leastBrightness : 0)
        return ThemeColor(hue: hue, saturation: saturation, brightness: brightness)
    }

    /// The selected dot once there are `count` colors: the same one while it's still there,
    /// otherwise the last.
    static func selection(_ selected: Int, count: Int) -> Int {
        max(0, min(selected, count - 1))
    }

    /// The color a theme started from the pad keeps the brightness of: a light gray.
    static let startingColor = ThemeColor(hue: 0, saturation: 0, brightness: 0.85)

    /// The colors with one more: a third of the way around the hue circle from the last, as
    /// saturated and bright; for none, a soft blue.
    static func adding(to colors: [ThemeColor]) -> [ThemeColor] {
        guard let last = colors.last else { return [ThemeColor(hex: "#7aa7e0")!] }
        let (hue, saturation, brightness) = last.hsb
        return colors + [ThemeColor(hue: hue + 1.0 / 3, saturation: max(saturation, 0.35), brightness: max(brightness, leastBrightness))]
    }

    /// The color with its hue turned by `steps` twenty-fourths of the circle, for the keyboard
    /// and VoiceOver.
    static func turningHue(_ color: ThemeColor, by steps: Int) -> ThemeColor {
        let (hue, saturation, brightness) = color.hsb
        return ThemeColor(hue: hue + Double(steps) / 24, saturation: max(saturation, 0.1), brightness: max(brightness, leastBrightness))
    }

    /// The color with its saturation changed by `steps` tenths, for the keyboard and VoiceOver.
    static func changingSaturation(_ color: ThemeColor, by steps: Int) -> ThemeColor {
        let (hue, saturation, brightness) = color.hsb
        return ThemeColor(hue: hue, saturation: saturation + Double(steps) / 10, brightness: max(brightness, leastBrightness))
    }
}

/// Automatic, Light, and Dark as three icons; the chosen one sits in a soft circle.
struct ThemeModeButtons: View {
    let mode: SpaceTheme.Mode?
    let isEnabled: Bool
    let choose: (SpaceTheme.Mode) -> Void

    var body: some View {
        HStack(spacing: 6) {
            button(.automatic, title: "Automatic", symbol: "sparkles")
            button(.light, title: "Light", symbol: "sun.max")
            button(.dark, title: "Dark", symbol: "moon")
        }
        .disabled(!isEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
        .accessibilityIdentifier("themeModePicker")
    }

    private func button(_ value: SpaceTheme.Mode, title: String, symbol: String) -> some View {
        let isSelected = mode == value
        return Button { choose(value) } label: {
            // A labeled icon, with the circle behind the chosen one hidden from accessibility.
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background { Circle().fill(.primary.opacity(isSelected ? 0.12 : 0)).accessibilityHidden(true) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("themeMode\(title)")
    }
}

/// The pad: the theme itself, as the window draws it, with a dot for each color to drag. A click
/// on the pad moves the dot last touched there; with the system's material, it starts a theme
/// with the color clicked.
struct ThemeColorPad: View {
    let theme: SpaceTheme?
    @Binding var selected: Int
    let systemIsDark: Bool
    let setColors: ([ThemeColor]) -> Void
    /// The color a drag started from, so a drag keeps that color's brightness throughout.
    @State private var dragOrigin: ThemeColor?

    static let side: CGFloat = 288

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                ThemeWheel(theme: theme, selected: selected, systemIsDark: systemIsDark)
                    // The material is an AppKit view, which would take the pad's clicks.
                    .allowsHitTesting(false)
                if let theme {
                    ForEach(Array(theme.colors.enumerated()), id: \.offset) { index, color in
                        dot(color, index: index, in: theme, size: size)
                    }
                }
            }
            .contentShape(.rect)
            // A click anywhere moves the selected dot there, and dragging on carries it along;
            // with no colors yet (System), it starts a theme there.
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let point = CGPoint(x: drag.location.x / size.width, y: drag.location.y / size.height)
                guard var colors = theme?.colors, !colors.isEmpty else {
                    setColors([ThemePadGeometry.color(at: point, keeping: ThemePadGeometry.startingColor)])
                    return
                }
                let index = min(selected, colors.count - 1)
                let origin = dragOrigin ?? colors[index]
                dragOrigin = origin
                colors[index] = ThemePadGeometry.color(at: point, keeping: origin)
                setColors(colors)
            }.onEnded { _ in dragOrigin = nil })
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(.rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colors")
        .accessibilityIdentifier("themeColorPad")
    }

    private func dot(_ color: ThemeColor, index: Int, in theme: SpaceTheme, size: CGSize) -> some View {
        let place = ThemePadGeometry.point(for: color)
        let isSelected = index == selected
        func set(_ new: ThemeColor) {
            var colors = theme.colors
            colors[index] = new
            setColors(colors)
        }
        return Circle()
            .fill(Color(themeColor: color))
            .frame(width: 26, height: 26)
            .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(isSelected ? 0.35 : 0.2), radius: isSelected ? 4 : 2, y: 1)
            .scaleEffect(isSelected ? 1.1 : 1)
            .position(x: place.x * size.width, y: place.y * size.height)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                selected = index
                let origin = dragOrigin ?? color
                dragOrigin = origin
                let point = CGPoint(x: drag.location.x / size.width, y: drag.location.y / size.height)
                set(ThemePadGeometry.color(at: point, keeping: origin))
            }.onEnded { _ in dragOrigin = nil })
            .focusable()
            // The dot's own ring and shadow show which is selected; no focus ring around it.
            .focusEffectDisabled()
            .onMoveCommand { direction in
                selected = index
                switch direction {
                case .left: set(ThemePadGeometry.turningHue(color, by: -1))
                case .right: set(ThemePadGeometry.turningHue(color, by: 1))
                case .up: set(ThemePadGeometry.changingSaturation(color, by: 1))
                case .down: set(ThemePadGeometry.changingSaturation(color, by: -1))
                @unknown default: break
                }
            }
            .accessibilityElement()
            // A button that selects the color (its default action), so the dot has a role: with
            // only adjust actions it had none, which the accessibility audit fails.
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { selected = index }
            .accessibilityLabel("Theme color \(index + 1)")
            .accessibilityValue(color.spokenName)
            .accessibilityAdjustableAction { direction in
                selected = index
                switch direction {
                case .increment: set(ThemePadGeometry.turningHue(color, by: 1))
                case .decrement: set(ThemePadGeometry.turningHue(color, by: -1))
                @unknown default: break
                }
            }
            .accessibilityAction(named: "More Saturated") { set(ThemePadGeometry.changingSaturation(color, by: 1)) }
            .accessibilityAction(named: "Less Saturated") { set(ThemePadGeometry.changingSaturation(color, by: -1)) }
            .accessibilityIdentifier("themeColor\(index + 1)")
    }
}

/// System and the presets in one row of swatches; the chosen one has a ring. Choosing a preset
/// keeps the draft's transparency, grain, and appearance.
struct ThemePresetRow: View {
    let selection: SpaceTheme?
    let choose: (SpaceTheme?) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ThemePresetSwatch(title: "System", isSelected: selection == nil, fill: AnyShapeStyle(.quaternary)) { choose(nil) }
                .accessibilityIdentifier("themePresetSystem")
            ForEach(ThemePreset.allCases) { preset in
                ThemePresetSwatch(title: preset.title, isSelected: selection?.colors == preset.theme.colors,
                                  fill: ThemePresetSwatch.fill(for: preset.theme)) {
                    choose(ThemePreset.chosen(preset, keeping: selection))
                }
                .accessibilityIdentifier("themePreset\(preset.title)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Presets")
    }
}

/// A value from 0 to 1 as a wavy line, as Arc draws its transparency slider: the waves grow
/// with the value, and the part before the thumb is drawn stronger. VoiceOver and UI tests see a
/// slider.
struct WavySlider: View {
    let title: String
    let identifier: String
    @Binding var value: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let thumbX = 4 + value * (width - 8)
            ZStack(alignment: .leading) {
                WaveShape(amplitude: 1 + value * 5)
                    .stroke(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                WaveShape(amplitude: 1 + value * 5)
                    .stroke(.primary.opacity(0.7), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .mask(alignment: .leading) { Rectangle().frame(width: thumbX) }
                Capsule()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 8, height: height)
                    .position(x: thumbX, y: height / 2)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = min(1, max(0, (drag.location.x - 4) / (width - 8)))
            })
        }
        .frame(height: 34)
        .accessibilityRepresentation {
            Slider(value: $value, in: 0...1) { Text(title) }
                .accessibilityValue("\(Int((value * 100).rounded())) percent")
        }
        .accessibilityIdentifier(identifier)
        .help(title)
    }
}

/// A sine wave across its rect, `amplitude` points high.
nonisolated struct WaveShape: Shape {
    var amplitude: Double

    var animatableData: Double {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let wavelength = 18.0
        let middle = rect.midY
        path.move(to: CGPoint(x: rect.minX, y: middle))
        var x = rect.minX
        while x <= rect.maxX {
            path.addLine(to: CGPoint(x: x, y: middle + sin((x - rect.minX) / wavelength * 2 * .pi) * amplitude))
            x += 1
        }
        return path
    }
}

/// A value from 0 to 1 as a knob, as Arc draws its grain control: a ring of ticks and a marker
/// that turns from the lower left (none) round to the lower right (most), following the pointer
/// around the knob's middle. VoiceOver and UI tests see a slider.
struct ThemeKnob: View {
    let title: String
    let identifier: String
    @Binding var value: Double

    static let side: CGFloat = 52

    var body: some View {
        let angle = Angle.degrees(ThemeKnobGeometry.angle(for: value))
        ZStack {
            Circle()
                .stroke(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 6]))
            Circle()
                .fill(.secondary.opacity(0.35))
                .padding(9)
            Capsule()
                .fill(.white)
                .frame(width: 4, height: 9)
                .offset(y: -22)
                .rotationEffect(angle)
        }
        .frame(width: Self.side, height: Self.side)
        .contentShape(.circle)
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let center = CGPoint(x: Self.side / 2, y: Self.side / 2)
            value = ThemeKnobGeometry.value(at: drag.location, around: center, current: value)
        })
        .accessibilityRepresentation {
            Slider(value: $value, in: 0...1) { Text(title) }
                .accessibilityValue("\(Int((value * 100).rounded())) percent")
        }
        .accessibilityIdentifier(identifier)
        .help(title)
    }
}

/// The knob's marker: its angle for a value, and the value for where the pointer is.
nonisolated enum ThemeKnobGeometry {
    /// The marker's angle at 0 and 1, in degrees clockwise from the top.
    static let range = -135.0...135.0

    static func angle(for value: Double) -> Double {
        range.lowerBound + min(1, max(0, value)) * (range.upperBound - range.lowerBound)
    }

    /// The value for the pointer at `point`, by its angle around `center` (clockwise from the top).
    /// In the gap at the bottom, it stays at whichever end is nearer `current`; right at the
    /// middle, it keeps `current`.
    static func value(at point: CGPoint, around center: CGPoint, current: Double) -> Double {
        let dx = point.x - center.x, dy = point.y - center.y
        guard dx * dx + dy * dy > 4 else { return current }
        let degrees = atan2(dx, -dy) * 180 / .pi
        if degrees < range.lowerBound || degrees > range.upperBound {
            return current < 0.5 ? 0 : 1
        }
        return (degrees - range.lowerBound) / (range.upperBound - range.lowerBound)
    }
}

/// System and the presets as round swatches in a grid (the New Space sheet); the chosen one has
/// a ring. Choosing a preset keeps the draft's transparency and grain.
struct ThemePresetGrid: View {
    let selection: SpaceTheme?
    let choose: (SpaceTheme?) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
            ThemePresetSwatch(title: "System", isSelected: selection == nil, fill: AnyShapeStyle(.quaternary)) { choose(nil) }
                .accessibilityIdentifier("themePresetSystem")
            ForEach(ThemePreset.allCases) { preset in
                ThemePresetSwatch(title: preset.title, isSelected: selection?.colors == preset.theme.colors,
                                  fill: ThemePresetSwatch.fill(for: preset.theme)) {
                    choose(ThemePreset.chosen(preset, keeping: selection))
                }
                .accessibilityIdentifier("themePreset\(preset.title)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Presets")
    }
}

extension ThemePreset {
    /// The preset's theme, keeping what the person set on the theme before it: transparency,
    /// grain, and appearance.
    static func chosen(_ preset: ThemePreset, keeping current: SpaceTheme?) -> SpaceTheme {
        var chosen = preset.theme
        if let current {
            chosen.transparency = current.transparency
            chosen.grain = current.grain
            chosen.mode = current.mode
        }
        return chosen
    }
}

/// A round swatch for a preset (or System), with a ring while it's chosen.
struct ThemePresetSwatch: View {
    let title: String
    let isSelected: Bool
    let fill: AnyShapeStyle
    let action: () -> Void

    static func fill(for theme: SpaceTheme) -> AnyShapeStyle {
        let colors = theme.colors.map(Color.init(themeColor:))
        return colors.count == 1 ? AnyShapeStyle(colors[0]) : AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
    }

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .overlay { Circle().strokeBorder(.separator, lineWidth: 0.5) }
                .frame(width: 20, height: 20)
                .overlay {
                    if isSelected { Circle().strokeBorder(.primary, lineWidth: 2).padding(-3) }
                }
                .frame(width: 25, height: 28)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif

#if os(macOS)
/// A small round picture of a theme: its colors, or the system's material for none.
struct ThemeSwatch: View {
    let theme: SpaceTheme?

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { Circle().strokeBorder(.separator, lineWidth: 0.5) }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }

    private var fill: AnyShapeStyle {
        guard let theme else { return AnyShapeStyle(.quaternary) }
        let colors = theme.colors.map(Color.init(themeColor:))
        return colors.count == 1 ? AnyShapeStyle(colors[0]) : AnyShapeStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
    }
}
#endif

/// The theme editor as a popover hanging from the view it's on (the Space name's ••• button),
/// while `isPresented`. Mac only: iOS has no theme editor yet.
struct ThemeEditorPopover: ViewModifier {
    let model: BrowserModel
    let isPresented: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.popover(isPresented: Binding(
            get: { isPresented },
            // Clicking outside keeps what the window shows, as other Mac popovers do; Esc and
            // Cancel restore the old theme first. Only this popover's own closing counts.
            set: { if !$0, isPresented { model.closeThemeEditor(save: true) } }
        ), arrowEdge: .trailing) {
            SpaceThemeEditor(model: model)
                // The popover follows the window's appearance; the sidebar has the theme's.
                .windowAppearance()
        }
        #else
        content
        #endif
    }
}

#if os(macOS)
/// The pad's colors: every hue around the middle and saturation growing outward, as
/// ``ThemePadGeometry`` places the dots, at the selected color's brightness, drawn with the
/// theme's transparency and grain over its material, so the pad previews how the window will
/// look. Without a theme (System), the wheel alone, at the brightness a new theme starts with.
struct ThemeWheel: View {
    let theme: SpaceTheme?
    let selected: Int
    let systemIsDark: Bool

    var body: some View {
        if let theme {
            let resolved = theme.resolved(systemIsDark: systemIsDark)
            let colors = theme.colors
            let brightness = colors.isEmpty ? ThemePadGeometry.startingColor.hsb.brightness
                : colors[min(selected, colors.count - 1)].hsb.brightness
            ThemeLayers(theme: resolved) { Self.wheel(brightness: brightness) }
        } else {
            Self.wheel(brightness: ThemePadGeometry.startingColor.hsb.brightness)
        }
    }

    /// The hues around the middle, red at the right going counterclockwise, white toward the
    /// middle, darkened to `brightness`.
    static func wheel(brightness: Double) -> some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) / 2 * ThemePadGeometry.reach
            ZStack {
                // SwiftUI's angles run clockwise on screen, the pad's hues counterclockwise.
                AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                    Color(hue: (1 - $0).truncatingRemainder(dividingBy: 1), saturation: 1, brightness: 1)
                }, center: .center)
                RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius)
                Color.black.opacity(1 - brightness)
            }
        }
    }
}
#endif
