import AxoCore
import AxoWeb
import SwiftUI
// The Mac sidebar; iPhone and iPad have their own chrome.
#if os(macOS)

/// The sidebar: the address bar, the Space's pinned tabs, and its other tabs.
struct SidebarView: View {
    let model: BrowserModel
    @AppStorage(NavigationBarPlacement.storageKey) private var navigationBarPlacement = NavigationBarPlacement.sidebar
    @Environment(\.isFloatingSidebar) private var isFloatingSidebar
    @AppStorage(AddressBarSettings.showsSidebarAddressBarKey) private var showsAddressBar = true
    /// The Spaces' pages and a swipe between them as it happens (#84).
    @State private var ownSwipe = SidebarSwipeState()
    /// The floating footer's height, which the Space pages' lists leave room for at their end.
    @State private var footerHeight: CGFloat = 0
    /// The window's, when there is one, so the theme's backgrounds follow the pages.
    @Environment(\.sidebarSwipe) private var sharedSwipe
    private var swipe: SidebarSwipeState { sharedSwipe ?? ownSwipe }
    /// Which Space's list has keyboard focus, if any (from Full Keyboard Access or VoiceOver).
    /// On a switch it moves to the shown Space's list, so the arrow keys move through the Space
    /// switched to rather than the one left, which is still drawn beside it but takes no input.
    @FocusState private var focusedList: Space.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        spacePages
        // The Space's list runs under the footer's inset, to the sidebar's bottom (its own
        // room at the end keeps the last rows clear of the footer, ``SpacePage``).
        .ignoresSafeArea(.container, edges: .bottom)
        .modifier(BrowserSheets(model: model))
        // Two-finger swipes over the favorites and tabs move between Spaces (not over the
        // address bar, which stays put).
        .background { SidebarSwipeCatcher(model: model, state: swipe, opensLibrary: !isFloatingSidebar) }
        // Slide to the shown Space's page when it changes some other way (the keyboard, the
        // dots, the menu); after a swipe the pages are already there.
        .onChange(of: model.space?.id, initial: true) {
            followShownSpace(animated: true)
            if focusedList != nil { focusedList = model.space?.id }
        }
        // A hidden Space's list takes no input, so focus that lands on one (Full Keyboard
        // Access's Tab still reaches it) goes to the shown Space's list instead.
        .onChange(of: focusedList) {
            if let focusedList, focusedList != model.space?.id { self.focusedList = model.space?.id }
        }
        .onChange(of: model.spaces.map(\.id)) { followShownSpace(animated: false) }
        // The footer floats over the Space's list, which scrolls under it and fades out
        // there (``SpacePage``), as Arc's does; the list leaves room for it at its end. An
        // inset the pages ignore rather than an overlay: SwiftUI gave the overlay's layer an
        // accessibility element with no role, which the accessibility audit fails.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SpaceSwitcher(model: model)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                // Accessibility finds what's at a point by this order, not by what's drawn on top:
                // without it the footer's buttons were the list under them, and the Downloads
                // list and theme editor, which hang from them, left the accessibility tree.
                .accessibilitySortPriority(1)
        }
        .environment(\.sidebarFooterHeight, footerHeight)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                // Like Arc, the address bar can sit at the top of the sidebar; it stays put while
                // the Spaces' pages slide beneath it.
                if navigationBarPlacement == .sidebar, showsAddressBar {
                    SidebarAddressBar(model: model)
                        .padding(.horizontal, SidebarFill.rowInset)
                }
            }
            // Arc's room between the address bar and the favorites.
            .padding(.bottom, 8)
            // Still read before the footer.
            .accessibilitySortPriority(2)
        }
        // An address edited in the sidebar: its suggestions hang below the bar, over the
        // favorites and tabs, as in Dia.
        .overlayPreferenceValue(AddressBarBounds.self, alignment: .topLeading) { anchor in
            if let anchor, model.isAddressEditedInSidebar {
                GeometryReader { proxy in
                    let bar = proxy[anchor]
                    AddressSuggestions(model: model)
                        .frame(width: bar.width)
                        .offset(x: bar.minX, y: bar.maxY + 6)
                }
            }
        }
        .toolbar {
            // The floating sidebar's copy adds none: the window has no toolbar while it shows.
            if !isFloatingSidebar {
                if navigationBarPlacement == .sidebar {
                    SidebarNavigationToolbar(model: model)
                }
                ToolbarItem {
                    Button("New Tab", axoSymbol: "plus") { model.beginNewTab() }
                        .help("New Tab")
                        .accessibilityIdentifier("newTabButton")
                }
            }
        }
    }
}

extension SidebarView {
    /// Every Space's page side by side, resting on the shown Space's and moved by a swipe that
    /// locks onto a page when the fingers lift. Only the shown page takes clicks and is in the
    /// accessibility tree, where its list is the `sidebar` element. No accessibility container
    /// wraps the pages: one around the lists' AppKit views gave them two parents (the audit's
    /// "Parent/Child mismatch").
    private var spacePages: some View {
        GeometryReader { proxy in
            // The pages are an overlay of a sidebar-sized base, so the strip, as wide as all of
            // them, never sets the sidebar's size.
            Color.clear
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                            SpacePage(model: model, space: space, isShown: space.id == model.space?.id,
                                      focusedList: $focusedList,
                                      favorites: SpaceSwipe.favoritesPlacement(
                                          forPage: index, resting: swipe.pageIndex, offset: swipe.offset,
                                          width: proxy.size.width, profiles: model.spaces.map(\.profileID)))
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                    // Only the width: each page's height is the sidebar's. Fixing the height
                    // too let an empty Space's list set it, pushing the window's layout up.
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: -CGFloat(swipe.pageIndex) * proxy.size.width + swipe.offset)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipped()
    }

    /// Rests the pages on the shown Space's, sliding there unless `animated` is off or Reduce
    /// Motion is on (``SidebarSwipeState/follow(shown:in:animated:)``).
    private func followShownSpace(animated: Bool) {
        swipe.follow(shown: model.space?.id, in: model.spaces, animated: animated && !reduceMotion)
    }
}

