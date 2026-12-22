import AxoCore
import AxoWeb
import SwiftUI
#if os(macOS)
import AppKit
#endif

// The rows that use these styles live in the part of `SidebarView.swift` every platform builds,
// so only the Mac list's highlight remover is Mac only.

/// How the sidebar's tiles and rows are filled, as in Arc: each is a surface a level above the
/// sidebar (AxoCore's ``SurfaceTone``: lightness along a curve that favors the first levels, white on most themes, sized for
/// the theme behind them so they show on pale and dark ones alike and the text stays readable).
/// States are parts of a level; a button on a row is a level above the row
/// (``SurfaceFill``, ``EnvironmentValues/surfaceLevel``). What's showing, a row or a tile, isn't a
/// level but ``ActiveSurface``: white on a light sidebar and dark on a dark one, as in Arc.
nonisolated enum SidebarFill {
    /// What's being filled.
    enum Kind {
        /// A favorite's tile at rest.
        case tile
        /// A favorite's tile under the pointer.
        case tileHover
        /// A row under the pointer.
        case rowHover
        /// The outline of a selected folder.
        case rowOutline
    }

    /// The level `kind` sits at above the sidebar: a row half a level under the pointer; a tile a
    /// little above a row, since it's always filled.
    static func level(_ kind: Kind) -> Double {
        switch kind {
        case .tile: 1
        case .tileHover: 1.5
        case .rowHover: 0.5
        case .rowOutline: 1
        }
    }

    /// How far a button on a surface sits above it: half a level at rest, a whole one under the
    /// pointer (the row's close button).
    static func buttonStep(isHovering: Bool) -> Double { isHovering ? 1 : 0.5 }

    /// A row's corner radius, round enough for the rows' height, as in Dia.
    static let rowCornerRadius: CGFloat = 10
    /// The height of a tab's, folder's, Space name's, or New Tab's row in the list: thicker than
    /// the system's sidebar rows, as Dia's tabs are, so each is an easy target with room around
    /// its title.
    static let rowHeight: CGFloat = 40
    /// The padding the sidebar list adds above and below a row's content, together.
    static let listRowPadding: CGFloat = 8
    /// The height a row's content asks for, so the list's row comes to ``rowHeight``.
    static let rowContentHeight = rowHeight - listRowPadding
    /// How far a row's fill sits in from the sidebar's edges, lined up with the favorites grid
    /// and the address bar.
    static let rowInset: CGFloat = 8
    /// How far a row's icon and the end of its title sit in from its fill, as in Arc.
    static let rowPadding: CGFloat = 10
}

/// A sidebar row's background (``SidebarFill``): nothing at rest, a faint fill under the pointer,
/// and ``ActiveSurface`` while selected. It stands in for the list's own highlight, which
/// ``ListHighlightRemover`` turns off, so rows look the same whether or not the list has focus.
struct SidebarRowBackground: View {
    let isSelected: Bool
    let isHovering: Bool
    /// Room at the row's top the fill leaves out (New Tab's divider).
    var topInset: CGFloat = 0
    /// Whether to outline the row: a selected folder, which leaves the fill to the tab showing.
    var isOutlined = false
    /// Whether the row is one of several chosen (#79) but not the one showing: filled in the
    /// outline's color as well as outlined, so it reads as chosen at a glance.
    var isChosen = false
    /// What a click on the background does, for a row whose content starts left of its cell (in
    /// the caret's column), where only the background takes clicks.
    var onTap: (() -> Void)?
    /// Hears the pointer over the background itself, which also covers what's left of the cell.
    /// Only for a background that takes clicks (`onTap`): hovering follows the hit test.
    var onHover: ((Bool) -> Void)?

    /// The level the row's fill reaches, which its content (the close button) stands on.
    nonisolated static func level(isHovering: Bool) -> Double {
        isHovering ? SidebarFill.level(.rowHover) : 0
    }

