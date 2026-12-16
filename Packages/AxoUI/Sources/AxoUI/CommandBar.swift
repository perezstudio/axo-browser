import AxoCore
import Foundation

/// An action the command bar can run.
public enum CommandAction: String, CaseIterable, Hashable, Sendable {
    case newSpace
    case newFolder
    case reopenClosedTab
    case showArchivedTabs
    case showHistory
    case showDownloads
    case pinTab
    case unpinTab
    case findInPage
    case printPage
    case makeDefaultBrowser
    case importBrowserData
    case renameSpace
    case deleteSpace
    case renameFolder
    case deleteFolder
    case addSplitView
    case separateSplitView
    case rotateSplitView
    case translatePage
    case showOriginalPage
    case summarizePage
    case duplicateTab
    case closeOtherTabs
    case closeTabsBelow

    /// The name shown in the command bar.
    public var title: String {
        switch self {
        case .newSpace: "New Space"
        case .newFolder: "New Folder"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .showArchivedTabs: "Show Archived Tabs"
        case .showHistory: "Show History"
        case .showDownloads: "Show Downloads"
        case .pinTab: "Pin Tab"
        case .unpinTab: "Unpin Tab"
        case .findInPage: "Find on Page"
        case .printPage: "Print Page"
        case .makeDefaultBrowser: "Make Axo Your Default Browser"
        case .importBrowserData: "Import from Another Browser"
        case .renameSpace: "Rename Space"
        case .deleteSpace: "Delete Space"
        case .renameFolder: "Rename Folder"
        case .deleteFolder: "Delete Folder"
        case .addSplitView: "Add Split View"
        case .separateSplitView: "Separate Split View"
        case .rotateSplitView: "Rotate Split View"
        case .translatePage: "Translate Page"
        case .showOriginalPage: "Show Original Page"
        case .summarizePage: "Summarize Page"
        case .duplicateTab: "Duplicate Tab"
        case .closeOtherTabs: "Close Other Tabs"
        case .closeTabsBelow: "Close Tabs Below"
        }
    }

    /// The titles of the menu items that do what this action does, so the command bar offers
    /// the action and not those items too (#123). Compared without a trailing ellipsis.
    var menuTitles: [String] {
        switch self {
        case .findInPage: [title, "Find"]
        case .printPage: [title, "Print"]
        case .newFolder: [title, "New Folder Inside"]
        case .showDownloads: [title, "Hide Downloads"]
        case .rotateSplitView: [title, "Stack Panes", "Show Panes Side by Side"]
        default: [title]
        }
    }

    /// The SF Symbol shown next to the title.
    public var systemImage: String {
        switch self {
        case .newSpace: "square.stack"
        case .newFolder: "folder.badge.plus"
        case .reopenClosedTab: "arrow.uturn.backward"
        case .showArchivedTabs: "archivebox"
        case .showHistory: "clock"
        case .showDownloads: "arrow.down.circle"
        case .pinTab: "pin"
        case .unpinTab: "pin.slash"
        case .findInPage: "magnifyingglass"
        case .printPage: "printer"
        case .makeDefaultBrowser: "checkmark.seal"
        case .importBrowserData: "square.and.arrow.down.on.square"
        case .renameSpace: "pencil"
        case .deleteSpace: "trash"
        case .renameFolder: "folder.badge.gearshape"
        case .deleteFolder: "folder.badge.minus"
        case .addSplitView: "rectangle.split.2x1"
        case .separateSplitView: "rectangle"
        case .rotateSplitView: "rectangle.split.1x2"
        case .translatePage: "translate"
        case .showOriginalPage: "arrow.uturn.backward.circle"
        case .summarizePage: "text.line.3.summary"
        case .duplicateTab: "plus.square.on.square"
        case .closeOtherTabs: "xmark.square"
        case .closeTabsBelow: "arrow.down.to.line"
        }
    }
}

/// One row in the command bar.
public enum CommandResult: Identifiable, Hashable {
    /// Open what was typed: a URL, or a search.
    case open(URL, isSearch: Bool, text: String)
    /// Switch to an open tab in this Space.
    case tab(AxoCore.Tab)
    /// Run an action.
    case action(CommandAction)
    /// Open a page from history in a new tab.
    case history(HistoryItem)
    /// Run an item from Axo's menus (#123).
    case menuCommand(MenuCommand)
    /// Search for the engine's suggestion, at its results page (#132).
    case suggestion(String, url: URL)

