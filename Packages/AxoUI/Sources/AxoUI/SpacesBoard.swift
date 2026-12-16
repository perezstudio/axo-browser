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

/// A drag of one of the board's columns. Only what moves reads it (``BoardColumnMotion``), so a
/// drag redraws no columns.
@Observable
final class BoardDrag {
    /// The column being dragged.
    private(set) var spaceID: Space.ID?
    private(set) var translation: CGFloat = 0
    /// The columns' order as the drag began, which it ends with if it changes.
    @ObservationIgnored private var order: [Space.ID] = []
    /// The Space whose drag was cancelled: the rest of that drag does nothing.
    @ObservationIgnored private var cancelledID: Space.ID?
    /// From one column's start to the next one's.
    let step: CGFloat

    init(step: CGFloat) { self.step = step }

    /// Follows the pointer, starting a drag if there's none.
    func move(_ id: Space.ID, by translation: CGFloat, in order: [Space.ID]) {
        guard cancelledID == nil, order.contains(id) else { return }
        if spaceID != id {
            spaceID = id
            self.order = order
        }
        self.translation = translation
    }

    /// Ends the drag, returning the place to move its Space to.
    func drop() -> (id: Space.ID, index: Int)? {
        defer { reset() }
        guard let spaceID, let reorder else { return nil }
        return (spaceID, reorder.target)
    }

    /// The Spaces changed: their places aren't the drag's anymore, so the columns go back and the
    /// rest of the drag does nothing.
    func ordersChanged(to order: [Space.ID]) {
        guard order != self.order else { return }
        cancel()
    }

    /// Puts the columns back; the rest of the drag does nothing. Esc closes the Library in the
    /// middle of one, and letting go as it slides away mustn't move the Space.
    func cancel() {
        guard let spaceID else { return }
        reset()
        cancelledID = spaceID
    }

    /// The gesture is over, however it ended.
    func gestureEnded() {
        reset()
        cancelledID = nil
    }

    /// A Space's handle is gone, and its gesture with it: no end is reported for one. The board
    /// has cancelled the drag already when the Space was deleted.
    func handleDisappeared(of id: Space.ID) {
        if spaceID == id || cancelledID == id { gestureEnded() }
    }

    private func reset() {
        if spaceID != nil { spaceID = nil }
        if translation != 0 { translation = 0 }
        order = []
    }

    private var reorder: BoardReorder? {
        guard let spaceID, let index = order.firstIndex(of: spaceID) else { return nil }
        return BoardReorder(index: index, count: order.count, step: step, translation: translation)
    }

    /// How far a Space's column is moved.
    func offset(of id: Space.ID) -> CGFloat {
        guard let reorder, let index = order.firstIndex(of: id) else { return 0 }
        return reorder.offset(of: index)
    }
}

extension BrowserModel {
    /// Every Space's rows for the Library's board, in order: the shown Space's live ones, and
    /// the others' kept ones.
    var boardRows: [(space: Space, rows: SpaceSidebarPreview?)] {
        spaces.map { ($0, $0.id == space?.id ? shownSpaceRows : spacePreviews[$0.id]) }
    }

    /// Whether the board's theme editor is open with its column gone: the Library closed or
    /// shows another section, or the Space was deleted.
    var hasLostBoardThemeEditor: Bool {
        guard let editing = themeEditing, editing.isOpen, editing.placement == .board else { return false }
        return !library.isOpen || library.section != .spaces || !spaces.contains { $0.id == editing.spaceID }
    }

    /// Closes the board's theme editor once its column is gone, as a click outside it does,
    /// keeping what the person chose.
    func closeLostBoardThemeEditor() {
        if hasLostBoardThemeEditor { closeThemeEditor(save: true) }
    }