    /// The level of a row's fill that isn't the one showing: a chosen row's (#79) the outline's,
    /// above any hover, so it reads as chosen.
    nonisolated static func level(isHovering: Bool, isChosen: Bool) -> Double {
        isChosen ? max(SidebarFill.level(.rowOutline), level(isHovering: isHovering)) : level(isHovering: isHovering)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
        SurfaceFill(shape: shape, level: isSelected ? 0 : Self.level(isHovering: isHovering, isChosen: isChosen), over: 0)
            .overlay { if isSelected { ActiveSurface(shape: shape) } }
            .overlay {
                if isOutlined || isChosen {
                    SurfaceOutline(shape: shape, level: SidebarFill.level(.rowOutline))
                }
            }
            .padding(.horizontal, SidebarFill.rowInset)
            .padding(.vertical, 1)
            .contentShape(.rect)
            .onTapGesture { onTap?() }
            .onHover { onHover?($0) }
            // Outside the click and the hover: the room above New Tab isn't New Tab.
            .padding(.top, topInset)
            .allowsHitTesting(onTap != nil)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Gives a sidebar list row ``SidebarRowBackground``.
    func sidebarRowBackground(isSelected: Bool, isHovering: Bool, topInset: CGFloat = 0, isOutlined: Bool = false,
                              isChosen: Bool = false,
                              onTap: (() -> Void)? = nil, onHover: ((Bool) -> Void)? = nil) -> some View {
        listRowBackground(SidebarRowBackground(isSelected: isSelected, isHovering: isHovering, topInset: topInset,
                                               isOutlined: isOutlined, isChosen: isChosen, onTap: onTap, onHover: onHover))
            // The row's buttons stand on its fill.
            .environment(\.surfaceLevel, SidebarRowBackground.level(isHovering: isHovering, isChosen: isChosen && !isSelected))
            .environment(\.isOnActiveSurface, isSelected)
    }
}

/// A sidebar row's icon and title, laid out as the system's sidebar label lays them out. The
/// rows draw their icons this way because the sidebar list gives a plain label's icon a blending
/// effect that doesn't survive the list's fade (the mask in ``SpacePage``): icons came out pale,
/// and New Tab's and the Space's didn't show at all until hovered.
struct SidebarRowLabelStyle: LabelStyle {
    /// The icon's column, a favicon's width (a split's two icons take more), and the room before
    /// the title.
    static let iconWidth: CGFloat = 16
    static let spacing: CGFloat = 10
    /// How far the icon moves from where the row's content starts: into the caret's column, to
    /// ``SidebarFill/rowPadding`` inside the fill.
    #if os(macOS)
    static let leadingPadding = SidebarFill.rowInset + SidebarFill.rowPadding - SidebarCaret.contentStart
    #else
    static let leadingPadding: CGFloat = 0
    #endif
    /// The room after the title. The list ends a row's content ``SidebarCaret/contentEnd`` from
    /// the sidebar's edge, which is right for the buttons at a row's end but close for a title.
    #if os(macOS)
    static let trailingPadding = SidebarFill.rowInset + SidebarFill.rowPadding - SidebarCaret.contentEnd
    #else
    static let trailingPadding: CGFloat = 0
    #endif

    /// How far the icon moves, for the list the row is in.
    var leadingPadding = Self.leadingPadding
    @Environment(\.sidebarIconColor) private var iconColor

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Self.spacing) {
            // The Space's color, brightened; an icon with its own style keeps it.
            configuration.icon
                .foregroundStyle(iconColor ?? .accentColor)
                .frame(minWidth: Self.iconWidth)
            configuration.title
        }
        // The icon goes where the list would draw a folder's caret.
        .padding(.leading, leadingPadding)
        .padding(.trailing, Self.trailingPadding)
    }
}

extension EnvironmentValues {
    /// The sidebar's tone (AxoCore's ``SurfaceTone``) for its theme, which ``SpaceThemeModifier``
    /// sets; without one, the system sidebar's for the color scheme.
    @Entry var surfaceTone: SurfaceTone?
    /// The level of the surface a view stands on: 0 on the sidebar, a row's level inside it.
    @Entry var surfaceLevel: Double = 0
    /// Whether a view stands on ``ActiveSurface``, the selected row's, rather than at a level.
    @Entry var isOnActiveSurface = false
    /// The color of the rows' icons: a bright version of their Space's (``SidebarIconColor``),
    /// or nil for the accent color, for a Space without a color.
    @Entry var sidebarIconColor: Color?
}

