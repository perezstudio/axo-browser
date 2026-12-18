import AxoCore
import AxoWeb
import Foundation

/// Favorites: the grid above the pinned tabs, shared by every Space of a profile. A favorite's
/// web view is keyed by its ID, so it's the same page in every Space of the profile.
extension BrowserModel {
    /// The selected favorite, if a favorite is showing.
    public var selectedFavorite: Favorite? {
        favorites.first { $0.id == selectedTabID }
    }

    /// The page showing: the selected tab, or the selected favorite as a stand-in tab.
    public var shownTab: AxoCore.Tab? {
        if let selectedTab { return selectedTab }
        guard let favorite = selectedFavorite, let space else { return nil }
        return favorite.tab(in: space.id)
    }

    /// Whether an ID belongs to one of the current profile's favorites.
    public func isFavorite(_ id: AxoCore.Tab.ID) -> Bool {
        favorites.contains { $0.id == id }
    }

    /// Whether a favorite's page has moved away from its home page.
    public func favoriteHasLeftHome(_ favorite: Favorite) -> Bool {
        guard let url = pool.state(for: favorite.id)?.url else { return false }
        return !Self.isSameAddress(url, favorite.url)
    }

    /// Whether two addresses are the same page: a site's root is, with and without its slash,
    /// which a page reports and a favorite may not have.
    static func isSameAddress(_ a: URL, _ b: URL) -> Bool {
        func withRoot(_ url: URL) -> URL {
            guard url.host() != nil, url.path().isEmpty,
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            components.percentEncodedPath = "/"
            return components.url ?? url
        }
        return a == b || withRoot(a) == withRoot(b)
    }

    /// Shows favorite number `index` (0-based), as ⌘1–⌘9 do.
    public func showFavorite(at index: Int) {
        guard favorites.indices.contains(index) else { return }
        select(favorites[index].id)
    }

    /// Makes a tab a favorite of its Space's profile. It keeps its page and stays selected.
    public func addToFavorites(_ tabID: AxoCore.Tab.ID) async {
        await recordingUndo("Add to Favorites") { await makeFavorite(tabID) }
    }

    private func makeFavorite(_ tabID: AxoCore.Tab.ID) async {
        guard let space else { return }
        do {
            let favorite = try await store.favorites.add(fromTab: tabID)
            // Update both lists before the next frame, so the page never disappears.
            favorites = try await store.favorites.favorites(for: space.profileID)
            tabs = try await store.tabs(in: space.id)
            onTabEvent?(.closed(tabID))
            if selectedTabID == tabID { activateSelectedTab() }
            postNotice("Added \(Self.title(of: favorite)) to Favorites", undo: undoForNotice())
        } catch {
            report(error, "Axo couldn't add the favorite.")
        }
    }

    /// Removes a favorite, closing its page.
    public func removeFavorite(_ id: Favorite.ID) async {
        await recordingUndo("Remove from Favorites") { await deleteFavorite(id) }
    }

    private func deleteFavorite(_ id: Favorite.ID) async {
        guard let favorite = favorites.first(where: { $0.id == id }) else { return }
        do {
            try await store.favorites.remove(id)
            favorites.removeAll { $0.id == id }
            prompts.dismissAll(from: id)
            pool.discard(id)
            if selectedTabID == id { select(visibleTabOrder.first) }
            postNotice("Removed \(Self.title(of: favorite)) from Favorites", undo: undoForNotice())
        } catch {
            report(error, "Axo couldn't remove the favorite.")
        }
    }

    /// Turns a favorite into a pinned tab of the current Space (or, with `pinned` false, a tab
    /// in its tabs section), keeping its page.
    public func moveFavoriteToPinned(_ id: Favorite.ID, pinned: Bool = true) async {
        await recordingUndo(pinned ? "Pin Favorite" : "Move to Sidebar") { await favoriteToTab(id, pinned: pinned) }
    }

    private func favoriteToTab(_ id: Favorite.ID, pinned: Bool) async {
        guard let space else { return }
        do {
            try await store.favorites.moveToTab(id, in: space.id, pinned: pinned)
            tabs = try await store.tabs(in: space.id)
            favorites.removeAll { $0.id == id }
            onTabEvent?(.opened(id))
            if selectedTabID == id { activateSelectedTab() }
        } catch {
            report(error, "Axo couldn't pin the favorite.")
        }
    }