    /// Goes to a tab from the board, in its own Space, closing the Library.
    func openFromBoard(_ tabID: AxoCore.Tab.ID, in spaceID: Space.ID) async {
        if space?.id != spaceID {
            // The Space opens on it, not on the tab it showed last, unless it was closed
            // meanwhile.
            let isThere = (try? await store.tabs(in: spaceID))?.contains { $0.id == tabID } ?? false
            let last = selectedTabBySpace[spaceID]
            if isThere { selectedTabBySpace[spaceID] = tabID }
            await selectSpace(spaceID)
            guard space?.id == spaceID else {
                selectedTabBySpace[spaceID] = last
                return
            }
        }
        if selectedTabID != tabID, tabs.contains(where: { $0.id == tabID }) { select(tabID) }
        hideLibrary()
        focusPage()
    }

    /// The pane a split's row opens from the board: the one that last had focus, as from the
    /// sidebar, or the row's own tab.
    func boardPane(of panes: [AxoCore.Tab], row: AxoCore.Tab) -> AxoCore.Tab {
        guard let splitID = row.splitID, let last = focusedPaneBySplit[splitID] else { return row }
        return panes.first { $0.id == last } ?? row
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
        spaceMoves = (spaceMoves.count + 1, moved.map(\.id))
        let task = Task {
            // One at a time, in order: each is placed after its neighbor as it was then.
            await last?.value
            await moveSpace(spaceID, after: anchor)
            spaceMoves.count -= 1
            // The saved order, also if saving failed. Until the last move is saved, reads keep
            // the order they come to.
            _ = try? await refreshSpaces()
        }
        spaceMoveTask = task
        return task
    }

    /// Spaces as read, in the order the moves still being saved come to.
    func inMovedOrder(_ fresh: [Space]) -> [Space] {
        spaceMoves.count > 0 ? Self.spaces(fresh, inOrder: spaceMoves.order) : fresh
    }

    /// `spaces` with those in `order` in that order, and any others where they are.
    static func spaces(_ spaces: [Space], inOrder order: [Space.ID]) -> [Space] {
        let known = order.compactMap { id in spaces.first { $0.id == id } }
        var next = known.makeIterator()
        let ids = Set(known.map(\.id))
        return spaces.map { ids.contains($0.id) ? next.next() ?? $0 : $0 }
    }
}

// Mac only; iPhone and iPad have their own chrome.
#if os(macOS)
/// The Library's Spaces board: every Space as a column in its own colors, with its pinned tabs
/// and tabs. A click on a tab goes to it, a click on a name to its Space; a tab drags to any place
/// in any column (``BoardTabDrag``), a column by its handle to another place, and + makes a new Space.
struct SpacesBoard: View {
    let model: BrowserModel
    @State private var drag = BoardDrag(step: Self.columnWidth + Self.spacing)
    @State private var tabDrag = BoardTabDrag()
    @State private var profiles: [Profile] = []

    static let columnWidth: CGFloat = 250
    static let spacing: CGFloat = 12

    var body: some View {
        let columns = model.boardRows
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(Array(columns.enumerated()), id: \.element.space.id) { index, column in
                        SpaceColumn(model: model, space: column.space, rows: column.rows, index: index, count: columns.count,
                                    profiles: profiles, drag: drag, tabDrag: tabDrag)
                            .frame(width: Self.columnWidth)
                            .modifier(BoardColumnMotion(drag: drag, spaceID: column.space.id))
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
            .modifier(BoardAutoScroll(drag: tabDrag, spaceID: nil))
            .onAppear { if let id = model.space?.id { scroller.scrollTo(id, anchor: .center) } }
        }
        .overlay(alignment: .topLeading) { BoardTabCopy(model: model, drag: tabDrag) }
        .coordinateSpace(.spacesBoard)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabDrag.boardWidth = $0 }
        // A moved tab's notice, with Undo: the page's own would be under the board.
        .overlay(alignment: .bottom) { NoticeView(model: model) }
        .onChange(of: model.spaces.map(\.id)) { _, order in drag.ordersChanged(to: order) }
        .task(id: model.spaces.map(\.profileID)) { profiles = await model.profiles() }
        // The other Spaces' rows, in case something changed them meanwhile.
        .task { await model.loadSpacePreviews() }
        // Nothing here takes typing, and what's covered mustn't.
        .onChange(of: model.library.isOpen, initial: true) {
            if model.library.isOpen { NSApp.keyWindowUnderCommandBar?.makeFirstResponder(nil) } else { drag.cancel(); tabDrag.cancel() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
        .accessibilityIdentifier("spacesBoard")
    }
}

/// Moves a column while one is dragged: the dragged one stays with the pointer, the others slide.
private struct BoardColumnMotion: ViewModifier {
    let drag: BoardDrag
    let spaceID: Space.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isDragged = drag.spaceID == spaceID
        let offset = drag.offset(of: spaceID)
        content
            .offset(x: offset)
            .animation(isDragged || reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: offset)
            .zIndex(isDragged ? 1 : 0)
    }
}

