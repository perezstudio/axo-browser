import AxoPersistence
import Foundation
import GRDB

// Undo and Redo for organizing the sidebar (#118). An action is recorded as the rows it changed:
// a snapshot of the rows it could touch is taken before and after it, and the difference is the
// step. Undoing writes the rows back as they were, sort keys included, so things come back to
// exactly their places; redoing writes them as the action left them. Both are ordinary writes,
// so the sync triggers send them like any other change.

/// A table whose rows organizing the sidebar changes, parents before children.
public enum OrganizingTable: String, CaseIterable, Hashable, Sendable {
    case space
    case tabSplit
    case folder
    case tab
    case favorite
    case linkRoute
    case historyVisit

    /// The columns that name a row.
    var primaryKey: [String] {
        self == .historyVisit ? ["historyItemID", "spaceID"] : ["id"]
    }

    /// Columns that change on their own as pages load and the person browses (a tab's address
    /// and title, when it was last shown), and a folder's open or closed state. An undo never
    /// puts these back, so it never takes a page back to an earlier address or reopens a
    /// folder the person closed since.
    var volatileColumns: Set<String> {
        switch self {
        case .tab: ["url", "title", "lastActiveAt"]
        case .favorite: ["title"]
        case .folder: ["isExpanded"]
        case .historyVisit: ["visitedAt"]
        case .space, .tabSplit, .linkRoute: []
        }
    }

    /// Whether a step checks this table's rows are where it left them. History goes on its own
    /// (it can be cleared, and visits pile up), so a Space's visits come back where they can
    /// and never make a step stale.
    var tracksPresence: Bool { self != .historyVisit }
}

/// One row of an organizing table, named by its primary key.
public struct OrganizingRowKey: Hashable, Sendable {
    public let table: OrganizingTable
    let values: [DatabaseValue]

    /// The row of `table` whose ID is `id`.
    public init(_ table: OrganizingTable, id: UUID) {
        self.table = table
        values = [id.databaseValue]
    }

    init(table: OrganizingTable, values: [DatabaseValue]) {
        self.table = table
        self.values = values
    }

    /// The row's ID, for tables named by one.
    public var id: UUID? {
        guard values.count == 1 else { return nil }
        return UUID.fromDatabaseValue(values[0])
    }
}

/// Where a row is: gone, there, or (a tab) closed to the archive.
public enum OrganizingPresence: Hashable, Sendable {
    case absent
    case present
    case archived

    init(_ row: OrganizingRow?, in table: OrganizingTable) {
        guard let row else { self = .absent; return }
        if table == .tab, let archived = row["archivedAt"], !archived.isNull {
            self = .archived
        } else {
            self = .present
        }
    }
}

/// A row's columns.
typealias OrganizingRow = [String: DatabaseValue]

/// The rows an organizing action could change: the Spaces' tabs, folders, splits, and link
/// routes, the profiles' favorites, and every Space record (there are few, and creating,
/// deleting, and reordering Spaces changes them).
public struct OrganizingScope: Hashable, Sendable {
    public var spaceIDs: Set<Space.ID>
    public var profileIDs: Set<Profile.ID>
    /// Whether the Spaces' history visits are included, which only deleting a Space removes.
    public var includesHistory: Bool

    public init(spaceIDs: Set<Space.ID> = [], profileIDs: Set<Profile.ID> = [], includesHistory: Bool = false) {
        self.spaceIDs = spaceIDs
        self.profileIDs = profileIDs
        self.includesHistory = includesHistory
    }

    /// Both scopes' rows.
    public func union(_ other: OrganizingScope) -> OrganizingScope {
        OrganizingScope(spaceIDs: spaceIDs.union(other.spaceIDs), profileIDs: profileIDs.union(other.profileIDs),
                        includesHistory: includesHistory || other.includesHistory)
    }
}

/// The rows of a scope at one moment.
public struct OrganizingSnapshot: Sendable {
    let rows: [OrganizingRowKey: OrganizingRow]
}