/// A Space's sections in its sidebar page: pinned tabs and folders, then its other tabs, with
/// their menus and actions. Every page uses these, built from the Space's rows
/// (``SpaceSidebarPreview``: the model's for the shown Space, the kept ones for the others), so
/// a page turning live when its Space is shown keeps the same rows and nothing reloads (#84).
/// Only the shown page takes clicks, so only its menus and moves can be used.
struct SidebarSections: View {
    let model: BrowserModel
    let data: SpaceSidebarPreview
    /// The floating footer's height, which the list leaves room for at its end.
    @Environment(\.sidebarFooterHeight) private var footerHeight

    /// Whether this is the shown Space's live page, whose rows drag and take drops (#77).
    private var isLive: Bool { data.space.id == model.space?.id }

    var body: some View {
        // A selected folder (a click or the keyboard) gets an outline; the tab showing keeps its fill.
        let selectedFolderID = isLive ? model.selectedFolderID : nil
        // The Space's name, between the favorites and its pinned tabs, styled like a tab (#171),
        // in the pinned tabs' section with no gap before them. There's no "Pinned"
        // heading: the Space's name is theirs.
        let isCollapsed = model.isPinnedCollapsed(data.space.id)
        Section {
            SpaceNameRow(model: model, space: data.space, canDelete: model.spaces.count > 1,
                         isCollapsed: isCollapsed, hasPinned: !data.pinnedTree.isEmpty)
                // With no Pinned rows on screen to drop into (none, or hidden), this row takes it.
                .pinDropTarget(model: model, isEnabled: (data.pinnedTree.isEmpty || isCollapsed) && data.space.id == model.space?.id)
            if !data.pinnedTree.isEmpty, !isCollapsed {
                PinnedLevel(model: model, nodes: data.pinnedTree, parent: nil, splitPanes: data.splitPanes,
                            selectedTabID: data.selectedTabID, selectedFolderID: selectedFolderID, isLive: isLive)
                    // On the pinned rows (it replaces their own identifiers), not the Space's name.
                    .accessibilityIdentifier("pinnedSection")
            } else if isCollapsed {
                // Hidden, all but the tabs showing or loaded, as in Arc.
                KeptPinnedTabs(model: model, nodes: data.pinnedTree, splitPanes: data.splitPanes,
                               selectedTabID: data.selectedTabID, isLive: isLive)
            }
            // In the same section as the pinned tabs: the list puts a wide gap between sections,
            // and New Tab's row draws the hairline and room between the groups itself.
            SidebarNewTabRow(model: model)
            // As pinned nodes, so one reorder container moves rows between the sections (#77).
            let rowTabs = data.rows.map(leader(of:))
            ForEach(rowTabs) { tab in
                SidebarTabRow(model: model, tab: tab, panes: data.splitPanes[tab.id],
                              isSelected: data.holdsSelection(tab.id))
                    .tag(PinnedItem.tab(tab.id))
                    .sidebarDraggable(.tab(tab.id), isEnabled: isLive) { model.dragAddress(for: tab.id) }
                    .sidebarRowDropTarget(model: model, collection: .tabs, item: .tab(tab.id), isEnabled: isLive)
                    .sidebarMoveActions(model: model, item: .tab(tab.id))
            }
            // Rows drag between Pinned, folders, the tabs section, and Favorites (#77).
            .sidebarDropTarget(model: model, collection: .tabs, items: rowTabs.map { .tab($0.id) }, isEnabled: isLive)
            // Room at the list's end for the floating footer, so the last rows scroll clear of it:
            // a row, not a bottom inset. An inset view was an accessibility element with no role
            // (the audit fails it), the Mac's list ignores `contentMargins`, and with safe-area
            // padding the list dropped out of the accessibility tree on a click in it
            // (`testSpaceNameHidesPinnedTabsAndOpensItsMenu`). A drop below the rows lands at the end.
            ForEach([SidebarFooterRoom.id], id: \.self) { _ in
                SidebarFooterRoom(height: footerHeight)
                    .moveDisabled(true)
            }
            .sidebarDropTarget(model: model, collection: .tabs, items: [], isEnabled: isLive)
        }
    }

    /// The tab a row stands for: a split's first tab in sidebar order.
    private func leader(of row: SpaceSidebarPreview.Row) -> AxoCore.Tab {
        switch row {
        case .tab(let tab): tab
        case .split(let leader, let panes): panes.first { $0.id == leader } ?? panes[0]
        }
    }
}
#endif


/// The Space's name, between the favorites and its pinned tabs, styled like a tab row: its icon
/// and name at a tab's size and height, with the rows' hover fill (#171). Under the pointer, as in
/// Arc, a caret takes the icon's place (``SpaceNameIcon``), pointing down while the pinned tabs show
/// and turning right as a click hides them, and a ••• button at the end opens the Space's menu. A click on the row hides or
/// shows the pinned tabs. It's a heading for VoiceOver, with the same as actions, and its context
/// menu offers the Space's actions, as its dot's does. It isn't selectable.
struct SpaceNameRow: View {
    let model: BrowserModel
    let space: Space
    /// Whether the Space can be deleted (it isn't the only one), from the parent, so a change to
    /// another Space doesn't redraw every page's row.
    let canDelete: Bool
    /// Whether the Space's pinned tabs are hidden.
    let isCollapsed: Bool
    /// Whether the Space has pinned tabs to hide.
    let hasPinned: Bool
    @State private var isOverContent = false
    /// The content starts partway through the icon, so the pointer over the icon's start, where
    /// the caret shows, is over the background alone.
    @State private var isOverBackground = false
    @State private var caret = SpaceCaret()
    #if os(macOS)
    @Environment(\.isFloatingSidebar) private var isFloatingSidebar
    #endif

    /// Whether the theme editor hangs from this row's ••• button: it's open for this Space from
    /// its name, and this is the sidebar on screen (the window's, or the floating card). The
    /// editor is Mac only.
    private var isEditingTheme: Bool {
        #if os(macOS)
        guard let editing = model.themeEditing else { return false }
        return editing.isOpen && editing.placement == .spaceName && editing.spaceID == space.id
            && isFloatingSidebar == model.isFloatingSidebarShown
        #else
        false
        #endif
    }

    /// What a click on the name does: hides or shows the pinned tabs, if there are any.
    private func toggle() {
        if hasPinned {
            model.togglePinnedCollapsed(space.id)
        } else {
            caret.toggleWhileEmpty()
        }
    }

