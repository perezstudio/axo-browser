import AxoCore
import AxoWeb
import Foundation
import SwiftUI

/// How far back Clear History goes (#59).
public enum HistoryClearRange: String, CaseIterable, Identifiable, Sendable {
    case lastHour, today, todayAndYesterday, all

    public var id: String { rawValue }

    /// Its name in the sheet.
    var title: String {
        switch self {
        case .lastHour: "The Last Hour"
        case .today: "Today"
        case .todayAndYesterday: "Today and Yesterday"
        case .all: "All History"
        }
    }

    /// When it starts, or `nil` for the beginning.
    func start(now: Date, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        return switch self {
        case .lastHour: now.addingTimeInterval(-3600)
        case .today: today
        case .todayAndYesterday: calendar.date(byAdding: .day, value: -1, to: today) ?? today
        case .all: nil
        }
    }
}

/// An open Clear History sheet: which profile it starts on.
public struct HistoryClearRequest: Identifiable, Hashable, Sendable {
    public let id = UUID()
    /// The profile chosen at first, or `nil` for every profile.
    public var profileID: Profile.ID?
}

extension BrowserModel {
    /// Opens the Clear History sheet, on the profile of `spaceID`'s Space, or on every profile.
    /// History belongs to profiles, so one Space's can't be cleared by itself.
    public func askToClearHistory(ofSpace spaceID: Space.ID? = nil) {
        historyClear = HistoryClearRequest(profileID: spaces.first { $0.id == spaceID }?.profileID)
    }

    /// Deletes a page from its profile's history, whenever it was visited, and from the engine's
    /// copy, so its links stop showing as visited.
    func deleteFromHistory(_ visit: HistoryVisit) async {
        let url = visit.page.url, profileID = visit.page.profileID
        // Pages that loaded before are saved, so none comes back after.
        await pageChangeSave?.value
        let end = now()
        do {
            // After any step being recorded or undone, and before the next.
            await takeOrganizingTurn()
            let deletion: HistoryDeletion
            do {
                defer { endOrganizingTurn() }
                organizingHistory.forgetClosedTabs(profileID: profileID, spaceIDs: spaceIDs(of: profileID)) { $0 == url && $1 <= end }
                deletion = try await store.history.forget(url, through: end, profileID: profileID)
            }
            await historyWasDeleted()
            await finish(deletion)
            announce("Deleted \(visit.page.title.isEmpty ? url.host() ?? "page" : visit.page.title) from history")
        } catch {
            report(error, "Axo couldn't delete the page from history.")
        }
    }

    /// Clears the history of a profile, or of every profile for `nil`, and the engine's copy. A
    /// page last visited in `range` goes with its earlier visits; tabs closed in it can't be
    /// reopened, by Undo either. Open tabs, downloads, and website data stay.
    public func clearHistory(_ range: HistoryClearRange, profileID: Profile.ID?) async {
        await pageChangeSave?.value
        let end = now(), start = range.start(now: end)
        do {
            let profiles = try await store.profiles().map(\.id)
            let cleared = profileID.map { id in profiles.filter { $0 == id } } ?? profiles
            // The profile chosen was deleted, with its history, while the sheet was open.
            guard !cleared.isEmpty else { return }
            // Every profile's rows first, so the lists empty at once, then the engine's copies.
            var deletions: [HistoryDeletion] = []
            await takeOrganizingTurn()
            do {
                defer { endOrganizingTurn() }
                for id in cleared {
                    organizingHistory.forgetClosedTabs(profileID: id, spaceIDs: spaceIDs(of: id)) { $1 >= start ?? .distantPast && $1 <= end }
                    deletions.append(try await store.history.clear(from: start, through: end, profileID: id))
                }
            }
            await historyWasDeleted()
            var isDone = true
            for deletion in deletions {
                let isDeleted = await finish(deletion)
                isDone = isDone && isDeleted
            }
            postNotice(isDone ? "History cleared" : "History cleared. Visited links reset when Axo next opens.")
        } catch {
            report(error, "Axo couldn't clear history.")
        }
    }