/// What an organizing action changed: each row it inserted, deleted, or changed (in columns
/// other than ``OrganizingTable/volatileColumns``), as it was before and after.
public struct OrganizingChange: Sendable {
    struct Entry: Sendable {
        let key: OrganizingRowKey
        let before: OrganizingRow?
        let after: OrganizingRow?

        /// The columns the action changed, for a row that was there before and after.
        var changedColumns: [String] {
            guard let before, let after else { return [] }
            let volatile = key.table.volatileColumns
            return Set(before.keys).union(after.keys)
                .filter { !volatile.contains($0) && before[$0] != after[$0] }
                .sorted()
        }
    }

    let entries: [Entry]

    /// The difference between two snapshots of the same scope.
    public init(from before: OrganizingSnapshot, to after: OrganizingSnapshot) {
        var entries: [Entry] = []
        for key in Set(before.rows.keys).union(after.rows.keys) {
            let entry = Entry(key: key, before: before.rows[key], after: after.rows[key])
            if entry.before == nil || entry.after == nil || !entry.changedColumns.isEmpty {
                entries.append(entry)
            }
        }
        self.entries = entries
    }

    /// Whether the action changed nothing that an undo would put back.
    public var isEmpty: Bool { entries.isEmpty }

    /// Where each row the action changed is, before it (`undone`) or after it. History visits
    /// aren't included (``OrganizingTable/tracksPresence``).
    public func presence(undone: Bool) -> [OrganizingRowKey: OrganizingPresence] {
        var presence: [OrganizingRowKey: OrganizingPresence] = [:]
        for entry in entries where entry.key.table.tracksPresence {
            presence[entry.key] = OrganizingPresence(undone ? entry.before : entry.after, in: entry.key.table)
        }
        return presence
    }

    /// The tabs and favorites the action changed, as they were before it (`undone`) or after it:
    /// nil for one that wasn't there.
    public func tabStates(undone: Bool) -> [OrganizingTabState] {
        entries.compactMap { entry in
            guard entry.key.table == .tab || entry.key.table == .favorite, let id = entry.key.id else { return nil }
            let row = undone ? entry.before : entry.after
            return OrganizingTabState(
                id: id,
                isFavorite: entry.key.table == .favorite,
                presence: OrganizingPresence(row, in: entry.key.table),
                spaceID: row?["spaceID"].flatMap(UUID.fromDatabaseValue),
                profileID: row?["profileID"].flatMap(UUID.fromDatabaseValue)
            )
        }
    }

    /// A Space's profile as the step has it before it (`undone`) or after it, for a Space that
    /// comes back with the step.
    public func profileID(ofSpace id: Space.ID, undone: Bool) -> Profile.ID? {
        let entry = entries.first { $0.key == OrganizingRowKey(.space, id: id) }
        return (undone ? entry?.before : entry?.after)?["profileID"].flatMap(UUID.fromDatabaseValue)
    }

    /// Whether a closed tab `isDeleted` accepts, of a Space in `spaceIDs` or one of the profile's
    /// that the action made or deleted, is among the rows on either side.
    func holdsClosedTab(profileID: Profile.ID, spaceIDs: Set<Space.ID>, where isDeleted: (URL, Date) -> Bool) -> Bool {
        entries.contains { entry in
            entry.key.table == .tab && [entry.before, entry.after].contains { row in
                guard let row, let closed = row["archivedAt"].flatMap(Date.fromDatabaseValue),
                      let url = row["url"].flatMap(URL.fromDatabaseValue),
                      let spaceID = row["spaceID"].flatMap(UUID.fromDatabaseValue) else { return false }
                let isProfiles = spaceIDs.contains(spaceID)
                    || [true, false].contains { self.profileID(ofSpace: spaceID, undone: $0) == profileID }
                return isProfiles && isDeleted(url, closed)
            }
        }
    }

    /// The tables the action changed rows of.
    public var tables: Set<OrganizingTable> { Set(entries.map(\.key.table)) }