    var body: some View {
        let isHovering = isOverContent || isOverBackground
        // The ••• stays while the editor hangs from it.
        let showsControls = isHovering || isEditingTheme
        let isClosed = caret.isClosed(hasPinned: hasPinned, isCollapsed: isCollapsed)
        HStack(spacing: 4) {
            Label {
                // The name is the row's element for VoiceOver and UI tests: a heading, as text.
                Text(space.name)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("spaceNameRow")
                    // A value replaces the text VoiceOver reads, so the name is the label too.
                    .accessibilityLabel(space.name)
                    .accessibilityValue(hasPinned && isCollapsed ? "Pinned tabs hidden" : "")
                    .accessibilityActions {
                        if hasPinned {
                            Button(isCollapsed ? "Show Pinned Tabs" : "Hide Pinned Tabs") {
                                model.togglePinnedCollapsed(space.id)
                            }
                        }
                    }
            } icon: {
                SpaceNameIcon(symbol: space.icon ?? "square.stack", showsCaret: isHovering, isClosed: isClosed)
            }
            .labelStyle(SidebarRowLabelStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { toggle() }

            // Always there, faded out until hovered: taking it away while its menu is open could
            // close the menu. VoiceOver users have the same items in the row's context menu.
            Menu {
                SpaceMenuItems(model: model, space: space, canDelete: canDelete, themePlacement: .spaceName)
            } label: {
                Image(axoSymbol: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    // The dots, not the button around them, line up with the titles' end.
                    .offset(x: SidebarCaret.optionsOffset)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Space options")
            .accessibilityLabel("Space Options")
            .accessibilityIdentifier("spaceOptionsButton")
            .opacity(showsControls ? 1 : 0)
            // The theme editor (#137), from this Space's name, hangs from the button clicked.
            .modifier(ThemeEditorPopover(model: model, isPresented: isEditingTheme))
        }
        .fontWeight(.medium)
        .frame(maxWidth: .infinity, minHeight: SidebarFill.rowContentHeight, alignment: .leading)
        .contentShape(.rect)
        .onHover { isOverContent = $0 }
        .onChange(of: hasPinned) { caret.pinnedCameOrWent() }
        .sidebarRowBackground(isSelected: false, isHovering: showsControls, onTap: toggle,
                              onHover: { isOverBackground = $0 })
        .contextMenu { SpaceMenuItems(model: model, space: space, canDelete: canDelete, themePlacement: .spaceName) }
    }
}

/// Which way the caret of a Space's name points. With tabs pinned it says whether they're hidden;
/// with none there's nothing to hide, and a click only turns it, as every click on the name does,
/// until a tab is pinned or the last one goes.
nonisolated struct SpaceCaret: Equatable {
    private var isClosedWhileEmpty = false

    func isClosed(hasPinned: Bool, isCollapsed: Bool) -> Bool {
        hasPinned ? isCollapsed : isClosedWhileEmpty
    }

    mutating func toggleWhileEmpty() { isClosedWhileEmpty.toggle() }

    /// The Space got its first pinned tab or lost its last: the caret starts again, open.
    mutating func pinnedCameOrWent() { isClosedWhileEmpty = false }
}

/// The icon of a Space's name: the Space's own, or, under the pointer, a caret that points down
/// while its pinned tabs show and turns to point right as they hide, as in Arc.
struct SpaceNameIcon: View {
    let symbol: String
    let showsCaret: Bool
    let isClosed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(axoSymbol: symbol)
                .opacity(showsCaret ? 0 : 1)
            Image(axoSymbol: "chevron.down")
                .font(.system(size: 13, weight: .semibold))
                .rotationEffect(.degrees(isClosed ? -90 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isClosed)
                .opacity(showsCaret ? 1 : 0)
        }
        // No wider than the icons' column, so the name never moves.
        .frame(width: SidebarRowLabelStyle.iconWidth, height: SidebarRowLabelStyle.iconWidth)
        .accessibilityHidden(true)
    }
}

/// A Space's actions, for its name's context menu and its ••• menu.
struct SpaceMenuItems: View {
    let model: BrowserModel
    let space: Space
    let canDelete: Bool
    /// Where Edit Theme… opens the editor: from the control the menu belongs to.
    var themePlacement: ThemeEditing.Placement = .sidebar

    var body: some View {
        // From the keyboard too (Full Keyboard Access), not only a click on the name.
        // The Library's board always shows them.
        if themePlacement != .board, space.id == model.space?.id, !model.pinnedTree.isEmpty {
            let isCollapsed = model.isPinnedCollapsed(space.id)
            Button(isCollapsed ? "Show Pinned Tabs" : "Hide Pinned Tabs") { model.togglePinnedCollapsed(space.id) }
            Divider()
        }
        Button("Rename…") { model.spaceToRename = space }
        Button("Edit Theme…") { model.beginEditingTheme(for: space.id, in: themePlacement) }
        Button("Delete Space…", role: .destructive) { model.spaceToDelete = space }
            .disabled(!canDelete)
    }
}

/// A hairline between the Space's pinned tabs and its other tabs, as in Arc, with room around it
/// so the two groups read apart. New Tab's row draws it at its top (``SidebarNewTabRow``): a row
/// of its own came out as tall as any row, since the list won't make rows shorter, and a section
/// break added more. Hidden from VoiceOver, whose headings and rows already tell the groups apart.
struct SidebarGroupDivider: View {
    /// The room the divider takes above New Tab's row, the hairline in its middle: Arc's gap
    /// between its pinned tabs and the others.
    static let height: CGFloat = 16

    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.12))
            .frame(height: 1)
            // From the icons' start to the titles' end.
            .padding(.leading, SidebarRowLabelStyle.leadingPadding)
            .padding(.trailing, SidebarRowLabelStyle.trailingPadding)
            .frame(height: Self.height)
            .accessibilityHidden(true)
    }
}