    /// Moves a favorite in the grid, after `anchor` or first when it's `nil`. The grid shows it
    /// there at once, before it's saved.
    public func moveFavorite(_ id: Favorite.ID, after anchor: Favorite.ID?) async {
        let before = favorites.map(\.id)
        var shown: [Favorite.ID]?
        if let moving = favorites.first(where: { $0.id == id }) {
            var order = favorites.filter { $0.id != id }
            let index = anchor.map { anchor in order.firstIndex { $0.id == anchor }.map { $0 + 1 } } ?? 0
            if let index {
                order.insert(moving, at: index)
                favorites = order
                shown = order.map(\.id)
            }
        }
        let saved = await recordingUndo("Move Favorite") { () -> Error? in
            do {
                try await store.favorites.move(id, after: anchor)
                return nil
            } catch {
                return error
            }
        }
        if let error = saved {
            // Back where it was, unless something else has changed the order meanwhile (a later
            // move, or a sync), with the favorites' latest records.
            if let shown, favorites.map(\.id) == shown {
                let latest = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                favorites = before.compactMap { latest[$0] }
            }
            report(error, "Axo couldn't move the favorite.")
        }
    }

    /// Moves a favorite one place earlier (`-1`) or later (`1`) in the grid.
    public func moveFavorite(_ id: Favorite.ID, by offset: Int) async {
        guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard favorites.indices.contains(target) else { return }
        var order = favorites
        order.remove(at: index)
        await moveFavorite(id, after: target > 0 ? order[target - 1].id : nil)
    }

    #if os(macOS)
    /// A click on a favorite's tile, the `clickCount`th in a row: shows it, and a double-click
    /// takes its page back to the favorite's address, as in Arc. `nil` is a press from the
    /// keyboard or VoiceOver.
    func clickFavorite(_ id: Favorite.ID, clickCount: Int?) {
        select(id)
        if clickCount == 2 { goToFavoriteHome(id) }
    }
    #endif

    /// Takes a favorite's page back to its home page, unless it's there.
    public func goToFavoriteHome(_ id: Favorite.ID) {
        guard let favorite = favorites.first(where: { $0.id == id }), favoriteHasLeftHome(favorite) else { return }
        pool.load(favorite.url, in: id)
    }

    /// Makes a favorite's current page its home page.
    public func setFavoriteHome(_ id: Favorite.ID) async {
        guard let url = pool.state(for: id)?.url else { return }
        do {
            try await store.favorites.setHome(url, title: pool.state(for: id)?.title ?? "", for: id)
        } catch {
            report(error, "Axo couldn't change the favorite.")
        }
    }

    /// Unloads a favorite: its page goes away and returns to its home page next time.
    func closeFavorite(_ id: Favorite.ID) {
        guard let favorite = favorites.first(where: { $0.id == id }) else { return }
        prompts.dismissAll(from: id)
        pool.discard(id)
        if selectedTabID == id { select(visibleTabOrder.first) }
        announce("Unloaded \(Self.title(of: favorite))")
    }

    /// Starts showing `profileID`'s favorites, if they aren't already.
    func observeFavorites(for profileID: Profile.ID) async {
        guard favoritesProfileID != profileID else { return }
        favoritesProfileID = profileID
        let loaded = (try? await store.favorites.favorites(for: profileID)) ?? []
        // Another profile's favorites may have been asked for meanwhile; theirs win.
        guard favoritesProfileID == profileID else { return }
        favorites = loaded
        favoritesObservationTask?.cancel()
        let observation = store.favorites.observe(for: profileID)
        favoritesObservationTask = Task { [weak self] in
            do {
                for try await _ in observation {
                    // Re-read, so a value observed before this model's own write can't undo it.
                    guard let self, self.favoritesProfileID == profileID else { return }
                    self.favorites = try await self.store.favorites.favorites(for: profileID)
                    self.scheduleOrganizingPrune()
                }
            } catch {
                self?.logger.error("Favorite observation failed: \(error)")
            }
        }
    }

    /// A favorite's title, or its host for one without a title.
    static func title(of favorite: Favorite) -> String {
        favorite.title.isEmpty ? (favorite.url.host() ?? favorite.url.absoluteString) : favorite.title
    }
}
