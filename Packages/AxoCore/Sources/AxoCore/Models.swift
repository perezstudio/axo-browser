import Foundation
import GRDB

/// A browsing profile with its own isolated website data (cookies, storage, cache).
///
/// AxoWeb creates one `WKWebsiteDataStore(forIdentifier:)` per profile, using ``id`` as the
/// identifier. Spaces point at a profile.
public struct Profile: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "profile"

    /// The profile's identifier, also used as its website data store identifier.
    public var id: UUID
    /// The name shown in the interface.
    public var name: String
    /// The search engine its Spaces search with (#132), or `nil` for Google. An ID that isn't a
    /// visible engine (removed, or not synced yet) also means Google
    /// (``SearchEngine/engine(for:in:)``).
    public var searchEngineID: UUID?
    /// Whether the command bar and address field show its engine's suggestions as you type.
    public var showsSearchSuggestions: Bool

    /// Creates a profile.
    public init(id: UUID = UUID(), name: String, searchEngineID: UUID? = nil, showsSearchSuggestions: Bool = true) {
        self.id = id
        self.name = name
        self.searchEngineID = searchEngineID
        self.showsSearchSuggestions = showsSearchSuggestions
    }
}

/// A Space: a named set of tabs in the sidebar, tied to one profile.
public struct Space: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "space"

    /// The Space's identifier.
    public var id: UUID
    /// The profile whose website data this Space uses.
    public var profileID: UUID
    /// The name shown in the interface.
    public var name: String
    /// The Space's position among its siblings. See ``SortKey``.
    public var sortKey: String
    /// The Space's color: a palette name, such as `"blue"`, or `nil` for the app's accent color.
    public var color: String?
    /// The Space's icon: an SF Symbol name, or `nil` for none.
    public var icon: String?
    /// The theme for the window's background while the Space is shown (#137), or `nil` for the
    /// system's sidebar material. Stored as JSON. Write it only on purpose (`setSpaceTheme`):
    /// other writes must name their columns, since re-encoding a theme from another device or a
    /// newer Axo would drop what this one can't read, and sync that loss everywhere.
    public var theme: SpaceTheme?

    /// Creates a Space.
    public init(id: UUID = UUID(), profileID: UUID, name: String, sortKey: String, color: String? = nil, icon: String? = nil,
                theme: SpaceTheme? = nil) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.sortKey = sortKey
        self.color = color
        self.icon = icon
        self.theme = theme
    }

    enum CodingKeys: String, CodingKey {
        case id, profileID, name, sortKey, color, icon, theme
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        profileID = try container.decode(UUID.self, forKey: .profileID)
        name = try container.decode(String.self, forKey: .name)
        sortKey = try container.decode(String.self, forKey: .sortKey)
        color = try container.decodeIfPresent(String.self, forKey: .color)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        // A theme that doesn't read (from another device or a newer Axo) is no theme, never a
        // Space that can't be read.
        theme = (try? container.decodeIfPresent(SpaceTheme.self, forKey: .theme)) ?? nil
    }
}