/// A sidebar row for a tab, or for a split view when the tab's split stands behind it (`panes`,
/// in pane order, from the Space's rows), with a
/// close (or, for a pinned tab, unload) button while the pointer is over it (#69), a spinner
/// while its page loads (#70), and dimmed while it has no live page (#72).
struct SidebarTabRow: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    /// The split's panes, in pane order, when the row stands for a split.
    var panes: [AxoCore.Tab]?
    /// Whether the row holds the selection, from the parent, so rows don't each read it.
    let isSelected: Bool
    @State private var isHovering = false
    /// The row's frame in the window, where its hover card goes (#76), kept outside SwiftUI's
    /// state so scrolling (every row's frame changing) redraws nothing.
    @State private var frame = TabPreviewFrame()

    /// What the button and the accessibility action are called. On a split row it closes the
    /// row's tab, the first pane, so it names it.
    private var closeTitle: String {
        let verb = tab.isPinned ? "Unload" : "Close"
        return panes == nil ? "\(verb) Tab" : "\(verb) \(TabRow.displayTitle(for: tab))"
    }

    var body: some View {
        HStack(spacing: 4) {
            content
                // On the row's own element, which VoiceOver focuses, and always there.
                .accessibilityActions {
                    if isAwayFromHome {
                        Button("Go to Pinned Page") { goHome() }
                    }
                    Button(closeTitle) { close() }
                    if media.hasSound {
                        Button(media.muteTitle) { toggleMute() }
                    }
                    if BrowserModel.usesDeviceInSiteSettings(media) {
                        Button("Site Settings") { Task { await model.showSiteSettings(forTabUsingDevices: rowTabIDs) } }
                    }
                    if problem != nil {
                        Button("Reload Page") { reloadStopped() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Double-clicking a tab's title names it (#80). Simultaneous, so the list's own
                // click still selects the row and a drag still drags it.
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    model.beginRenaming(tab.id)
                }, including: panes == nil && !isRenaming ? .all : .none)
            // Sound and devices sit where the close button appears (the Tab row states board):
            // the dot gives way to the close button, and the speaker, last, never moves, so the
            // pointer heading for it never lands on Close.
            if !media.capture.isEmpty, !isHovering {
                TabCaptureDot(media: media)
            }
            if isHovering {
                // A borderless button in a List row gets its click without selecting the row
                // first; the square is drawn in its label.
                Button { close() } label: {
                    TabRowCloseSquare(systemImage: tab.isPinned ? "minus" : "xmark")
                }
                .buttonStyle(.borderless)
                .help(closeTitle)
                .accessibilityLabel(closeTitle)
                // Shown only under the pointer; VoiceOver and the keyboard also get the row's
                // action, which is always there.
                .accessibilityIdentifier("tabRowCloseButton")
            }
            // A page that stopped working (#75): after the close button, so it never moves.
            if let problem {
                TabProblemButton(problem: problem) { reloadStopped() }
            }
            if media.hasSound {
                TabMuteButton(media: media) { toggleMute() }
            }
            // A pinned tab away from its pinned page shows it at a glance, as in Arc, with a
            // control that goes back (#73). Last in the row, so the close button appearing on
            // hover never moves it under the pointer.
            if isAwayFromHome {
                Button { goHome() } label: {
                    TabRowCloseSquare(systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .help("Go to Pinned Page")
                .accessibilityLabel("Go to Pinned Page")
                .accessibilityIdentifier("goToPinnedPageButton")
            }
        }
        // Thicker than the system's rows, as Dia's tabs are.
        .frame(minHeight: SidebarFill.rowContentHeight)
        // The whole row's width counts as over it, not just its icon and title, for every row
        // (hibernated ones included).
        .contentShape(.rect)
        .tabPreviewAnchor(frame)
        .onHover { hovering in
            isHovering = hovering
            // Resting the pointer shows the row's card beside the sidebar (#76).
            if hovering {
                model.beginTabPreview(rowTabIDs, anchor: frame.rect, edge: .trailing)
            } else {
                model.endTabPreview(rowTabIDs)
            }
        }
        // A row that goes (its tab closed) may never say the pointer left.
        .onDisappear { model.endTabPreview(rowTabIDs) }
        // Arc's soft highlight, in place of the list's own (``ListHighlightRemover``).
        // While a new tab is being chosen, New Tab's row is the active one.
        // While rows are chosen (#79), the chosen ones take the strong fill and the row showing
        // looks like any other unless it's chosen too, so the fill marks exactly what menus and
        // keys will act on.
        .sidebarRowBackground(isSelected: model.hasMultipleSelection ? isChosenWithOthers : isSelected && !model.isChoosingNewTab,
                              isHovering: isHovering)
        .accessibilityAddTraits(isChosenWithOthers ? .isSelected : [])
        #if os(macOS)
        // Says which tab a ⌘- or ⇧-click landed on (#79, `SidebarRowMarker`).
        .background { SidebarRowMarker(tabID: tab.id).accessibilityHidden(true) }
        #endif
        // Here rather than on the list's row, so the menu gets the sound it shows from the row,
        // which redraws when it changes. A row chosen with others gets the menu for all of them.
        .contextMenu {
            if isChosenWithOthers {
                SelectedTabsContextMenu(model: model)
            } else {
                TabContextMenu(model: model, tab: tab, media: media)
            }
        }
    }

    /// Whether the row's tab is being named in place (#80).
    private var isRenaming: Bool { panes == nil && model.renamingTabID == tab.id }

    /// Whether the row is one of several chosen together (#79). Reads only the chosen set, which
    /// changes rarely, so a row doesn't redraw for other rows' changes.
    private var isChosenWithOthers: Bool { model.multiSelection.contains(.tab(tab.id)) }

    @ViewBuilder
    private var content: some View {
        Group {
            if isRenaming {
                InlineTabNameField(model: model, tab: tab, favicon: model.favicon(for: tab))
            } else if let panes {
                SplitRow(panes: panes, favicon: model.favicon(for:),
                         isLoading: panes.contains { model.isTabLoading($0.id) },
                         // Dimmed only when every pane is unloaded.
                         isDimmed: panes.allSatisfy { model.isTabDimmed($0.id, isSelected: isSelected) },
                         media: media, problem: problem)
            } else {
                TabRow(tab: tab, favicon: model.favicon(for: tab),
                       isLoading: model.isTabLoading(tab.id), isDimmed: model.isTabDimmed(tab.id, isSelected: isSelected),
                       media: media, problem: problem)
            }
        }
        .labelStyle(SidebarRowLabelStyle())
    }

    /// The row's tabs: a split's panes, or the tab.
    private var rowTabIDs: [AxoCore.Tab.ID] { panes?.map(\.id) ?? model.muteTargets(for: tab.id) }

    /// What the row's pages play and use (#71, #74), for a split all its panes'.
    private var media: PageMedia { model.tabMedia(rowTabIDs) }

    private func toggleMute() { model.toggleMuted(rowTabIDs) }

    /// Whether the row's page (for a split, any pane's) stopped working (#75).
    private var problem: PageProblem? { model.tabProblem(rowTabIDs) }

    private func reloadStopped() { model.reloadStoppedPages(rowTabIDs) }

    /// Whether the row is a pinned tab away from its pinned page. A split row shows its panes
    /// instead.
    private var isAwayFromHome: Bool { panes == nil && tab.hasLeftHome }

    /// Goes back to the pinned page, as the context menu's Go to Pinned Page does.
    private func goHome() {
        Task { await model.goToPinnedHome(tab.id) }
    }

    /// Closes the tab, or unloads a pinned one, as its context menu does (for a split, the
    /// row's tab, whose pane leaves the split).
    private func close() {
        Task { await model.closeTab(tab.id, byPerson: true) }
    }
}

/// One split view in the sidebar: its tabs' icons and titles in pane order.
struct SplitRow: View {
    let panes: [AxoCore.Tab]
    let favicon: (AxoCore.Tab) -> PlatformImage?
    var isLoading = false
    var isDimmed = false
    var media = PageMedia()
    var problem: PageProblem?

    var body: some View {
        Label {
            Text(panes.map(TabRow.displayTitle(for:)).joined(separator: " | "))
                .foregroundStyle(isDimmed || problem != nil ? .secondary : .primary)
        } icon: {
            HStack(spacing: 2) {
                if isLoading {
                    TabRowSpinner()
                } else {
                    ForEach(panes) { pane in
                        if let image = favicon(pane) {
                            SiteIcon(image: image, side: 14)
                        } else {
                            Image(axoSymbol: "globe").font(.system(size: 11))
                        }
                    }
                }
            }
            .opacity(isDimmed || problem != nil ? TabRow.dimmedIconOpacity : 1)
            .accessibilityHidden(true)
        }
        .lineLimit(1)
        // Only when there's state to tell: a value replaces the text a row exposes.
        .modifier(StateValue(description: TabRow.stateDescription(isLoading: isLoading, isDimmed: isDimmed,
                                                                   media: media, problem: problem)))
        .accessibilityLabel("Split view: " + panes.map(TabRow.displayTitle(for:)).formatted(.list(type: .and)))
        .accessibilityCustomContent(Text("Addresses"), Text(verbatim: panes.map(\.url.absoluteString).formatted(.list(type: .and))))
        .accessibilityIdentifier("splitRow")
    }
}

/// The actions for a tab in the sidebar.
struct TabContextMenu: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    /// What the row's pages play, from the row, which redraws when it changes (a menu reading it
    /// itself can show it stale).
    var media = PageMedia()

    var body: some View {
        if media.hasSound || BrowserModel.usesDeviceInSiteSettings(media) {
            if media.hasSound {
                Button(media.muteTitle) { model.toggleMuted(model.muteTargets(for: tab.id)) }
            }
            // A page using the camera, microphone, screen, or location (#74): Site Settings,
            // where its access can be stopped.
            if BrowserModel.usesDeviceInSiteSettings(media) {
                Button("Site Settings…") { Task { await model.showSiteSettings(forTabUsingDevices: model.muteTargets(for: tab.id)) } }
            }
            Divider()
        }
        if let split = model.split(of: tab.id) {
            Button("Separate Split View") {
                model.selectSidebarItem(.tab(tab.id))
                Task { await model.separateSelectedSplit() }
            }
            Button(split.orientation == .horizontal ? "Stack Panes" : "Show Panes Side by Side") {
                model.selectSidebarItem(.tab(tab.id))
                Task { await model.toggleSplitOrientation() }
            }
            Divider()
        } else if model.canAddToSplit, let selected = model.selectedTabID, selected != tab.id {
            Button("Add to Split View") { Task { await model.addToSplit(tab.id) } }
            Divider()
        }
        Button("Rename Tab…") { model.beginRenaming(tab.id) }
        if tab.customTitle != nil {
            Button("Reset Name") { Task { await model.renameTab(tab.id, to: nil) } }
        }
        Divider()
        Button("Duplicate Tab") { Task { await model.duplicateTab(tab.id) } }
        Button("Copy Link") { model.copyLink(of: tab.id) }
        Button("Add to Favorites") { Task { await model.addToFavorites(tab.id) } }
        if model.canMoveToSpace(tab.id) {
            Menu("Move to Space") {
                MoveToSpaceItems(model: model, tabID: tab.id)
            }
        }
        Divider()
        if tab.isPinned {
            Button("Go to Pinned Page") { Task { await model.goToPinnedHome(tab.id) } }
                .disabled(!tab.hasLeftHome)
            Button("Pin This Page Instead") { Task { await model.makeCurrentPagePinnedHome(tab.id) } }
                .disabled(!tab.hasLeftHome)
            Button("Unpin Tab") { Task { await model.setPinned(false, tabID: tab.id) } }
            Divider()
            Button("Unload Tab") { Task { await model.closeTab(tab.id, byPerson: true) } }
        } else {
            Button("Pin Tab") { Task { await model.setPinned(true, tabID: tab.id) } }
            Divider()
            Button("Close Tab") { Task { await model.closeTab(tab.id, byPerson: true) } }
            Button("Close Other Tabs") { Task { await model.closeOtherTabs(than: tab.id) } }
                .disabled(model.otherUnpinnedTabs(than: tab.id).isEmpty)
            Button("Close Tabs Below") { Task { await model.closeTabs(below: tab.id) } }
                .disabled(model.unpinnedTabs(below: tab.id).isEmpty)
        }
        Divider()
        MoveToFolderMenu(model: model, item: .tab(tab.id), current: tab.isPinned ? tab.folderID : nil, excluding: [])
    }
}

/// The empty row at the end of a Space's list, as tall as the footer floating over it. An empty
/// group, so the list always has its caret column (``SidebarCaret``).
private struct SidebarFooterRoom: View {
    static let id = "sidebarFooterRoom"
    let height: CGFloat

    var body: some View {
        DisclosureGroup(isExpanded: .constant(false)) {
            EmptyView()
        } label: {
            Color.clear
                // The list adds its own room around a row's content.
                .frame(height: max(0, height - SidebarFill.listRowPadding))
                #if os(macOS)
                .background { SidebarCaretHider(isGone: true) }
                #endif
                .listRowBackground(Color.clear)
                .selectionDisabled()
                // SwiftUI gives an empty row an element even when it's hidden, so it says what it
                // is. (Never silence the row's AppKit views instead: the list reuses them, and the
                // next row to get them would be silent too.)
                .accessibilityElement()
                .accessibilityLabel("End of tabs")
        }
    }
}

/// The pinned tabs that stay in sight while their folder is collapsed or their Space hides its
/// pinned tabs: the tab showing and those with a loaded page
/// (``BrowserModel/staysWhenCollapsed(_:panes:selected:)``), without the folders they're in. They
/// drag like any row, but nothing drops between them, since their neighbors are hidden.
struct KeptPinnedTabs: View {
    let model: BrowserModel
    let nodes: [PinnedNode]
    var splitPanes: [AxoCore.Tab.ID: [AxoCore.Tab]] = [:]
    var selectedTabID: AxoCore.Tab.ID?
    var isLive = false

    static func tabs(in nodes: [PinnedNode], model: BrowserModel, splitPanes: [AxoCore.Tab.ID: [AxoCore.Tab]],
                     selectedTabID: AxoCore.Tab.ID?) -> [AxoCore.Tab] {
        PinnedNode.keptTabs(in: nodes) { model.staysWhenCollapsed($0, panes: splitPanes[$0.id], selected: selectedTabID) }
    }

    var body: some View {
        ForEach(Self.tabs(in: nodes, model: model, splitPanes: splitPanes, selectedTabID: selectedTabID)) { tab in
            SidebarTabRow(model: model, tab: tab, panes: splitPanes[tab.id],
                          isSelected: selectedTabID.map { id in
                              tab.id == id || splitPanes[tab.id]?.contains { $0.id == id } == true
                          } ?? false)
                .tag(PinnedItem.tab(tab.id))
                .sidebarDraggable(.tab(tab.id), isEnabled: isLive) { model.dragAddress(for: tab.id) }
                .sidebarMoveActions(model: model, item: .tab(tab.id))
        }
    }
}

/// What the sidebar list's asking to open or close a folder means for the folder. A collapsed one
/// that keeps tabs in sight (``KeptPinnedTabs``) is open as far as the list knows, so the list can
/// only ask to close it.
enum FolderDisclosure {
    /// Whether the folder should be expanded, or nil to leave it: a click on the (see-through)
    /// caret of a collapsed folder keeping tabs opens it, but the Left arrow, VoiceOver's collapse,
    /// and an ⌥-click on a folder around it, which closes every folder inside, change nothing.
    static func answer(to expanded: Bool, keepsTabs: Bool, isPlainClick: Bool) -> Bool? {
        guard keepsTabs else { return expanded }
        return !expanded && isPlainClick ? true : nil
    }

    static func answer(to expanded: Bool, keepsTabs: Bool) -> Bool? {
        #if os(macOS)
        let event = NSApp.currentEvent
        let isPlainClick = SidebarClick.isClick(event?.type) && event?.modifierFlags.contains(.option) == false
        #else
        let isPlainClick = true
        #endif
        return answer(to: expanded, keepsTabs: keepsTabs, isPlainClick: isPlainClick)
    }
}

/// One level of the pinned section: folders (expandable) and pinned tabs, reorderable.
struct PinnedLevel: View {
    let model: BrowserModel
    let nodes: [PinnedNode]
    let parent: Folder.ID?
    /// Each split's panes, by the tab whose row stands for it.
    var splitPanes: [AxoCore.Tab.ID: [AxoCore.Tab]] = [:]
    /// The tab the page's Space shows, whose row (or split's row) holds the selection.
    var selectedTabID: AxoCore.Tab.ID?
    /// The selected folder, outlined while the tab showing keeps its fill.
    var selectedFolderID: Folder.ID?
    /// Whether this is the shown Space's live page, whose rows drag and take drops (#77).
    var isLive = false

    /// Whether `tab`'s row holds the selection: it's the selected tab, or its split has it.
    private func holdsSelection(_ tab: AxoCore.Tab, _ selected: AxoCore.Tab.ID) -> Bool {
        tab.id == selected || splitPanes[tab.id]?.contains { $0.id == selected } == true
    }

    var body: some View {
        ForEach(nodes) { node in
            switch node {
            case .tab(let tab):
                SidebarTabRow(model: model, tab: tab, panes: splitPanes[tab.id],
                              isSelected: selectedTabID.map { holdsSelection(tab, $0) } ?? false)
                    .tag(PinnedItem.tab(tab.id))
                    .sidebarDraggable(.tab(tab.id), isEnabled: isLive) { model.dragAddress(for: tab.id) }
                    .sidebarRowDropTarget(model: model, collection: .pinned(parent), item: .tab(tab.id), isEnabled: isLive)
                    .sidebarMoveActions(model: model, item: .tab(tab.id))
            case .folder(let folder, let children):
                // A collapsed folder keeps the tabs showing or loaded under it, as in Arc, so the
                // list has it open while there are any; its icon says which it is.
                let keepsTabs = !folder.isExpanded && !KeptPinnedTabs.tabs(
                    in: children, model: model, splitPanes: splitPanes, selectedTabID: selectedTabID).isEmpty
                DisclosureGroup(isExpanded: Binding(
                    get: { folder.isExpanded || keepsTabs },
                    set: { expanded in
                        guard let expanded = FolderDisclosure.answer(to: expanded, keepsTabs: keepsTabs) else { return }
                        Task { await model.setFolderExpanded(expanded, id: folder.id) }
                    }
                )) {
                    if folder.isExpanded {
                        // Type-erased because the view contains itself.
                        AnyView(PinnedLevel(model: model, nodes: children, parent: folder.id, splitPanes: splitPanes,
                                            selectedTabID: selectedTabID, selectedFolderID: selectedFolderID, isLive: isLive))
                    } else {
                        KeptPinnedTabs(model: model, nodes: children, splitPanes: splitPanes,
                                       selectedTabID: selectedTabID, isLive: isLive)
                    }
                } label: {
                    FolderRowLabel(folder: folder, isSelected: selectedFolderID == folder.id,
                                   rename: model.renamingFolderID == folder.id ? { name in
                                       Task { await model.endRenamingFolder(folder.id, saving: name) }
                                   } : nil)
                        // A click anywhere on the row opens or closes it, as in Arc, not only on
                        // the chevron. Alongside the list's own click, which still selects the
                        // folder so the Tabs menu's folder commands apply to it; a drag moves
                        // more than a tap allows, so dragging a folder never toggles it.
                        .simultaneousGesture(TapGesture().onEnded {
                            guard isLive, model.renamingFolderID != folder.id else { return }
                            Task { await model.toggleFolderExpanded(folder.id) }
                        })
                        // A double-click names it, as a tab's does; its two clicks open and
                        // close it again on the way, so it ends as it was.
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            guard isLive else { return }
                            model.beginRenamingFolder(folder.id)
                        }, including: model.renamingFolderID == folder.id ? .none : .all)
                        .modifier(FolderRowAccessibility(
                            model: model, folder: folder, isRenaming: model.renamingFolderID == folder.id,
                            // VoiceOver calls a collapsed folder that keeps tabs in sight expanded,
                            // as the list does, so its value says it isn't.
                            value: (children.count == 1 ? "1 item" : "\(children.count) items")
                                + (keepsTabs ? ", collapsed" : "")))
                        .tag(PinnedItem.folder(folder.id))
                        .sidebarDraggable(.folder(folder.id), isEnabled: isLive)
                        .contextMenu { FolderContextMenu(model: model, folder: folder) }
                        .folderDropTarget(model: model, folder: folder)
                }
            }
        }
        // Rows drag between Pinned, folders, the tabs section, and Favorites (#77).
        .sidebarDropTarget(model: model, collection: .pinned(parent), items: nodes.map(\.item), isEnabled: isLive)
    }
}