/// A site's icon in a row, tile, or tab. On a dark sidebar, one drawn in dark colors alone
/// (GitHub's black mark) gets a light plate behind it, since it would all but vanish, most of all
/// on the dark ``ActiveSurface``.
struct SiteIcon: View {
    let image: PlatformImage
    var side: CGFloat = 16
    var cornerRadius: CGFloat = 3
    @Environment(\.colorScheme) private var colorScheme

    private var needsPlate: Bool {
        #if os(macOS)
        colorScheme == .dark && FaviconColor.isDark(image)
        #else
        false
        #endif
    }

    var body: some View {
        Image(platformImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .background {
                if needsPlate {
                    // A little past the icon, which fills its square to the edge.
                    RoundedRectangle(cornerRadius: cornerRadius + 1.5).fill(.white.opacity(0.88)).padding(-1.5)
                }
            }
    }
}

/// Colors a Space's rows' icons with a bright version of the Space's color, adjusted to show on
/// the sidebar (AxoCore's ``ThemeColor/brightIcon(on:isDark:minimumContrast:)``).
struct SidebarIconColor: ViewModifier {
    let model: BrowserModel
    let space: Space
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.environment(\.sidebarIconColor, color)
    }

    private var color: Color? {
        guard let base = model.sidebarColor(of: space, in: environment) else { return nil }
        let isDark = colorScheme == .dark
        // On the sidebar, a hovered row's fill, and the selected row's.
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: isDark)
        let grounds = tone.grounds(upTo: SidebarFill.level(.rowHover)) + tone.activeGrounds
        return Color(themeColor: base.brightIcon(on: grounds, isDark: isDark))
    }
}

extension BrowserModel {
    /// The theme whose first color a Space goes by in the sidebar: the editor's draft while it's
    /// being edited, so what's drawn with it changes as the person edits.
    func sidebarTheme(of space: Space) -> SpaceTheme? {
        if space.id == self.space?.id { return shownTheme }
        // Another Space's, edited from the Library's board.
        if let themeEditing, themeEditing.spaceID == space.id { return themeEditing.draft }
        return space.theme
    }

    /// The color a Space goes by in the sidebar: its theme's first (``sidebarTheme(of:)``), or
    /// its palette color, if it has either.
    func sidebarColor(of space: Space, in environment: EnvironmentValues) -> ThemeColor? {
        if let first = sidebarTheme(of: space)?.colors.first { return first }
        guard let resolved = space.spaceColor?.color.resolve(in: environment) else { return nil }
        return ThemeColor(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }
}

/// A surface's fill: `shape` in white (or black, on a backdrop too pale for white) at the opacity
/// that takes the surface it stands on, at `parent`, to `level` (``SurfaceTone/opacity(at:over:)``),
/// so stacked surfaces come to exactly their own level.
struct SurfaceFill<S: Shape>: View {
    let shape: S
    let level: Double
    let parent: Double
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    init(shape: S, level: Double, over parent: Double) {
        self.shape = shape
        self.level = level
        self.parent = parent
    }

    var body: some View {
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)
        shape.fill(Self.color(for: tone).opacity(tone.opacity(at: level, over: parent)))
    }

    static func color(for tone: SurfaceTone) -> Color {
        tone.direction == .lighter ? .white : .black
    }
}

/// What's showing, as Arc draws it: `shape` in white on a light sidebar and in black on a dark one
/// (``SurfaceTone/activeOpacity``), so it goes the other way from the fills around it on most
/// themes. An edge and, on a light sidebar, a soft shadow set it off where the sidebar is nearly
/// its own color: the system's light one, and almost black themes.
struct ActiveSurface<S: InsettableShape>: View {
    let shape: S
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)
        let edge = contrast == .increased ? 0.5 : tone.activeEdgeOpacity
        shape.fill((tone.isDark ? Color.black : .white).opacity(tone.activeOpacity))
            .shadow(color: .black.opacity(tone.isDark ? 0 : 0.22), radius: 2, y: 1)
            .overlay { shape.strokeBorder((tone.isDark ? Color.white : .black).opacity(edge), lineWidth: 1) }
    }
}