    /// The Spaces whose rows the action changed, on either side.
    public var spaceIDs: Set<Space.ID> {
        var ids: Set<Space.ID> = []
        for entry in entries {
            for row in [entry.before, entry.after].compactMap(\.self) {
                let column = entry.key.table == .space ? "id" : "spaceID"
                if let id = row[column].flatMap(UUID.fromDatabaseValue) { ids.insert(id) }
            }
        }
        return ids
    }
}

/// Where a tab or favorite an organizing step changed is on one side of the step.
public struct OrganizingTabState: Hashable, Sendable {
    public let id: UUID
    /// A favorite's row (a favorite made from a tab keeps the tab's ID).
    public let isFavorite: Bool
    public let presence: OrganizingPresence
    /// A tab's Space.
    public let spaceID: Space.ID?
    /// A favorite's profile.
    public let profileID: Profile.ID?
}

/// One action that can be undone, as Edit › Undo names it ("Delete Folder").
public struct OrganizingStep: Identifiable, Sendable {
    /// What the window showed on one side of the step: the Space and the selected tab or
    /// favorite, and the tab each other Space shows when it's next shown, which an undo or redo
    /// goes back to when the step changed them.
    public struct Focus: Hashable, Sendable {
        public var spaceID: Space.ID?
        public var tabID: UUID?
        public var remembered: [Space.ID: UUID]

        public init(spaceID: Space.ID?, tabID: UUID?, remembered: [Space.ID: UUID] = [:]) {
            self.spaceID = spaceID
            self.tabID = tabID
            self.remembered = remembered
        }
    }

    public let id: UUID
    /// The action's name, title case, for the menu ("Undo Delete Folder").
    public let name: String
    public let change: OrganizingChange
    public let before: Focus
    public let after: Focus

    public init(id: UUID = UUID(), name: String, change: OrganizingChange, before: Focus, after: Focus) {
        self.id = id
        self.name = name
        self.change = change
        self.before = before
        self.after = after
    }
}

/// The steps that can be undone and redone, latest last. Pure, so it's tested on its own.
public struct OrganizingHistory: Sendable {
    /// How many steps are kept; older ones are forgotten.
    public static let limit = 50

    public private(set) var undoSteps: [OrganizingStep] = []
    public private(set) var redoSteps: [OrganizingStep] = []

    public init() {}

    /// Adds a step that was just done. Nothing done before it can be redone any more.
    public mutating func record(_ step: OrganizingStep) {
        undoSteps.append(step)
        if undoSteps.count > Self.limit { undoSteps.removeFirst(undoSteps.count - Self.limit) }
        redoSteps.removeAll()
    }

    /// The step Undo would undo, and Redo redo.
    public var nextUndo: OrganizingStep? { undoSteps.last }
    public var nextRedo: OrganizingStep? { redoSteps.last }

    /// Takes the step `id` out of the history, wherever it is.
    @discardableResult
    public mutating func remove(_ id: OrganizingStep.ID) -> OrganizingStep? {
        if let index = undoSteps.firstIndex(where: { $0.id == id }) { return undoSteps.remove(at: index) }
        if let index = redoSteps.firstIndex(where: { $0.id == id }) { return redoSteps.remove(at: index) }
        return nil
    }

    /// Forgets the steps that would bring back, or still hold, a closed tab of `profileID`'s that
    /// the person deleted with its history (#59). `spaceIDs` are the profile's Spaces, and
    /// `isDeleted` gets a closed tab's address and when it was closed.
    public mutating func forgetClosedTabs(profileID: Profile.ID, spaceIDs: Set<Space.ID>, where isDeleted: (URL, Date) -> Bool) {
        let holds = { (step: OrganizingStep) in step.change.holdsClosedTab(profileID: profileID, spaceIDs: spaceIDs, where: isDeleted) }
        undoSteps.removeAll(where: holds)
        redoSteps.removeAll(where: holds)
    }

    /// Records that `step` was undone: Redo does it again.
    public mutating func didUndo(_ step: OrganizingStep) {
        remove(step.id)
        redoSteps.append(step)
    }