/// A folder row's name, value, and actions for VoiceOver, while it isn't being renamed. Its name
/// is the label, so the value can add the item count. While it's renamed they're left off, as a
/// tab row's are: on the row they'd make the name field part of one static element, with no field
/// for VoiceOver (or UI tests) to reach. A disclosure group's label is still one element in the
/// list, so the field shows as static text there, with its label and the name typed as its value.
struct FolderRowAccessibility: ViewModifier {
    let model: BrowserModel
    let folder: Folder
    let isRenaming: Bool
    let value: String

    func body(content: Content) -> some View {
        if isRenaming {
            content
        } else {
            content
                .accessibilityLabel(folder.name)
                .accessibilityValue(value)
                .accessibilityAction(named: folder.isExpanded ? "Collapse" : "Expand") {
                    Task { await model.setFolderExpanded(!folder.isExpanded, id: folder.id) }
                }
                .sidebarMoveActions(model: model, item: .folder(folder.id))
                .accessibilityIdentifier("folderRow")
        }
    }
}

/// A folder's row: its icon (an open folder while it is open) and its name in semibold, as
/// Arc draws folders, with the rows' soft fill under the pointer and an outline while it's
/// selected (a click or the keyboard), so the strong fill always marks the page on screen.
struct FolderRowLabel: View {
    let folder: Folder
    let isSelected: Bool
    /// While the folder is being renamed in place, ends it with the name typed (nil cancels);
    /// its name is then a field.
    var rename: ((String?) -> Void)?
    @State private var isHovering = false

