import SwiftUI
#if os(macOS)
import AppKit
#endif

// The rows that use these styles live in the part of `SidebarView.swift` every platform builds,
// so only the Mac list's highlight remover is Mac only.

/// How the sidebar's tiles and rows are filled, as in Arc: soft white over the Space's theme,
/// stronger on a light theme (where a faint white wouldn't show) than on a dark one. The
/// sidebar's color scheme is the theme's (``SpaceThemeModifier``), so `isDark` comes from it.
nonisolated enum SidebarFill {
    /// What's being filled.
    enum Kind {
        /// A favorite's tile at rest.
        case tile
        /// A favorite's tile under the pointer.
        case tileHover
        /// The favorite showing.
        case tileSelected
        /// A row under the pointer.
        case rowHover
        /// The row showing, or the one the keyboard selected.
        case rowSelected
    }

    /// The white's opacity for `kind` on a dark or light sidebar.
    static func opacity(_ kind: Kind, isDark: Bool) -> Double {
        switch kind {
        case .tile: isDark ? 0.10 : 0.35
        case .tileHover: isDark ? 0.16 : 0.50
        case .tileSelected: isDark ? 0.28 : 0.85
        case .rowHover: isDark ? 0.08 : 0.30
        case .rowSelected: isDark ? 0.20 : 0.75
        }
    }

    /// The fill for `kind` on a dark or light sidebar.
    static func color(_ kind: Kind, isDark: Bool) -> Color {
        .white.opacity(opacity(kind, isDark: isDark))
    }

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
    static let rowInset: CGFloat = 10
}

/// A sidebar row's background (``SidebarFill``): nothing at rest, a faint fill under the pointer,
/// and a stronger one while selected. It stands in for the list's own highlight, which
/// ``ListHighlightRemover`` turns off, so rows look the same whether or not the list has focus.
struct SidebarRowBackground: View {
    let isSelected: Bool
    let isHovering: Bool
    /// Room at the row's top the fill leaves out (New Tab's divider).
    var topInset: CGFloat = 0
    /// Whether to outline the row: a selected folder, which leaves the fill to the tab showing.
    var isOutlined = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
            .fill(isSelected ? SidebarFill.color(.rowSelected, isDark: isDark)
                  : isHovering ? SidebarFill.color(.rowHover, isDark: isDark) : .clear)
            // A light theme's selected row lifts a little off it, as in Arc.
            .shadow(color: .black.opacity(isSelected && !isDark ? 0.08 : 0), radius: 1.5, y: 0.5)
            .overlay {
                if isOutlined {
                    RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
                        .strokeBorder(SidebarFill.color(.rowSelected, isDark: isDark), lineWidth: 1.5)
                }
            }
            .padding(.horizontal, SidebarFill.rowInset)
            .padding(.vertical, 1)
            .padding(.top, topInset)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Gives a sidebar list row ``SidebarRowBackground``.
    func sidebarRowBackground(isSelected: Bool, isHovering: Bool, topInset: CGFloat = 0, isOutlined: Bool = false) -> some View {
        listRowBackground(SidebarRowBackground(isSelected: isSelected, isHovering: isHovering, topInset: topInset,
                                               isOutlined: isOutlined))
    }
}

#if os(macOS)
/// Turns off the sidebar list's own selection highlight, so ``SidebarRowBackground`` is the only
/// one. SwiftUI's sidebar list on the Mac is an `NSTableView` that draws an accent-colored
/// highlight while it has focus and a gray one otherwise, and SwiftUI offers no way to restyle
/// it on the Mac. Selection itself (the keyboard, VoiceOver, drags) is untouched: only the
/// table's `selectionHighlightStyle`, public AppKit, changes. It finds the tables in the nearest
/// view above it that has any, so it never reaches another list in the window, and sets them
/// again whenever SwiftUI updates the list.
struct ListHighlightRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> RemoverView { RemoverView() }

    func updateNSView(_ view: RemoverView, context: Context) {
        view.removeHighlights()
    }

    final class RemoverView: NSView {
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
            for table in tables where table.selectionHighlightStyle != .none {
                table.selectionHighlightStyle = .none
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

#endif

/// "New Tab" at the top of the Space's tabs, as in Arc, under the hairline that sets the tabs
/// apart from the pinned ones (``SidebarGroupDivider``): it opens the command bar, as ⌘T does.
/// Not selectable, so the keyboard's arrows pass over it; VoiceOver reads it as a button.
struct SidebarNewTabRow: View {
    let model: BrowserModel
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 0) {
            SidebarGroupDivider()
            Button { model.beginNewTab() } label: {
                Label("New Tab", systemImage: "plus")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: SidebarFill.rowContentHeight, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
        }
        .sidebarRowBackground(isSelected: false, isHovering: isHovering, topInset: SidebarGroupDivider.height)
        .selectionDisabled()
        .accessibilityIdentifier("sidebarNewTabRow")
    }
}
