import AxoCore
import SwiftUI

#if os(macOS)
import AppKit
/// One Space's page in the sidebar's strip of Spaces (#84): its favorites, pinned tabs, and tabs.
/// Every Space has one, always drawn, so a swipe slides the real page in. Every page draws its
/// rows the same way (``SidebarSections``) from the same kind of data: the shown Space's from the
/// model, the others' from their kept rows (``SpaceSidebarPreview``). A page that isn't shown
/// takes no clicks and stays out of VoiceOver; when its Space is shown it turns live in place,
/// with the same rows, so nothing reloads.
struct SpacePage: View {
    let model: BrowserModel
    let space: Space
    let isShown: Bool
    /// Which Space's list has keyboard focus, shared by every page (``SidebarView`` moves it to
    /// the shown Space's list on a switch). The list gets it from the keyboard (Full Keyboard
    /// Access's Tab), and then the arrow keys move through its rows.
    var focusedList: FocusState<Space.ID?>.Binding
    /// Where the page's favorites go during a swipe: held still between two Spaces of one
    /// profile (drawn by one page only), otherwise sliding with the page.
    var favorites = SpaceSwipe.FavoritesPlacement()
    /// Where the favorites grid and the room below it end, in global coordinates: rows are
    /// hidden above it. Global, because the list's own frame starts higher, under the sidebar's
    /// top row and address bar.
    @State private var favoritesBottom: CGFloat = 0
    /// The floating footer's height (``SidebarView``): rows fade out under it.
    @Environment(\.sidebarFooterHeight) private var footerHeight

    /// The page's rows: the model's for the shown Space, the kept ones otherwise.
    private var data: SpaceSidebarPreview? { isShown ? model.shownSpaceRows : model.spacePreviews[space.id] }
    private var preview: SpaceSidebarPreview? { isShown ? nil : model.spacePreviews[space.id] }

    /// The list's selection: a set, so ⌘-click and ⇧-click choose several rows (#79).
    private var selection: Binding<Set<PinnedItem>> {
        Binding(
            get: { isShown ? model.sidebarSelection : previewSelection.map { [$0] } ?? [] },
            set: { items in
                // Covered by the Library, the list is out of reach: what it writes then is SwiftUI's
                // doing, and choosing a tab would close the Library.
                guard isShown, !model.library.isOpen else { return }
                // ⌘ and ⇧ (a click or an arrow key) choose rows. The list doesn't say, and it can
                // write the selection after the click's event has passed, so read the keys held.
                let flags = NSEvent.modifierFlags
                let extending = flags.contains(.command) || flags.contains(.shift)
                // A ⌘- or ⇧-click chooses the row under the pointer, read from AppKit: the list's
                // set can still hold the row it showed before (after switching tabs), so it can't
                // say which row was clicked.
                if extending, let event = NSApp.currentEvent, SidebarClick.isClick(event.type) {
                    if let tabID = SidebarRowMarker.tabID(under: event) {
                        if flags.contains(.shift) { model.chooseRange(to: tabID) } else { model.toggleChosen(tabID) }
                    }
                    return
                }
                if items != model.sidebarSelection {
                    model.setSidebarSelection(items, extending: extending, isRange: flags.contains(.shift))
                }
                let item = !extending && items.count == 1 ? items.first : nil
                // A click on a tab hands keyboard focus to its page, as in Arc, so typing and
                // scrolling go there. Only a click: the arrow keys in a focused list, VoiceOver,
                // and SwiftUI writing the selection back leave focus where it is.
                if case .tab = item, SidebarClick.isClick(NSApp.currentEvent?.type) { model.focusPage() }
            }
        )
    }