    var body: some View {
        Group {
            #if os(macOS)
            if let rename {
                InlineNameField("Folder Name", text: folder.name, identifier: "folderNameField", onEnd: rename) { icon }
            } else {
                label
            }
            #else
            label
            #endif
        }
            .labelStyle(SidebarRowLabelStyle())
            .fontWeight(.semibold)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: SidebarFill.rowContentHeight, alignment: .leading)
            .contentShape(.rect)
            .onHover { isHovering = $0 }
            #if os(macOS)
            .background { SidebarCaretHider().accessibilityHidden(true) }
            #endif
            .sidebarRowBackground(isSelected: false, isHovering: isHovering, isOutlined: isSelected)
    }

    private var label: some View {
        Label { Text(folder.name) } icon: { icon }
    }

    private var icon: some View {
        // Opal draws outlines only, so an open folder is its open folder, not an unfilled one.
        Group {
            if folder.isExpanded { Image(opal: .openFolder) } else { Image(axoSymbol: "folder") }
        }
        // No wider than the icons' column, or its title would start right of the others.
        .frame(width: SidebarRowLabelStyle.iconWidth)
    }
}

/// The actions for a folder in the sidebar.
struct FolderContextMenu: View {
    let model: BrowserModel
    let folder: Folder

    var body: some View {
        Button("New Folder Inside…") { model.namingRequest = .newFolder(parent: folder.id, moving: nil) }
        Button("Rename…") { model.beginRenamingFolder(folder.id) }
        MoveToFolderMenu(
            model: model,
            item: .folder(folder.id),
            current: folder.parentID,
            excluding: PinnedNode.folderAndDescendants(folder.id, in: model.pinnedTree)
        )
        Divider()
        Button("Delete Folder") { Task { await model.deleteFolder(folder.id) } }
            .help("Delete the folder and move what's inside it up a level")
    }
}

