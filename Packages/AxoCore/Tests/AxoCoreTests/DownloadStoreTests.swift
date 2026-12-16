import Foundation
import Testing
@testable import AxoCore

struct DownloadStoreTests {
    private let store: DownloadStore
    private let tabs: TabStore
    private let profileID: Profile.ID
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() async throws {
        tabs = try TabStore.makeInMemory()
        profileID = try await tabs.bootstrap().profileID
        store = tabs.downloads
    }

    private func record(_ name: String, at offset: TimeInterval) -> DownloadRecord {
        DownloadRecord(id: UUID(), profileID: profileID, filename: name, sourceURL: URL(string: "https://example.com/\(name)"), path: "/tmp/\(name)",
                       state: .inProgress, byteCount: 4, startedAt: start + offset)
    }

    @Test func downloadsAreKeptNewestFirstAndUpdated() async throws {
        var first = record("a", at: 0)
        let second = record("b", at: 1)
        try await store.save(first)
        try await store.save(second)
        first.state = .failed
        first.message = "The network went away."
        try await store.save(first)
        #expect(try await store.all() == [second, first])

        try await store.delete(second.id)
        #expect(try await store.all() == [first])
    }

    @Test func clearingKeepsTheOnesNamed() async throws {
        let kept = record("kept", at: 0)
        for item in [kept, record("a", at: 1), record("b", at: 2)] { try await store.save(item) }
        try await store.deleteAll(except: [kept.id])
        #expect(try await store.all() == [kept])
        try await store.deleteAll(except: [])
        #expect(try await store.all().isEmpty)
    }

    @Test func theOldestGoBeyondTheLimit() async throws {
        for index in 0...DownloadStore.limit { try await store.save(record("\(index)", at: TimeInterval(index))) }
        let names = try await store.all().map(\.filename)
        #expect(names.count == DownloadStore.limit && names.first == "\(DownloadStore.limit)" && names.last == "1")
    }

    @Test func deletingAProfileForgetsItsDownloadsOnly() async throws {
        let work = try await tabs.createProfile(name: "Work").id
        let kept = record("kept", at: 0)
        var gone = record("gone", at: 1)
        gone.profileID = work
        for item in [kept, gone] { try await store.save(item) }
        try await tabs.deleteProfile(id: work)
        #expect(try await store.all() == [kept])
    }
}
