import AxoCore
import Foundation
import Testing
@testable import AxoUI
@testable import AxoWeb

@MainActor
struct FavoritesModelTests {
    let store: TabStore
    let model: BrowserModel

    init() async throws {
        store = try TabStore.makeInMemory()
        model = BrowserModel(store: store, pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
    }

    /// Opens and selects a tab on a page that never loads (a closed loopback port).
    private func openTab(_ path: String) async throws -> AxoCore.Tab.ID {
        await model.openTab(url: URL(string: "http://127.0.0.1:9/\(path)")!)
        return try #require(model.selectedTabID)
    }

    @Test func aTabBecomesAFavoriteWithoutReloading() async throws {
        let id = try await openTab("mail")
        let webView = try #require(model.pool.liveWebView(for: id))

        await model.addToFavorites(id)
        #expect(model.favorites.map(\.id) == [id])
        #expect(!model.tabs.contains { $0.id == id }, "It leaves the sidebar's tabs")
        #expect(model.selectedTabID == id && model.selectedTab == nil)
        #expect(model.shownTab?.id == id, "It's still showing")
        #expect(model.pool.liveWebView(for: id) === webView, "Same page, no reload")
    }

    @Test func favoritesAreSharedByTheProfilesSpaces() async throws {
        let id = try await openTab("mail")
        await model.addToFavorites(id)
        let home = try #require(model.space)
        let webView = try #require(model.pool.liveWebView(for: id))

        await model.createSpace(name: "Work")
        try await waitUntil { model.space?.name == "Work" }
        #expect(model.favorites.map(\.id) == [id], "Same profile, same favorites")
        model.select(id)
        #expect(model.pool.liveWebView(for: id) === webView, "The same page in every Space")

        await model.createSpace(name: "Private", newProfileName: "Private")
        try await waitUntil { model.space?.name == "Private" }
        try await waitUntil { model.favorites.isEmpty }
        #expect(model.shownTab == nil, "Another profile doesn't show it")

        await model.selectSpace(home.id)
        try await waitUntil { model.favorites.map(\.id) == [id] }
    }

    @Test func closingUnloadsAndRemovingDeletes() async throws {
        let tab = try await openTab("news")
        let id = try await openTab("mail")
        await model.addToFavorites(id)

        await model.closeSelectedTab()
        #expect(model.pool.liveWebView(for: id) == nil, "Its page unloads")
        #expect(model.favorites.map(\.id) == [id], "It stays a favorite")
        #expect(model.selectedTabID == tab, "The sidebar's first tab shows")

        await model.removeFavorite(id)
        #expect(model.favorites.isEmpty)
        try await waitUntilAsync { try await store.favorites.favorites(for: model.space!.profileID).isEmpty }
    }

    @Test func aFavoriteGoesBackToPinnedKeepingItsPage() async throws {
        let id = try await openTab("mail")
        await model.addToFavorites(id)
        let webView = try #require(model.pool.liveWebView(for: id))
        await model.moveFavoriteToPinned(id)
        #expect(model.favorites.isEmpty)
        #expect(model.selectedTab?.isPinned == true)
        #expect(model.pool.liveWebView(for: id) === webView)
    }

    @Test func theShownPageBecomesTheFavoritesHome() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "AxoFavoriteTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func page(_ name: String) throws -> URL {
            let url = directory.appending(path: "\(name).html")
            try "<title>\(name)</title>".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        await model.openTab(url: try page("inbox"))
        let id = try #require(model.selectedTabID)
        // WebKit can refuse a second file asked for while the first one is still loading.
        try await waitUntil { model.pool.state(for: id)?.title == "inbox" && model.pool.state(for: id)?.isLoading == false }
        await model.addToFavorites(id)
        let profileID = try #require(model.space).profileID
        let elsewhere = try page("archive")
        model.pool.load(elsewhere, in: id)
        try await waitUntil { model.pool.state(for: id)?.title == "archive" && model.pool.state(for: id)?.isLoading == false }

        await model.setFavoriteHome(id)

        let saved = try #require(try await store.favorites.favorites(for: profileID).first)
        #expect(saved.id == id)
        #expect(saved.url == elsewhere)
        #expect(saved.title == "archive")
    }