/// A surface's outline, in the color of a fill at `level` on the sidebar: a selected folder's.
struct SurfaceOutline<S: InsettableShape>: View {
    let shape: S
    let level: Double
    var lineWidth: CGFloat = 1.5
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tone = tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)
        shape.strokeBorder(SurfaceFill<S>.color(for: tone).opacity(tone.opacity(at: level)), lineWidth: lineWidth)
    }
}

/// The column the Mac's sidebar list makes for folders' carets. Axo's rows put their icons there
/// instead; a folder's icon (open or closed) and a click on its row do the caret's job. The list
/// makes the column when it first has a folder, moving every row over, and keeps it once the
/// folder is gone, so its last row (``SidebarFooterRoom``) is an empty group that keeps the column
/// there always, and rows never move.
enum SidebarCaret {
    /// Where the list starts a top-level row's content, from the sidebar's edge, with the column
    /// (9 of it): `PageLayerTests` measures it.
    static let contentStart: CGFloat = 25
    /// Where a list that never holds folders, such as Settings' panes, starts it.
    static let plainContentStart: CGFloat = 16
    /// How far from the sidebar's other edge it ends.
    static let contentEnd: CGFloat = 16
    /// How far a Space's ••• dots sit from the middle of their button, so they end where titles
    /// do. The button itself stays inside the cell: past it, the row's background takes clicks.
    static let optionsOffset: CGFloat = 4
}

#if os(macOS)
/// Hides the caret of the folder row it's in: the disclosure button the list's `NSOutlineView`
/// adds to the row, found by AppKit's public identifier. See-through rather than hidden, so a
/// click there still opens and closes the folder; `isGone` takes it away altogether, for the
/// list's empty last row.
struct SidebarCaretHider: NSViewRepresentable {
    var isGone = false

    func makeNSView(context: Context) -> HiderView {
        let view = HiderView()
        view.isGone = isGone
        return view
    }
    func updateNSView(_ view: HiderView, context: Context) { view.hideCaretSoon() }

    final class HiderView: NSView {
        var isGone = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hideCaretSoon()
        }

        override func layout() {
            super.layout()
            hideCaretSoon()
        }

        /// Now, and again once the list has finished the row: it adds the caret after the content.
        func hideCaretSoon() {
            hideCaret()
            DispatchQueue.main.async { [weak self] in self?.hideCaret() }
        }

        /// Makes the caret of the row around this view see-through; whether there was one.
        @discardableResult
        func hideCaret() -> Bool {
            var next = superview
            while let view = next, !(view is NSTableRowView) { next = view.superview }
            guard let caret = next?.subviews.first(where: { $0.identifier == NSOutlineView.disclosureButtonIdentifier }) else { return false }
            caret.alphaValue = 0
            // Set both ways: the list reuses its row views, so a folder can get this one next.
            caret.isHidden = isGone
            return true
        }
    }
}

/// Turns off the sidebar list's own selection highlight, so ``SidebarRowBackground`` is the only
/// one. SwiftUI's sidebar list on the Mac is an `NSTableView` that draws an accent-colored
/// highlight while it has focus and a gray one otherwise, and SwiftUI offers no way to restyle
/// it on the Mac. Selection itself (the keyboard, VoiceOver, drags) is untouched: only the
/// table's `selectionHighlightStyle`, public AppKit, changes. It finds the tables in the nearest
/// view above it that has any, so it never reaches another list in the window, and sets them
/// again whenever SwiftUI updates the list.
struct ListHighlightRemover: NSViewRepresentable {
    /// Whether the list gives up the keyboard and turns it down (AppKit's `refusesFirstResponder`; SwiftUI's
    /// `disabled` doesn't reach the table).
    var refusesKeyboard = false

    func makeNSView(context: Context) -> RemoverView { RemoverView() }

    func updateNSView(_ view: RemoverView, context: Context) {
        view.refusesKeyboard = refusesKeyboard
        view.removeHighlights()
    }

    final class RemoverView: NSView {
        var refusesKeyboard = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeHighlights()
            // The list's table may come a moment after this view.
            DispatchQueue.main.async { [weak self] in self?.removeHighlights() }
        }

