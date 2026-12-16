import AxoCore
import AxoWeb
import SwiftUI

/// Where a tab dragged on the Spaces board would land, and how its column shows it.
nonisolated struct BoardDrop: Equatable {
    /// How the column shows the drop, in its list's content.
    enum Mark: Equatable {
        /// A line between rows, as deep as the row it goes beside.
        case line(y: CGFloat, depth: Int)
        /// The folder it goes in, the row starting at `y`.
        case folder(y: CGFloat, depth: Int)
    }

    let place: TabPlace
    let mark: Mark
}

/// The rows of one of the board's columns, top to bottom, for finding what's at a point: every
/// row is as tall, so nothing has to be measured.
nonisolated struct BoardColumnLayout: Equatable {
    struct Row: Equatable {
        let item: PinnedItem
        var isPinned = false
        /// The folder it's in.
        var parent: Folder.ID?
        var depth = 0
        /// For a folder, whether its rows show.
        var isOpen = false
        /// Whether it stands for a split, which stays in its Space.
        var isSplit = false
    }

    static let rowHeight: CGFloat = 36
    static let dividerHeight: CGFloat = 16

    let spaceID: Space.ID
    let rows: [Row]

    private var pinnedCount: Int { rows.prefix { $0.isPinned }.count }
    /// The hairline between the pinned rows and the tabs, when there are both.
    var hasDivider: Bool { pinnedCount > 0 && pinnedCount < rows.count }
    private var pinnedEnd: CGFloat { CGFloat(pinnedCount) * Self.rowHeight }
    private var tabsStart: CGFloat { pinnedEnd + (hasDivider ? Self.dividerHeight : 0) }
    private var end: CGFloat { tabsStart + CGFloat(rows.count - pinnedCount) * Self.rowHeight }

    /// Where the row at `index` starts.
    fileprivate func top(of index: Int) -> CGFloat {
        CGFloat(index) * Self.rowHeight + (index >= pinnedCount && hasDivider ? Self.dividerHeight : 0)
    }

    fileprivate func index(at y: CGFloat) -> Int? {
        rows.indices.first { (top(of: $0)..<top(of: $0) + Self.rowHeight).contains(y) }
    }

    /// The row at `y` in the list's content, if there's one.
    func row(at y: CGFloat) -> Row? { index(at: y).map { rows[$0] } }

    /// Where a tab dropped at `y` goes: beside the row there, in the middle of a folder's row
    /// into the folder, above the list to the start of the pinned tabs, and below it to the end
    /// of the tabs. Nil where it is already.
    func drop(at y: CGFloat, dragging tabID: AxoCore.Tab.ID) -> BoardDrop? {
        let dragged = PinnedItem.tab(tabID)
        let found: BoardDrop
        if y < 0 {
            found = BoardDrop(place: place(pinned: true, .start), mark: .line(y: 0, depth: 0))
        } else if y >= end {
            found = BoardDrop(place: place(pinned: false, .end), mark: .line(y: end, depth: 0))
        } else if let index = index(at: y) {
            let row = rows[index]
            let top = top(of: index)
            let fraction = (y - top) / Self.rowHeight
            if row.item == dragged { return nil }
            if case .folder(let folder) = row.item, fraction >= 0.25, fraction < 0.75 || row.isOpen {
                // Below the middle of an open folder: before its first row.
                let isFirst = fraction >= 0.75
                found = BoardDrop(
                    place: place(pinned: true, in: folder, isFirst ? .start : .end),
                    mark: isFirst ? .line(y: top + Self.rowHeight, depth: row.depth + 1) : .folder(y: top, depth: row.depth))
            } else if fraction < 0.5 {
                let previous = siblings(of: row, without: dragged).prefix { $0 != row.item }.last
                found = BoardDrop(place: place(pinned: row.isPinned, in: row.parent, previous.map { .after($0) } ?? .start),
                                  mark: .line(y: top, depth: row.depth))
            } else {
                found = BoardDrop(place: place(pinned: row.isPinned, in: row.parent, .after(row.item)),
                                  mark: .line(y: top + Self.rowHeight, depth: row.depth))
            }
        } else if y < pinnedEnd + Self.dividerHeight / 2 {
            found = BoardDrop(place: place(pinned: true, .end), mark: .line(y: pinnedEnd, depth: 0))
        } else {
            found = BoardDrop(place: place(pinned: false, .start), mark: .line(y: tabsStart, depth: 0))
        }
        return isThere(dragged, found.place) ? nil : found
    }

    private func place(pinned: Bool, in folder: Folder.ID? = nil, _ position: TabPlace.Position) -> TabPlace {
        TabPlace(spaceID: spaceID, isPinned: pinned, folderID: folder, position: position)
    }

    /// The rows beside `row`, itself included.
    private func siblings(of row: Row, without dragged: PinnedItem) -> [PinnedItem] {
        level(pinned: row.isPinned, parent: row.parent).filter { $0 != dragged }
    }

    private func level(pinned: Bool, parent: Folder.ID?) -> [PinnedItem] {
        rows.filter { $0.isPinned == pinned && $0.parent == parent }.map(\.item)
    }

    private func isThere(_ item: PinnedItem, _ place: TabPlace) -> Bool {
        let level = level(pinned: place.isPinned, parent: place.folderID)
        guard let index = level.firstIndex(of: item) else { return false }
        return switch place.position {
        case .start: index == 0
        case .end: index == level.count - 1
        case .after(let other): index > 0 && level[index - 1] == other
        }
    }
}

