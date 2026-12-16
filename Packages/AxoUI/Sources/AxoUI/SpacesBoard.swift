import AxoCore
import AxoWeb
import SwiftUI

/// Where the Spaces board's columns go while one is dragged: the dragged one follows the pointer,
/// and the others close up behind it and open a gap where it would land.
nonisolated struct BoardReorder: Equatable {
    /// The dragged column's place, and how many there are.
    let index: Int
    let count: Int
    /// From one column's start to the next one's.
    let step: CGFloat
    /// How far the pointer moved it.
    var translation: CGFloat = 0

    /// The place it would land in: the nearest one.
    var target: Int {
        guard step > 0, count > 0 else { return index }
        return min(max(index + Int((translation / step).rounded()), 0), count - 1)
    }

    /// How far the column at `other` is moved.
    func offset(of other: Int) -> CGFloat {
        if other == index { return translation }
        if other > index, other <= target { return -step }
        if other < index, other >= target { return step }
        return 0
    }
}

extension BrowserModel {
    /// Every Space's rows for the Library's board, in order: the shown Space's live ones, and
    /// the others' kept ones.
    var boardRows: [(space: Space, rows: SpaceSidebarPreview?)] {
        spaces.map { ($0, $0.id == space?.id ? shownSpaceRows : spacePreviews[$0.id]) }
    }

    /// A Space's theme as the board draws it: the editor's draft while it's being edited.
    func boardTheme(of space: Space) -> SpaceTheme? {
        if let editing = themeEditing, editing.spaceID == space.id { return editing.draft }
        return space.theme
    }

    /// Goes to a tab from the board, in its own Space, closing the Library.
    func openFromBoard(_ tabID: AxoCore.Tab.ID, in spaceID: Space.ID) async {
        if space?.id != spaceID {
            // The Space opens on it, not on the tab it showed last.
            let last = selectedTabBySpace[spaceID]
            selectedTabBySpace[spaceID] = tabID
            await selectSpace(spaceID)
            guard space?.id == spaceID else {
                selectedTabBySpace[spaceID] = last
                return
            }
        }
        // Closed meanwhile: the Space shows what it shows.
        if selectedTabID != tabID, tabs.contains(where: { $0.id == tabID }) { select(tabID) }
        hideLibrary()
        focusPage()
    }

    /// Goes to a Space from the board, closing the Library.
    func openFromBoard(_ spaceID: Space.ID) async {
        await selectSpace(spaceID)
        guard space?.id == spaceID else { return }
        hideLibrary()
        focusPage()
    }

    /// Moves a Space to `index` in the order at once, so a dropped column lands where it was
    /// dropped, and saves it.
    ///
    /// - Returns: The saving, or nil if the Space is there already.
    @discardableResult
    func moveSpace(_ spaceID: Space.ID, to index: Int) -> Task<Void, Never>? {
        guard let from = spaces.firstIndex(where: { $0.id == spaceID }) else { return nil }
        let index = min(max(index, 0), spaces.count - 1)
        guard index != from else { return nil }
        var moved = spaces
        let space = moved.remove(at: from)
        moved.insert(space, at: index)
        spaces = moved
        announce("Moved \(space.name) to position \(index + 1) of \(moved.count)")
        let anchor = index > 0 ? moved[index - 1].id : nil
        let last = spaceMoveTask
        let task = Task {
            // One at a time, in order: each is placed after its neighbor as it was then.
            await last?.value
            await moveSpace(spaceID, after: anchor)
            // The saved order, also if saving failed.
            _ = try? await refreshSpaces()
        }
        spaceMoveTask = task
        return task
    }
}

// Mac only; iPhone and iPad have their own chrome.
#if os(macOS)
/// The Library's Spaces board: every Space as a column in its own colors, with its pinned tabs
/// and tabs. A click on a tab goes to it, a click on a name to its Space; a column drags by its
/// handle to another place, and + makes a new Space.
struct SpacesBoard: View {
    let model: BrowserModel
    @State private var drag: (id: Space.ID, reorder: BoardReorder)?
    @State private var profiles: [Profile] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let columnWidth: CGFloat = 250
    static let spacing: CGFloat = 12