    public var id: String {
        switch self {
        case .open(let url, _, _): "open:\(url.absoluteString)"
        case .tab(let tab): "tab:\(tab.id)"
        case .action(let action): "action:\(action.rawValue)"
        case .history(let item): "history:\(item.url.absoluteString)"
        case .menuCommand(let command): "menu:\(command.id)"
        case .suggestion(let text, _): "suggestion:\(text.lowercased())"
        }
    }
}

/// What one command bar session has matched so far (#122): the last query, every open tab and
/// action it matched (not just the ones shown), and each tab's searchable text. Reset when the
/// bar opens, when the query is cleared, and whenever the tabs or actions change.
struct CommandSearchCache {
    private(set) var query = ""
    private var tabs: [AxoCore.Tab] = []
    private var actions: [CommandAction] = []
    private(set) var matchingTabs: [AxoCore.Tab] = []
    private(set) var matchingActions: [CommandAction] = []
    private var searchTexts: [AxoCore.Tab.ID: (title: String, url: URL, text: SearchText)] = [:]

    /// A tab's searchable text, and whether it's plain ASCII, worked out once.
    struct SearchText {
        let string: String
        let isASCII: Bool
    }

    /// Whether `query`'s matches are among the last query's: it extends the last query, over the
    /// same tabs and actions.
    func canNarrow(to query: String, tabs: [AxoCore.Tab], actions: [CommandAction]) -> Bool {
        !self.query.isEmpty && query.hasPrefix(self.query) && actions == self.actions && tabs == self.tabs
    }

    /// The text a tab is searched by: its title and address, kept while they stay the same.
    mutating func searchText(for tab: AxoCore.Tab) -> SearchText {
        if let kept = searchTexts[tab.id], kept.title == tab.title, kept.url == tab.url { return kept.text }
        let string = "\(tab.title) \(tab.url.absoluteString)"
        let text = SearchText(string: string, isASCII: string.allSatisfy(\.isASCII))
        searchTexts[tab.id] = (tab.title, tab.url, text)
        return text
    }

    mutating func remember(query: String, tabs: [AxoCore.Tab], actions: [CommandAction],
                           matchingTabs: [AxoCore.Tab], matchingActions: [CommandAction]) {
        self.query = query
        self.tabs = tabs
        self.actions = actions
        self.matchingTabs = matchingTabs
        self.matchingActions = matchingActions
    }

    /// Forgets the matches (the searchable text stays, since it depends only on each tab).
    mutating func reset() {
        query = ""
        tabs = []
        actions = []
        matchingTabs = []
        matchingActions = []
    }
}

/// Builds the command bar's results. Pure, so ranking is easy to test.
enum CommandRanking {
    static let maxTabs = 5
    static let maxActions = 3
    static let maxHistory = 8
    static let maxMenuCommands = 4

    /// Whether every word of `query` appears in `text`, ignoring case and accents.
    static func matches(_ query: String, in text: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { text.localizedStandardContains($0) }
    }

    /// Results that don't need the database: what was typed, open tabs, and actions.
    static func immediateResults(
        for query: String,
        tabs: [AxoCore.Tab],
        availableActions: [CommandAction],
        search: SearchContext = .default
    ) -> [CommandResult] {
        var cache = CommandSearchCache()
        return immediateResults(for: query, tabs: tabs, availableActions: availableActions, search: search, cache: &cache)
    }

