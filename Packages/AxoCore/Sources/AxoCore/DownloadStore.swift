import AxoPersistence
import Foundation
import GRDB

/// A download as it's remembered after Axo quits. The file itself stays where it was saved.
public struct DownloadRecord: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "download"

    /// How a download stood when it was last saved.
    public enum State: String, Codable, Sendable {
        /// Still running. Read after a launch, it means Axo quit before it finished.
        case inProgress
        case finished
        case failed
        case cancelled
    }

    /// The download's identifier in the list.
    public var id: UUID
    /// The profile that downloaded it. Deleting the profile deletes the record, never the file.
    public var profileID: Profile.ID
    /// The file's name.
    public var filename: String
    /// The web address it came from, if it had one.
    public var sourceURL: URL?
    /// Where the file was saved, once chosen.
    public var path: String?
    /// How it stood.
    public var state: State
    /// What went wrong, described for display, when it failed.
    public var message: String?
    /// The file's size in bytes, if known.
    public var byteCount: Int64?
    /// When it started, which orders the list.
    public var startedAt: Date

    /// Creates a record.
    public init(id: UUID, profileID: Profile.ID, filename: String, sourceURL: URL? = nil, path: String? = nil, state: State,
                message: String? = nil, byteCount: Int64? = nil, startedAt: Date) {
        self.id = id
        self.profileID = profileID
        self.filename = filename
        self.sourceURL = sourceURL
        self.path = path
        self.state = state
        self.message = message
        self.byteCount = byteCount
        self.startedAt = startedAt
    }

    /// Column names, for building queries.
    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let startedAt = Column(CodingKeys.startedAt)
    }
}

/// Remembers the downloads list across launches. It stays on this device: it never syncs.
public final class DownloadStore: Sendable {
    /// The most downloads remembered; the oldest go first.
    public static let limit = 500

    private let database: AppDatabase

    /// Creates a store over `database`. Usually reached through ``TabStore/downloads``.
    public init(database: AppDatabase) {
        self.database = database
    }

    /// The downloads remembered, newest first.
    public func all() async throws -> [DownloadRecord] {
        try await database.writer.read { db in
            try DownloadRecord.order(DownloadRecord.Columns.startedAt.desc).fetchAll(db)
        }
    }

    /// Adds or updates a download, forgetting the oldest beyond ``limit``.
    public func save(_ record: DownloadRecord) async throws {
        try await database.writer.write { db in
            try record.save(db)
            try db.execute(sql: """
                DELETE FROM download WHERE id NOT IN (SELECT id FROM download ORDER BY startedAt DESC LIMIT ?)
                """, arguments: [Self.limit])
        }
    }

    /// Forgets one download.
    public func delete(_ id: UUID) async throws {
        _ = try await database.writer.write { db in try DownloadRecord.deleteOne(db, key: id) }
    }

    /// Forgets every download but these.
    public func deleteAll(except ids: Set<UUID>) async throws {
        _ = try await database.writer.write { db in
            try DownloadRecord.filter(!ids.contains(DownloadRecord.Columns.id)).deleteAll(db)
        }
    }
}

extension TabStore {
    /// The downloads list, in the same database as the sidebar.
    public var downloads: DownloadStore {
        DownloadStore(database: database)
    }
}