/// The handle a column is dragged by.
private struct BoardHandle: View {
    let model: BrowserModel
    let spaceID: Space.ID
    let drag: BoardDrag
    /// Goes back to false however the gesture ends, also when it's cancelled.
    @GestureState private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(axoSymbol: "arrow.up.and.down.and.arrow.left.and.right")
            .frame(width: 28, height: 28)
            .contentShape(.rect)
            // In the window's coordinates: the handle moves with its column.
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($isDragging) { _, isDragging, _ in isDragging = true }
                .onChanged { drag.move(spaceID, by: $0.translation.width, in: model.spaces.map(\.id)) }
                .onEnded { _ in
                    // The columns take their new places and lose their offsets together, so only
                    // the dragged one moves, the rest of the way into its gap.
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0)) {
                        if let drop = drag.drop() { model.moveSpace(drop.id, to: drop.index) }
                    }
                })
            .onChange(of: isDragging) { if !isDragging { drag.gestureEnded() } }
            .onDisappear { drag.handleDisappeared(of: spaceID) }
            .help("Drag to reorder")
            // The menu's Move Left and Move Right do this without the pointer.
            .accessibilityHidden(true)
    }
}

/// One Space on the board.
private struct SpaceColumn: View {
    let model: BrowserModel
    let space: Space
    let rows: SpaceSidebarPreview?
    let index: Int
    let count: Int
    let profiles: [Profile]
    let drag: BoardDrag
    let tabDrag: BoardTabDrag
    /// Folders opened or closed here, apart from the sidebar's own.
    @State private var toggledFolders: Set<Folder.ID> = []
    @Environment(\.windowColorScheme) private var windowColorScheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isShown: Bool { space.id == model.space?.id }