    /// Results that don't need the database, narrowing the previous query's matches when the
    /// query only adds to it (#122). For plain ASCII text, whatever matches the longer query
    /// matched the shorter one, so only those need checking again. Text with characters that fold
    /// into more than one ("ß" matches "ss", "ﬁ" matches "fi") can match a longer query but not a
    /// shorter one ("Straße" matches "strass" but not "stras"), so those tabs are always checked
    /// again, and so are the actions, which are few. `cache` keeps the session's matches and each
    /// tab's searchable text.
    static func immediateResults(
        for query: String,
        tabs: [AxoCore.Tab],
        availableActions: [CommandAction],
        search: SearchContext = .default,
        cache: inout CommandSearchCache
    ) -> [CommandResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cache.reset()
            return tabs.prefix(maxTabs * 2).map(CommandResult.tab)
        }
        var results: [CommandResult] = []
        if let resolved = AddressInput.resolve(trimmed, search: search) {
            results.append(.open(resolved.url, isSearch: resolved.isSearch, text: trimmed))
        }
        let narrows = cache.canNarrow(to: trimmed, tabs: tabs, actions: availableActions)
        let matchingTabs: [AxoCore.Tab]
        if narrows {
            // The previous matches, plus every tab whose text isn't plain ASCII, in sidebar order.
            let previous = Set(cache.matchingTabs.map(\.id))
            matchingTabs = tabs.filter { tab in
                let text = cache.searchText(for: tab)
                return (previous.contains(tab.id) || !text.isASCII) && matches(trimmed, in: text.string)
            }
        } else {
            matchingTabs = tabs.filter { matches(trimmed, in: cache.searchText(for: $0).string) }
        }
        let matchingActions = availableActions.filter { matches(trimmed, in: $0.title) }
        cache.remember(query: trimmed, tabs: tabs, actions: availableActions, matchingTabs: matchingTabs, matchingActions: matchingActions)
        // Open tabs by when they were last used, most recent first (#121); the sort is stable,
        // so ties keep sidebar order.
        results += sortedByUse(matchingTabs).prefix(maxTabs).map(CommandResult.tab)
        results += matchingActions.prefix(maxActions).map(CommandResult.action)
        return results
    }

    /// Menu items matching `query` by title and menu (#123), recently used first, leaving out
    /// items the command bar already offers as an action.
    static func menuCommandResults(for query: String, commands: [MenuCommand], recent: [String]) -> [CommandResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let actionTitles = Set(CommandAction.allCases.flatMap(\.menuTitles).map(menuTitleKey))
        var seen = Set<String>()
        let matching = commands.filter { command in
            !actionTitles.contains(menuTitleKey(command.title))
                && matches(trimmed, in: "\(command.title) \(command.path.joined(separator: " "))")
                && seen.insert(command.id).inserted
        }
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = matching.enumerated().sorted { a, b in
            switch (rank[a.element.id], rank[b.element.id]) {
            case let (x?, y?): x < y
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): a.offset < b.offset
            }
        }
        return ordered.prefix(maxMenuCommands).map { CommandResult.menuCommand($0.element) }
    }

    /// A menu title as compared with actions': lowercased, without a trailing ellipsis.
    static func menuTitleKey(_ title: String) -> String {
        var title = title.lowercased()
        if title.hasSuffix("…") { title.removeLast() } else if title.hasSuffix("...") { title.removeLast(3) }
        return title
    }

    /// Tabs by when they were last used, most recent first, keeping sidebar order for ties.
    static func sortedByUse(_ tabs: [AxoCore.Tab]) -> [AxoCore.Tab] {
        tabs.enumerated().sorted { a, b in
            a.element.lastActiveAt != b.element.lastActiveAt ? a.element.lastActiveAt > b.element.lastActiveAt : a.offset < b.offset
        }.map(\.element)
    }

    /// History results to add, skipping pages already open as tabs.
    static func historyResults(_ items: [HistoryItem], excludingOpen tabs: [AxoCore.Tab]) -> [CommandResult] {
        let open = Set(tabs.map(\.url))
        return items.filter { !open.contains($0.url) }.prefix(maxHistory).map(CommandResult.history)
    }
}

extension CommandResult {
    /// The row's title.
    public var title: String {
        switch self {
        case .open(let url, let isSearch, let text):
            if isSearch, let engine = KnownSearchEngines.all.first(where: { $0.searchTerms(in: url) != nil }),
               let terms = engine.searchTerms(in: url) {
                // Names the engine, so a keyword's engine is plain to see.
                "Search \(engine.name) for “\(terms)”"
            } else {
                isSearch ? "Search for “\(text)”" : url.absoluteString
            }
        case .tab(let tab): TabRow.displayTitle(for: tab)
        case .action(let action): action.title
        case .history(let item): item.title.isEmpty ? (item.url.host() ?? item.url.absoluteString) : item.title
        case .menuCommand(let command): command.title
        case .suggestion(let text, _): text
        }
    }

    /// The page the row opens, for a typed address or search and for history.
    var pageURL: URL? {
        switch self {
        case .open(let url, _, _): url
        case .suggestion(_, let url): url
        case .history(let item): item.url
        case .tab, .action, .menuCommand: nil
        }
    }

    /// What Return does with the row, such as "Open" or "Switch to Tab".
    public var hint: String {
        switch self {
        case .open(_, let isSearch, _): isSearch ? "Search" : "Open"
        case .suggestion: "Search suggestion"
        case .tab: "Switch to Tab"
        case .action, .menuCommand: "Run"
        case .history: "Open"
        }
    }
}
