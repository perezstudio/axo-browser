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
        let url = visit.page.url, profileID = visit.page.profileID, now = Date()
        do {
            // Axo's first, so the row goes at once, and again once the engine has none of it: a
            // visit an extension had just added could have been on its way here.
            try await store.history.forget(url, through: now, profileID: profileID)
            await pool.deleteHistory(of: [url], profileID: profileID)
            await engineHistoryChangesApplied()
            try await store.history.forget(url, through: now, profileID: profileID)
            announce("Deleted \(visit.page.title.isEmpty ? url.host() ?? "page" : visit.page.title) from history")
        } catch {
            report(error, "Axo couldn't delete the page from history.")
        }
    }

    /// Clears the history of a profile, or of every profile for `nil`, and the engine's copy. A
    /// page last visited in `range` goes with its earlier visits; tabs closed in it can't be
    /// reopened. Open tabs, downloads, and website data stay.
    public func clearHistory(_ range: HistoryClearRange, profileID: Profile.ID?) async {
        let now = Date(), start = range.start(now: now)
        do {
            let profiles = try await store.profiles().map(\.id)
            let cleared = profileID.map { id in profiles.filter { $0 == id } } ?? profiles
            // Undoing a closed tab or a deleted Space would bring back what's being cleared.
            organizingHistory = OrganizingHistory()
            // Every profile's rows first, so the lists empty at once, then the engine's copies.
            var pages: [Profile.ID: [URL]] = [:]
            for id in cleared { pages[id] = try await store.history.clear(from: start, through: now, profileID: id) }
            for id in cleared {
                await pool.deleteHistory(from: start, to: start == nil ? nil : now, profileID: id)
                // Pages also visited before the range, which Axo forgets whole.
                if start != nil { await pool.deleteHistory(of: pages[id] ?? [], profileID: id) }
                // A visit an extension had just added could have been on its way here.
                await engineHistoryChangesApplied()
                try await store.history.clear(from: start, through: now, profileID: id)
            }
            postNotice("History cleared")
        } catch {
            report(error, "Axo couldn't clear history.")
        }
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
                Picker("Clear", selection: $range) {
                    ForEach(HistoryClearRange.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("historyClearRange")
                if model.allProfiles.count > 1 {
                    Picker("Profile", selection: $profileID) {
                        Text("All Profiles").tag(Profile.ID?.none)
                        Divider()
                        ForEach(model.allProfiles) { Text($0.name).tag(Profile.ID?.some($0.id)) }
                    }
                    .accessibilityIdentifier("historyClearProfile")
                }
            } header: {
                Text("Clear History")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } footer: {
                Text(Self.message(for: range, hasSeveralSpaces: model.spaces.count > 1))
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

    /// What clearing does, plainly. History belongs to a profile, whose Spaces share it.
    static func message(for range: HistoryClearRange, hasSeveralSpaces: Bool) -> String {
        let place = hasSeveralSpaces ? " in any of the profile's Spaces" : ""
        let pages = range == .all
            ? "Every page you visited\(place) is deleted, and closed tabs can't be reopened."
            : "Pages you visited\(place) in this time are deleted, with any earlier visits to them, and tabs you closed in it can't be reopened."
        return pages + " Open tabs, downloads, cookies, and website data stay. This can't be undone."
    }
}
#endif