/// A tab being dragged on the Spaces board: what it is, where the pointer is, and where it would
/// land. The column each drop mark is in, the row dragged, and the copy under the pointer read it,
/// in views of their own, so a drag redraws no columns.
@Observable
final class BoardTabDrag {
    /// The tab dragged, as its row shows it.
    struct Item: Equatable {
        let id: AxoCore.Tab.ID
        let title: String
        let spaceID: Space.ID
        let isSplit: Bool
        /// From the row's corner to where it was taken.
        let grab: CGSize
    }

    /// One column on the board, in the board's coordinates.
    struct Column: Equatable {
        var layout: BoardColumnLayout
        /// Its list's visible part.
        var list = CGRect.zero
        /// Where its rows start, which scrolling moves.
        var contentTop: CGFloat = 0

        /// One whose rows aren't known yet: SwiftUI reports where a column is before them.
        static func empty(_ spaceID: Space.ID) -> Column { Column(layout: BoardColumnLayout(spaceID: spaceID, rows: [])) }
    }

    private(set) var item: Item?
    private(set) var location = CGPoint.zero
    private(set) var drop: BoardDrop?
    /// Which way the board scrolls for a pointer near its left or right edge: -1, 0, or 1.
    private(set) var boardScroll = 0
    /// Which way the list under the pointer scrolls, near its top or bottom.
    private(set) var listScroll = 0
    /// The Space whose list ``listScroll`` is for.
    private(set) var listScrollSpaceID: Space.ID?

    @ObservationIgnored private(set) var columns: [Space.ID: Column] = [:]
    @ObservationIgnored var boardWidth: CGFloat = 0
    /// The gesture going on does nothing more: it began on no tab, or was cancelled.
    @ObservationIgnored private var isIgnored = false
    /// The tab was let go and is moving to its place, which its copy waits for.
    @ObservationIgnored private var isLanding = false

    /// How near an edge the pointer scrolls.
    static let scrollEdge: CGFloat = 28

    // MARK: The columns

    func setLayout(_ layout: BoardColumnLayout) {
        columns[layout.spaceID, default: .empty(layout.spaceID)].layout = layout
        update()
    }

    func setList(_ list: CGRect, of spaceID: Space.ID) {
        columns[spaceID, default: .empty(spaceID)].list = list
        update()
    }

    func setContentTop(_ top: CGFloat, of spaceID: Space.ID) {
        columns[spaceID, default: .empty(spaceID)].contentTop = top
        update()
    }

    /// A column is gone, and a drag from it with it: no end is reported for one.
    func removeColumn(_ spaceID: Space.ID) {
        columns[spaceID] = nil
        if item?.spaceID == spaceID { gestureEnded() } else { update() }
    }

    // MARK: The drag

    /// Follows the pointer, starting a drag if the gesture began on a tab's row of `spaceID`.
    func move(from start: CGPoint, to location: CGPoint, in spaceID: Space.ID, title: (AxoCore.Tab.ID) -> String) {
        guard !isIgnored else { return }
        if item == nil || isLanding {
            guard let column = columns[spaceID], let row = column.layout.row(at: start.y - column.contentTop),
                  case .tab(let id) = row.item else {
                isIgnored = true
                return
            }
            isLanding = false
            let y = start.y - column.contentTop
            let top = column.layout.rowTop(at: y) ?? y
            item = Item(id: id, title: title(id), spaceID: spaceID, isSplit: row.isSplit,
                        grab: CGSize(width: start.x - column.list.minX - SidebarFill.rowInset, height: y - top))
        }
        self.location = location
        update()
    }

    /// Lets the tab go, returning where it goes. Its copy stays there until ``landed(_:)``.
    func release() -> (tab: Item, place: TabPlace)? {
        stopScrolling()
        guard !isIgnored, let item, let drop else {
            reset()
            return nil
        }
        isLanding = true
        return (item, drop.place)
    }

