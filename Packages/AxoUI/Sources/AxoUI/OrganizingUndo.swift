import AxoCore
import Foundation

// Undo and Redo for organizing the sidebar (#118): Edit › Undo and Redo (⌘Z, ⇧⌘Z), and the
// Undo in notices, take back closing, moving, pinning, renaming, folders, splits, favorites,
// and Spaces. Each action the person takes runs inside `recordingUndo`, which records the rows
// it changed (AxoCore's `OrganizingChange`); undoing writes them back, and this file keeps the
// window in step: pages, the selection, the Space shown, and the extensions' view of the tabs.

/// The step the current task is recording, if any: an action inside another (in the same
/// task, or a task it started) is part of the outer step, while other tasks' actions wait their
/// turn and record steps of their own.
enum OrganizingRecording {
    @TaskLocal static var stepID: OrganizingStep.ID?
}

extension BrowserModel {
    /// The name of the step Edit › Undo would undo ("Delete Folder"), if any.
    public var organizingUndoName: String? { organizingHistory.nextUndo?.name }

    /// The name of the step Edit › Redo would redo, if any.
    public var organizingRedoName: String? { organizingHistory.nextRedo?.name }

    /// The shown Space's rows and its profile's favorites, where most actions happen.
    var shownOrganizingScope: OrganizingScope {
        guard let space else { return OrganizingScope() }
        return OrganizingScope(spaceIDs: [space.id], profileIDs: [space.profileID])
    }

    /// The shown Space and `spaceIDs`, with every one's profile's favorites.
    func organizingScope(including spaceIDs: [Space.ID?]) -> OrganizingScope {
        let ids = Set(spaceIDs.compactMap(\.self))
        let profiles = spaces.filter { ids.contains($0.id) }.map(\.profileID)
        return shownOrganizingScope.union(OrganizingScope(spaceIDs: ids, profileIDs: Set(profiles)))
    }

    private var organizingFocus: OrganizingStep.Focus {
        OrganizingStep.Focus(spaceID: space?.id, tabID: selectedTabID, remembered: selectedTabBySpace)
    }

    /// Runs an action the person took and records what it changed as a step Undo takes back,
    /// named `name` ("Delete Folder"). `scope` is every row it could change (the shown Space
    /// and its profile's favorites by default). An action that changes nothing (it failed, or
    /// only touched pages) records nothing, and one inside another is part of the outer step.
    /// Steps take turns with each other and with Undo and Redo, so two actions never land in
    /// one step and an undo never lands in an action's. While it runs,
    /// ``OrganizingRecording/stepID`` names the step, for a notice's Undo.
    @discardableResult
    func recordingUndo<Result>(_ name: String, in scope: OrganizingScope? = nil,
                               _ action: () async -> Result) async -> Result {
        guard OrganizingRecording.stepID == nil else { return await action() }
        await takeOrganizingTurn()
        defer { endOrganizingTurn() }
        // Read once it's this action's turn: the one before may have changed the Space shown.
        let scope = scope ?? shownOrganizingScope
        let id = UUID()
        let focus = organizingFocus
        let before = try? await store.organizingSnapshot(of: scope)
        let result = await OrganizingRecording.$stepID.withValue(id) { await action() }
        let after = try? await store.organizingSnapshot(of: scope)
        if let before, let after {
            let change = OrganizingChange(from: before, to: after)
            if !change.isEmpty {
                organizingHistory.record(OrganizingStep(id: id, name: name, change: change, before: focus, after: organizingFocus))
            }
        }
        scheduleOrganizingPrune()
        return result
    }

    /// Undoes the latest organizing step (Edit › Undo).
    public func undoOrganizing() async {
        await performOrganizing(undoing: true, stepID: nil)
    }

    /// Redoes the step undone last (Edit › Redo).
    public func redoOrganizing() async {
        await performOrganizing(undoing: false, stepID: nil)
    }

    /// Undoes step `id`, from its notice's Undo: as Edit › Undo does while it's the latest
    /// step; an older one is undone on its own (if what it acts on is still where it left it)
    /// and can't be redone.
    func undoOrganizingStep(_ id: OrganizingStep.ID?) async {
        guard let id else { return }
        await performOrganizing(undoing: true, stepID: id)
    }