/// "Move to Folder" with every folder (by its path), the top level, and a new folder.
struct MoveToFolderMenu: View {
    let model: BrowserModel
    let item: PinnedItem
    /// The folder the item is in now, if any.
    let current: Folder.ID?
    /// Folders the item can't move into, such as a folder itself and its subfolders.
    let excluding: Set<Folder.ID>

    var body: some View {
        Menu("Move to Folder") {
            if current != nil {
                Button("Pinned (No Folder)") { Task { await model.move(item, toFolder: nil) } }
                Divider()
            }
            // Each folder by its path ("Work › Drafts"), which VoiceOver reads too.
            ForEach(PinnedNode.flattenedFolders(model.pinnedTree), id: \.folder.id) { entry in
                Button(entry.path) {
                    Task { await model.move(item, toFolder: entry.folder.id) }
                }
                .disabled(entry.folder.id == current || excluding.contains(entry.folder.id))
            }
            Divider()
            Button("New Folder…") { model.namingRequest = .newFolder(parent: nil, moving: item) }
        }
    }
}

extension View {
    /// VoiceOver actions to move a sidebar row up or down within its level, the equivalent of
    /// dragging it. Selecting the row first makes the model's move commands act on it.
    func sidebarMoveActions(model: BrowserModel, item: PinnedItem) -> some View {
        accessibilityAction(named: "Move Up") {
            model.selectSidebarItem(item)
            Task { await model.moveSelectedItem(by: -1) }
        }
        .accessibilityAction(named: "Move Down") {
            model.selectSidebarItem(item)
            Task { await model.moveSelectedItem(by: 1) }
        }
    }
}