    var body: some View {
        let systemIsDark = (windowColorScheme ?? colorScheme) == .dark
        // Solid: the column lies on the window's theme, whose colors would show through.
        let theme = model.sidebarTheme(of: space)?.resolved(
            systemIsDark: systemIsDark, reduceTransparency: true, increaseContrast: contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isDragged = drag.spaceID == space.id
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
            .accessibilityLabel("Edit Theme of \(space.name)")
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
            .accessibilityLabel("Profile of \(space.name)")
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
                            .frame(height: BoardColumnLayout.dividerHeight)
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
            .overlay(alignment: .topLeading) { BoardDropMark(drag: tabDrag, spaceID: space.id) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .spacesBoard).minY } action: { tabDrag.setContentTop($0, of: space.id) }
            .padding(.horizontal, SidebarFill.rowInset)
            // A lazy stack gets an element of its own, which needs a name.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs in \(space.name)")
        }
        .scrollBounceBehavior(.basedOnSize)
        .modifier(BoardAutoScroll(drag: tabDrag, spaceID: space.id))
        .frame(maxHeight: .infinity)
        .onChange(of: layout, initial: true) { tabDrag.setLayout(layout) }
        .modifier(BoardTabDragging(model: model, spaceID: space.id, drag: tabDrag))
    }

    /// Its rows as drawn, for a tab dragged over them.
    private var layout: BoardColumnLayout {
        guard let rows else { return BoardColumnLayout(spaceID: space.id, rows: []) }
        let pinned = flattened(rows.pinnedTree).map { item in
            switch item.node {
            case .tab(let tab):
                BoardColumnLayout.Row(item: item.id, isPinned: true, parent: item.parent, depth: item.depth, isSplit: rows.splitPanes[tab.id] != nil)
            case .folder(let folder, _):
                BoardColumnLayout.Row(item: item.id, isPinned: true, parent: item.parent, depth: item.depth, isOpen: isOpen(folder))
            }
        }
        let tabs = rows.rows.map { BoardColumnLayout.Row(item: .tab($0.id), isSplit: rows.splitPanes[$0.id] != nil) }
        return BoardColumnLayout(spaceID: space.id, rows: pinned + tabs)
    }

    private func row(_ tab: AxoCore.Tab, panes: [AxoCore.Tab]?, rows: SpaceSidebarPreview, depth: Int) -> some View {
        BoardTabRow(model: model, tab: tab, panes: panes, isShowing: isShown && rows.holdsSelection(tab.id), depth: depth) {
            let pane = panes.map { model.boardPane(of: $0, row: tab) } ?? tab
            Task { await model.openFromBoard(pane.id, in: space.id) }
        }
        .modifier(BoardDraggedRow(drag: tabDrag, tabID: tab.id))
        // What a drag does, for the keyboard and VoiceOver.
        .contextMenu {
            if panes == nil, !model.spacesToMoveTabs(from: space).isEmpty {
                Menu("Move to Space") { MoveToSpaceItems(model: model, tabID: tab.id, boardSpace: space) }
            }
        }
    }

    private func isOpen(_ folder: Folder) -> Bool { folder.isExpanded != toggledFolders.contains(folder.id) }

    /// The pinned rows in sight, with how deep each is.
    private func flattened(_ nodes: [PinnedNode], in parent: Folder.ID? = nil, depth: Int = 0) -> [BoardItem] {
        nodes.flatMap { node -> [BoardItem] in
            let item = BoardItem(node: node, parent: parent, depth: depth)
            guard case .folder(let folder, let children) = node, isOpen(folder) else { return [item] }
            return [item] + flattened(children, in: folder.id, depth: depth + 1)
        }
    }

    private var footer: some View {
        HStack {
            BoardHandle(model: model, spaceID: space.id, drag: drag)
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

    private func move(to index: Int) {
        withAnimation(reduceMotion ? nil : .default) { _ = model.moveSpace(space.id, to: index) }
    }

    @ViewBuilder
    private var moves: some View {
        if index > 0 { Button("Move Left") { move(to: index - 1) } }
        if index < count - 1 { Button("Move Right") { move(to: index + 1) } }
    }
}

/// A pinned row on the board, and how many folders it's in.
private struct BoardItem: Identifiable {
    let node: PinnedNode
    let parent: Folder.ID?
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
            .frame(height: BoardColumnLayout.rowHeight)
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
        let addresses = (panes ?? [tab]).map(\.url.absoluteString)
        BoardRow(title: title, isShowing: isShowing, depth: depth, action: action) {
            if let favicon = model.favicon(for: tab) {
                SiteIcon(image: favicon)
            } else {
                Image(axoSymbol: "globe").modifier(BoardIconColor())
            }
        }
        // A long address (a `data:` page's) would fill the screen.
        .help(([title] + addresses.map { String($0.prefix(200)) }).joined(separator: "\n"))
        .accessibilityLabel(title)
        .accessibilityCustomContent(Text(panes == nil ? "Address" : "Addresses"), Text(verbatim: addresses.formatted(.list(type: .and))))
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