    /// The tab is in its place: its copy goes, unless another drag began meanwhile.
    func landed(_ item: Item) {
        if isLanding, self.item == item { reset() }
    }

    /// Puts the tab back; the rest of the gesture does nothing.
    func cancel() {
        guard item != nil, !isLanding else { return }
        reset()
        isIgnored = true
    }

    /// The gesture is over, however it ended.
    func gestureEnded() {
        isIgnored = false
        if !isLanding { reset() }
    }

    private func reset() {
        isLanding = false
        if item != nil { item = nil }
        if drop != nil { drop = nil }
        stopScrolling()
    }

    private func stopScrolling() {
        if boardScroll != 0 { boardScroll = 0 }
        if listScroll != 0 { listScroll = 0 }
        if listScrollSpaceID != nil { listScrollSpaceID = nil }
    }

    /// Where it would land now, also as columns scroll under a still pointer.
    private func update() {
        guard let item, !isLanding else { return }
        let column = columns.values.first { $0.list.width > 0 && ($0.list.minX..<$0.list.maxX).contains(location.x) }
        let new = column.flatMap { column -> BoardDrop? in
            // A split's tabs stay together, in their Space.
            if item.isSplit, column.layout.spaceID != item.spaceID { return nil }
            // Above the list, on the Space's name, is the start of the pinned tabs, and below
            // it the end of the tabs, wherever the list is scrolled.
            let y = if location.y < column.list.minY {
                -CGFloat(1)
            } else if location.y >= column.list.maxY {
                CGFloat.infinity
            } else {
                max(location.y - column.contentTop, 0)
            }
            return column.layout.drop(at: y, dragging: item.id)
        }
        if new != drop { drop = new }

        let board = boardWidth > 0 ? Self.direction(location.x, in: 0...boardWidth) : 0
        if board != boardScroll { boardScroll = board }
        let list = column.map { column in
            let range = column.list.minY...column.list.maxY
            return range.contains(location.y) ? Self.direction(location.y, in: range) : 0
        } ?? 0
        if list != listScroll { listScroll = list }
        let scrolled = list == 0 ? nil : column?.layout.spaceID
        if scrolled != listScrollSpaceID { listScrollSpaceID = scrolled }
    }

    private static func direction(_ point: CGFloat, in range: ClosedRange<CGFloat>) -> Int {
        if point < range.lowerBound + scrollEdge { return -1 }
        if point > range.upperBound - scrollEdge { return 1 }
        return 0
    }
}

extension BoardColumnLayout {
    /// Where the row at `y` starts.
    fileprivate func rowTop(at y: CGFloat) -> CGFloat? { index(at: y).map(top(of:)) }
}

extension BrowserModel {
    /// Moves a tab on the board, one move at a time with the sidebar's own drops.
    func moveBoardTab(_ tabID: AxoCore.Tab.ID, from spaceID: Space.ID, to place: TabPlace) async {
        let previous = sidebarMoveTask
        let task = Task { [weak self] in
            await previous?.value
            await self?.moveTab(tabID, from: spaceID, to: place)
        }
        sidebarMoveTask = task
        await task.value
    }

    /// Move to Space from a row on the board: to the end of the other Space's pinned tabs or tabs.
    func moveBoardTab(_ tabID: AxoCore.Tab.ID, from spaceID: Space.ID, toEndOf target: Space.ID) async {
        guard let tab = try? await store.tab(id: tabID) else { return }
        await moveBoardTab(tabID, from: spaceID, to: TabPlace(spaceID: target, isPinned: tab.isPinned))
    }
}

#if os(macOS)
/// The board's coordinates, which a drag on it is followed in.
extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    nonisolated static var spacesBoard: NamedCoordinateSpace { .named("spacesBoard") }
}

/// Lets a column's rows be dragged. On the list, not the rows: a long list lets go of a row
/// scrolled out of sight, and its gesture with it.
struct BoardTabDragging: ViewModifier {
    let model: BrowserModel
    let spaceID: Space.ID
    let drag: BoardTabDrag
    /// Goes back to false however the gesture ends, also when it's cancelled.
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        content
            // Before the rows' buttons, so letting go over the row a drag began on isn't a click.
            .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .spacesBoard)
                .updating($isDragging) { _, isDragging, _ in isDragging = true }
                .onChanged { drag.move(from: $0.startLocation, to: $0.location, in: spaceID, title: title(of:)) }
                .onEnded { _ in
                    guard let (tab, place) = drag.release() else { return }
                    Task {
                        await model.moveBoardTab(tab.id, from: tab.spaceID, to: place)
                        drag.landed(tab)
                    }
                })
            .onChange(of: isDragging) { if !isDragging { drag.gestureEnded() } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .spacesBoard) } action: { drag.setList($0, of: spaceID) }
            .onDisappear { drag.removeColumn(spaceID) }
    }

    private func title(of id: AxoCore.Tab.ID) -> String {
        let rows = model.boardRows.first { $0.space.id == spaceID }?.rows
        if let panes = rows?.splitPanes[id] { return panes.map(TabRow.displayTitle(for:)).joined(separator: " | ") }
        return model.boardTab(id, in: spaceID).map(TabRow.displayTitle(for:)) ?? ""
    }
}