/// One tab in the sidebar: the site's icon (or a globe) and the page title.
struct TabRow: View {
    let tab: AxoCore.Tab
    let favicon: PlatformImage?
    /// Whether its page is loading: a spinner takes the icon's place.
    var isLoading = false
    /// Whether it has no live page: the icon fades and the title turns secondary, which keeps
    /// it readable in light and dark mode.
    var isDimmed = false
    /// What its page plays and uses (#71, #74), for its accessibility value; the row's speaker
    /// and dot show it.
    var media = PageMedia()
    /// Why its page stopped working (#75): the row dims like an unloaded one, and its warning
    /// says why.
    var problem: PageProblem?

    /// How faded a dimmed row's icon is.
    static let dimmedIconOpacity = 0.5

    var body: some View {
        Label {
            Text(Self.displayTitle(for: tab))
                .foregroundStyle(isDimmed || problem != nil ? .secondary : .primary)
        } icon: {
            Group {
                if isLoading {
                    TabRowSpinner()
                } else if let favicon {
                    SiteIcon(image: favicon)
                } else {
                    Image(axoSymbol: "globe")
                }
            }
            .opacity(isDimmed || problem != nil ? Self.dimmedIconOpacity : 1)
            .accessibilityHidden(true)
        }
        .lineLimit(1)
        // The address for VoiceOver, which the hover card (#76) shows on screen, and a pinned tab's
        // pinned page (#73), which the tooltip told before.
        .accessibilityCustomContent(Text("Address"), Text(verbatim: tab.url.absoluteString))
        .modifier(PinnedPageContent(tab: tab))
        // The title is the label, so a value can add state without replacing it.
        .accessibilityLabel(Self.displayTitle(for: tab))
        .accessibilityHint(Self.pageTitleHint(for: tab).map { Text(verbatim: $0) } ?? Text(""))
        .accessibilityValue(Self.stateDescription(
            isLoading: isLoading, isDimmed: isDimmed, isAwayFromHome: tab.hasLeftHome, media: media,
            problem: problem))
        .accessibilityIdentifier("tabRow")
    }

    /// The row's state for VoiceOver: "Page stopped working" or "Page isn't responding",
    /// "Loading", "Unloaded", "Away from pinned page", "Playing audio" or "Muted", and the devices
    /// it uses, as they apply.
    static func stateDescription(isLoading: Bool, isDimmed: Bool, isAwayFromHome: Bool = false,
                                 media: PageMedia = PageMedia(), problem: PageProblem? = nil) -> String {
        ([problem?.rowDescription, isLoading ? "Loading" : nil, isDimmed ? "Unloaded" : nil,
          isAwayFromHome ? "Away from pinned page" : nil]
            .compactMap(\.self) + media.stateDescription)
            .joined(separator: ", ")
    }

    /// For a pinned tab away from its pinned page (#73), that page, for its hover card (#76);
    /// nil otherwise.
    static func pinnedPageNote(for tab: AxoCore.Tab) -> String? {
        guard tab.hasLeftHome, let home = tab.homeURL else { return nil }
        // The site, or for a page without one (a data: page holds a whole file), the start of
        // its address.
        let page = home.host() ?? String(home.absoluteString.prefix(80))
        return "Pinned page: \(page)"
    }

    /// The tab's own name (#80), or its page's title.
    static func displayTitle(for tab: AxoCore.Tab) -> String {
        tab.customTitle ?? pageTitle(for: tab)
    }

    /// The page title, or the host (or full URL) for pages without one.
    static func pageTitle(for tab: AxoCore.Tab) -> String {
        if !tab.title.isEmpty { return tab.title }
        return tab.url.host() ?? tab.url.absoluteString
    }

    /// For a tab with a name of its own (#80), its page's title, which VoiceOver gives as the
    /// row's hint; nil otherwise.
    static func pageTitleHint(for tab: AxoCore.Tab) -> String? {
        tab.customTitle == nil ? nil : "Page title: \(pageTitle(for: tab))"
    }
}

/// The small spinner a row shows in place of its icon while its page loads, as Arc does.
struct TabRowSpinner: View {
    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .frame(width: 16, height: 16)
    }
}

/// The row's close button's face: a small square with rounded corners, like an app icon, a
/// surface half a level above the row it's on, and a whole level under the pointer
/// (``SidebarFill/buttonStep(isHovering:)``). On the selected row, whose color is known (white, or
/// dark), it's a light wash of the text's color instead, since levels may go the row's own way.
struct TabRowCloseSquare: View {
    let systemImage: String
    @State private var isHovering = false
    @Environment(\.surfaceLevel) private var rowLevel
    @Environment(\.isOnActiveSurface) private var isOnActiveSurface

    var body: some View {
        Image(axoSymbol: systemImage)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .background {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                if isOnActiveSurface {
                    shape.fill(.primary.opacity(isHovering ? 0.16 : 0.08))
                } else {
                    SurfaceFill(shape: shape, level: rowLevel + SidebarFill.buttonStep(isHovering: isHovering), over: rowLevel)
                }
            }
            .contentShape(.rect(cornerRadius: 5, style: .continuous))
            .onHover { isHovering = $0 }
    }
}

/// Adds a row's state as its accessibility value, but only when there's some: an empty value
/// would still replace the text the row exposes.
private struct StateValue: ViewModifier {
    let description: String

    func body(content: Content) -> some View {
        if description.isEmpty {
            content
        } else {
            content.accessibilityValue(description)
        }
    }
}

extension EnvironmentValues {
    /// The sidebar's floating footer's height, which its lists leave room for and fade under.
    @Entry var sidebarFooterHeight: CGFloat = 0
}