    /// Deletes from the engine's copy of history what quitting, or an engine that failed, left
    /// there last time.
    func finishHistoryDeletions() async {
        for deletion in (try? await store.history.unfinishedDeletions()) ?? [] {
            await finish(deletion, isResuming: true)
        }
    }

    /// Deletes what `deletion` did from the engine's copy, and forgets the deletion once that's
    /// done. Returns whether it is; if not, it's tried again at the next launch.
    @discardableResult
    private func finish(_ deletion: HistoryDeletion, isResuming: Bool = false) async -> Bool {
        let profileID = deletion.profileID
        var isDone = true
        if deletion.isRange {
            // Without an end, the engine deletes everything its fastest and most thorough way, but
            // visits made since then too, which a deletion resumed later must keep.
            let end = deletion.start == nil && !isResuming ? nil : deletion.end
            isDone = await pool.deleteHistory(from: deletion.start, to: end, profileID: profileID)
        }
        // For a range, pages also visited before it, which Axo forgets whole.
        if isDone { isDone = await pool.deleteHistory(of: deletion.urls, before: deletion.end, profileID: profileID) }
        historyDeletionCount += 1
        // A visit an extension had just added could have been on its way to Axo's history.
        await engineHistoryChangesApplied()
        do {
            try await store.history.repeat(deletion)
            if isDone { try await store.history.finish(deletion) }
        } catch {
            return false
        }
        return isDone
    }

    private func spaceIDs(of profileID: Profile.ID) -> Set<Space.ID> {
        Set(spaces.filter { $0.profileID == profileID }.map(\.id))
    }
}

#if os(macOS)
/// Asks how much history to clear, and whose.
struct ClearHistorySheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var range = HistoryClearRange.lastHour
    @State private var profileID: Profile.ID?

    init(model: BrowserModel, request: HistoryClearRequest) {
        self.model = model
        _profileID = State(initialValue: request.profileID)
    }

    var body: some View {
        Form {
            // Sheets don't show their navigation title, so the sheet names itself.
            Section {
                // Radio buttons: a pop-up in a sheet has no action VoiceOver can press, which the
                // audit fails on (as in the New Space and Website Permissions sheets).
                Picker("Clear", selection: $range) {
                    ForEach(HistoryClearRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("historyClearRange")
                if model.allProfiles.count > 1 {
                    Picker("Profile", selection: $profileID) {
                        Text("All Profiles").tag(Profile.ID?.none)
                        ForEach(model.allProfiles) { Text($0.name).tag(Profile.ID?.some($0.id)) }
                    }
                    .pickerStyle(.radioGroup)
                    .accessibilityIdentifier("historyClearProfile")
                }
            } header: {
                Text("Clear History")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } footer: {
                Text(Self.message(for: range, in: scope))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("historyClearMessage")
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .navigationTitle("Clear History")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            // Not the default button, so Return never clears anything.
            ToolbarItem(placement: .destructiveAction) {
                Button("Clear History", role: .destructive) {
                    let range = range, profileID = profileID
                    dismiss()
                    Task { await model.clearHistory(range, profileID: profileID) }
                }
                .accessibilityIdentifier("confirmClearHistory")
            }
        }
    }

    /// Whose history it clears.
    enum Scope {
        /// A profile with one Space, or with several, which share its history.
        case oneSpace, severalSpaces
        case everyProfile
    }

    private var scope: Scope {
        let profiles = model.allProfiles
        if profileID == nil, profiles.count > 1 { return .everyProfile }
        let chosen = profileID ?? profiles.first?.id
        return model.spaces.filter { $0.profileID == chosen }.count > 1 ? .severalSpaces : .oneSpace
    }

    /// What clearing does, plainly.
    static func message(for range: HistoryClearRange, in scope: Scope) -> String {
        let place = switch scope {
        case .oneSpace: ""
        case .severalSpaces: " in any of the profile's Spaces"
        case .everyProfile: " in any profile"
        }
        let pages = range == .all
            ? "Every page you visited\(place) is deleted, and closed tabs can't be reopened."
            : "Pages you visited\(place) in this time are deleted, with any earlier visits to them, and tabs you closed in it can't be reopened."
        return pages + " Open tabs stay, but may lose those pages from Back and Forward. Downloads, cookies, and website data stay. This can't be undone."
    }
}
#endif