    var body: some View {
        let columns = model.boardRows
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(Array(columns.enumerated()), id: \.element.space.id) { index, column in
                        let isDragged = drag?.id == column.space.id
                        SpaceColumn(model: model, space: column.space, rows: column.rows, index: index, count: columns.count,
                                    profiles: profiles, isDragged: isDragged, handle: handle(for: column.space.id, at: index, of: columns.count))
                            .frame(width: Self.columnWidth)
                            .offset(x: drag?.reorder.offset(of: index) ?? 0)
                            // The dragged one stays with the pointer; the others slide.
                            .animation(isDragged || reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: drag?.reorder.target)
                            .zIndex(isDragged ? 1 : 0)
                            .id(column.space.id)
                    }
                    Button { model.isCreatingSpace = true } label: { Label("New Space", axoSymbol: "plus") }
                        .modifier(SidebarGlassButtonStyle())
                        .help("New Space")
                        .accessibilityLabel("New Space")
                        .accessibilityIdentifier("boardNewSpaceButton")
                }
                .padding(.vertical, 8)
                .padding(.trailing, 16)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onAppear { if let id = model.space?.id { scroller.scrollTo(id, anchor: .center) } }
        }
        .task(id: model.spaces.map(\.profileID)) { profiles = await model.profiles() }
        // The other Spaces' rows, in case something changed them meanwhile.
        .task { await model.loadSpacePreviews() }
        // Nothing here takes typing, and what's covered mustn't.
        .onChange(of: model.library.isOpen, initial: true) {
            if model.library.isOpen { NSApp.keyWindowUnderCommandBar?.makeFirstResponder(nil) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
        .accessibilityIdentifier("spacesBoard")
    }

    private func handle(for id: Space.ID, at index: Int, of count: Int) -> some Gesture {
        // In the window's coordinates: the handle moves with its column.
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                var reorder = drag?.id == id ? drag!.reorder
                    : BoardReorder(index: index, count: count, step: Self.columnWidth + Self.spacing)
                reorder.translation = value.translation.width
                drag = (id, reorder)
            }
            .onEnded { _ in
                guard let reorder = drag?.reorder else { return }
                // The columns take their new places and lose their offsets together, so only the
                // dragged one moves, the rest of the way into its gap.
                withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0)) {
                    drag = nil
                    model.moveSpace(id, to: reorder.target)
                }
            }
    }
}

/// One Space on the board.
private struct SpaceColumn<Handle: Gesture>: View {
    let model: BrowserModel
    let space: Space
    let rows: SpaceSidebarPreview?
    let index: Int
    let count: Int
    let profiles: [Profile]
    let isDragged: Bool
    let handle: Handle
    /// Folders opened or closed here, apart from the sidebar's own.
    @State private var toggledFolders: Set<Folder.ID> = []
    @Environment(\.windowColorScheme) private var windowColorScheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var isShown: Bool { space.id == model.space?.id }

