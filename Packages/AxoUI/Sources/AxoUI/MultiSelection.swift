import AxoCore
import Foundation
import SwiftUI

/// Several sidebar rows chosen at once (#79): ⌘-click adds or removes a row, ⇧-click selects a
/// range, and the menus and keyboard then act on all of them. The row clicked last is the one
/// showing (`selectedTabID`); Esc in the list or a plain click goes back to one row. A drag of a
/// chosen row moves that row alone (the sidebar's drops take one row).
extension BrowserModel {
    /// The rows the sidebar's list shows selected: every row chosen while several are, otherwise
    /// the one selected row.
    public var sidebarSelection: Set<PinnedItem> {
        multiSelection.count > 1 ? multiSelection : Set([selectedSidebarItem].compactMap(\.self))
    }

    /// Whether several rows are selected.
    public var hasMultipleSelection: Bool { multiSelection.count > 1 }

    /// Whether `tabID`'s row is one of several selected, for its look.
    public func isInMultipleSelection(_ tabID: AxoCore.Tab.ID) -> Bool {
        hasMultipleSelection && multiSelection.contains(.tab(sidebarRowTab(for: tabID)))
    }

    /// Takes the selection the sidebar's list asks for. One row (or none) selects it as before;
    /// several keep only tabs (folders can't be acted on together) and show the row just added,
    /// or, when the one showing left the selection, the first one left in sidebar order.
    public func setSidebarSelection(_ requested: Set<PinnedItem>) {
        guard requested.count > 1 else {
            let wasSeveral = hasMultipleSelection
            multiSelection = []
            selectSidebarItem(requested.first)
            if wasSeveral { announce("1 tab selected") }
            return
        }
        let before = sidebarSelection
        let rows = Set(requested.compactMap { item -> PinnedItem? in
            guard case .tab(let id) = item, tabs.contains(where: { $0.id == id }) else { return nil }
            return .tab(sidebarRowTab(for: id))
        })
        guard rows.count > 1 else {
            multiSelection = []
            if let only = rows.first ?? requested.first { selectSidebarItem(only) }
            return
        }
        let order = sidebarRowOrder
        let showing = selectedTabID.map { PinnedItem.tab(sidebarRowTab(for: $0)) }
        // The row clicked: for ⌘-click the one added; for ⇧-click the far end of the range from
        // the row showing (the list doesn't say which row was clicked).
        let newRows = order.filter { rows.contains(.tab($0)) && !before.contains(.tab($0)) }
        let anchorIndex = showing.flatMap { item in order.firstIndex { .tab($0) == item } }
        let added = anchorIndex.map { anchor in
            newRows.max { abs((order.firstIndex(of: $0) ?? 0) - anchor) < abs((order.firstIndex(of: $1) ?? 0) - anchor) }
        } ?? newRows.first
        let shown = added ?? (showing.map(rows.contains) == true ? nil : order.first { rows.contains(.tab($0)) })
        isExtendingSelection = true
        if let shown { selectSplitRow(shown) } else if selectedFolderID != nil { selectedFolderID = nil }
        isExtendingSelection = false
        multiSelection = rows
        if rows != before { announce("\(rows.count) tabs selected") }
    }

    /// Goes back to the one row showing: Esc.
    public func collapseMultipleSelection() {
        guard hasMultipleSelection else { return }
        multiSelection = []
        announce("1 tab selected")
    }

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
        let rows = selectedRowTabs
        let pin = !rows.allSatisfy(\.isPinned)
        let kept = multiSelection
        for tab in rows where tab.isPinned != pin { await setPinned(pin, tabID: tab.id) }
        multiSelection = kept.filter { item in if case .tab(let id) = item { tabs.contains { $0.id == id } } else { false } }
        if multiSelection.count < 2 { multiSelection = [] }
        announce("\(pin ? "Pinned" : "Unpinned") \(rows.count) tabs")
    }

    /// Moves every selected row into a folder (`nil` for the top of the pinned section), keeping
    /// their order.
    public func moveSelectedTabs(toFolder folder: Folder.ID?) async {
        let rows = selectedRowTabs
        for tab in rows { await move(.tab(tab.id), toFolder: folder, postsNotice: false) }
        let name = folder.flatMap { id in folders.first { $0.id == id }?.name } ?? "Pinned"
        postNotice("Moved \(rows.count) tabs to \(name)")
    }

    /// Moves every selected row to another Space under one notice, whose Undo puts them all back
    /// where they were. Rows that can't move (a split's) stay.
    public func moveSelectedTabs(toSpace target: Space.ID) async {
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
        let shownID = space.id
        let profileNote = destination.profileID != space.profileID
            ? allProfiles.first { $0.id == destination.profileID }.map { " in the \($0.name) profile" } ?? "" : ""
        postNotice(moved.count == 1 ? "Moved 1 tab to \(destination.name)\(profileNote)" : "Moved \(moved.count) tabs to \(destination.name)\(profileNote)") { [weak self] in
            guard let self, self.space?.id == shownID else { return }
            // Last moved first, so each goes back before the one that was after it.
            for item in moved.reversed() { await self.returnMovedTab(item) }
        }
    }

    /// Makes every selected row a favorite, in order. Splits' rows stay.
    public func addSelectedTabsToFavorites() async {
        let rows = selectedRowTabs.filter { split(of: $0.id) == nil }
        multiSelection = []
        for tab in rows { await addToFavorites(tab.id) }
    }
}

#if os(macOS)
/// The context menu of a row chosen with others (#79): what can be done to all of them at once.
struct SelectedTabsContextMenu: View {
    let model: BrowserModel

    var body: some View {
        let rows = model.selectedRowTabs
        let allPinned = !rows.isEmpty && rows.allSatisfy(\.isPinned)
        Button(allPinned ? "Unpin \(rows.count) Tabs" : "Pin \(rows.count) Tabs") {
            Task { await model.togglePinSelectedTabs() }
        }
        Button("Add \(rows.count) Tabs to Favorites") {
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
        Button("Close \(rows.count) Tabs") { Task { await model.closeSelectedTabs() } }
    }

    private func spaceButtons(_ spaces: [Space]) -> some View {
        ForEach(spaces) { space in
            Button(space.name) { Task { await model.moveSelectedTabs(toSpace: space.id) } }
        }
    }
}
#endif