        override func layout() {
            super.layout()
            removeHighlights()
        }

        /// Sets the nearby tables' highlight style to none, returning how many it found.
        @discardableResult
        func removeHighlights() -> Int {
            let tables = Self.nearestTables(from: self)
            for table in tables {
                if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                guard table.refusesFirstResponder != refusesKeyboard else { continue }
                table.refusesFirstResponder = refusesKeyboard
                // Refusing doesn't give up a keyboard it already has. On a later turn, not during
                // SwiftUI's update, unless something else has taken it by then.
                if refusesKeyboard {
                    DispatchQueue.main.async { [weak table] in
                        guard let table, table.refusesFirstResponder, let window = table.window, window.firstResponder === table else { return }
                        window.makeFirstResponder(nil)
                    }
                }
            }
            return tables.count
        }

        /// The tables under the nearest view above `view` that has any.
        static func nearestTables(from view: NSView) -> [NSTableView] {
            var next = view.superview
            while let current = next {
                let tables = tables(in: current)
                if !tables.isEmpty { return tables }
                next = current.superview
            }
            return []
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap(tables(in:))
        }
    }
}

/// A Space's list without its own highlight, and without the keyboard while the Library covers it:
/// otherwise it could take it from the Library's search, as a closed tab leaves it there and a
/// section's own search goes away. A view of its own, so opening the Library doesn't build the
/// Space's page again.
struct SidebarListSettings: View {
    let library: LibraryState

    var body: some View {
        ListHighlightRemover(refusesKeyboard: library.isOpen)
    }
}

/// Takes away row views the sidebar's list left behind. When the selected row moves in or out of a
/// folder (its folder or Space collapses while it stays in sight, or it's moved by a menu), the
/// list keeps its old view where it was, over the rows now there, though it's no row of the
/// table's any more. Runs after every change to what the list shows: `data` and `isCollapsed` are
/// here so SwiftUI updates it then.
struct LeftoverRowRemover: NSViewRepresentable {
    let data: SpaceSidebarPreview?
    let isCollapsed: Bool

    func makeNSView(context: Context) -> RemoverView { RemoverView() }
    func updateNSView(_ view: RemoverView, context: Context) { view.removeLeftoversSoon() }

    final class RemoverView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Once the list has made its change, the selected row's old view, the one it leaves; other
        /// rows may still be fading out, so any left over goes after the list's animations.
        func removeLeftoversSoon() {
            DispatchQueue.main.async { [weak self] in self?.removeLeftovers(onlySelected: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.removeLeftovers(onlySelected: false) }
        }

        private func removeLeftovers(onlySelected: Bool) {
            for table in ListHighlightRemover.RemoverView.nearestTables(from: self) {
                for case let row as NSTableRowView in table.subviews where table.row(for: row) == -1 && (row.isSelected || !onlySelected) {
                    row.removeFromSuperview()
                }
            }
        }
    }
}

#endif

/// "New Tab" at the top of the Space's tabs, as in Arc, under the hairline that sets the tabs
/// apart from the pinned ones (``SidebarGroupDivider``): it opens the command bar, as ⌘T does.
/// Not selectable, so the keyboard's arrows pass over it; VoiceOver reads it as a button.
struct SidebarNewTabRow: View {
    let model: BrowserModel
    @State private var isOverContent = false
    /// The pointer over the icon's start, which is left of the content (``SpaceNameRow``).
    @State private var isOverBackground = false

    var body: some View {
        VStack(spacing: 0) {
            SidebarGroupDivider()
            Button { model.beginNewTab() } label: {
                Label("New Tab", axoSymbol: "plus")
                    .labelStyle(SidebarRowLabelStyle())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: SidebarFill.rowContentHeight, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isOverContent = $0 }
        }
        .sidebarRowBackground(isSelected: model.isChoosingNewTab, isHovering: isOverContent || isOverBackground,
                              topInset: SidebarGroupDivider.height,
                              onTap: { model.beginNewTab() }, onHover: { isOverBackground = $0 })
        .selectionDisabled()
        .accessibilityIdentifier("sidebarNewTabRow")
    }
}