/// A tab in a Space's sidebar.
///
/// This is persisted state only. A tab may or may not have a live web view; AxoWeb's pool maps
/// tab IDs to web views separately, so hibernated tabs are just rows.
public struct Tab: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "tab"

    /// The tab's identifier.
    public var id: UUID
    /// The Space the tab belongs to.
    public var spaceID: UUID
    /// The page the tab shows.
    public var url: URL
    /// The page title, or an empty string before the page reports one.
    public var title: String
    /// The tab's position within its Space. See ``SortKey``.
    public var sortKey: String
    /// Whether the tab is pinned. Pinned tabs sit above the others, never auto-archive, and
    /// reset to ``homeURL`` instead of closing.
    public var isPinned: Bool
    /// When the tab was archived, or `nil` while it is in the sidebar.
    public var archivedAt: Date?
    /// The page a pinned tab returns to when it's closed or reset. `nil` for unpinned tabs.
    public var homeURL: URL?
    /// When the tab was last shown. Unpinned tabs archive after a period without being shown.
    public var lastActiveAt: Date
    /// The folder a pinned tab is in, or `nil` at the top of the pinned section.
    public var folderID: Folder.ID?
    /// The split view the tab is a pane of, if any.
    public var splitID: TabSplit.ID?
    /// The tab's pane order within its split. See ``SortKey``.
    public var splitSortKey: String?
    /// The tab's own name (#80), shown in the sidebar in place of the page's title, or `nil`
    /// for none. A pinned tab's syncs.
    public var customTitle: String?

    /// Creates a tab.
    public init(
        id: UUID = UUID(),
        spaceID: UUID,
        url: URL,
        title: String = "",
        sortKey: String,
        isPinned: Bool = false,
        archivedAt: Date? = nil,
        homeURL: URL? = nil,
        lastActiveAt: Date = Date(),
        folderID: Folder.ID? = nil,
        splitID: TabSplit.ID? = nil,
        splitSortKey: String? = nil,
        customTitle: String? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.url = url
        self.title = title
        self.sortKey = sortKey
        self.isPinned = isPinned
        self.archivedAt = archivedAt
        self.homeURL = homeURL
        self.lastActiveAt = lastActiveAt
        self.folderID = folderID
        self.splitID = splitID
        self.splitSortKey = splitSortKey
        self.customTitle = customTitle
    }

    /// The longest name a tab keeps (#80): anything longer is cut, so a name pasted or set by an
    /// extension can't grow a synced record past what iCloud takes.
    public static let customTitleLimit = 200

    /// `name` as a tab's own name: on one line, without control characters, trimmed, and cut to
    /// ``customTitleLimit``; `nil` when that leaves nothing, or leaves the page's own `pageTitle`
    /// (a name that's the page's title would stop following it).
    public static func customTitle(from name: String?, pageTitle: String) -> String? {
        guard let name else { return nil }
        let oneLine = String(String.UnicodeScalarView(name.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }))
        let trimmed = String(oneLine.trimmingCharacters(in: .whitespaces).prefix(customTitleLimit))
            .trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == pageTitle ? nil : trimmed
    }

    /// Whether a pinned tab has navigated away from its home page.
    public var hasLeftHome: Bool {
        guard isPinned, let homeURL else { return false }
        return url != homeURL
    }

    /// Column names, for building queries.
    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let spaceID = Column(CodingKeys.spaceID)
        public static let url = Column(CodingKeys.url)
        public static let title = Column(CodingKeys.title)
        public static let sortKey = Column(CodingKeys.sortKey)
        public static let archivedAt = Column(CodingKeys.archivedAt)
        public static let isPinned = Column(CodingKeys.isPinned)
        public static let lastActiveAt = Column(CodingKeys.lastActiveAt)
        public static let folderID = Column(CodingKeys.folderID)
        public static let splitID = Column(CodingKeys.splitID)
        public static let splitSortKey = Column(CodingKeys.splitSortKey)
    }
}

extension Space {
    /// Column names, for building queries.
    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let profileID = Column(CodingKeys.profileID)
        public static let sortKey = Column(CodingKeys.sortKey)
        public static let name = Column(CodingKeys.name)
        public static let color = Column(CodingKeys.color)
        public static let icon = Column(CodingKeys.icon)
        public static let theme = Column(CodingKeys.theme)
    }
}

/// A site's icon, shared by every tab on that host.
public struct Favicon: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "favicon"

    /// The lowercased host the icon belongs to, such as `www.apple.com`.
    public var host: String
    /// The icon as PNG data, normalized by AxoWeb.
    public var data: Data
    /// When the icon was last fetched.
    public var updatedAt: Date

    /// Creates a favicon record.
    public init(host: String, data: Data, updatedAt: Date = Date()) {
        self.host = host.lowercased()
        self.data = data
        self.updatedAt = updatedAt
    }

    /// The key used to look up a page's icon: its lowercased host, or `nil` if it has none.
    public static func key(for url: URL) -> String? {
        url.host()?.lowercased()
    }

    /// The key of the icon a pinned tab or favorite showed at its home page, by its ID: its
    /// home may redirect to another host (gmail.com to mail.google.com), whose icon it is. Never
    /// a host (hosts have no colon), and never shared between tabs or profiles.
    public static func homeKey(for id: UUID) -> String {
        "home:" + id.uuidString.lowercased()
    }
}

/// A folder in a Space's pinned section. Folders can hold pinned tabs and other folders.
public struct Folder: Codable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "folder"

    /// The folder's identifier.
    public var id: UUID
    /// The Space the folder belongs to.
    public var spaceID: Space.ID
    /// The folder containing this one, or `nil` at the top of the pinned section.
    public var parentID: Folder.ID?
    /// The name shown in the sidebar.
    public var name: String
    /// The folder's position among the folders and pinned tabs at its level. See ``SortKey``.
    public var sortKey: String
    /// Whether the folder shows its contents in the sidebar.
    public var isExpanded: Bool

    /// Creates a folder.
    public init(id: UUID = UUID(), spaceID: Space.ID, parentID: Folder.ID? = nil, name: String, sortKey: String, isExpanded: Bool = true) {
        self.id = id
        self.spaceID = spaceID
        self.parentID = parentID
        self.name = name
        self.sortKey = sortKey
        self.isExpanded = isExpanded
    }

    /// Column names, for building queries.
    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let spaceID = Column(CodingKeys.spaceID)
        public static let parentID = Column(CodingKeys.parentID)
        public static let sortKey = Column(CodingKeys.sortKey)
    }
}

/// Something in a Space's pinned section: a pinned tab or a folder.
public enum PinnedItem: Hashable, Sendable {
    case tab(Tab.ID)
    case folder(Folder.ID)
}
