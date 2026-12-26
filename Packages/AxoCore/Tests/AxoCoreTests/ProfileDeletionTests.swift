import AxoPersistence
import Foundation
import Testing
@testable import AxoCore

/// Deleted profiles whose website data is still to delete (#57).
struct ProfileDeletionTests {
    @Test func aDeletedProfileIsListedUntilItsDataIsGone() async throws {
        let store = TabStore(database: try AppDatabase.makeInMemory())
        let home = try await store.bootstrap()
        let work = try await store.createProfile(name: "Work"), play = try await store.createProfile(name: "Play")
        #expect(try await store.unfinishedProfileDeletions().isEmpty)

        try await store.deleteProfile(id: work.id)
        try await store.deleteProfile(id: home.profileID, movingSpacesTo: play.id)
        #expect(Set(try await store.unfinishedProfileDeletions()) == [work.id, home.profileID])

        try await store.finishProfileDeletion(id: work.id)
        #expect(try await store.unfinishedProfileDeletions() == [home.profileID])
        #expect(try await store.profiles().map(\.id) == [play.id])
    }
}