    /// Records that `step` was redone: Undo undoes it again.
    public mutating func didRedo(_ step: OrganizingStep) {
        remove(step.id)
        undoSteps.append(step)
    }

    /// Every row the steps change, to read where each is now for ``prune(current:)``.
    public var keys: Set<OrganizingRowKey> {
        Set((undoSteps + redoSteps).flatMap { $0.change.presence(undone: false).keys })
    }

    /// Forgets the steps that can no longer be undone or redone, because everything they act on
    /// went another way (a tab closed or deleted by other means, a Space deleted on another
    /// device), so Undo never does something surprising. A step with some of its rows still
    /// where it left them is kept, and acts on those alone (``TabStore/applyOrganizing(_:undoing:)``).
    /// `current` is where each of ``keys`` is now (a key it leaves out is gone). Each stack is
    /// followed from its next step, as if the steps before were undone (or redone) in turn, so a
    /// step that only works after the ones above it is kept. Returns the steps forgotten.
    @discardableResult
    public mutating func prune(current: [OrganizingRowKey: OrganizingPresence]) -> [OrganizingStep] {
        var forgotten: [OrganizingStep] = []
        undoSteps = Self.applicable(undoSteps, undoing: true, from: current, forgetting: &forgotten)
        redoSteps = Self.applicable(redoSteps, undoing: false, from: current, forgetting: &forgotten)
        return forgotten
    }

    private static func applicable(_ steps: [OrganizingStep], undoing: Bool, from current: [OrganizingRowKey: OrganizingPresence],
                                   forgetting forgotten: inout [OrganizingStep]) -> [OrganizingStep] {
        var state = current
        var kept: [OrganizingStep] = []
        for step in steps.reversed() {
            let leaving = step.change.presence(undone: !undoing)
            let arriving = step.change.presence(undone: undoing)
            let matching = leaving.filter { (state[$0.key] ?? .absent) == $0.value }.keys
            if matching.isEmpty {
                forgotten.append(step)
            } else {
                for key in matching { state[key] = arriving[key] }
                kept.append(step)
            }
        }
        return kept.reversed()
    }
}

extension TabStore {
    /// The rows of `scope` as they are now, for recording an organizing step.
    public func organizingSnapshot(of scope: OrganizingScope) async throws -> OrganizingSnapshot {
        try await database.writer.read { db in try Self.snapshot(of: scope, db) }
    }

    private static func snapshot(of scope: OrganizingScope, tables: [OrganizingTable] = OrganizingTable.allCases,
                                 _ db: Database) throws -> OrganizingSnapshot {
        do {
            var rows: [OrganizingRowKey: OrganizingRow] = [:]
            let spaces = scope.spaceIDs.map(\.databaseValue)
            let profiles = scope.profileIDs.map(\.databaseValue)
            for table in tables {
                let selection: (sql: String, arguments: [DatabaseValue])?
                switch table {
                case .space:
                    selection = ("SELECT * FROM space", [])
                case .favorite:
                    selection = profiles.isEmpty ? nil : ("SELECT * FROM favorite WHERE profileID IN \(Self.placeholders(profiles.count))", profiles)
                case .historyVisit:
                    selection = !scope.includesHistory || spaces.isEmpty ? nil
                        : ("SELECT * FROM historyVisit WHERE spaceID IN \(Self.placeholders(spaces.count))", spaces)
                case .tabSplit, .folder, .tab, .linkRoute:
                    selection = spaces.isEmpty ? nil
                        : ("SELECT * FROM \(table.rawValue) WHERE spaceID IN \(Self.placeholders(spaces.count))", spaces)
                }
                guard let selection else { continue }
                for row in try Row.fetchAll(db, sql: selection.sql, arguments: StatementArguments(selection.arguments)) {
                    let columns = columns(of: row)
                    let key = OrganizingRowKey(table: table, values: table.primaryKey.map { columns[$0] ?? .null })
                    rows[key] = columns
                }
            }
            return OrganizingSnapshot(rows: rows)
        }
    }