extension BrowserModel {
    /// A tab with a row on the board.
    func boardTab(_ id: AxoCore.Tab.ID, in spaceID: Space.ID) -> AxoCore.Tab? {
        guard let rows = boardRows.first(where: { $0.space.id == spaceID })?.rows else { return nil }
        return PinnedNode.allTabs(in: rows.pinnedTree).first { $0.id == id } ?? rows.rows.lazy.compactMap { row in
            switch row {
            case .tab(let tab): tab.id == id ? tab : nil
            case .split(_, let panes): panes.first { $0.id == id }
            }
        }.first
    }
}

/// Shows where a dragged tab would land in a column.
struct BoardDropMark: View {
    let drag: BoardTabDrag
    let spaceID: Space.ID

    var body: some View {
        if let drop = drag.drop, drop.place.spaceID == spaceID {
            GeometryReader { proxy in
                switch drop.mark {
                case .line(let y, let depth):
                    let leading = inset(depth)
                    Capsule()
                        .fill(.tint)
                        .frame(width: max(proxy.size.width - leading, 0), height: 2)
                        // Inside the list at its very top and bottom.
                        .offset(x: leading, y: max(y - 1, 0))
                case .folder(let y, let depth):
                    let leading = inset(depth) - SidebarFill.rowPadding
                    RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
                        .strokeBorder(.tint, lineWidth: 2)
                        .frame(width: max(proxy.size.width - leading, 0), height: BoardColumnLayout.rowHeight)
                        .offset(x: leading, y: y)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func inset(_ depth: Int) -> CGFloat { SidebarFill.rowPadding + CGFloat(depth) * 16 }
}

/// Fades the row being dragged, whose copy is under the pointer.
struct BoardDraggedRow: ViewModifier {
    let drag: BoardTabDrag
    let tabID: AxoCore.Tab.ID

    func body(content: Content) -> some View {
        content.opacity(drag.item?.id == tabID ? 0.35 : 1)
    }
}

/// The dragged tab's copy under the pointer.
struct BoardTabCopy: View {
    let model: BrowserModel
    let drag: BoardTabDrag

    var body: some View {
        if let item = drag.item {
            let shape = RoundedRectangle(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous)
            HStack(spacing: 10) {
                Group {
                    if let favicon = model.boardTab(item.id, in: item.spaceID).flatMap(model.favicon(for:)) {
                        SiteIcon(image: favicon)
                    } else {
                        Image(axoSymbol: "globe").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
                Text(item.title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SidebarFill.rowPadding)
            .frame(width: SpacesBoard.columnWidth - SidebarFill.rowInset * 2, height: BoardColumnLayout.rowHeight)
            .background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            // The line it would land on shows through.
            .opacity(0.8)
            .offset(x: drag.location.x - item.grab.width, y: drag.location.y - item.grab.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Scrolls the board, or one of its lists, while a dragged tab is held near its edge.
struct BoardAutoScroll: ViewModifier {
    let drag: BoardTabDrag
    /// The Space of the list it scrolls, or nil for the board itself.
    let spaceID: Space.ID?
    @State private var position = ScrollPosition()
    @State private var place = Place()

    /// Where it's scrolled to, kept out of view updates.
    private final class Place {
        var offset: CGFloat = 0
        var end: CGFloat = 0
    }

    private var direction: Int {
        guard let spaceID else { return drag.boardScroll }
        return drag.listScrollSpaceID == spaceID ? drag.listScroll : 0
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGSize.self) { geometry in
                spaceID == nil
                    ? CGSize(width: geometry.contentOffset.x, height: geometry.contentSize.width - geometry.containerSize.width)
                    : CGSize(width: geometry.contentOffset.y, height: geometry.contentSize.height - geometry.containerSize.height)
            } action: { _, new in
                place.offset = new.width
                place.end = new.height
            }
            .task(id: direction) {
                let step = CGFloat(direction) * 8
                guard step != 0 else { return }
                var offset = place.offset
                while !Task.isCancelled, step < 0 ? offset > 0 : offset < place.end {
                    offset = min(max(offset + step, 0), max(place.end, 0))
                    if spaceID == nil { position.scrollTo(x: offset) } else { position.scrollTo(y: offset) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
    }
}
#endif
