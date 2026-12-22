import AxoCore
import Foundation
import SwiftUI

/// Several sidebar rows chosen at once (#79): ⌘-click adds or removes a row, ⇧-click chooses a
/// range from the row showing, and the menus and keyboard then act on the rows chosen. Choosing
/// never changes the tab showing (`selectedTabID`); a first ⌘-click chooses the row showing and
/// the row clicked, as in Arc and Finder. Esc in the list or a plain click stops choosing. A drag
/// of a chosen row carries every chosen row (``draggedRows(_:)``), wherever it's dropped.
extension BrowserModel {
    /// The rows the sidebar's list shows selected: the rows chosen while choosing, otherwise the
    /// one selected row.
    public var sidebarSelection: Set<PinnedItem> {
        multiSelection.isEmpty ? Set([selectedSidebarItem].compactMap(\.self)) : multiSelection
    }

    /// Whether rows are chosen (#79), so the menus and keyboard act on them rather than on the
    /// tab showing.
    public var hasMultipleSelection: Bool { !multiSelection.isEmpty }

    /// Takes the selection the sidebar's list asks for. `extending` is a ⌘- or ⇧-click (or
    /// ⇧-arrow): it chooses rows (tabs only; folders can't be acted on together) and leaves the
    /// tab showing alone; `isRange` is ⇧, whose range from the row showing includes it. Anything
    /// else selects one row as before.
    public func setSidebarSelection(_ requested: Set<PinnedItem>, extending: Bool = false, isRange: Bool = false) {
        guard extending else {
            let wasChoosing = hasMultipleSelection
            multiSelection = []
            selectSidebarItem(requested.first)
            if wasChoosing { announce("Stopped choosing tabs") }
            return
        }
        let rows = Set(requested.compactMap { item -> PinnedItem? in
            guard case .tab(let id) = item, tabs.contains(where: { $0.id == id }) else { return nil }
            return .tab(sidebarRowTab(for: id))
        })
        guard rows != multiSelection else { return }
        multiSelection = rows
        announce(rows.isEmpty ? "Stopped choosing tabs" : rows.count == 1 ? "1 tab chosen" : "\(rows.count) tabs chosen")
    }

    /// A ⌘-click on `tabID`'s row: adds it to the rows chosen, or takes it out. The first one
    /// starts from the row showing (as in Arc and Finder), so ⌘-clicking another row chooses
    /// both, and ⌘-clicking the row showing stops choosing. The row says which it is, since the
    /// list's own set can still hold the row it showed before (after switching tabs) or repeat
    /// a click.
    public func toggleChosen(_ tabID: AxoCore.Tab.ID) {
        let row = PinnedItem.tab(sidebarRowTab(for: tabID))
        if multiSelection.isEmpty, let shown = selectedTabID, tabs.contains(where: { $0.id == shown }) {
            multiSelection = [.tab(sidebarRowTab(for: shown))]
        }
        if multiSelection.contains(row) { multiSelection.remove(row) } else { multiSelection.insert(row) }
        announceChosen()
    }

    /// A ⇧-click on `tabID`'s row: chooses the rows from the one showing to it, both included.
    public func chooseRange(to tabID: AxoCore.Tab.ID) {
        let order = sidebarRowOrder
        let target = sidebarRowTab(for: tabID)
        guard let end = order.firstIndex(of: target) else { return }
        let start = selectedTabID.flatMap { id in order.firstIndex(of: sidebarRowTab(for: id)) } ?? end
        multiSelection = Set(order[min(start, end)...max(start, end)].map { PinnedItem.tab($0) })
        announceChosen()
    }

    private func announceChosen() {
        let count = multiSelection.count
        announce(count == 0 ? "Stopped choosing tabs" : count == 1 ? "1 tab chosen" : "\(count) tabs chosen")
    }

    /// The rows a drag of `items` moves (#79): when a dragged row is one of the rows chosen,
    /// every chosen row, in sidebar order, as in Arc; otherwise `items` alone.
    func draggedRows(_ items: [PinnedItem]) -> [PinnedItem] {
        guard hasMultipleSelection, items.contains(where: multiSelection.contains) else { return items }
        let chosen = sidebarRowOrder.map(PinnedItem.tab).filter(multiSelection.contains)
        return chosen + items.filter { !chosen.contains($0) }
    }