    var body: some View {
        // Folders are selectable too, so the keyboard can reach, open, and act on them.
        List(selection: selection) {
            if let data {
                SidebarSections(model: model, data: data)
            }
        }
        .modifier(SidebarIconColor(model: model, space: space))
        // Scrolls, and bounces, only when its rows don't fit.
        .scrollBounceBehavior(.basedOnSize)
        // Rows go under the favorites and the floating footer, fading out at both (Arc's
        // sidebar): hidden under the see-through tiles, and fading over the room below them;
        // fading out under the footer's glass buttons.
        .mask {
            GeometryReader { proxy in
                SidebarListMask(top: max(0, favoritesBottom - proxy.frame(in: .global).minY), bottom: footerHeight)
            }
            .ignoresSafeArea()
        }
        // Rows draw Arc's soft highlight themselves (``SidebarRowBackground``), so the list's own
        // accent or gray highlight is turned off.
        .background { SidebarListSettings(library: model.library).accessibilityHidden(true) }
        // A quick drag takes the row pressed, not one the pointer is over by the time it starts.
        .background { PressedRowDrag(isEnabled: isShown).accessibilityHidden(true) }
        .background { LeftoverRowRemover(data: data, isCollapsed: model.isPinnedCollapsed(space.id)).accessibilityHidden(true) }
        // A right-click on the list's empty space (#81): New Tab and Reopen Closed Tab. A plain
        // menu, which rows' own menus override, since the innermost one wins; the list-wide
        // `contextMenu(forSelectionType:)` changed how the list handled clicks and drags (rows
        // no longer dropped into Pinned) and didn't open on the empty space.
        .contextMenu {
            if isShown {
                Button("New Tab") { model.showCommandBar() }
                Button("Reopen Closed Tab") { Task { await model.reopenLastClosedTab() } }
            }
        }
        // The Right arrow opens the selected folder, also a collapsed one keeping tabs in sight,
        // which the list has open already (``FolderDisclosure``).
        .onKeyPress(.rightArrow) {
            guard isShown, let folder = model.selectedFolder, !folder.isExpanded else { return .ignored }
            Task { await model.setFolderExpanded(true, id: folder.id) }
            return .handled
        }
        .focused(focusedList, equals: space.id)
        // Esc in the list goes back to one row from several (#79). On the list, not a menu
        // shortcut: a bare-Esc menu item would take Esc from the find bar and address field.
        // Only while several are chosen: `onExitCommand` took every Esc, so one meant for a
        // popover (the theme editor's Cancel) never reached it.
        .onKeyPress(.escape) {
            isShown && model.collapseMultipleSelection() ? .handled : .ignored
        }
        // No hover card (#76), nor its picture, while the rows move under the pointer.
        .onScrollPhaseChange { _, phase in
            // A hidden page's scrolling stopping still counts, so the flag can't stick.
            if isShown || !phase.isScrolling { model.setSidebarScrolling(phase.isScrolling) }
        }
        // Switching to tabs at the top mid-scroll mustn't leave the flag set either.
        .onDisappear { if isShown { model.setSidebarScrolling(false) } }
        // The shown page's list is the sidebar UI tests and VoiceOver find, as before the pages.
        .accessibilityIdentifier(isShown ? "sidebar" : "")
        // Named here rather than by the split view's column, so the floating sidebar's copy
        // (#67), outside the column, is named too.
        .accessibilityLabel("Sidebar")
        // Favorites sit above the pinned tabs, each Space's page showing all of its profile's.
        .safeAreaInset(edge: .top, spacing: 0) {
            // Measured through a stack that's always there: with no favorites the grid draws
            // nothing, and a measurement on it alone would keep the last grid's bottom, hiding the
            // top rows under a grid that's gone.
            VStack(spacing: 0) {
                Color.clear.frame(height: 0)
                Group {
                    if isShown {
                        FavoritesGrid(model: model)
                    } else if let preview {
                        PreviewFavoritesGrid(model: model, preview: preview)
                    }
                }
                .padding(.horizontal, SidebarFill.rowInset)
                // Arc's room between the favorites and the Space's name.
                .padding(.bottom, 10)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { favoritesBottom = $0 }
            .offset(x: favorites.offset)
            .opacity(favorites.isHidden ? 0 : 1)
        }
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    /// The row a kept Space's selection shows on: a split's row for any of its panes.
    private var previewSelection: PinnedItem? {
        guard let preview, let selected = preview.selectedTabID else { return nil }
        let leader = preview.splitPanes.first { $0.value.contains { $0.id == selected } }?.key
        return .tab(leader ?? selected)
    }
}

/// Where a Space's list shows: hidden under the favorites (`top`, the grid and the room below
/// it), fading in over the bottom of that room, and fading out under the floating footer
/// (`bottom`). Drawn over the list's whole frame, which reaches under both.
struct SidebarListMask: View {
    let top: CGFloat
    let bottom: CGFloat

    /// How far the fade at each edge runs.
    static let fade: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            if top > 0 {
                Color.clear.frame(height: max(0, top - Self.fade))
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(top, Self.fade))
            }
            Color.black
            if bottom > 0 {
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: bottom)
            }
        }
    }
}

/// Tells a click on a sidebar row from other ways its selection changes.
/// An empty AppKit view behind each tab row that names its tab, so a ⌘- or ⇧-click can tell
/// which row it landed on (#79). Draws nothing and takes no clicks.
struct SidebarRowMarker: NSViewRepresentable {
    let tabID: AxoCore.Tab.ID

    func makeNSView(context: Context) -> MarkerView { MarkerView(tabID: tabID) }
    func updateNSView(_ view: MarkerView, context: Context) { view.tabID = tabID }

    final class MarkerView: NSView {
        var tabID: AxoCore.Tab.ID
        init(tabID: AxoCore.Tab.ID) {
            self.tabID = tabID
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// The tab of the sidebar row under `event`'s pointer: the marker in the table row view
    /// AppKit finds there.
    static func tabID(under event: NSEvent) -> AxoCore.Tab.ID? {
        guard let content = event.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        else { return nil }
        var view: NSView? = hit
        while let current = view, !(current is NSTableRowView) { view = current.superview }
        guard let row = view else { return nil }
        func marker(in view: NSView) -> MarkerView? {
            if let marker = view as? MarkerView { return marker }
            return view.subviews.lazy.compactMap(marker(in:)).first
        }
        return marker(in: row)?.tabID
    }
}

enum SidebarClick {
    /// Whether the event behind a selection change is a mouse click on the row.
    static func isClick(_ type: NSEvent.EventType?) -> Bool {
        type == .leftMouseDown || type == .leftMouseUp
    }

    /// Which click in a row `event` is (2 for a double-click's second), or `nil` when it isn't
    /// a click (AppKit raises an exception when another event is asked) or isn't a new one: an
    /// app's current event stays the last one, so a press from VoiceOver finds an older click.
    static func count(of event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard let event, isClick(event.type), now - event.timestamp < 1 else { return nil }
        return event.clickCount
    }
}

#endif