    /// Where each row is now.
    public func organizingPresence(of keys: Set<OrganizingRowKey>) async throws -> [OrganizingRowKey: OrganizingPresence] {
        try await database.writer.read { db in
            var presence: [OrganizingRowKey: OrganizingPresence] = [:]
            for key in keys {
                presence[key] = OrganizingPresence(try Self.row(key, db), in: key.table)
            }
            return presence
        }
    }

    /// Undoes (`undoing`) or redoes an organizing step: writes the rows it changed back as they
    /// were before it, or as it left them. Only rows still where the step left them (or, to
    /// redo, where the undo left them) are written: one closed, reopened, or deleted since is
    /// left as it is. When none are, or what's left can't stand on its own, nothing is written
    /// and it returns false: the step is stale. What's left can't stand when it would change a
    /// row the step doesn't name (deleting a Space or folder that has rows added since, which
    /// the database would delete or take out of it), break a reference (a tab whose folder
    /// went), put a folder inside itself, or leave a split with fewer than two tabs. History
    /// visits come back only for pages still in the history.
    public func applyOrganizing(_ change: OrganizingChange, undoing: Bool) async throws -> Bool {
        do {
            return try await writeOrganizing(change, undoing: undoing)
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY {
            return false
        } catch is StaleOrganizingStep {
            return false
        }
    }

    /// Whether ``applyOrganizing(_:undoing:)`` would write the step now, without writing it,
    /// so the window can get ready for it (or leave everything as it is).
    public func canApplyOrganizing(_ change: OrganizingChange, undoing: Bool) async throws -> Bool {
        do {
            _ = try await writeOrganizing(change, undoing: undoing, dryRun: true)
            return false
        } catch is WouldApplyOrganizing {
            return true
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY {
            return false
        } catch is StaleOrganizingStep {
            return false
        }
    }

    /// Thrown inside the write to roll it back.
    private struct StaleOrganizingStep: Error {}

    /// Thrown at the end of a dry run, which rolls back what it wrote.
    private struct WouldApplyOrganizing: Error {}

    /// The tables whose rows belong to a Space, which deleting a Space or folder can reach.
    /// History visits aren't checked: deleting a Space takes its history with it.
    private static let spaceTables: [OrganizingTable] = [.tabSplit, .folder, .tab, .linkRoute]

    private func writeOrganizing(_ change: OrganizingChange, undoing: Bool, dryRun: Bool = false) async throws -> Bool {
        try await database.writer.write { db in
            var skipped: Set<OrganizingRowKey> = []
            for (key, expected) in change.presence(undone: !undoing)
            where OrganizingPresence(try Self.row(key, db), in: key.table) != expected {
                skipped.insert(key)
            }
            guard skipped.count < change.presence(undone: !undoing).count else { return false }
            // Rows come back parents first, but a folder's parent, or a tab's split, can come
            // later in the same table: the database checks references when the write ends.
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            let order = Dictionary(uniqueKeysWithValues: OrganizingTable.allCases.enumerated().map { ($1, $0) })
            let entries = change.entries.filter { !skipped.contains($0.key) }.sorted { order[$0.key.table]! < order[$1.key.table]! }
            // The rows of the Spaces involved that the step doesn't write, which must come
            // through untouched.
            let scope = OrganizingScope(spaceIDs: change.spaceIDs)
            let written = Set(entries.map(\.key))
            let others = try Self.snapshot(of: scope, tables: Self.spaceTables, db).rows.filter { !written.contains($0.key) }
            // Inserts and updates first, then deletes, children first: a row moving out of a
            // folder or Space that goes has moved before the database's cascades could reach it.
            for entry in entries {
                guard let target = undoing ? entry.before : entry.after else { continue }
                if try Self.row(entry.key, db) != nil {
                    let columns = entry.changedColumns
                    guard !columns.isEmpty else { continue }
                    try Self.update(entry.key, columns: columns.map { ($0, target[$0] ?? .null) }, db)
                } else {
                    try Self.insert(target, into: entry.key.table, db)
                }
            }
            for entry in entries.reversed() where (undoing ? entry.before : entry.after) == nil {
                try Self.delete(entry.key, db)
            }
            let now = try Self.snapshot(of: scope, tables: Self.spaceTables, db).rows
            guard others.allSatisfy({ now[$0.key] == $0.value }),
                  try Self.foldersFormATree(in: change.spaceIDs, db),
                  try Self.splitsHaveTwoTabs(in: change.spaceIDs, db) else {
                throw StaleOrganizingStep()
            }
            if dryRun { throw WouldApplyOrganizing() }
            return true
        }
    }

    /// Whether no folder in `spaceIDs` is inside itself.
    private static func foldersFormATree(in spaceIDs: Set<Space.ID>, _ db: Database) throws -> Bool {
        guard !spaceIDs.isEmpty else { return true }
        let ids = spaceIDs.map(\.databaseValue)
        var parents: [DatabaseValue: DatabaseValue] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT id, parentID FROM folder WHERE spaceID IN \(placeholders(ids.count))",
                                    arguments: StatementArguments(ids)) {
            parents[row["id"]] = row["parentID"]
        }
        for start in parents.keys {
            var seen: Set<DatabaseValue> = [start]
            var next = parents[start]
            while let current = next, !current.isNull {
                guard seen.insert(current).inserted else { return false }
                next = parents[current]
            }
        }
        return true
    }

    /// Whether every split in `spaceIDs` has at least two tabs.
    private static func splitsHaveTwoTabs(in spaceIDs: Set<Space.ID>, _ db: Database) throws -> Bool {
        guard !spaceIDs.isEmpty else { return true }
        let ids = spaceIDs.map(\.databaseValue)
        return try Bool.fetchOne(db, sql: """
            SELECT NOT EXISTS (
                SELECT 1 FROM tabSplit WHERE spaceID IN \(placeholders(ids.count))
                AND (SELECT COUNT(*) FROM tab WHERE tab.splitID = tabSplit.id) < 2
            )
            """, arguments: StatementArguments(ids)) ?? true
    }

    private static func placeholders(_ count: Int) -> String {
        "(" + Array(repeating: "?", count: count).joined(separator: ", ") + ")"
    }

    private static func columns(of row: Row) -> OrganizingRow {
        var columns: OrganizingRow = [:]
        for (name, value) in row { columns[name] = value }
        return columns
    }

    private static func keyCondition(_ key: OrganizingRowKey) -> String {
        key.table.primaryKey.map { "\($0) = ?" }.joined(separator: " AND ")
    }

    private static func row(_ key: OrganizingRowKey, _ db: Database) throws -> OrganizingRow? {
        try Row.fetchOne(db, sql: "SELECT * FROM \(key.table.rawValue) WHERE \(keyCondition(key))",
                         arguments: StatementArguments(key.values)).map(columns(of:))
    }

    private static func delete(_ key: OrganizingRowKey, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM \(key.table.rawValue) WHERE \(keyCondition(key))", arguments: StatementArguments(key.values))
    }

    private static func update(_ key: OrganizingRowKey, columns: [(String, DatabaseValue)], _ db: Database) throws {
        let assignments = columns.map { "\($0.0) = ?" }.joined(separator: ", ")
        try db.execute(sql: "UPDATE \(key.table.rawValue) SET \(assignments) WHERE \(keyCondition(key))",
                       arguments: StatementArguments(columns.map(\.1) + key.values))
    }

    private static func insert(_ row: OrganizingRow, into table: OrganizingTable, _ db: Database) throws {
        // A visit comes back only for a page still in the history.
        if table == .historyVisit, let item = row["historyItemID"],
           try Row.fetchOne(db, sql: "SELECT 1 FROM historyItem WHERE id = ?", arguments: [item]) == nil {
            return
        }
        // Only the columns this database has: a row read from it always fits.
        let names = row.keys.sorted()
        let list = names.joined(separator: ", ")
        try db.execute(sql: "INSERT INTO \(table.rawValue) (\(list)) VALUES \(placeholders(names.count))",
                       arguments: StatementArguments(names.map { row[$0] ?? .null }))
    }
}