    #if os(macOS)
    /// A double-click's two clicks: the first shows the favorite, the second takes it home.
    @Test func aDoubleClickTakesAFavoriteHome() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func page(_ name: String) throws -> URL {
            let url = directory.appending(path: "\(name).html")
            try "<title>\(name)</title>".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let home = try page("inbox")
        await model.openTab(url: home)
        let id = try #require(model.selectedTabID)
        // WebKit can refuse a second file asked for while the first one is still loading.
        try await waitUntil { model.pool.state(for: id)?.title == "inbox" && model.pool.state(for: id)?.isLoading == false }
        await model.addToFavorites(id)
        let other = try await openTab("other")
        let elsewhere = try page("archive")
        model.pool.load(elsewhere, in: id)
        try await waitUntil { model.pool.state(for: id)?.title == "archive" && model.pool.state(for: id)?.isLoading == false }

        model.clickFavorite(id, clickCount: 1)
        #expect(model.selectedTabID == id)
        model.clickFavorite(id, clickCount: nil)
        #expect(model.pool.state(for: id)?.url == elsewhere, "One click, or the keyboard, only shows it")
        model.clickFavorite(id, clickCount: 2)
        try await waitUntil { model.pool.state(for: id)?.title == "inbox" && model.pool.state(for: id)?.isLoading == false }
        #expect(model.pool.state(for: id)?.url == home)
        #expect(model.selectedTabID == id)

        // On its home page, there's nowhere to go: the page isn't loaded again.
        model.goToFavoriteHome(id)
        #expect(model.pool.state(for: id)?.isLoading == false)
        // A tab isn't a favorite.
        model.goToFavoriteHome(other)
        #expect(model.pool.state(for: other)?.url?.path() != home.path())
    }
    #endif

    /// Otherwise a favorite saved without the slash would always look away from home, and a
    /// double-click would load it again.
    @Test func aSitesRootIsHomeWithAndWithoutItsSlash() throws {
        func same(_ a: String, _ b: String) -> Bool { BrowserModel.isSameAddress(URL(string: a)!, URL(string: b)!) }
        #expect(same("https://example.com", "https://example.com/"))
        #expect(same("https://example.com?q=1", "https://example.com/?q=1"))
        #expect(!same("https://example.com/a", "https://example.com/a/"), "Two pages, for a server")
        #expect(!same("https://example.com", "http://example.com/"))
        #expect(!same("https://example.com", "https://example.com/#top"))
    }

    @Test func favoritesReorderAndOpenByNumber() async throws {
        let profileID = try #require(model.space).profileID
        let a = try await store.favorites.add(url: URL(string: "http://127.0.0.1:9/a")!, profileID: profileID)
        let b = try await store.favorites.add(url: URL(string: "http://127.0.0.1:9/b")!, profileID: profileID)
        try await waitUntil { model.favorites.count == 2 }

        await model.moveFavorite(b.id, by: -1)
        try await waitUntil { model.favorites.map(\.id) == [b.id, a.id] }
        model.showFavorite(at: 1)
        #expect(model.selectedTabID == a.id && model.shownTab?.url == a.url)
        model.showFavorite(at: 5)
        #expect(model.selectedTabID == a.id, "No favorite there")
    }

    @Test func theCommandBarFindsFavorites() async throws {
        let profileID = try #require(model.space).profileID
        let favorite = try await store.favorites.add(url: URL(string: "http://127.0.0.1:9/inbox")!, title: "Inbox", profileID: profileID)
        try await waitUntil { model.favorites.count == 1 }
        model.showCommandBar()
        model.setCommandQuery("Inbox")
        #expect(model.commandResults.contains { if case .tab(let tab) = $0 { tab.id == favorite.id } else { false } })
    }
}