    /// Rows dropped in a section (#77, #79): a chosen row brings the other chosen rows along.
    /// A drop on one of the rows moving lands before the first row after it that isn't.
    public func dropSidebarRows(_ items: [PinnedItem], to collection: SidebarCollection, before target: PinnedItem?) async {
        let moving = draggedRows(items)
        var before = target
        if let target, moving.contains(target) {
            let order: [PinnedItem] = switch collection {
            case .pinned(let folder): PinnedNode.items(at: folder, in: pinnedTree)
            case .tabs: unpinnedTabs.map { .tab($0.id) }
            }
            before = order.firstIndex(of: target).flatMap { index in order[(index + 1)...].first { !moving.contains($0) } }
        }
        await moveSidebarItems(moving, to: collection, before: before)
    }

    /// Stops choosing rows: Esc in the list. Answers whether there were any to stop choosing, so Esc goes on to others when there weren't.
    @discardableResult
    public func collapseMultipleSelection() -> Bool {
        guard hasMultipleSelection else { return false }
        multiSelection = []
        announce("Stopped choosing tabs")
        return true
    }

    /// "1 Tab" or "3 Tabs", for the menus' titles.
    static func tabCount(_ count: Int) -> String { count == 1 ? "1 Tab" : "\(count) Tabs" }

    /// The sidebar's rows in order, each by its tab (a split's by its first tab).
    var sidebarRowOrder: [AxoCore.Tab.ID] {
        var seen = Set<AxoCore.Tab.ID>()
        return visibleTabOrder.map(sidebarRowTab(for:)).filter { seen.insert($0).inserted }
    }

    /// The selected rows' tabs, in sidebar order: each row's tab (for a split, its first tab).
    public var selectedRowTabs: [AxoCore.Tab] {
        guard hasMultipleSelection else { return selectedTab.map { [tabs.first { $0.id == sidebarRowTab(for: $0.id) } ?? $0] } ?? [] }
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return sidebarRowOrder.filter { multiSelection.contains(.tab($0)) }.compactMap { byID[$0] }
    }

    /// Every tab of the selected rows (a split's panes too), in sidebar order.
    private var selectedRowsTabIDs: [AxoCore.Tab.ID] {
        selectedRowTabs.flatMap { tab in split(of: tab.id).map { panes(of: $0.id).map(\.id) } ?? [tab.id] }
    }

    // MARK: Acting on several rows

    /// Closes every selected row: unpinned tabs together under one notice whose Undo brings them
    /// back, and pinned ones unloaded. The tab after them is selected.
    public func closeSelectedTabs() async {
        await recordingUndo("Close Tabs") { await closeChosenTabs() }
    }

    private func closeChosenTabs() async {
        let ids = selectedRowsTabIDs
        let pinned = ids.filter { id in tabs.first { $0.id == id }?.isPinned == true }
        let unpinned = ids.filter { !pinned.contains($0) }
        // The tab to show afterwards, chosen once and first: a pinned tab showing stays (its
        // page unloads and loads again, as Unload Tab does); otherwise the row after them.
        let order = visibleTabOrder
        let next: AxoCore.Tab.ID? = selectedTabID.flatMap { selected in
            unpinned.contains(selected) ? Self.neighbor(of: selected, in: order, among: order.filter { !ids.contains($0) }) ?? order.first { pinned.contains($0) } : selected
        }
        multiSelection = []
        if next != selectedTabID { select(next) }
        for id in pinned { await closeTab(id, byPerson: false) }
        if !unpinned.isEmpty { await closeTabs(unpinned, keeping: next) }
    }

    /// Pins every selected row, or unpins them all when they all are, keeping their order.
    public func togglePinSelectedTabs() async {
        let pin = !selectedRowTabs.allSatisfy(\.isPinned)
        await recordingUndo(pin ? "Pin Tabs" : "Unpin Tabs") { await pinChosenTabs(pin) }
    }

    private func pinChosenTabs(_ pin: Bool) async {
        let rows = selectedRowTabs
        let kept = multiSelection
        for tab in rows where tab.isPinned != pin { await setPinned(pin, tabID: tab.id) }
        multiSelection = kept.filter { item in if case .tab(let id) = item { tabs.contains { $0.id == id } } else { false } }
        announce("\(pin ? "Pinned" : "Unpinned") \(Self.tabCount(rows.count).lowercased())")
    }

    /// Moves every selected row into a folder (`nil` for the top of the pinned section), keeping
    /// their order.
    public func moveSelectedTabs(toFolder folder: Folder.ID?) async {
        await recordingUndo("Move to Folder") { await moveChosenTabs(toFolder: folder) }
    }

