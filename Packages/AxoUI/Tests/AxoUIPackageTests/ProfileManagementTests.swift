import AxoCore
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

@MainActor
struct ProfileManagementTests {
    let store: TabStore
    let model: BrowserModel
    private let removed = Removed()

    private final class Removed {
        var profiles: [Profile.ID] = []
    }

    init() async throws {
        store = try TabStore.makeInMemory()
        let pool = WebViewPool(makeDataStore: { _ in .nonPersistent() })
        let removed = removed
        pool.removeDataStore = { removed.profiles.append($0) }
        model = BrowserModel(store: store, pool: pool)
        model.announce = { _ in }
        await model.start()
    }

    @Test func profilesAreListedAddedAndRenamed() async throws {
        try await waitUntil { model.allProfiles.count == 1 }
        let work = try #require(await model.addProfile(named: "work"))
        await model.renameProfile(work.id, to: "Work")
        try await waitUntil { model.allProfiles.map(\.name) == [TabStore.defaultProfileName, "Work"] }
        #expect(model.spaces(using: work.id).isEmpty)
        #expect(model.spaces(using: try #require(model.space).profileID).count == 1)
    }

    /// A profile deleted on another device goes from the store alone, and the model only notices.
    @Test func aProfileDeletedElsewhereTakesItsDownloadsAlong() async throws {
        let home = try #require(model.space)
        let work = try #require(await model.addProfile(named: "Work"))
        let downloads = model.pool.downloads
        downloads.remember(in: store.downloads)
        _ = downloads.begin(sourceURL: nil, sourceTabID: nil, profileID: work.id) {}
        let kept = downloads.begin(sourceURL: nil, sourceTabID: nil, profileID: home.profileID) {}
        try await waitUntil { model.allProfiles.count == 2 }
        #expect(downloads.items.count == 2)

        try await store.deleteProfile(id: work.id)
        try await waitUntil { downloads.items.map(\.id) == [kept.id] }
        #expect(kept.isActive)
    }

    @Test func deletingAProfileMovesItsSpacesAndRemovesItsData() async throws {
        let home = try #require(model.space)
        let work = try #require(await model.addProfile(named: "Work"))
        await model.openTab(url: URL(string: "about:blank")!)
        let tabID = try #require(model.selectedTabID)
        let oldWebView = try #require(model.pool.liveWebView(for: tabID))

        let downloads = model.pool.downloads
        _ = downloads.begin(sourceURL: nil, sourceTabID: nil, profileID: home.profileID) {}
        let kept = downloads.begin(sourceURL: nil, sourceTabID: nil, profileID: work.id) {}

        await model.deleteProfile(home.profileID, movingSpacesTo: work.id)
        #expect(downloads.items.map(\.id) == [kept.id], "Its downloads leave the list")
        // The Space and the profile list come from separate observations, in either order.
        try await waitUntil { model.space?.profileID == work.id && model.allProfiles.map(\.id) == [work.id] }
        #expect(removed.profiles == [home.profileID])
        #expect(model.allProfiles.map(\.id) == [work.id])
        #expect(model.selectedTabID == tabID, "The tab stays selected")
        #expect(model.pool.liveWebView(for: tabID) !== oldWebView, "Its page reloads with the new profile's data")
    }

    /// A Space and its profile often share a name, so each question says which one it deletes, and
    /// the Space's says where its profile goes once nothing else uses it.
    @Test func deleteQuestionsTellASpaceFromItsProfile() async throws {
        let home = try #require(model.space)
        try await waitUntil { model.allProfiles.count == 1 }
        #expect(!model.spaceDeletionMessage(for: home).contains("Settings"), "The only profile can't be deleted")

        let work = try #require(await model.addProfile(named: "Work", firstSpaceName: "Work"))
        try await waitUntil { model.allProfiles.count == 2 && model.spaces.count == 2 }
        let space = try #require(model.spaces(using: work.id).first)
        #expect(BrowserModel.spaceDeletionTitle(for: space) == "Delete the Space “Work”?")
        #expect(BrowserModel.profileDeletionTitle(for: work) == "Delete the profile “Work”?")
        #expect(model.spaceDeletionMessage(for: space) == "Its tabs will be closed. Its profile and website data are kept."
            + " No other Space uses the profile “Work”; you can delete it in Settings › Profiles.")

        // Asked with the record from before it moved, it goes by the profile the Space has now.
        await model.moveSpace(space.id, toProfile: home.profileID)
        try await waitUntil { model.spaces(using: home.profileID).count == 2 }
        #expect(!model.spaceDeletionMessage(for: space).contains("Settings"), "Home uses its profile too")
        await model.moveSpace(space.id, toProfile: work.id)
        try await waitUntil { model.spaces(using: work.id).count == 1 }

        await model.moveSpace(home.id, toProfile: work.id)
        try await waitUntil { model.spaces(using: work.id).count == 2 }
        #expect(model.spaceDeletionMessage(for: space) == "Its tabs will be closed. Its profile and website data are kept.")
    }

    @Test func spacesMoveBetweenProfiles() async throws {
        let home = try #require(model.space)
        let work = try #require(await model.addProfile(named: "Work"))
        await model.moveSpace(home.id, toProfile: work.id)
        try await waitUntil { model.space?.profileID == work.id }
        #expect(model.spaces(using: work.id).map(\.id) == [home.id])
    }

    @Test func theLastProfileCantBeDeleted() async throws {
        let home = try #require(model.space)
        await model.deleteProfile(home.profileID, movingSpacesTo: nil)
        #expect(model.alertMessage != nil)
        #expect(removed.profiles.isEmpty)
    }
}