    var body: some View {
        let systemIsDark = (windowColorScheme ?? colorScheme) == .dark
        // Solid: the column lies on the window's theme, whose colors would show through.
        let theme = model.boardTheme(of: space)?.resolved(
            systemIsDark: systemIsDark, reduceTransparency: true, increaseContrast: contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 0) {
            header
            list
            footer
        }
        .modifier(SidebarIconColor(model: model, space: space))
        .background {
            ZStack {
                if let theme {
                    ThemeMesh(theme: theme)
                    if theme.grainOpacity > 0 {
                        Image(decorative: ThemeGrain.image, scale: 2)
                            .resizable(resizingMode: .tile)
                            .blendMode(.overlay)
                            .opacity(theme.grainOpacity)
                    }
                } else {
                    Color(nsColor: .windowBackgroundColor)
                }
            }
            .compositingGroup()
            .clipShape(shape)
            .shadow(color: .black.opacity(isDragged ? 0.35 : 0.15), radius: isDragged ? 14 : 4, y: isDragged ? 6 : 1)
            .accessibilityHidden(true)
        }
        // An edge, so the shown Space's column shows on its own colors.
        .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.12)).allowsHitTesting(false) }
        .environment(\.surfaceTone, SurfaceTone(theme: theme, systemIsDark: systemIsDark, increaseContrast: contrast == .increased))
        .environment(\.colorScheme, theme.map { $0.isDark ? .dark : .light } ?? (systemIsDark ? .dark : .light))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(space.name), Space \(index + 1) of \(count)")
        .accessibilityIdentifier("spaceColumn")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { Task { await model.openFromBoard(space.id) } } label: {
                HStack(spacing: 10) {
                    Image(axoSymbol: space.icon ?? "square.stack").modifier(BoardIconColor()).frame(width: 16)
                    Text(space.name).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Go to \(space.name)")
            .accessibilityLabel("Go to \(space.name)")
            .accessibilityValue(isShown ? "Current Space" : "")
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .accessibilityIdentifier("boardSpaceButton")
            .accessibilityActions { moves }

            profileMenu
            Button { model.beginEditingTheme(for: space.id, in: .board) } label: {
                Image(axoSymbol: "paintbrush").frame(width: 24, height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Edit Theme")
            .accessibilityLabel("Edit Theme")
            .accessibilityIdentifier("boardThemeButton")
            .modifier(ThemeEditorPopover(model: model, isPresented: isEditingTheme))
        }
        // In line with the rows' icons.
        .padding(.leading, SidebarFill.rowInset + SidebarFill.rowPadding)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    private var isEditingTheme: Bool {
        guard let editing = model.themeEditing else { return false }
        return editing.isOpen && editing.placement == .board && editing.spaceID == space.id
    }

    /// The Space's profile, whose logins and website data its tabs use, and the others to change it to.
    @ViewBuilder
    private var profileMenu: some View {
        if let profile = profiles.first(where: { $0.id == space.profileID }) {
            Menu {
                Picker("Profile", selection: Binding(
                    get: { space.profileID },
                    set: { id in Task { await model.moveSpace(space.id, toProfile: id) } }
                )) {
                    ForEach(profiles) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(profile.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background { SurfaceFill(shape: .capsule, level: SidebarFill.level(.tile), over: 0) }
                    .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(maxWidth: 90)
            .fixedSize(horizontal: true, vertical: false)
            .help("Profile: \(profile.name)")
            .accessibilityLabel("Profile")
            .accessibilityValue(profile.name)
            .accessibilityIdentifier("boardProfileMenu")
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let rows {
                    ForEach(flattened(rows.pinnedTree)) { item in
                        switch item.node {
                        case .tab(let tab):
                            row(tab, panes: rows.splitPanes[tab.id], rows: rows, depth: item.depth)
                        case .folder(let folder, _):
                            BoardFolderRow(folder: folder, isOpen: isOpen(folder), depth: item.depth) {
                                toggledFolders.formSymmetricDifference([folder.id])
                            }
                        }
                    }
                    if !rows.pinnedTree.isEmpty, !rows.rows.isEmpty {
                        Rectangle()
                            .fill(.primary.opacity(0.12))
                            .frame(height: 1)
                            .padding(.horizontal, SidebarFill.rowPadding)
                            .frame(height: SidebarGroupDivider.height)
                            .accessibilityHidden(true)
                    }
                    ForEach(rows.rows) { item in
                        switch item {
                        case .tab(let tab): row(tab, panes: nil, rows: rows, depth: 0)
                        case .split(let leader, let panes):
                            if let tab = panes.first(where: { $0.id == leader }) { row(tab, panes: panes, rows: rows, depth: 0) }
                        }
                    }
                    if rows.pinnedTree.isEmpty, rows.rows.isEmpty {
                        Text("No Tabs").font(.callout).foregroundStyle(.secondary).padding(.top, 12)
                    }
                }
            }
            .padding(.horizontal, SidebarFill.rowInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
    }

    private func row(_ tab: AxoCore.Tab, panes: [AxoCore.Tab]?, rows: SpaceSidebarPreview, depth: Int) -> some View {
        BoardTabRow(model: model, tab: tab, panes: panes, isShowing: isShown && rows.holdsSelection(tab.id), depth: depth) {
            // A split opens on the pane that had the keyboard last, when that's one of its own.
            let pane = panes?.first { $0.id == rows.selectedTabID } ?? tab
            Task { await model.openFromBoard(pane.id, in: space.id) }
        }
    }

    private func isOpen(_ folder: Folder) -> Bool { folder.isExpanded != toggledFolders.contains(folder.id) }

    /// The pinned rows in sight, with how deep each is.
    private func flattened(_ nodes: [PinnedNode], depth: Int = 0) -> [BoardItem] {
        nodes.flatMap { node -> [BoardItem] in
            let item = BoardItem(node: node, depth: depth)
            guard case .folder(let folder, let children) = node, isOpen(folder) else { return [item] }
            return [item] + flattened(children, depth: depth + 1)
        }
    }

    private var footer: some View {
        HStack {
            Image(axoSymbol: "arrow.up.and.down.and.arrow.left.and.right")
                .frame(width: 28, height: 28)
                .contentShape(.rect)
                .gesture(handle)
                .help("Drag to reorder")
                // The menu's Move Left and Move Right do this without the pointer.
                .accessibilityHidden(true)
            Spacer()
            Menu {
                moves
                Divider()
                SpaceMenuItems(model: model, space: space, canDelete: count > 1, themePlacement: .board)
            } label: {
                Image(axoSymbol: "ellipsis").frame(width: 28, height: 28).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Space options")
            .accessibilityLabel("\(space.name) Options")
            .accessibilityIdentifier("boardOptionsButton")
        }
        .foregroundStyle(.secondary)
        .padding(6)
    }

    @ViewBuilder
    private var moves: some View {
        if index > 0 { Button("Move Left") { withAnimation { _ = model.moveSpace(space.id, to: index - 1) } } }
        if index < count - 1 { Button("Move Right") { withAnimation { _ = model.moveSpace(space.id, to: index + 1) } } }
    }
}

/// A pinned row on the board, and how many folders it's in.
private struct BoardItem: Identifiable {
    let node: PinnedNode
    let depth: Int
    var id: PinnedItem { node.id }
}

/// An icon in the Space's color, as in its sidebar.
private struct BoardIconColor: ViewModifier {
    @Environment(\.sidebarIconColor) private var color

    func body(content: Content) -> some View {
        content.foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint))
    }
}

/// A row on the board: an icon and a title, filled on hover.
private struct BoardRow<Icon: View>: View {
    let title: String
    var weight = Font.Weight.regular
    var isShowing = false
    let depth: Int
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 16, height: 16)
                Text(title).fontWeight(weight).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, SidebarFill.rowPadding + CGFloat(depth) * 16)
            .padding(.trailing, SidebarFill.rowPadding)
            .frame(height: 36)
            .background {
                if isShowing {
                    ActiveSurface(shape: shape)
                } else {
                    SurfaceFill(shape: shape, level: isHovering ? SidebarFill.level(.rowHover) : 0, over: 0)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// A tab, or a split's tabs, on the board.
private struct BoardTabRow: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    let panes: [AxoCore.Tab]?
    let isShowing: Bool
    let depth: Int
    let action: () -> Void

    var body: some View {
        let title = (panes ?? [tab]).map(TabRow.displayTitle(for:)).joined(separator: " | ")
        BoardRow(title: title, isShowing: isShowing, depth: depth, action: action) {
            if let favicon = model.favicon(for: tab) {
                SiteIcon(image: favicon)
            } else {
                Image(axoSymbol: "globe").modifier(BoardIconColor())
            }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isShowing ? .isSelected : [])
        .accessibilityIdentifier("boardTabRow")
    }
}

/// A folder on the board, which a click opens or closes there.
private struct BoardFolderRow: View {
    let folder: Folder
    let isOpen: Bool
    let depth: Int
    let action: () -> Void

    var body: some View {
        BoardRow(title: folder.name, weight: .semibold, depth: depth, action: action) {
            Group {
                if isOpen { Image(opal: .openFolder) } else { Image(axoSymbol: "folder") }
            }
            .modifier(BoardIconColor())
        }
        .accessibilityLabel(folder.name)
        .accessibilityValue(isOpen ? "Open folder" : "Closed folder")
        .accessibilityIdentifier("boardFolderRow")
    }
}
#endif