    private func moveChosenTabs(toFolder folder: Folder.ID?) async {
        let rows = selectedRowTabs
        for tab in rows { await move(.tab(tab.id), toFolder: folder, postsNotice: false) }
        let name = folder.flatMap { id in folders.first { $0.id == id }?.name } ?? "Pinned"
        postNotice("Moved \(Self.tabCount(rows.count).lowercased()) to \(name)", undo: undoForNotice())
    }

    /// Moves every selected row to another Space under one notice, whose Undo puts them all back
    /// where they were. Rows that can't move (a split's) stay.
    public func moveSelectedTabs(toSpace target: Space.ID) async {
        await recordingUndo("Move to Space", in: organizingScope(including: [target])) { await moveChosenTabs(toSpace: target) }
    }

    private func moveChosenTabs(toSpace target: Space.ID) async {
        guard let space, let destination = spacesToMoveTabsTo.first(where: { $0.id == target }) else { return }
        let rows = selectedRowTabs.filter { canMoveToSpace($0.id) }
        multiSelection = []
        // The tab to show afterwards first, so no row that's moving shows (and makes its page,
        // perhaps with the profile it's leaving) on the way.
        let order = visibleTabOrder
        let leaving = Set(rows.map(\.id))
        if let selected = selectedTabID, leaving.contains(sidebarRowTab(for: selected)) {
            select(Self.neighbor(of: selected, in: order, among: order.filter { !leaving.contains(sidebarRowTab(for: $0)) }))
        }
        var moved: [MovedTab] = []
        for tab in rows {
            if let result = await moveTab(tab.id, from: space.id, to: TabPlace(spaceID: target, isPinned: tab.isPinned), postsNotice: false) {
                moved.append(result)
            }
        }
        guard !moved.isEmpty else { return }
        let profileNote = destination.profileID != space.profileID
            ? allProfiles.first { $0.id == destination.profileID }.map { " in the \($0.name) profile" } ?? "" : ""
        // Undo puts every one back where it was.
        postNotice(moved.count == 1 ? "Moved 1 tab to \(destination.name)\(profileNote)" : "Moved \(moved.count) tabs to \(destination.name)\(profileNote)",
                   undo: undoForNotice())
    }

    /// Makes every selected row a favorite, in order. Splits' rows stay.
    public func addSelectedTabsToFavorites() async {
        await recordingUndo("Add to Favorites") { await addChosenTabsToFavorites() }
    }

    private func addChosenTabsToFavorites() async {
        let rows = selectedRowTabs.filter { split(of: $0.id) == nil }
        multiSelection = []
        for tab in rows { await addToFavorites(tab.id) }
    }
}

/// The context menu of a row chosen with others (#79): what can be done to all of them at once.
struct SelectedTabsContextMenu: View {
    let model: BrowserModel

    var body: some View {
        let rows = model.selectedRowTabs
        let allPinned = !rows.isEmpty && rows.allSatisfy(\.isPinned)
        Button(allPinned ? "Unpin \(BrowserModel.tabCount(rows.count))" : "Pin \(BrowserModel.tabCount(rows.count))") {
            Task { await model.togglePinSelectedTabs() }
        }
        Button("Add \(BrowserModel.tabCount(rows.count)) to Favorites") {
            Task { await model.addSelectedTabsToFavorites() }
        }
        .disabled(rows.allSatisfy { model.split(of: $0.id) != nil })
        Menu("Move to Folder") {
            Button("Pinned (No Folder)") { Task { await model.moveSelectedTabs(toFolder: nil) } }
            Divider()
            ForEach(PinnedNode.flattenedFolders(model.pinnedTree), id: \.folder.id) { entry in
                Button(entry.path) { Task { await model.moveSelectedTabs(toFolder: entry.folder.id) } }
            }
        }
        if !model.moveToSpaceGroups.isEmpty {
            Menu("Move to Space") {
                ForEach(model.moveToSpaceGroups) { group in
                    if let profile = group.profileName {
                        Section(profile) { spaceButtons(group.spaces) }
                    } else {
                        spaceButtons(group.spaces)
                    }
                }
            }
        }
        Divider()
        Button("Close \(BrowserModel.tabCount(rows.count))") { Task { await model.closeSelectedTabs() } }
    }

    private func spaceButtons(_ spaces: [Space]) -> some View {
        ForEach(spaces) { space in
            Button(space.name) { Task { await model.moveSelectedTabs(toSpace: space.id) } }
        }
    }
}