    /// A notice's Undo for the action being recorded now. Pressed before the action has
    /// finished, it waits for the step.
    func undoForNotice() -> @MainActor () async -> Void {
        let id = OrganizingRecording.stepID
        return { [weak self] in await self?.undoOrganizingStep(id) }
    }

    /// Waits until no other step is being recorded, undone, or redone, in the order asked.
    func takeOrganizingTurn() async {
        if isOrganizing {
            await withCheckedContinuation { organizingWaiters.append($0) }
        } else {
            isOrganizing = true
        }
    }

    /// Hands the turn to the next step waiting, if any.
    func endOrganizingTurn() {
        if organizingWaiters.isEmpty {
            isOrganizing = false
        } else {
            organizingWaiters.removeFirst().resume()
        }
    }

    private func performOrganizing(undoing: Bool, stepID: OrganizingStep.ID?) async {
        // One at a time, after the actions and steps before: each reads the sidebar the one
        // before left.
        await takeOrganizingTurn()
        defer { endOrganizingTurn() }
        await runOrganizing(undoing: undoing, stepID: stepID)
    }

    private func runOrganizing(undoing: Bool, stepID: OrganizingStep.ID?) async {
        let step: OrganizingStep? = if let stepID {
            organizingHistory.undoSteps.first { $0.id == stepID }
        } else {
            undoing ? organizingHistory.nextUndo : organizingHistory.nextRedo
        }
        guard let step else { return }
        let inOrder = stepID == nil || organizingHistory.nextUndo?.id == stepID
        let change = step.change
        let wanted = undoing ? step.before : step.after
        let left = undoing ? step.after : step.before
        let targetPresence = change.presence(undone: undoing)
        let target = change.tabStates(undone: undoing)
        let current = Dictionary(change.tabStates(undone: !undoing).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // A step that can't be written leaves the window as it is.
        guard (try? await store.canApplyOrganizing(change, undoing: undoing)) == true else {
            refuse(step, undoing: undoing)
            return
        }

        // The shown Space going away: another first, the one the step left if it can.
        if let shown = space?.id, targetPresence[OrganizingRowKey(.space, id: shown)] == .absent {
            let staying = spaces.filter { targetPresence[OrganizingRowKey(.space, id: $0.id)] != .absent }
            if let next = staying.first(where: { $0.id == wanted.spaceID }) ?? staying.first {
                try? await show(next, leavingLibrary: false)
            }
        }

        // Tabs that won't be live in the shown Space, and favorites that go: the selection moves
        // off them first, and the pages of those going (or going to another profile) close. A
        // tab becoming a favorite, or a favorite a tab, keeps its ID and its page.
        let shownID = space?.id
        let targetIDs = Set(target.map(\.id))
        var leaving: Set<UUID> = []
        var closing: [UUID] = []
        for id in targetIDs {
            let states = target.filter { $0.id == id }
            let tab = states.first { !$0.isFavorite && $0.presence == .present }
            let favorite = states.first { $0.isFavorite && $0.presence == .present }
            if tab?.spaceID != shownID, favorite == nil { leaving.insert(id) }
            // The profile the row will belong to: a favorite's own, or its Space's.
            let profile = favorite?.profileID
                ?? tab?.spaceID.flatMap { profileID(ofSpace: $0) ?? change.profileID(ofSpace: $0, undone: undoing) }
            if tab == nil, favorite == nil {
                closing.append(id)
            } else if let live = pool.liveProfileID(for: id), live != profile {
                // A page keeps the profile it was made with (hard rule 6), however its row got
                // to another one since (a Space moved to another profile, a move undone).
                closing.append(id)
            }
        }
        if let selected = selectedTabID, leaving.contains(selected) {
            let order = visibleTabOrder
            let next = Self.neighbor(of: selected, in: order, among: order.filter { !leaving.contains($0) })
            select(next ?? favorites.first { !leaving.contains($0.id) }?.id, leavingLibrary: false)
        }
        for id in closing {
            if fullscreenTabID == id { exitPageFullscreen() }
            prompts.dismissAll(from: id)
            pool.discard(id)
        }

        let shownBefore = Set(tabs.map(\.id))
        let applied: Bool
        do {
            applied = try await store.applyOrganizing(change, undoing: undoing)
        } catch {
            organizingHistory.remove(step.id)
            report(error, undoing ? "Axo couldn't undo that." : "Axo couldn't redo that.")
            return
        }
        guard applied else {
            refuse(step, undoing: undoing)
            return
        }
        if !inOrder {
            organizingHistory.remove(step.id)
        } else if undoing {
            organizingHistory.didUndo(step)
        } else {
            organizingHistory.didRedo(step)
        }

        // The window's lists, read again rather than waiting for their observations.
        if change.tables.contains(.space) { _ = try? await refreshSpaces() }
        try? await refreshSidebar()
        if change.tables.contains(.favorite), let space {
            favorites = (try? await store.favorites.favorites(for: space.profileID)) ?? favorites
        }
        let shownAfter = Set(tabs.map(\.id))
        let closedElsewhere = target.filter { !$0.isFavorite && $0.presence != .present && current[$0.id]?.presence == .present }.map(\.id)
        for id in shownBefore.subtracting(shownAfter).union(closedElsewhere) { onTabEvent?(.closed(id)) }
        for id in shownAfter.subtracting(shownBefore) { onTabEvent?(.opened(id)) }
        for id in change.spaceIDs { await refreshPreview(of: id) }

        // Back to what the window showed on that side of the step, when the step changed it.
        if wanted.spaceID != left.spaceID, let id = wanted.spaceID, space?.id != id,
           let destination = spaces.first(where: { $0.id == id }) {
            try? await show(destination, leavingLibrary: false)
        }
        // Other Spaces show the tab they showed then, unless they've moved on since.
        for spaceID in change.spaceIDs where spaceID != space?.id && wanted.remembered[spaceID] != left.remembered[spaceID] {
            guard selectedTabBySpace[spaceID] == left.remembered[spaceID] else { continue }
            selectedTabBySpace[spaceID] = wanted.remembered[spaceID]
        }
        if wanted.tabID != left.tabID, let id = wanted.tabID, selectedTabID != id,
           tabs.contains(where: { $0.id == id }) || favorites.contains(where: { $0.id == id }) {
            select(id, leavingLibrary: false)
        } else if let selected = selectedTabID, targetIDs.contains(selected) {
            // The same ID can now be a tab rather than a favorite, or the reverse.
            activateSelectedTab()
        }
        announce(undoing ? "Undid \(step.name)" : "Redid \(step.name)")
        scheduleOrganizingPrune()
    }

    /// Forgets a step that can't be undone or redone any more, since what it acts on went
    /// another way (closed, deleted, moved by another device), and says so.
    private func refuse(_ step: OrganizingStep, undoing: Bool) {
        organizingHistory.remove(step.id)
        postNotice(undoing ? "Can't undo \(step.name)" : "Can't redo \(step.name)")
    }

    /// A Space's profile, from the window's list.
    private func profileID(ofSpace id: Space.ID) -> Profile.ID? {
        spaces.first { $0.id == id }?.profileID
    }

    /// Forgets the steps that can't be undone or redone any more, once the window has seen
    /// its lists change (``OrganizingHistory/prune(current:)``), so Edit › Undo never offers a
    /// step for something that's gone. Never while a step is being recorded or applied, whose
    /// rows are halfway.
    func scheduleOrganizingPrune() {
        guard !organizingHistory.undoSteps.isEmpty || !organizingHistory.redoSteps.isEmpty else { return }
        organizingPruneTask?.cancel()
        organizingPruneTask = Task { [weak self] in
            await self?.pruneOrganizingHistory()
        }
    }

    func pruneOrganizingHistory() async {
        guard !isOrganizing else { return }
        let history = organizingHistory
        guard let current = try? await store.organizingPresence(of: history.keys), !Task.isCancelled else { return }
        // Only for the history read: a step recorded or applied meanwhile has its own prune.
        guard !isOrganizing,
              organizingHistory.undoSteps.map(\.id) == history.undoSteps.map(\.id),
              organizingHistory.redoSteps.map(\.id) == history.redoSteps.map(\.id) else { return }
        organizingHistory.prune(current: current)
    }
}
