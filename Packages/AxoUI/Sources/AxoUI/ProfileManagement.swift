import AxoCore
import AxoWeb
import Foundation

extension BrowserModel {
    /// The Spaces that use a profile, in sidebar order.
    public func spaces(using profileID: Profile.ID) -> [Space] {
        spaces.filter { $0.profileID == profileID }
    }

    /// The question before deleting a Space. It says it's the Space, since a profile can have the
    /// same name and asks a question of its own (``profileDeletionTitle(for:)``).
    static func spaceDeletionTitle(for space: Space?) -> String {
        "Delete the Space “\(space?.name ?? "")”?"
    }

    /// What deleting a Space does and keeps and, when no other Space uses its profile, where to
    /// delete that too.
    func spaceDeletionMessage(for space: Space) -> String {
        let message = "Its tabs will be closed. Its profile and website data are kept."
        // The Space as it is now: it can have moved to another profile since it was asked about.
        let space = spaces.first { $0.id == space.id } ?? space
        guard allProfiles.count > 1, !spaces(using: space.profileID).contains(where: { $0.id != space.id }),
              let profile = allProfiles.first(where: { $0.id == space.profileID }) else { return message }
        return message + " No other Space uses the profile “\(profile.name)”; you can delete it in Settings › Profiles."
    }

    /// The question before deleting a profile.
    static func profileDeletionTitle(for profile: Profile) -> String {
        "Delete the profile “\(profile.name)”?"
    }

    /// Creates a profile with its first Space (#176) and shows that Space.
    @discardableResult
    public func addProfile(named name: String, firstSpaceName: String) async -> Profile? {
        guard let profile = await addProfile(named: name) else { return nil }
        await createSpace(name: firstSpaceName, profileID: profile.id)
        return profile
    }

    /// Creates a profile with its own cookies and website data.
    @discardableResult
    public func addProfile(named name: String) async -> Profile? {
        do {
            return try await store.createProfile(name: name)
        } catch {
            report(error, "Axo couldn't create the profile.")
            return nil
        }
    }

    /// Renames a profile.
    public func renameProfile(_ id: Profile.ID, to name: String) async {
        do {
            try await store.renameProfile(id: id, to: name)
        } catch {
            report(error, "Axo couldn't rename the profile.")
        }
    }

    /// Deletes a profile and its website data for good, first moving the Spaces that use it to
    /// `replacement`. Those Spaces' pages reload with their new profile's cookies.
    public func deleteProfile(_ id: Profile.ID, movingSpacesTo replacement: Profile.ID?) async {
        let name = allProfiles.first { $0.id == id }?.name ?? "Profile"
        do {
            let movedTabs = try await store.deleteProfile(id: id, movingSpacesTo: replacement)
            await discardWebViews(for: movedTabs)
            await pool.downloads.removeDownloads(ofDeletedProfiles: [id])
            await removeData(ofDeletedProfile: id)
            announce("Deleted \(name)")
        } catch {
            report(error, "Axo couldn't delete the profile.")
        }
    }

    /// Deletes the website data of profiles deleted earlier that still have it (#57): quitting or
    /// the engine cut the deletion short, or they were deleted on another device. Only profiles
    /// the database recorded as deleted, never folders it merely doesn't know.
    func finishProfileDeletions() async {
        for id in (try? await store.unfinishedProfileDeletions()) ?? [] {
            // Starting the engine takes a while, and iCloud can bring the profile back meanwhile.
            await pool.waitUntilEngineStarted()
            guard (try? await store.unfinishedProfileDeletions().contains(id)) == true else { continue }
            await removeData(ofDeletedProfile: id)
        }
    }

    /// Deletes a deleted profile's website data, and forgets the profile once that's certain; if
    /// it isn't, the next launch tries again.
    private func removeData(ofDeletedProfile id: Profile.ID) async {
        guard await pool.removeWebsiteData(for: id) else { return }
        try? await store.finishProfileDeletion(id: id)
    }

    /// Moves a Space to another profile. Its pages reload with that profile's cookies and
    /// website data.
    public func moveSpace(_ spaceID: Space.ID, toProfile profileID: Profile.ID) async {
        do {
            await discardWebViews(for: try await store.moveSpace(id: spaceID, toProfile: profileID))
        } catch {
            report(error, "Axo couldn't move the Space.")
        }
    }

    /// Signs a profile out of every site by removing its cookies and website data.
    public func clearWebsiteData(for profileID: Profile.ID) async {
        guard await pool.clearWebsiteData(for: profileID) else {
            alertMessage = "Axo couldn't clear the profile's website data. Quit and reopen Axo, then try again."
            return
        }
        // That clears the engine's own copy of site answers too; Axo's still count.
        await syncLastingPermissions(profileID: profileID)
        announce("Website data cleared")
    }

    /// Discards tabs' pages, which belong to their old profile's website data. If the shown
    /// Space moved, it takes its new profile first (from the store, without waiting for the Spaces
    /// observation), so its shown tab's new page uses the new profile's data, never the old one's.
    private func discardWebViews(for tabIDs: [AxoCore.Tab.ID]) async {
        for tabID in tabIDs {
            if fullscreenTabID == tabID { exitPageFullscreen() }
            prompts.dismissAll(from: tabID)
            pool.discard(tabID)
        }
        // Without the Space's new record (a failed read, or one a newer read overtook, which makes
        // the page itself), the page waits: made now, it would use the old profile.
        guard (try? await refreshSpaces()) == true else { return }
        if let selectedTabID, tabIDs.contains(selectedTabID), !pool.isLive(selectedTabID) {
            activateSelectedTab()
        }
    }

    func observeProfiles() {
        profilesObservationTask?.cancel()
        let observation = store.observeProfiles()
        profilesObservationTask = Task { [weak self] in
            do {
                for try await profiles in observation {
                    guard let self else { return }
                    allProfiles = profiles
                    // Also for ones deleted on another device, before this first heard of them too.
                    await pool.downloads.removeDownloads(ofProfilesOtherThan: Set(profiles.map(\.id)))
                }
            } catch {
                self?.logger.error("Profile observation failed: \(error)")
            }
        }
    }
}

extension BrowserModel {
    /// Sets a Space's color and icon; `nil` clears either.
    public func setSpaceAppearance(_ spaceID: Space.ID, color: SpaceColor?, icon: String?) async {
        do {
            try await store.setSpaceAppearance(id: spaceID, color: color?.rawValue, icon: icon)
        } catch {
            report(error, "Axo couldn't change the Space.")
        }
    }

    /// Moves a Space in the Space order, after `anchor` or first when it's `nil`.
    public func moveSpace(_ spaceID: Space.ID, after anchor: Space.ID?) async {
        await recordingUndo("Move Space", in: OrganizingScope()) { await placeSpace(spaceID, after: anchor) }
    }

    private func placeSpace(_ spaceID: Space.ID, after anchor: Space.ID?) async {
        do {
            // The Space observation updates `spaces`.
            try await store.moveSpace(id: spaceID, after: anchor)
        } catch {
            report(error, "Axo couldn't move the Space.")
        }
    }
}
