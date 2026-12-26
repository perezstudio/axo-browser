#if os(macOS)
import AppKit
#endif
import AxoCore
import AxoWeb
import Foundation
import Observation
import os
import SwiftUI
import Translation

/// The state behind a browser window: the current Space, its tabs, and the selected tab.
///
/// The model connects the persisted sidebar (``TabStore``) to live web views (``WebViewPool``):
/// it asks the pool for the selected tab's web view and saves page changes the pool reports.
@Observable
public final class BrowserModel {
    /// Every Space, in switcher order.
    public internal(set) var spaces: [Space] = [] {
        // New, renamed, moved, or deleted Spaces: read their rows again for swiping.
        didSet { if spaces != oldValue { scheduleSpacePreviewLoad() } }
    }
    @ObservationIgnored var spacePreviewLoad: Task<Void, Never>?
    /// The Space shown in the sidebar, once ``start()`` finishes.
    public private(set) var space: Space? {
        // An extension's side panel belongs to its profile's Spaces.
        didSet {
            if let profileID = extensionSidePanel?.profileID, profileID != space?.profileID {
                closeExtensionSidePanel()
            }
        }
    }
    /// The Space's tabs in sidebar order, kept current as the database changes.
    public internal(set) var tabs: [AxoCore.Tab] = [] {
        didSet {
            syncEngineWindow()
            // Rows of several selected (#79) that closed or left the Space drop out.
            if !multiSelection.isEmpty {
                let ids = Set(tabs.map(\.id))
                multiSelection = multiSelection.filter { if case .tab(let id) = $0 { ids.contains(id) } else { false } }
            }
            if let spaceID = tabs.first?.spaceID {
                notePinned(Set(tabs.lazy.filter(\.isPinned).map(\.id)), in: spaceID, kind: \.pinnedTabsSeen)
            }
        }
    }
    /// The Space's folders, kept current as the database changes.
    public private(set) var folders: [Folder] = [] {
        didSet {
            if let spaceID = folders.first?.spaceID {
                notePinned(Set(folders.map(\.id)), in: spaceID, kind: \.pinnedFoldersSeen)
            }
        }
    }
    /// The pinned tabs and folders each Space last had, so whatever is pinned later, by any
    /// path (a menu, a drop, a favorite, iCloud), shows its Space's hidden pinned tabs again.
    /// Only lists that name their Space count (an empty one, as between Spaces, doesn't).
    @ObservationIgnored var pinnedTabsSeen: [Space.ID: Set<UUID>] = [:]
    @ObservationIgnored var pinnedFoldersSeen: [Space.ID: Set<UUID>] = [:]
    /// The Space's split views, kept current as the database changes.
    public internal(set) var splits: [TabSplit] = []
    /// The page open in Peek, a temporary card over the current tab, if any.
    public internal(set) var peek: Peek?
    /// Pages open in mini windows (links from other apps), oldest first.
    public internal(set) var miniWindows: [MiniWindow] = []
    /// Whether the shown page's connection details show, from the address bar's lock (#96).
    public var isShowingConnectionInfo = false
    /// Shows certificates in macOS's own view; tests record instead.
    @ObservationIgnored public var showCertificates: ([SecCertificate]) -> Void = { CertificateViewer.show($0) }
    /// The sidebar drop being applied, so the next waits for it (#77).
    @ObservationIgnored var sidebarMoveTask: Task<Void, Never>?
    /// The hover card showing for a tab row, if any (#76, `TabPreviews.swift`).
    public internal(set) var tabPreview: TabPreview?
    /// The rows the pointer rests on, while their card is coming or showing.
    @ObservationIgnored var tabPreviewRequest: [AxoCore.Tab.ID]?
    @ObservationIgnored var tabPreviewTask: Task<Void, Never>?
    /// When the last card went, so the next row's shows at once.
    @ObservationIgnored var tabPreviewHiddenAt: ContinuousClock.Instant?
    /// How long the pointer rests on a row before its card shows. Tests shorten it.
    @ObservationIgnored public var tabPreviewDelay: Duration = .milliseconds(600)
    /// Whether the sidebar or the tab bar is scrolling: no card shows meanwhile.
    @ObservationIgnored public internal(set) var isSidebarScrolling = false
    /// Shows a mini window on screen. The default makes an AppKit window; tests record instead.
    @ObservationIgnored public var presentMiniWindow: ((MiniWindow) -> Void)?
    /// Brings the browser window forward, reopening it if it was closed, so a tab added from
    /// outside it (a routed link, Open in Axo) is on screen. Set by the app.
    /// Counts reads of the Spaces, so only the newest is applied (``refreshSpaces()``).
    @ObservationIgnored var spacesReadGeneration = 0
    @ObservationIgnored public var showBrowserWindow: (() -> Void)?
    /// Whether Axo is the active app. Pages asking to be shown are only followed while it is.
    @ObservationIgnored public var isAppActive: () -> Bool = { true }
    /// Closes a mini window's AppKit window after its page moved to a tab.
    @ObservationIgnored public var dismissMiniWindow: ((MiniWindow.ID) -> Void)?
    /// The tab the next command bar choice joins in a split view (Add Split View).
    public internal(set) var pendingSplitAnchor: AxoCore.Tab.ID?
    /// A name the sidebar should ask for, such as a new folder's.
    public var namingRequest: NamingRequest?
    /// The tab shown in the window.
    public private(set) var selectedTabID: AxoCore.Tab.ID?
    /// The folder selected in the sidebar, if a folder row is selected instead of a tab. The
    /// selected tab keeps showing.
    public internal(set) var selectedFolderID: Folder.ID?
    /// The rows chosen with ⌘- or ⇧-click (#79), by each row's tab; empty when not choosing. See
    /// `MultiSelection.swift`.
    public internal(set) var multiSelection: Set<PinnedItem> = []
    /// The Spaces whose pinned tabs are hidden under their name in the sidebar, as in Arc. Kept
    /// while Axo runs, not across launches.
    public internal(set) var pinnedCollapsedSpaceIDs: Set<Space.ID> = []
    /// A Space waiting to be renamed, which shows the Rename Space sheet.
    public var spaceToRename: Space?
    /// A Space waiting for the person to confirm deleting it.
    public var spaceToDelete: Space?
    /// The Space theme being edited (#137), whose draft the window shows while it's open.
    public internal(set) var themeEditing: ThemeEditing?
    /// The live state of the selected tab's web view.
    public private(set) var selectedPage: WebTabState?
    /// Whether Peek, the Library, or the command bar covers the window's pages. Their link status labels hide
    /// then: the cover takes the pointer, so the engine never says it left the link. An address
    /// edited in the sidebar covers nothing.
    public var arePagesCovered: Bool { peek != nil || isFloatingSidebarShown || library.isOpen || (isCommandBarVisible && !isAddressEditedInSidebar) }
    /// Incremented to ask the address field to take focus.
    public private(set) var addressFocusRequest = 0
    /// The ⌃⇥ switcher (#101) while it's open.
    public internal(set) var recentSwitcher: RecentTabSwitcher?
    /// Tabs and favorites shown this launch, most recent first, for ⌃⇥.
    @ObservationIgnored var recentlyUsed: [UUID] = []
    @ObservationIgnored var recentSwitcherShowTask: Task<Void, Never>?
    /// Whether ⌃ is held, which decides whether ⌃⇥ opens the switcher or (chosen from the menu)
    /// switches at once. Tests replace it.
    @ObservationIgnored public var isControlHeld: @MainActor () -> Bool = {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.control)
        #else
        false
        #endif
    }
    #if os(macOS)
    /// The key monitor the open switcher uses.
    @ObservationIgnored var recentTabKeyMonitor: Any?
    #endif
    /// A problem worth telling the user about, such as the database failing to open.
    public var alertMessage: String?
    /// Whether the downloads list is open.
    public var isShowingDownloads = false
    /// The Library, the area before the first Space (downloads, Spaces, and history).
    public let library = LibraryState()
    /// Whether the New Space sheet is open.
    public var isCreatingSpace = false
    /// Whether Axo is the default browser, as of the last check. `nil` when there's no way to
    /// check (no ``defaultBrowser``).
    public private(set) var isDefaultBrowser: Bool?
    /// Whether the command bar is showing.
    public private(set) var isCommandBarVisible = false
    /// Closes the Mac's command bar panel at once, rather than on SwiftUI's next update, so what a
    /// result does next finds the browser window key. Set while the panel is open.
    @ObservationIgnored var closeCommandPanel: (() -> Void)?
    /// Whether the command bar is choosing what a new tab opens (⌘T), not editing an address or
    /// filling a split view. New Tab's row in the sidebar is the active one meanwhile, as in Arc.
    var isChoosingNewTab: Bool {
        isCommandBarVisible && commandBarEditedTabID == nil && pendingSplitAnchor == nil
    }
    /// Counts the times the command bar was opened.
    private(set) var commandBarOpenCount = 0
    /// What's typed in the command bar.
    public private(set) var commandQuery = ""
    /// The tab whose address the command bar is editing (``editAddress()``), or `nil` when it's
    /// opening something new. Return on a page or history result loads it in this tab.
    public private(set) var commandBarEditedTabID: AxoCore.Tab.ID?
    /// Incremented when the command bar should select everything typed in it.
    public private(set) var commandQuerySelectionRequest = 0
    /// Whether the command bar's query is being edited in the sidebar's address bar (with its
    /// results below it) instead of in the command bar over the page.
    public private(set) var isAddressEditedInSidebar = false
    /// Whether ``editAddress()`` edits in the sidebar's address bar (Settings › General › Edit
    /// the address in), as the window last reported. Only while that bar is on screen; the
    /// command bar opens otherwise.
    public var editsAddressInSidebar = false
    /// The notice showing (``postNotice(_:placement:undo:)``), if any.
    public internal(set) var notice: Notice?
    /// The notice the pointer is over, which keeps it up.
    var heldNoticeID: Notice.ID?
    @ObservationIgnored var noticeDismissal: Task<Void, Never>?
    /// The sidebar changes Edit › Undo and Redo take back (#118, `OrganizingUndo.swift`).
    public internal(set) var organizingHistory = OrganizingHistory()
    /// Whether a step is being recorded, undone, or redone. They take turns
    /// (`takeOrganizingTurn`), and nothing is pruned meanwhile.
    @ObservationIgnored var isOrganizing = false
    /// Steps waiting for their turn, first come first served.
    @ObservationIgnored var organizingWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var organizingPruneTask: Task<Void, Never>?
    /// Waits out a notice's time on screen. Tests replace it to decide when notices go, and the
    /// app keeps notices up longer in test runs, where each UI query can take seconds.
    @ObservationIgnored public var noticeSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// How many times ``focusPage()`` was asked, for tests.
    @ObservationIgnored var pageFocusRequestCount = 0
    /// The request ``focusPage()`` is carrying out, waiting for the page to be in a window.
    @ObservationIgnored var pageFocusTask: Task<Void, Never>?
    /// How long ``focusPage()`` waits for a page to be in a window. Tests, whose main thread is
    /// shared with the rest of the suite, wait longer.
    @ObservationIgnored var pageFocusWaitLimit: Duration = .seconds(1)
    /// Whether the shown page gets the loading bar along its top. Not while the address is edited
    /// in the sidebar and its bar is on screen: the bar's own loading line shows it there, so the
    /// page shows only one. (In a split view, the other panes keep theirs.)
    public var showsPageLoadingBar: Bool { !(editsAddressInSidebar && isSidebarAddressBarOnScreen) }
    /// Asks the windows to show (`true`) or hide the sidebar's address bar (View menu), counted so
    /// each request is seen. The windows keep the setting, in their own settings store; every
    /// window sets the same value, so two windows can't undo each other.
    public private(set) var sidebarAddressBarRequest: (count: Int, shown: Bool) = (0, true)
    /// How many of the sidebar's address bars are on screen: the sidebar's, and the floating
    /// sidebar's (#67), which can both be there for a moment as one replaces the other.
    /// The tab whose sidebar row shows its name being edited in place (#80), if any.
    public internal(set) var renamingTabID: AxoCore.Tab.ID?
    /// The folder whose sidebar row shows its name being edited in place, if any.
    public internal(set) var renamingFolderID: Folder.ID?
    /// Whether the window's docked sidebar is showing (not collapsed, tabs not at the top), which
    /// the window keeps in step, so Rename Tab… edits in a row when there's one on screen.
    public var isDockedSidebarShown = false

    public var sidebarAddressBarsOnScreen = 0 {
        // The address being edited there has nowhere to show.
        didSet { if !isSidebarAddressBarOnScreen, isAddressEditedInSidebar { hideCommandBar(focusingPage: false) } }
    }
    /// Whether the sidebar's address bar is on screen now (it's hidden, or the sidebar is
    /// collapsed with no floating sidebar, otherwise), so Site Settings knows where to appear.
    public var isSidebarAddressBarOnScreen: Bool {
        get { sidebarAddressBarsOnScreen > 0 }
        set { sidebarAddressBarsOnScreen = newValue ? 1 : 0 }
    }
    /// Whether the floating sidebar covers part of the page (#67), which takes the pointer, so
    /// the page's hovered-link label hides as under Peek.
    public var isFloatingSidebarShown = false
    /// The tab bar's state with tabs at the top (#136), which the window keeps and the View
    /// menu's Hide or Show Tab Bar reads and asks to change.
    public var tabBarState = TabBarState()
    /// Whether the sidebar's address bar is showing, as the window last reported, for the View
    /// menu's title.
    public var isSidebarAddressBarShown = true
    /// Copies a link instead of the system pasteboard, for tests, which mustn't change the
    /// person's clipboard. The app sets one in UI testing mode.
    @ObservationIgnored public var copyLink: ((URL) -> Void)?
    /// The command bar's rows, best first.
    public internal(set) var commandResults: [CommandResult] = []
    /// The highlighted row.
    public internal(set) var commandSelection = 0
    /// Whether the find bar is showing above the page.
    public private(set) var isFindBarVisible = false
    /// The text to find in the selected page.
    public var findText = ""
    /// Whether the last search found nothing.
    public private(set) var findHasNoMatches = false
    /// Incremented to ask the find field to take focus.
    public private(set) var findFocusRequest = 0
    /// The page question to show now (a permission request or a JavaScript dialog), if any.
    public private(set) var currentPrompt: PagePrompt?
    /// Site icons by lowercased host, for the tabs in the sidebar.
    public private(set) var favicons: [String: PlatformImage] = [:]

    /// The web view pool that owns this window's web views.
    public let pool: WebViewPool

    @ObservationIgnored let store: TabStore
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var spacesObservationTask: Task<Void, Never>?
    @ObservationIgnored var profilesObservationTask: Task<Void, Never>?
    /// The extension side panel showing beside the page, if any.
    public internal(set) var extensionSidePanel: ExtensionSidePanel?
    /// The tab whose page fills the screen (`element.requestFullscreen()`), if any. The window
    /// shows only it meanwhile.
    public internal(set) var fullscreenTabID: AxoCore.Tab.ID?
    /// A tab the engine selected (an extension's `chrome.tabs.create`) before it joined the
    /// sidebar. It's selected once it does, and the engine's window keeps it selected meanwhile.
    @ObservationIgnored var engineSelectionAwaitingAdoption: AxoCore.Tab.ID?
    /// The current Space's profile's favorites, in grid order.
    public internal(set) var favorites: [Favorite] = [] {
        didSet { syncEngineWindow() }
    }
    @ObservationIgnored var favoritesObservationTask: Task<Void, Never>?
    /// The profile whose favorites are being observed.
    @ObservationIgnored var favoritesProfileID: Profile.ID?
    /// Every profile, by name, kept current for Settings.
    public internal(set) var allProfiles: [Profile] = []
    /// Every search engine, hidden built-in ones included (#132), in Settings' order.
    public internal(set) var searchEngines: [SearchEngine] = SearchEngine.builtIns {
        didSet { KnownSearchEngines.all = searchEngines }
    }
    @ObservationIgnored var searchEnginesObservationTask: Task<Void, Never>?
    @ObservationIgnored private var foldersObservationTask: Task<Void, Never>?
    @ObservationIgnored private var splitsObservationTask: Task<Void, Never>?
    /// The pane each split last had focused, so selecting the split's row returns to it.
    @ObservationIgnored var focusedPaneBySplit: [TabSplit.ID: AxoCore.Tab.ID] = [:]
    /// The last Space dropped in a new place, being saved (``moveSpace(_:to:)``).
    @ObservationIgnored var spaceMoveTask: Task<Void, Never>?
    /// How many Space moves are being saved, and the order they come to, which reads of the
    /// Spaces keep meanwhile.
    @ObservationIgnored var spaceMoves: (count: Int, order: [Space.ID]) = (0, [])
    /// The tab each Space had selected, so switching back returns to it.
    @ObservationIgnored var selectedTabBySpace: [Space.ID: AxoCore.Tab.ID] = [:]
    /// The Space a switch is reading the records of, before showing it.
    @ObservationIgnored private(set) var spaceBeingShown: Space.ID?
    /// Every other Space's sidebar rows, kept ready for a swipe between Spaces (#84).
    public internal(set) var spacePreviews: [Space.ID: SpaceSidebarPreview] = [:]

    /// The tab a Space selects when switched to: the one it had selected when left.
    func rememberedSelection(in spaceID: Space.ID) -> AxoCore.Tab.ID? {
        selectedTabBySpace[spaceID]
    }
    /// The Space to show at launch, if it still exists.
    @ObservationIgnored private let initialSpaceID: Space.ID?
    /// Called with the Space's ID whenever the window switches Spaces, so the app can reopen it.
    @ObservationIgnored public var onSpaceChange: ((Space.ID) -> Void)?
    /// How long an unpinned tab can go unshown before it's archived. Defaults to 12 hours.
    @ObservationIgnored public var archiveAfter: TimeInterval = 12 * 60 * 60
    /// How often to look for idle tabs to archive while Axo runs.
    @ObservationIgnored public var archiveCheckInterval: Duration = .seconds(60 * 60)
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private var archiveTask: Task<Void, Never>?
    @ObservationIgnored private var commandSearchTask: Task<Void, Never>?
    /// Fetches search suggestions (#132). Set by the app; a stand-in in test runs. Without one,
    /// no suggestions are asked for.
    @ObservationIgnored public var searchSuggester: (any SearchSuggesting)?
    /// The pause before asking for suggestions; tests replace it.
    @ObservationIgnored public var suggestionSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var searchSuggestionTask: Task<Void, Never>?
    /// Axo's menus, which the command bar searches too (#123). Set by the app on the Mac.
    @ObservationIgnored public var menuCommands: (any MenuCommandProviding)?
    /// The menus' commands as they were when the command bar opened.
    @ObservationIgnored var indexedMenuCommands: [MenuCommand]?
    /// Menu commands run from the command bar, most recent first, which rank first.
    @ObservationIgnored var recentMenuCommandIDs: [String] = []
    /// The command bar session's matches so far, which a longer query narrows (#122).
    @ObservationIgnored var commandSearchCache = CommandSearchCache()
    /// Opens the Web Inspector. Set by the app.
    @ObservationIgnored public var developerTools: (any DeveloperToolsProviding)?
    /// Installs and manages extensions. Set by the app.
    @ObservationIgnored public var extensionManagement: (any ExtensionManaging)?
    /// An extension waiting for the person to agree to add it.
    public internal(set) var pendingExtensionInstall: ExtensionInstallPrompt?
    /// The profile ``pendingExtensionInstall`` goes to.
    @ObservationIgnored var pendingExtensionInstallProfileID: Profile.ID?
    /// Site Settings' Manage Website Permissions… (#133): the profile and site Settings ›
    /// Profiles shows, until it has.
    public var websitePermissionsRequest: WebsitePermissionsRequest?
    /// Whether macOS keeps Axo from a device a kind needs (camera, microphone, location), for the
    /// pane to say so. Set by the app; tests leave it saying no.
    @ObservationIgnored public var isBlockedBySystem: @MainActor (SitePermission.Kind) -> Bool = { _ in false }
    /// Whether the Extensions window is open.
    public var isShowingExtensions = false
    /// The profile whose extensions the Extensions window shows; `nil` for the shown Space's.
    public var extensionsProfileID: Profile.ID?
    /// The extension chosen in the Extensions window, if one was asked for (Manage Extension).
    public var extensionsSelection: String?
    /// An extension waiting for the person to confirm removing it.
    public var pendingExtensionRemoval: ExtensionRemoval?
    /// Bumped when Axo changes an extension (pins, removal), so the Extensions window reads them again.
    public internal(set) var extensionsRevision = 0
    /// Speaks a selection for the page menu's Speech items; tests replace it.
    @ObservationIgnored public var selectionSpeech: any SelectionSpeaking = SystemSelectionSpeech()
    /// Extension toolbar buttons. Set by the app.
    @ObservationIgnored public var extensionToolbar: (any ExtensionToolbarProviding)?
    /// Called for tab and window events extensions hear about. Set by the app.
    @ObservationIgnored public var onTabEvent: ((TabEvent) -> Void)?
    /// The views behind extension toolbar buttons, by extension ID, for showing popups.
    @ObservationIgnored var extensionAnchors: [String: PlatformView] = [:]
    /// Asks macOS for location access when the person first allows a site's location request.
    /// Set by the app.
    @ObservationIgnored public var locationAuthorization: (any LocationAuthorizing)?
    /// Whether the Site Settings popover is open.
    public var isShowingSiteSettings = false
    /// The saved permission answers for the selected page's site, while Site Settings is open.
    public internal(set) var sitePermissions: [SitePermission.Kind: SitePermission.Decision] = [:]
    /// The profile's defaults, for Site Settings to say what a site without an answer gets.
    public internal(set) var siteDefaults: [SitePermission.Kind: SitePermission.Decision] = [:]
    /// The kinds of links to other apps (schemes, such as `zoommtg`) Site Settings' site may open
    /// without asking.
    public internal(set) var siteExternalApps: [String] = []
    /// How Site Settings names each of those: the app and the scheme, looked up when it opens.
    public internal(set) var siteExternalAppTitles: [String: String] = [:]
    /// What each extension may do on Site Settings' site (#110), read when it opens.
    public internal(set) var siteExtensionAccess: [String: SiteExtensionAccess] = [:]
    /// The profile and site ``siteExtensionAccess`` was read for: the list shows nothing once
    /// the page goes to another site or the Space to another profile.
    var siteExtensionAccessKey: SiteAccessKey?
    /// Clearing a site's website data that the window's alert is asking about, if any.
    public var siteDataClear: SiteDataClear?
    /// The Clear History sheet's request, while it's open (#59).
    public var historyClear: HistoryClearRequest?
    /// Counts the deletions of history, for the Back and Forward menus: the engine can take
    /// deleted pages out of them.
    var historyDeletionCount = 0
    /// Runs once Axo's history has lost what the person deleted, for what else shows it. Set by
    /// the app, for Spotlight.
    @ObservationIgnored public var historyWasDeleted: @MainActor () async -> Void = {}
    /// Waits until the history changes the engine reported so far are in Axo's history. Set by the
    /// app for an engine with a copy of its own.
    @ObservationIgnored public var engineHistoryChangesApplied: @MainActor () async -> Void = {}
    /// Turns iCloud sync on and off, for the iCloud pane in Settings. Set by the app.
    @ObservationIgnored public var iCloudSync: (any SyncControlling)?
    /// Reads and imports other browsers' data. Set by the app.
    @ObservationIgnored public var browserImporter: (any BrowserImporting)?
    /// The open Import sheet's state, if it's open.
    public var importSession: ImportSession?
    /// Whether first run has been through, set by the app outside test runs (and by UI tests that
    /// ask for first run). Without one, first run never shows.
    @ObservationIgnored public var firstRunRecord: (any FirstRunRecord)?
    /// First run while it shows (#175).
    public internal(set) var firstRun: FirstRun?
    /// Checks and changes the default browser. Set by the app.
    @ObservationIgnored public var defaultBrowser: (any DefaultBrowserSetting)? {
        didSet { refreshDefaultBrowserStatus() }
    }
    #if os(macOS)
    /// Software updates (#180), set by the app on the Mac. Settings › General shows its section,
    /// and an update that downloaded in the background posts a notice with Restart Now.
    @ObservationIgnored public var softwareUpdate: SoftwareUpdate? {
        didSet { connectSoftwareUpdate() }
    }
    #endif
    /// Links that arrived before the model finished starting.
    @ObservationIgnored private var pendingExternalURLs: [(url: URL, sourceApp: String?)] = []
    /// Whether the window offers its page to the person's other devices through Handoff. Off in
    /// UI testing, so test pages never reach real devices.
    public var isHandoffEnabled = true
    /// The Space shown before a Focus filter switched Spaces, to return to when the Focus ends.
    @ObservationIgnored var spaceBeforeFocus: Space.ID?
    /// Per-site custom CSS and JavaScript, kept current and applied to every web view.
    public internal(set) var siteCustomizations: [SiteCustomization] = []
    /// The customization being edited in the window's editor sheet, if it's open.
    public var customizationDraft: SiteCustomization?
    @ObservationIgnored private var siteCustomizationsObservationTask: Task<Void, Never>?
    /// Translated tabs, by tab ID, so the window can offer to show the original.
    public internal(set) var translatedPages: [AxoCore.Tab.ID: TranslatedPage] = [:]
    /// The window's translation request. Setting it asks SwiftUI for a translation session.
    public internal(set) var translationConfiguration: TranslationSession.Configuration?
    /// The page text waiting to be translated.
    @ObservationIgnored var pendingTranslation: PendingTranslation?
    /// The language pages are translated into. Defaults to the person's preferred language.
    @ObservationIgnored public var translationTarget = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
    /// Writes page summaries. Set by the app; Summarize Page is hidden without it.
    @ObservationIgnored public var pageSummarizer: (any PageSummarizing)?
    /// Whether the summary popover is open.
    public var isShowingSummary = false
    /// The summary popover's state.
    public internal(set) var pageSummary: PageSummaryState?
    /// Link routing rules, kept current for Settings.
    public internal(set) var linkRoutes: [LinkRoute] = []
    @ObservationIgnored private var linkRoutesObservationTask: Task<Void, Never>?
    /// The most recent page-change save; each new one waits for it, keeping saves in order.
    @ObservationIgnored private(set) var pageChangeSave: Task<Void, Never>?
    /// Tabs whose current page was already counted as a visit since launch. A tab's first page
    /// change counts even if its saved URL is unchanged, since that's a fresh load.
    @ObservationIgnored private var hasRecordedVisit: Set<AxoCore.Tab.ID> = []
    /// The page each Peek, mini window, and favorite last recorded, whose new titles aren't visits.
    @ObservationIgnored private var lastRecordedURL: [AxoCore.Tab.ID: URL] = [:]
    /// The Space each favorite's page was last on screen in: its history while it's hidden.
    @ObservationIgnored private var favoriteSpaces: [AxoCore.Tab.ID: Space.ID] = [:]
    /// Addresses typed in the command bar whose pages haven't committed yet, by tab, with the
    /// query that led to them (#121). The typed visit and the choice are counted for the URL the
    /// page commits (`github.com` loads as `https://github.com/`), so a typo that never loads
    /// leaves nothing behind: only a page on the typed site (`www.` aside) counts, and the tab's
    /// next visit clears it either way.
    @ObservationIgnored private var pendingTypedLearning: [AxoCore.Tab.ID: (query: String, host: String, profileID: Profile.ID)] = [:]
    @ObservationIgnored let prompts = PagePromptQueue()
    /// Finds and opens the apps pages' links to other apps go to. Names none and opens nothing
    /// until the app connects the system's, so tests never open an app.
    @ObservationIgnored public var externalApps: any ExternalAppOpening = NoExternalApps()
    /// Tabs whose link to another app is being handled, so a page asks one at a time.
    @ObservationIgnored var tabsOpeningExternalLinks: Set<AxoCore.Tab.ID> = []
    /// Tabs whose page the person said no to (Cancel), with the page's address then: they can't
    /// ask again without a click until they go to another address.
    @ObservationIgnored var tabsMutedForExternalLinks: [AxoCore.Tab.ID: URL?] = [:]
    #if os(macOS)
    /// The file panels open for pages, closed when a page gives up on its panel or its tab closes.
    @ObservationIgnored let openFilePanels = OpenFilePanels()
    #endif
    /// Hosts whose saved icon was found, so each is read from the database once. Hosts with
    /// none are looked up again later: another window may save one meanwhile.
    @ObservationIgnored private var lookedUpFaviconHosts: Set<String> = []
    /// Speaks a short message to VoiceOver users. Tests replace it to record messages.
    @ObservationIgnored public var announce: (String) -> Void = { message in
        AccessibilityNotification.Announcement(message).post()
    }
    @ObservationIgnored let logger = Logger(subsystem: "com.perezstudio.Axo", category: "BrowserModel")

    /// Creates a model. Call ``start()`` before showing it.
    ///
    /// - Parameter initialSpaceID: The Space to open at launch, such as the last one used. The
    ///   first Space opens if it's `nil` or no longer exists.
    public init(
        store: TabStore,
        pool: WebViewPool,
        alertMessage: String? = nil,
        initialSpaceID: Space.ID? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.pool = pool
        self.now = now
        self.alertMessage = alertMessage
        self.initialSpaceID = initialSpaceID
        pool.onPageChange = { [weak self] tabID, url, title in
            self?.forgetTranslation(ifPageChangedIn: tabID, to: url)
            self?.prompts.dismissFileAccess(from: tabID, notFrom: PageOrigin(url: url))
            if let muted = self?.tabsMutedForExternalLinks[tabID], muted != url {
                self?.tabsMutedForExternalLinks[tabID] = nil
            }
            self?.persistPageChange(tabID: tabID, url: url, title: title)
        }
        pool.onFaviconChange = { [weak self] tabID, pageURL, data in
            self?.saveFavicon(data, for: pageURL, tabID: tabID)
        }
        prompts.onChange = { [weak self] prompt in self?.currentPrompt = prompt }
        library.onLeaveBoard = { [weak self] in self?.closeLostBoardThemeEditor() }
        pool.permissionStore = SitePermissionAdapter(store: store.sitePermissions)
        pool.downloads.onEnd = { [weak self] item in
            switch item.state {
            case .finished: self?.announce("Downloaded \(item.filename)")
            case .failed: self?.announce("Download failed: \(item.filename)")
            default: break
            }
        }
        pool.onPermissionRequest = { [weak self] request in
            guard let self else { return nil }
            let decision = await self.prompts.ask(request)
            // macOS asks about location once, after the person allows a site in Axo.
            if request.kind == .location, decision == .allow { self.locationAuthorization?.requestIfNeeded() }
            return decision
        }
        pool.onJavaScriptDialog = { [weak self] dialog in
            await self?.prompts.ask(dialog) ?? .cancelled
        }
        pool.onFileSelection = { [weak self] request in
            await self?.chooseFiles(for: request)
        }
        pool.onExternalLink = { [weak self] link in self?.receiveExternalLink(link) }
        pool.onFileAccess = { [weak self] request in
            await self?.prompts.ask(request) ?? nil
        }
        #if os(macOS)
        pool.onFileSelectionDismissed = { [weak self] tabID in self?.openFilePanels.dismiss(tabID) }
        prompts.onDismissAll = { [weak self] tabID in self?.openFilePanels.dismiss(tabID) }
        #endif
        pool.onWebViewFocus = { [weak self] tabID in self?.paneDidTakeFocus(tabID) }
        #if os(macOS)
        presentMiniWindow = { [weak self] mini in
            guard let self else { return }
            MiniWindowController.show(mini, model: self)
        }
        dismissMiniWindow = { id in MiniWindowController.dismiss(id) }
        #endif
        pool.onPageOpened = { [weak self] opened, sourceID in
            guard let self else {
                opened.page.close()
                return
            }
            self.showOpenedPage(opened, from: sourceID)
        }
        pool.onPageFullscreen = { [weak self] tabID, fullscreen in
            self?.pageSetsFullscreen(tabID, fullscreen)
        }
        pool.onOpenInNewTab = { [weak self] url, sourceID in
            guard let self else { return }
            if self.peek?.tab.id == sourceID || self.miniWindows.contains(where: { $0.id == sourceID }) {
                // New-window links in Peek or a mini window stay there.
                self.pool.load(url, in: sourceID)
            } else if self.tabs.first(where: { $0.id == sourceID })?.isPinned == true {
                self.openPeek(url, from: sourceID)
            } else if self.tabs.contains(where: { $0.id == sourceID }) {
                Task { await self.openTab(url: url, at: .after(sourceID)) }
            } else if self.isShownFavorite(sourceID) {
                // A favorite's page (#234): after the Space's tabs, as New Tab does; there's no
                // tab to follow.
                Task { await self.openTab(url: url) }
            }
            // Anything else is a page that isn't showing (a hidden Space's tab, another profile's
            // favorite): it doesn't get to open tabs in the shown Space.
        }
        // Right-clicks in pages whose engine leaves the menu to Axo (Chromium) get Axo's menu.
        #if os(macOS)
        pool.onContextMenu = { [weak self] menu, tabID in
            self?.showPageMenu(menu, tabID: tabID) ?? false
        }
        #endif
        // Extensions' popup windows open as mini windows.
        pool.onEnginePopupWindow = { [weak self] popup in
            guard let self else {
                popup.page.close()
                return
            }
            self.showEnginePopupWindow(popup)
        }
        // Tabs the engine changed on its own (Chromium's extension APIs) follow in the sidebar.
        pool.onEngineOpenedPage = { [weak self] opened in
            guard let self else {
                opened.page.close()
                return
            }
            Task { await self.adoptEngineOpenedPage(opened) }
        }
        pool.onEngineClosedTab = { [weak self] id in
            // Logged, so a tab the engine closes (an extension, a page's window.close(), Chrome
            // itself) can be told from one the person closed.
            self?.logger.notice("The engine closed tab \(id, privacy: .public)")
            Task { await self?.closeTab(id) }
        }
        // Only tabs this window shows; another profile's window can't change the selection here.
        // A tab the engine opened a moment ago is selected once it joins the sidebar.
        pool.onEngineActivatedTab = { [weak self] id in
            guard let self else { return }
            if tabs.contains(where: { $0.id == id }) || favorites.contains(where: { $0.id == id }) {
                select(id)
            } else if pool.isAwaitingAdoption(id) {
                engineSelectionAwaitingAdoption = id
                syncEngineWindow()
            }
        }
        pool.onPageWantsToBeShown = { [weak self] id in
            Task { await self?.showTabForPage(id) }
        }
        pool.onPageProblem = { [weak self] id, problem in
            self?.pageProblemChanged(id, problem)
        }
        pool.onPageError = { [weak self] id in
            self?.pageErrorChanged(id)
        }
        pool.onLinkClick = { [weak self] click in
            self?.handleLinkClick(click) ?? false
        }
    }

    isolated deinit {
        observationTask?.cancel()
        spacesObservationTask?.cancel()
        profilesObservationTask?.cancel()
        favoritesObservationTask?.cancel()
        linkRoutesObservationTask?.cancel()
        searchEnginesObservationTask?.cancel()
        siteCustomizationsObservationTask?.cancel()
        foldersObservationTask?.cancel()
        splitsObservationTask?.cancel()
        archiveTask?.cancel()
    }

    /// The selected tab's record.
    public var selectedTab: AxoCore.Tab? {
        tabs.first { $0.id == selectedTabID }
    }

    /// The icon for a tab's site, if Axo has one.
    public func favicon(for tab: AxoCore.Tab) -> PlatformImage? {
        // A pinned tab or favorite whose site has no icon of its own (a home that redirects)
        // shows the one it showed at its home page.
        Favicon.key(for: tab.url).flatMap { favicons[$0] }
            ?? (tab.homeURL == nil ? nil : favicons[Favicon.homeKey(for: tab.id)])
    }

    /// Loads the Spaces, opens the initial Space with its first tab selected, and starts
    /// observing changes.
    public func start() async {
        guard space == nil else { return }
        do {
            let first = try await store.bootstrap()
            spaces = inMovedOrder(try await store.spaces())
            let initial = spaces.first { $0.id == initialSpaceID } ?? first
            try await show(initial)
            let pending = pendingExternalURLs
            pendingExternalURLs = []
            // Decided before any link opens a tab: a launch that opens links skips first run.
            await beginFirstRunIfNeeded(opensLinks: !pending.isEmpty)
            for link in pending {
                await openExternalURL(link.url, sourceApp: link.sourceApp)
            }
            observeSpaces()
            observeProfiles()
            observeLinkRoutes()
            observeSearchEngines()
            observeSiteCustomizations()
            await syncLastingPermissions()
            pool.startHibernationTimer()
            startArchiving()
            Task {
                await finishProfileDeletions()
                await finishHistoryDeletions()
            }
        } catch {
            report(error, "Axo couldn't load your tabs.")
        }
    }

    // MARK: Spaces

    /// Switches the window to another Space, returning to the tab it had selected.
    /// `selectingTab` false shows the Space with no tab selected, as the iPhone's tabs view does
    /// (#182): selecting one there would open its page at once.
    public func selectSpace(_ id: Space.ID, selectingTab: Bool = true) async {
        guard id != space?.id, let target = spaces.first(where: { $0.id == id }) else { return }
        do {
            try await show(target, selectingTab: selectingTab)
            announce("Switched to \(target.name)")
        } catch {
            report(error, "Axo couldn't open that Space.")
        }
    }

    /// Switches to the Space at `index` in the switcher, if there is one.
    public func selectSpace(at index: Int) async {
        guard spaces.indices.contains(index) else { return }
        await selectSpace(spaces[index].id)
    }

    /// Switches to the next Space, wrapping around.
    public func selectNextSpace() async {
        await selectSpace(offsetBy: 1)
    }

    /// Switches to the previous Space, wrapping around.
    public func selectPreviousSpace() async {
        await selectSpace(offsetBy: -1)
    }

    private func selectSpace(offsetBy offset: Int) async {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == space?.id }) else { return }
        await selectSpace(at: (index + offset + spaces.count) % spaces.count)
    }

    /// Creates a Space and switches to it.
    ///
    /// - Parameters:
    ///   - name: The Space's name.
    ///   - newProfileName: A name for a new profile with its own cookies and website data, or
    ///     `nil` to share the current Space's profile.
    public func createSpace(
        name: String,
        newProfileName: String? = nil,
        profileID chosenProfileID: Profile.ID? = nil,
        icon: String? = nil,
        theme: SpaceTheme? = nil
    ) async {
        guard let current = space else { return }
        // Every Space record is in each step, so the new one's is too.
        // A Space made with a new profile isn't a step: Undo would leave the profile behind.
        guard newProfileName == nil else {
            return await createSpace(name: name, newProfileName: newProfileName, profileID: chosenProfileID, icon: icon, theme: theme, from: current)
        }
        await recordingUndo("New Space", in: OrganizingScope()) {
            await createSpace(name: name, newProfileName: nil, profileID: chosenProfileID, icon: icon, theme: theme, from: current)
        }
    }

    private func createSpace(name: String, newProfileName: String?, profileID chosenProfileID: Profile.ID?, icon: String?,
                             theme: SpaceTheme?, from current: Space) async {
        do {
            // A new profile, a chosen one, or the shown Space's.
            let profileID = if let newProfileName {
                try await store.createProfile(name: newProfileName).id
            } else {
                chosenProfileID ?? current.profileID
            }
            let created = try await store.createSpace(name: name, profileID: profileID)
            if let icon { try await store.setSpaceAppearance(id: created.id, color: nil, icon: icon) }
            if let theme { try await store.setSpaceTheme(id: created.id, theme: theme) }
            spaces = inMovedOrder(try await store.spaces())
            // Shown with its icon and theme, whose records are now in `spaces`.
            try await show(spaces.first { $0.id == created.id } ?? created)
        } catch {
            report(error, "Axo couldn't create the Space.")
        }
    }

    /// Renames a Space.
    public func renameSpace(_ id: Space.ID, to name: String) async {
        await recordingUndo("Rename Space", in: OrganizingScope()) { await saveSpaceName(id, name) }
    }

    private func saveSpaceName(_ id: Space.ID, _ name: String) async {
        do {
            try await store.renameSpace(id: id, to: name)
            spaces = inMovedOrder(try await store.spaces())
            if space?.id == id { space = spaces.first { $0.id == id } }
        } catch {
            report(error, "Axo couldn't rename the Space.")
        }
    }

    /// Deletes a Space and closes its tabs. If it was showing, the window switches to the Space
    /// next to it. The last Space can't be deleted.
    public func deleteSpace(_ id: Space.ID) async {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        // Its rows go with it, history visits included (and come back with Undo).
        await recordingUndo("Delete Space", in: OrganizingScope(spaceIDs: [id], includesHistory: true)) {
            await removeSpace(id, at: index)
        }
    }

    private func removeSpace(_ id: Space.ID, at index: Int) async {
        let name = spaces[index].name
        do {
            let closedTabs = try await store.deleteSpace(id: id)
            for tabID in closedTabs {
                prompts.dismissAll(from: tabID)
                pool.discard(tabID)
                onTabEvent?(.closed(tabID))
            }
            selectedTabBySpace[id] = nil
            spaces = inMovedOrder(try await store.spaces())
            if space?.id == id {
                try await show(spaces[min(index, spaces.count - 1)], leavingLibrary: false)
            }
            announce("Deleted \(name)")
        } catch {
            report(error, "Axo couldn't delete the Space.")
        }
    }

    /// The profiles a new Space could use, by name.
    public func profiles() async -> [Profile] {
        (try? await store.profiles()) ?? []
    }

    /// Keeps the shown Space current when it changes elsewhere, such as from iCloud: a rename
    /// shows, and if the Space is deleted, the window moves to the first Space (creating one if
    /// none are left).
    func followShownSpace() async throws {
        // A switch under way reads its Space's records before showing it; it'll show a Space
        // that's still here, so there's nothing to follow.
        if let pending = spaceBeingShown, spaces.contains(where: { $0.id == pending }) { return }
        guard let current = space else { return }
        if let fresh = spaces.first(where: { $0.id == current.id }) {
            await followShownSpaceChange(to: fresh)
            return
        }
        selectedTabBySpace[current.id] = nil
        // The deleted Space stays shown until the next one's records are read and it's shown in
        // its place (a delete here may be showing a neighbor already).
        let target: Space
        if let first = spaces.first {
            target = first
        } else {
            target = try await store.bootstrap()
            spaces = inMovedOrder(try await store.spaces())
        }
        try await show(target, leavingLibrary: false)
        announce("Switched to \(target.name)")
    }

    /// Takes the shown Space's latest record (a rename, a new color, another profile). When its
    /// profile changed (here, or on another device through iCloud), the Space's live pages, which
    /// use the old profile's website data, close (and with them Peek, page full screen, and a find
    /// bar on a closed page), the shown tab's is made again with the new profile's, and the new
    /// profile's favorites follow. All of that happens before the first suspension, so it applies
    /// to this Space and what's drawn next already uses the new profile. A selected favorite of
    /// the old profile gives way to the first tab.
    func followShownSpaceChange(to fresh: Space) async {
        guard let current = space, fresh.id == current.id, fresh != current else { return }
        space = fresh
        guard fresh.profileID != current.profileID else { return }
        if peek != nil { closePeek() }
        for tab in tabs {
            guard let profileID = pool.liveProfileID(for: tab.id), profileID != fresh.profileID else { continue }
            if fullscreenTabID == tab.id { exitPageFullscreen() }
            prompts.dismissAll(from: tab.id)
            pool.discard(tab.id)
        }
        if isFindBarVisible, let selectedTabID, !pool.isLive(selectedTabID) { closeFindBar() }
        activateSelectedTab()
        await observeFavorites(for: fresh.profileID)
        guard space?.id == fresh.id, space?.profileID == fresh.profileID, let selectedTabID,
              !tabs.contains(where: { $0.id == selectedTabID }),
              !favorites.contains(where: { $0.id == selectedTabID }) else { return }
        select(visibleTabOrder.first, leavingLibrary: false)
    }

    /// Reads the Spaces and follows the shown one's changes, dropping a read that a newer one
    /// overtook (reads can finish out of order), so an older record never undoes a newer one.
    /// Returns whether this read was applied; when it wasn't, the newer one applies its own.
    @discardableResult
    func refreshSpaces() async throws -> Bool {
        spacesReadGeneration += 1
        let generation = spacesReadGeneration
        let fresh = try await store.spaces()
        guard generation == spacesReadGeneration else { return false }
        spaces = inMovedOrder(fresh)
        endFirstRunIfSpacesChanged()
        try await followShownSpace()
        return true
    }

    /// Shows `target` in the window: its tabs, its remembered selection, and live updates. Its
    /// records are read first and then shown together, with no suspension between, so the
    /// sidebar never draws the new Space with the old one's rows (its page slides in already
    /// filled, #84).
    ///
    /// `leavingLibrary` false keeps the Library open, when the window moves on by itself.
    func show(_ target: Space, selectingTab: Bool = true, leavingLibrary: Bool = true) async throws {
        hideTabPreview()
        // The old Space's list may never say its scrolling stopped once it's hidden.
        isSidebarScrolling = false
        spaceBeingShown = target.id
        defer { if spaceBeingShown == target.id { spaceBeingShown = nil } }
        let newTabs = try await store.tabs(in: target.id)
        let newFolders = try await store.folders(in: target.id)
        let newSplits = try await store.splits(in: target.id)
        // The Space's record as it is now: it may have changed while its rows were read (iCloud,
        // another window), and the follow that would apply it waits for this switch. Its favorites
        // follow its latest profile, and its pages are made with that one.
        var observedProfileID: Profile.ID?
        var latest: Space?
        while true {
            latest = spaces.first { $0.id == target.id }
            guard let latest, latest.profileID != observedProfileID else { break }
            observedProfileID = latest.profileID
            await observeFavorites(for: latest.profileID)
        }
        guard let target = latest else {
            // Deleted meanwhile: the window stays where it is, or moves on as for any deletion
            // when the Space it showed is gone too.
            spaceBeingShown = nil
            if space == nil, let first = spaces.first {
                try await show(first, leavingLibrary: leavingLibrary)
            } else {
                try await followShownSpace()
            }
            return
        }
        if let current = space, spaces.contains(where: { $0.id == current.id }) {
            selectedTabBySpace[current.id] = selectedTabID
            keepPreviewOfShownSpace()
            // A notice's Undo would act on the Space left behind.
            if current.id != target.id { dismissNotice() }
        }
        space = target
        tabs = newTabs
        folders = newFolders
        splits = newSplits
        // The shown Space's rows are live; its kept copy goes. The others' stay for swiping.
        spacePreviews[target.id] = nil
        observeFolders(in: target.id)
        observeSplits(in: target.id)
        // A favorite stays shown in every Space of its profile.
        let remembered = selectedTabBySpace[target.id].flatMap { id in
            tabs.first { $0.id == id }?.id ?? favorites.first { $0.id == id }?.id
        }
        select(selectingTab ? (remembered ?? tabs.first?.id) : nil, leavingLibrary: leavingLibrary)
        observeTabs(in: target.id)
        await loadSavedFavicons()
        onSpaceChange?(target.id)
        onTabEvent?(.spaceChanged)
    }

    /// Archives idle tabs now and then every ``archiveCheckInterval``.
    private func startArchiving() {
        archiveTask?.cancel()
        let interval = archiveCheckInterval
        archiveTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.archiveInactiveTabs()
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func observeSiteCustomizations() {
        siteCustomizationsObservationTask?.cancel()
        let observation = store.siteCustomizations.observe()
        siteCustomizationsObservationTask = Task { [weak self] in
            do {
                for try await customizations in observation {
                    guard let self else { return }
                    self.siteCustomizations = customizations
                    self.pool.setSiteCustomizations(customizations)
                }
            } catch {
                self?.logger.error("Site customization observation failed: \(error)")
            }
        }
    }

    private func observeLinkRoutes() {
        linkRoutesObservationTask?.cancel()
        let observation = store.linkRoutes.observeRoutes()
        linkRoutesObservationTask = Task { [weak self] in
            do {
                for try await routes in observation {
                    self?.linkRoutes = routes
                }
            } catch {
                self?.logger.error("Link route observation failed: \(error)")
            }
        }
    }

    private func observeSpaces() {
        spacesObservationTask?.cancel()
        let observation = store.observeSpaces()
        spacesObservationTask = Task { [weak self] in
            do {
                for try await _ in observation {
                    // Re-read for the same reason as tabs: never apply a stale list.
                    guard let self else { return }
                    try await self.refreshSpaces()
                    self.scheduleOrganizingPrune()
                }
            } catch {
                self?.logger.error("Space observation failed: \(error)")
            }
        }
    }

    // MARK: Selection

    /// Shows the tab with `id`, or nothing if `id` is `nil`.
    public func select(_ id: AxoCore.Tab.ID?) {
        select(id, leavingLibrary: true)
    }

    /// ``select(_:)``, keeping the Library open with `leavingLibrary` false: when the window
    /// shows another tab by itself, such as after deleting the shown Space from the board.
    func select(_ id: AxoCore.Tab.ID?, leavingLibrary: Bool) {
        hideTabPreview()
        // Anything else choosing a tab goes back to one row.
        // (Only when there is one: rows read it, so an equal write would redraw them all.)
        if !multiSelection.isEmpty { multiSelection = [] }
        // The page chosen shows, not the Library beside it, and gets back the keyboard the
        // Library took from it.
        let leavesLibrary = leavingLibrary && library.isOpen
        if leavingLibrary { hideLibrary(focusingPage: false) }
        // The connection's details and Site Settings are the tab being left's.
        if id != selectedTabID {
            isShowingConnectionInfo = false
            isShowingSiteSettings = false
        }
        if id != selectedTabID, isFindBarVisible {
            closeFindBar()
        }
        // An address being edited is the tab being left's: Return mustn't load it there unseen.
        if let edited = commandBarEditedTabID, id != edited {
            hideCommandBar()
        }
        // Another tab can't show while a page fills the screen.
        if let fullscreenTabID, id != fullscreenTabID {
            exitPageFullscreen()
        }
        if let peek, id != peek.sourceTabID {
            closePeek()
        }
        // Both the tab being left and the one being shown were just in use.
        markActive([selectedTabID, id].compactMap { $0 })
        // Something else chose what shows (a click in the sidebar, a Space switch), so the ⌃⇥
        // switcher's choice is stale: it closes without switching.
        if recentSwitcher != nil { closeRecentSwitcher() }
        noteUsed(selectedTabID)
        noteUsed(id)
        let previous = selectedTabID
        selectedTabID = id
        if id != nil { selectedFolderID = nil }
        if previous != id { onTabEvent?(.activated(id, previous: previous)) }
        rememberFocusedPane()
        activateSelectedTab()
        if leavesLibrary { focusPage() }
    }

    /// Asks the pool for the selected tab's page, so its state is ready for the toolbar.
    func activateSelectedTab() {
        guard let tab = shownTab, let space else {
            selectedPage = nil
            return
        }
        pool.page(for: tab, profileID: space.profileID)
        selectedPage = pool.state(for: tab.id)
        // The selected tab may have just become live, so it joins the engine's window now.
        syncEngineWindow()
    }

    // MARK: Engine window

    /// Tells the engine which tabs the window shows (the profile's favorites, then the Space's
    /// tabs, in sidebar order) and which is selected, a favorite included. Chromium's extension
    /// APIs see them as the window's tabs; WebKit ignores it.
    func syncEngineWindow() {
        guard let space else { return }
        let favoriteIDs = favoritesProfileID == space.profileID ? favorites.map(\.id) : []
        let ids = favoriteIDs + tabs.map(\.id)
        let selected = engineSelectionAwaitingAdoption ?? selectedTabID.flatMap { ids.contains($0) ? $0 : nil }
        pool.setWindowTabs(ids, selected: selected, profileID: space.profileID)
    }

    /// Makes a sidebar tab for a page the engine opened on its own (an extension's
    /// `chrome.tabs.create`), keeping the page that's already loading. It goes right after the
    /// tab before it in the window when that tab is an unpinned sidebar tab, at the end otherwise.
    func adoptEngineOpenedPage(_ opened: EngineOpenedPage) async {
        guard let space, space.profileID == opened.profileID else {
            if engineSelectionAwaitingAdoption == opened.tabID { engineSelectionAwaitingAdoption = nil }
            pool.discard(opened.tabID)
            return
        }
        let position: TabPosition = if let after = opened.after,
                                       tabs.contains(where: { $0.id == after && !$0.isPinned && $0.folderID == nil }) {
            .after(after)
        } else {
            .end
        }
        do {
            let tab = try await store.openTab(
                id: opened.tabID,
                url: opened.page.url ?? URL(string: "about:blank")!,
                title: opened.page.title,
                in: space.id,
                at: position
            )
            pool.adopt(opened.page, as: tab, profileID: opened.profileID)
            tabs = try await store.tabs(in: space.id)
            onTabEvent?(.opened(tab.id))
            if engineSelectionAwaitingAdoption == tab.id {
                engineSelectionAwaitingAdoption = nil
                select(tab.id)
            }
        } catch {
            if engineSelectionAwaitingAdoption == opened.tabID { engineSelectionAwaitingAdoption = nil }
            pool.discard(opened.tabID)
            report(error, "Axo couldn't open the tab an extension asked for.")
        }
    }

    // MARK: Tabs

    /// Starts a new tab by opening the command bar, like Arc.
    public func beginNewTab() {
        showCommandBar()
    }

    /// Asks the address field to take focus, with its address selected (⌘L). With the
    /// navigation bar in the sidebar, the window answers by opening the command bar to edit the
    /// address (``editAddress()``).
    public func focusAddressField() {
        hideLibrary(focusingPage: false)
        leaveCommandBar()
        addressFocusRequest += 1
    }

    /// Opens the command bar to edit the shown page's address, as Arc does: the full address,
    /// selected, so typing replaces it and gets the command bar's results. Return loads in the
    /// same tab; an unchanged address just closes the bar. With ``editsAddressInSidebar``, the
    /// sidebar's address bar becomes the field instead, with the results below it.
    public func editAddress() {
        // The address is the pinned tab's, under Peek; edit it, not something hidden behind.
        if peek != nil { closePeek() }
        showCommandBar()
        pendingSplitAnchor = nil
        isAddressEditedInSidebar = editsAddressInSidebar && isSidebarAddressBarOnScreen
        guard let url = shownPageURL else { return }
        commandBarEditedTabID = shownTab?.id
        commandQuery = url.absoluteString
        refreshCommandResults()
        commandQuerySelectionRequest += 1
    }

    /// The shown page's address: its live URL, or the saved URL of a tab that hasn't loaded.
    var shownPageURL: URL? {
        selectedPage?.url ?? shownTab?.url
    }

    /// Copies the shown page's address (Copy Link, ⇧⌘C): Peek's page while Peek is open.
    public func copyShownPageLink() {
        guard let url = peekPage?.url ?? peek?.tab.url ?? shownPageURL else { return }
        if let copyLink { copyLink(url) } else { copyToPasteboard(url) }
        postNotice("Link copied", placement: .addressBar)
    }

    /// Asks the windows to show or hide the sidebar's address bar.
    public func setSidebarAddressBarShown(_ shown: Bool) {
        sidebarAddressBarRequest = (sidebarAddressBarRequest.count + 1, shown)
    }

    /// Handles text submitted from the address field: loads it in the selected tab, or opens a
    /// new tab when none is selected.
    public func submitAddress(_ text: String) async {
        guard let url = AddressInput.url(from: text, search: searchContext) else { return }
        if selectedTabID == nil {
            await openTab(url: url)
        } else if let tabID = selectedTabID {
            pool.load(url, in: tabID)
        }
    }

    /// Opens `url` in a new tab and selects it.
    ///
    /// - Returns: The new tab's ID, or `nil` if it couldn't be opened.
    @discardableResult
    public func openTab(url: URL, at position: TabPosition = .end) async -> AxoCore.Tab.ID? {
        guard let space else { return nil }
        do {
            let tab = try await store.openTab(url: url, in: space.id, at: position)
            tabs = try await store.tabs(in: space.id)
            onTabEvent?(.opened(tab.id))
            select(tab.id)
            return tab.id
        } catch {
            report(error, "Axo couldn't open a new tab.")
            return nil
        }
    }

    /// Closes a tab, the way Arc does: an unpinned tab is archived (⇧⌘T brings
    /// it back), and a pinned tab stays in the sidebar but unloads and returns to its home page.
    /// If the tab was selected, the tab below it (or above, if it was last) is selected.
    /// `byPerson` (⌘W, the context menu) shows a notice with Undo for an unpinned tab; closes
    /// the engine or an extension asks for are only announced.
    public func closeTab(_ id: AxoCore.Tab.ID, byPerson: Bool = false) async {
        // Only the person's closes can be undone: the engine's and extensions' are theirs.
        if byPerson {
            await recordingUndo("Close Tab") { await closeTab(id, recording: true) }
        } else {
            await closeTab(id, recording: false)
        }
    }

    private func closeTab(_ id: AxoCore.Tab.ID, recording byPerson: Bool) async {
        // Its row goes, and SwiftUI doesn't always say the pointer left it (#76).
        if tabPreviewRequest?.contains(id) == true { hideTabPreview() }
        logger.notice("Closing tab \(id, privacy: .public)\(byPerson ? " (by the person)" : "", privacy: .public); selected: \(self.selectedTabID?.uuidString ?? "none", privacy: .public)")
        if miniWindows.contains(where: { $0.id == id }) {
            closeMiniWindowForEngine(id)
            return
        }
        if isFavorite(id) {
            closeFavorite(id)
            return
        }
        guard let space, let tab = tabs.first(where: { $0.id == id }) else { return }
        let visibleOrder = tabs.map(\.id)
        let otherPanes = tab.splitID.map { splitID in tabs.filter { $0.splitID == splitID && $0.id != id }.map(\.id) } ?? []
        prompts.dismissAll(from: id)
        pendingTypedLearning[id] = nil
        pool.discard(id)
        do {
            if tab.isPinned {
                try await store.resetPinnedTab(id: id)
            } else {
                try await store.archiveTab(id: id, at: now())
                onTabEvent?(.closed(id))
            }
            tabs = try await store.tabs(in: space.id)
        } catch {
            report(error, "Axo couldn't close the tab.")
            return
        }
        if byPerson, !tab.isPinned {
            // Undo is Edit › Undo's: the tab comes back to its place (and its split), only while
            // it's still closed (not reopened with ⇧⌘T, or moved by another device).
            postNotice("Closed \(TabRow.displayTitle(for: tab))", undo: undoForNotice())
        } else {
            announce(tab.isPinned ? "Unloaded \(TabRow.displayTitle(for: tab))" : "Closed \(TabRow.displayTitle(for: tab))")
        }
        guard selectedTabID == id else { return }
        // Closing one pane of a split keeps the rest of the split on screen.
        if !tab.isPinned, let pane = otherPanes.first(where: { remaining in tabs.contains { $0.id == remaining } }) {
            select(pane)
            return
        }
        select(Self.neighbor(of: id, in: visibleOrder, among: tabs.map(\.id).filter { $0 != id }))
    }

    /// The tab to select after `id` goes away: the next one in `order`, else the previous one.
    static func neighbor(of id: AxoCore.Tab.ID, in order: [AxoCore.Tab.ID], among remaining: [AxoCore.Tab.ID]) -> AxoCore.Tab.ID? {
        guard let index = order.firstIndex(of: id) else { return remaining.first }
        let candidates = Set(remaining)
        let after = order[(index + 1)...].first { candidates.contains($0) }
        let before = order[..<index].last { candidates.contains($0) }
        return after ?? before
    }

    /// Closes the selected tab, if any.
    public func closeSelectedTab() async {
        guard let selectedTabID else { return }
        await closeTab(selectedTabID, byPerson: true)
    }

    /// Brings back the most recently closed (archived) tab in this Space and selects it.
    public func reopenLastClosedTab() async {
        guard let space else { return }
        do {
            guard let last = try await store.archivedTabs(in: space.id).first else { return }
            await restoreTab(last.id)
        } catch {
            report(error, "Axo couldn't reopen the tab.")
        }
    }

    /// The Space's archived tabs, most recently archived first.
    public func archivedTabs() async -> [AxoCore.Tab] {
        guard let space else { return [] }
        return (try? await store.archivedTabs(in: space.id)) ?? []
    }

    /// Puts an archived tab back in the sidebar and selects it.
    public func restoreTab(_ id: AxoCore.Tab.ID) async {
        guard let space else { return }
        do {
            try await store.restoreTab(id: id, at: now())
            tabs = try await store.tabs(in: space.id)
            onTabEvent?(.opened(id))
            select(id)
            if let tab = selectedTab { announce("Reopened \(TabRow.displayTitle(for: tab))") }
        } catch {
            report(error, "Axo couldn't restore the tab.")
        }
    }

    /// Archives unpinned tabs, in every Space, that haven't been shown for ``archiveAfter``.
    /// The selected tab is never archived.
    public func archiveInactiveTabs() async {
        do {
            let keeping: Set<AxoCore.Tab.ID> = selectedTabID.map { [$0] } ?? []
            let archived = try await store.archiveInactiveTabs(
                lastActiveBefore: now().addingTimeInterval(-archiveAfter),
                keeping: keeping,
                at: now()
            )
            for id in archived {
                prompts.dismissAll(from: id)
                pool.discard(id)
                onTabEvent?(.closed(id))
            }
            if let space, !archived.isEmpty {
                tabs = try await store.tabs(in: space.id)
            }
        } catch {
            logger.error("Couldn't archive idle tabs: \(error)")
        }
    }

    // MARK: Pinning

    /// The Space's pinned tabs, in order.
    public var pinnedTabs: [AxoCore.Tab] { tabs.filter(\.isPinned) }

    /// The Space's unpinned tabs, in order.
    public var unpinnedTabs: [AxoCore.Tab] { tabs.filter { !$0.isPinned } }

    /// Pins or unpins a tab. Pinning makes its current page the tab's home page.
    public func setPinned(_ pinned: Bool, tabID: AxoCore.Tab.ID) async {
        await recordingUndo(pinned ? "Pin Tab" : "Unpin Tab") { await savePinned(pinned, tabID: tabID) }
    }

    private func savePinned(_ pinned: Bool, tabID: AxoCore.Tab.ID) async {
        guard let space else { return }
        if pinned { revealPinnedTabs() }
        do {
            try await store.setPinned(pinned, tabID: tabID)
            tabs = try await store.tabs(in: space.id)
            if let tab = tabs.first(where: { $0.id == tabID }) {
                announce(pinned ? "Pinned \(TabRow.displayTitle(for: tab))" : "Unpinned \(TabRow.displayTitle(for: tab))")
            }
        } catch {
            report(error, pinned ? "Axo couldn't pin the tab." : "Axo couldn't unpin the tab.")
        }
    }

    /// Takes a pinned tab back to its home page.
    public func goToPinnedHome(_ tabID: AxoCore.Tab.ID) async {
        guard let space else { return }
        do {
            guard let home = try await store.resetPinnedTab(id: tabID) else { return }
            tabs = try await store.tabs(in: space.id)
            pool.load(home, in: tabID)
        } catch {
            report(error, "Axo couldn't go to the pinned page.")
        }
    }

    /// Makes a pinned tab's current page its new home page.
    public func makeCurrentPagePinnedHome(_ tabID: AxoCore.Tab.ID) async {
        guard let space, let url = tabs.first(where: { $0.id == tabID })?.url else { return }
        do {
            try await store.setHomeURL(url, tabID: tabID)
            tabs = try await store.tabs(in: space.id)
        } catch {
            report(error, "Axo couldn't update the pinned page.")
        }
    }

    // MARK: Folders

    /// The pinned section as a tree: folders (with their contents) and pinned tabs, each level
    /// in order.
    public var pinnedTree: [PinnedNode] {
        // A split shows as one row: its first tab stands for the others.
        PinnedNode.tree(folders: folders, pinnedTabs: pinnedTabs.filter { !isSplitFollower($0) })
    }

    /// Creates a folder at the end of a level of the pinned section, optionally moving a tab or
    /// folder into it.
    public func createFolder(named name: String, parent: Folder.ID? = nil, moving item: PinnedItem? = nil) async {
        guard let space else { return }
        await recordingUndo("New Folder") {
            do {
                let folder = try await store.createFolder(named: name, in: space.id, parent: parent)
                if let item {
                    try await store.movePinnedItem(item, into: folder.id, after: nil)
                }
                try await refreshSidebar()
            } catch {
                report(error, "Axo couldn't create the folder.")
            }
        }
    }

    /// Gives a tab a name of its own (#80), shown in the sidebar and tab bar in place of its
    /// page's title, or with `nil` resets it to the page's. Its page, history, and what extensions
    /// see keep the page's title.
    public func renameTab(_ id: AxoCore.Tab.ID, to name: String?) async {
        await recordingUndo(name == nil ? "Reset Name" : "Rename Tab") { await saveTabName(id, name) }
    }

    private func saveTabName(_ id: AxoCore.Tab.ID, _ name: String?) async {
        let before = tabs.first { $0.id == id }
        do {
            try await store.renameTab(id: id, to: name)
            try await refreshSidebar()
        } catch {
            report(error, "Axo couldn't rename the tab.")
            return
        }
        guard let tab = tabs.first(where: { $0.id == id }), tab.customTitle != before?.customTitle else { return }
        if let customTitle = tab.customTitle {
            announce("Renamed \(before.map(TabRow.displayTitle(for:)) ?? "tab") to \(customTitle)")
        } else if before?.customTitle != nil {
            announce("Name reset to \(TabRow.pageTitle(for: tab))")
        }
    }

    /// Renames a folder.
    public func renameFolder(_ id: Folder.ID, to name: String) async {
        await recordingUndo("Rename Folder") {
            await changeFolders("Axo couldn't rename the folder.") { try await self.store.renameFolder(id: id, to: name) }
        }
    }

    /// Deletes a folder. Its tabs and subfolders move up a level.
    public func deleteFolder(_ id: Folder.ID) async {
        if selectedFolderID == id { selectedFolderID = nil }
        await recordingUndo("Delete Folder") {
            await changeFolders("Axo couldn't delete the folder.") { try await self.store.deleteFolder(id: id) }
        }
    }

    /// Expands or collapses a folder.
    public func setFolderExpanded(_ expanded: Bool, id: Folder.ID) async {
        if let index = folders.firstIndex(where: { $0.id == id }) {
            folders[index].isExpanded = expanded
        }
        await changeFolders("Axo couldn't update the folder.") { try await self.store.setFolderExpanded(expanded, id: id) }
    }

    /// Whether `spaceID`'s pinned tabs are hidden under its name in the sidebar.
    public func isPinnedCollapsed(_ spaceID: Space.ID?) -> Bool {
        spaceID.map(pinnedCollapsedSpaceIDs.contains) ?? false
    }

    /// Hides the shown Space's pinned tabs under its name, or shows them again, as a click on its
    /// name in the sidebar does, and tells VoiceOver. A Space with nothing pinned has nothing to
    /// hide, so it stays as it is (a tab pinned later would otherwise vanish).
    public func togglePinnedCollapsed(_ spaceID: Space.ID) {
        guard spaceID == space?.id else { return }
        if pinnedCollapsedSpaceIDs.remove(spaceID) == nil {
            guard !pinnedTree.isEmpty else { return }
            pinnedCollapsedSpaceIDs.insert(spaceID)
            announce("Pinned tabs hidden")
        } else {
            announce("Pinned tabs shown")
        }
    }

    /// Shows the shown Space's pinned tabs again if they're hidden: pinning a tab or dropping one
    /// on the Space's name does, so a tab never goes out of sight that way. Selecting a hidden one
    /// (⌃Tab, a fallback after closing) doesn't: the tab showing always keeps its row.
    func revealPinnedTabs() {
        if let id = space?.id { pinnedCollapsedSpaceIDs.remove(id) }
    }

    /// Records a Space's pinned tabs or folders (`ids`), and shows its hidden pinned tabs again
    /// when something new is pinned there, or nothing is left pinned (so a tab pinned after that
    /// never starts hidden). Seeing a Space's rows for the first time reveals nothing.
    func notePinned(_ ids: Set<UUID>, in spaceID: Space.ID, kind: ReferenceWritableKeyPath<BrowserModel, [Space.ID: Set<UUID>]>) {
        let before = self[keyPath: kind][spaceID]
        self[keyPath: kind][spaceID] = ids
        guard pinnedCollapsedSpaceIDs.contains(spaceID) else { return }
        if let before, !ids.isSubset(of: before) {
            pinnedCollapsedSpaceIDs.remove(spaceID)
        } else if spaceID == space?.id, pinnedTree.isEmpty {
            pinnedCollapsedSpaceIDs.remove(spaceID)
        }
    }

    /// Opens a closed folder or closes an open one, as a click anywhere on its row does.
    public func toggleFolderExpanded(_ id: Folder.ID) async {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        await setFolderExpanded(!folder.isExpanded, id: id)
    }

    /// Moves a tab or folder to the end of a folder (or the top level when `folder` is `nil`).
    /// Moving an unpinned tab pins it.
    public func move(_ item: PinnedItem, toFolder folder: Folder.ID?, postsNotice: Bool = true) async {
        // After a split's row means after its last pane, never between its panes.
        let anchor = PinnedNode.items(at: folder, in: pinnedTree).last { $0 != item }.map(anchorAfterRow)
        await recordingUndo("Move to Folder") {
            await changeFolders("Axo couldn't move that.") {
                try await self.store.movePinnedItem(item, into: folder, after: anchor)
            }
        }
        guard postsNotice else { return }
        let name = folder.flatMap { id in folders.first { $0.id == id }?.name }
        postNotice(name.map { "Moved to \($0)" } ?? "Moved to Pinned")
    }

    /// Reorders a level of the pinned section after a drag, using `List.onMove` indices.
    public func movePinnedItems(fromOffsets source: IndexSet, toOffset destination: Int, in parent: Folder.ID?) async {
        let level = PinnedNode.items(at: parent, in: pinnedTree)
        guard let sourceIndex = source.first, source.count == 1, level.indices.contains(sourceIndex) else { return }
        var remaining = level
        let moving = remaining.remove(at: sourceIndex)
        let insertIndex = destination > sourceIndex ? destination - 1 : destination
        guard insertIndex != sourceIndex else { return }
        let anchor = insertIndex == 0 ? nil : anchorAfterRow(remaining[insertIndex - 1])
        await recordingUndo("Move") {
            await changeFolders("Axo couldn't move that.") {
                try await self.store.movePinnedItem(moving, into: parent, after: anchor)
            }
        }
    }

    private func changeFolders(_ failure: String, _ change: @escaping () async throws -> Void) async {
        do {
            try await change()
            try await refreshSidebar()
        } catch {
            report(error, failure)
        }
    }

    func refreshSidebar() async throws {
        guard let space else { return }
        tabs = try await store.tabs(in: space.id)
        folders = try await store.folders(in: space.id)
        splits = try await store.splits(in: space.id)
    }

    private func observeSplits(in spaceID: Space.ID) {
        splitsObservationTask?.cancel()
        let observation = store.observeSplits(in: spaceID)
        splitsObservationTask = Task { [weak self] in
            do {
                for try await _ in observation {
                    // Re-read for the same reason as tabs: never apply a stale list.
                    guard let self, self.space?.id == spaceID else { return }
                    let current = try await self.store.splits(in: spaceID)
                    guard self.space?.id == spaceID else { return }
                    self.splits = current
                }
            } catch {
                self?.logger.error("Split observation failed: \(error)")
            }
        }
    }

    private func observeFolders(in spaceID: Space.ID) {
        foldersObservationTask?.cancel()
        let observation = store.observeFolders(in: spaceID)
        foldersObservationTask = Task { [weak self] in
            do {
                for try await _ in observation {
                    // Re-read for the same reason as tabs: never apply a stale list.
                    guard let self, self.space?.id == spaceID else { return }
                    let current = try await self.store.folders(in: spaceID)
                    guard self.space?.id == spaceID else { return }
                    self.folders = current
                }
            } catch {
                self?.logger.error("Folder observation failed: \(error)")
            }
        }
    }

    /// Moves a tab within its section after a drag in the sidebar, using `List.onMove` indices
    /// relative to that section.
    public func moveTabs(fromOffsets source: IndexSet, toOffset destination: Int, pinned: Bool) async {
        let section = (pinned ? pinnedTabs : unpinnedTabs).filter { !isSplitFollower($0) }
        guard let space, let sourceIndex = source.first, source.count == 1, section.indices.contains(sourceIndex) else { return }
        let moving = section[sourceIndex]
        var remaining = section
        remaining.remove(at: sourceIndex)
        let insertIndex = destination > sourceIndex ? destination - 1 : destination
        guard insertIndex != sourceIndex else { return }
        let position: TabPosition = insertIndex == 0 ? .start : .after(remaining[insertIndex - 1].id)
        await recordingUndo("Move Tab") {
            do {
                try await store.moveTab(id: moving.id, to: position)
                tabs = try await store.tabs(in: space.id)
            } catch {
                report(error, "Axo couldn't move the tab.")
            }
        }
    }

    // MARK: Navigation

    /// Goes back in the selected tab.
    public func goBack() {
        if let selectedTabID { pool.goBack(in: selectedTabID) }
    }

    /// Goes forward in the selected tab.
    public func goForward() {
        if let selectedTabID { pool.goForward(in: selectedTabID) }
    }

    /// The pages Back (or Forward) would go to in the selected tab, the nearest first, for the
    /// buttons' history menus (#112). Empty without a live page.
    public func history(_ direction: HistoryDirection) -> [HistoryEntry] {
        guard let selectedTabID else { return [] }
        switch direction {
        case .back: return pool.backHistory(for: selectedTabID)
        case .forward: return pool.forwardHistory(for: selectedTabID)
        }
    }

    /// Goes straight to the `index`th page (0 is the nearest) of the selected tab's back or
    /// forward history, as choosing it from a history menu does.
    public func goToHistory(_ direction: HistoryDirection, index: Int) {
        guard let selectedTabID, index >= 0 else { return }
        let steps = index + 1
        pool.goToHistoryOffset(direction == .back ? -steps : steps, in: selectedTabID)
    }

    /// The icon Axo has for `url`'s site, for the history menus.
    public func favicon(for url: URL) -> PlatformImage? {
        Favicon.key(for: url).flatMap { favicons[$0] }
    }

    /// Reloads the selected tab, or stops it if it's loading.
    public func reloadOrStop() {
        guard let selectedTabID else { return }
        if selectedPage?.isLoading == true {
            pool.stopLoading(selectedTabID)
        } else {
            pool.reload(selectedTabID)
        }
    }

    // MARK: Page prompts

    /// Answers the current permission request.
    public func answerPermission(_ decision: PermissionDecision) {
        prompts.answerCurrent(with: decision)
    }

    /// Answers the current File System Access question: `true` for its button (allow, choose
    /// another, or save anyway), `false` for Cancel.
    public func answerFileAccess(_ answer: Bool) {
        prompts.answerCurrent(fileAccess: answer)
    }

    /// Answers the current JavaScript dialog.
    public func answerDialog(_ result: JavaScriptDialogResult) {
        prompts.answerCurrent(with: result)
    }

    /// Shows an Open or Save panel for a page's file input or file picker, as a sheet on the tab's
    /// window.
    private func chooseFiles(for request: FileSelectionRequest) async -> [URL]? {
        #if os(macOS)
        let panel = FilePanels.panel(for: request)
        openFilePanels.begin(panel, for: request.tabID)
        defer { openFilePanels.end(panel, for: request.tabID) }
        let response: NSApplication.ModalResponse
        if let window = pool.livePage(for: request.tabID)?.view.window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await withCheckedContinuation { continuation in
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        return FilePanels.chosenFiles(in: panel, response: response)
        #else
        // WebKit on iPhone and iPad shows its own file picker and never asks.
        return nil
        #endif
    }

    // MARK: Default browser and links from other apps

    /// Opens a link another app sent (as the default browser). A link routing rule for its
    /// domain or for the app that sent it opens it as a tab in the rule's Space, switching to that
    /// Space. Otherwise it opens in a mini window, which can move into the current Space as a tab.
    /// Links that arrive during launch open once Axo is ready.
    ///
    /// - Parameter sourceApp: The bundle ID of the app that sent the link, if known.
    public func openExternalURL(_ url: URL, sourceApp: String? = nil) async {
        guard space != nil else {
            pendingExternalURLs.append((url, sourceApp))
            return
        }
        // A link from another app means the person is browsing: first run gives way, rather
        // than hiding the link's tab under its card.
        finishFirstRun(announcing: nil)
        let routes = (try? await store.linkRoutes.routes()) ?? linkRoutes
        if let route = LinkRoute.route(for: url, from: sourceApp, in: routes),
           spaces.contains(where: { $0.id == route.spaceID }) {
            hideCommandBar()
            await selectSpace(route.spaceID)
            await openTab(url: url)
            showBrowserWindow?()
            return
        }
        openMiniWindow(url)
    }

    /// Checks again whether Axo is the default browser.
    public func refreshDefaultBrowserStatus() {
        isDefaultBrowser = defaultBrowser?.isDefault
    }

    /// Asks macOS to make Axo the default browser. If the person declines in macOS's dialog,
    /// nothing changes and nothing else is shown.
    public func makeDefaultBrowser() async {
        guard let defaultBrowser else { return }
        do {
            try await defaultBrowser.makeDefault()
        } catch {
            logger.info("Default browser not changed: \(error)")
        }
        refreshDefaultBrowserStatus()
    }

    // MARK: Extensions

    #if os(macOS)
    /// The window an extension's popup shows in when its button isn't on screen. Tests whose
    /// model has no window of its own set it to none: a popover in another model's window closes
    /// whatever popover is open there.
    @ObservationIgnored public var extensionPopupWindow: () -> NSWindow? = { NSApp.keyWindowUnderCommandBar }

    /// Shows an extension's popup under its toolbar button (or the window's top edge if the
    /// button isn't on screen).
    public func presentExtensionPopup(_ popover: NSPopover, extensionID: String) {
        if let anchor = extensionAnchors[extensionID], let window = anchor.window {
            // The window's appearance, not the Space theme's the sidebar may have (#67).
            popover.appearance = window.effectiveAppearance
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let content = extensionPopupWindow()?.contentView {
            let top = NSRect(x: content.bounds.maxX - 60, y: content.bounds.maxY - 1, width: 1, height: 1)
            popover.show(relativeTo: top, of: content, preferredEdge: .minY)
        }
    }
    #endif

    // MARK: Command bar

    /// Opens the command bar with an empty query.
    public func showCommandBar() {
        refreshDefaultBrowserStatus()
        isCommandBarVisible = true
        commandBarOpenCount += 1
        commandQuery = ""
        // Indexed on the first letter typed, not on every ⌘T or ⌘L.
        indexedMenuCommands = nil
        commandSearchCache = CommandSearchCache()
        commandBarEditedTabID = nil
        isAddressEditedInSidebar = false
        refreshCommandResults()
    }

    /// Closes the command bar, and gives the page focus unless `focusingPage` is false (when focus
    /// has already gone where the person chose, such as the find field after ⌘F).
    public func hideCommandBar(focusingPage: Bool = true) {
        commandSearchTask?.cancel()
        searchSuggestionTask?.cancel()
        commandSearchCache = CommandSearchCache()
        let wasVisible = isCommandBarVisible
        isCommandBarVisible = false
        pendingSplitAnchor = nil
        commandBarEditedTabID = nil
        isAddressEditedInSidebar = false
        closeCommandPanel?()
        if wasVisible, focusingPage { focusPage() }
    }

    /// Closes the command bar for a field in the window that's about to take the keyboard, which
    /// the bar's panel would keep. An address being edited in the sidebar stays.
    private func leaveCommandBar() {
        if isCommandBarVisible, !isAddressEditedInSidebar { hideCommandBar(focusingPage: false) }
    }

    /// Updates the query and its results: typed-text, tab, and action rows right away, then
    /// history from the full-text index.
    public func setCommandQuery(_ query: String) {
        // A text field commits its value again on Return; that's not a new query, and treating
        // it as one would reset the highlight before the highlighted row runs.
        guard query != commandQuery else { return }
        commandQuery = query
        refreshCommandResults()
    }

    /// Recomputes the results for the current query and highlights the first one.
    private func refreshCommandResults() {
        let query = commandQuery
        // Favorites switch like tabs, but can't join a split view.
        let favoriteTabs = pendingSplitAnchor == nil ? space.map { space in favorites.map { $0.tab(in: space.id) } } ?? [] : []
        let openTabs = favoriteTabs + tabs
        commandResults = CommandRanking.immediateResults(for: query, tabs: openTabs, availableActions: availableActions,
                                                         search: searchContext, cache: &commandSearchCache)
        if let menuCommands, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            if indexedMenuCommands == nil { indexedMenuCommands = menuCommands.commands() }
            commandResults += CommandRanking.menuCommandResults(for: query, commands: indexedMenuCommands ?? [], recent: recentMenuCommandIDs)
        }
        commandSelection = 0
        commandSearchTask?.cancel()
        requestSearchSuggestions(for: query)
        // A very long query (a data: page's address being edited) isn't worth searching history for.
        guard let profileID = space?.profileID, !query.trimmingCharacters(in: .whitespaces).isEmpty,
              query.count <= 512 else { return }
        let history = store.history
        commandSearchTask = Task { [weak self] in
            let items = (try? await history.search(query, profileID: profileID)) ?? []
            guard let self, !Task.isCancelled, self.commandQuery == query else { return }
            self.insertLocalCommandResults(CommandRanking.historyResults(items, excludingOpen: openTabs))
        }
    }

    /// Moves the highlight up or down, staying within the results.
    public func moveCommandSelection(by offset: Int) {
        guard !commandResults.isEmpty else { return }
        commandSelection = min(max(commandSelection + offset, 0), commandResults.count - 1)
        // Focus stays in the text field, so say which row is highlighted.
        let result = commandResults[commandSelection]
        announce("\(result.title), \(result.hint)")
    }

    /// Runs the highlighted row (or `index`), then closes the command bar.
    public func runCommand(at index: Int? = nil) async {
        let index = index ?? commandSelection
        guard commandResults.indices.contains(index) else { return }
        let result = commandResults[index]
        // Add Split View: what's chosen joins this tab in a split.
        let splitAnchor = pendingSplitAnchor
        // Editing the address: a page loads in the tab whose address it was.
        let editedTabID = commandBarEditedTabID
        let query = commandQuery
        hideCommandBar()
        learnFromCommand(result, query: query)
        if let editedTabID, let url = result.pageURL {
            if await loadEditedAddress(url, in: editedTabID) { learnTypedAddress(result, query: query, in: editedTabID) }
            return
        }
        switch result {
        case .open(let url, _, _):
            await openTab(url: url)
            if let selectedTabID { learnTypedAddress(result, query: query, in: selectedTabID) }
            await completePendingSplit(with: selectedTabID, anchor: splitAnchor)
        case .suggestion(_, let url):
            await openTab(url: url)
            await completePendingSplit(with: selectedTabID, anchor: splitAnchor)
        case .tab(let tab):
            if splitAnchor != nil {
                await completePendingSplit(with: tab.id, anchor: splitAnchor)
            } else {
                select(tab.id)
            }
        case .history(let item):
            await openTab(url: item.url)
            await completePendingSplit(with: selectedTabID, anchor: splitAnchor)
        case .action(let action):
            await perform(action)
        case .menuCommand(let command):
            recentMenuCommandIDs.removeAll { $0 == command.id }
            recentMenuCommandIDs.insert(command.id, at: 0)
            // The item acts on whatever has focus (Copy, Undo), so it runs once the page has
            // it back from the closed bar's field.
            await pageFocusTask?.value
            if menuCommands?.run(command) == false {
                postNotice("“\(command.title)” isn't available now.")
            }
        }
    }

    /// Teaches the ranking (#121): the query led to the page chosen (a history page or a tab).
    /// What was typed is learned once its page commits (``learnTypedAddress(_:query:in:)``);
    /// searches and actions teach nothing.
    private func learnFromCommand(_ result: CommandResult, query: String) {
        guard let profileID = space?.profileID else { return }
        let chosen: URL? = switch result {
        case .history(let item): item.url
        case .tab(let tab): tab.url
        case .open, .suggestion, .action, .menuCommand: nil
        }
        guard let chosen else { return }
        let history = store.history
        Task { try? await history.recordChoice(query: query, url: chosen, profileID: profileID) }
    }

    /// Remembers an address typed in the command bar until its page commits in `tabID`, where
    /// ``persistPageChange(tabID:url:title:)`` counts it as typed and as the query's choice.
    /// A search, including one the bar took for an address, teaches nothing.
    private func learnTypedAddress(_ result: CommandResult, query: String, in tabID: AxoCore.Tab.ID) {
        guard case .open(let url, let isSearch, _) = result, !isSearch, !searchContext.isResultsPage(url),
              let profileID = space?.profileID else { return }
        pendingTypedLearning[tabID] = (query, Self.siteHost(of: url), profileID)
    }

    /// A URL's host without `www.`, to tell whether a committed page is on the site typed.
    nonisolated static func siteHost(of url: URL) -> String {
        let host = url.host()?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Counts the visit `tabID` just committed as typed, if its address was typed in the command bar.
    private func learnTypedVisit(to url: URL, in tabID: AxoCore.Tab.ID) async throws {
        guard let (query, host, profileID) = pendingTypedLearning.removeValue(forKey: tabID),
              Self.siteHost(of: url) == host else { return }
        try await store.history.recordTypedVisit(to: url, profileID: profileID)
        try await store.history.recordChoice(query: query, url: url, profileID: profileID)
    }

    /// Loads an address edited in the command bar in its tab, unless it's the address already
    /// shown (Return on an unchanged address just closes the bar) or the tab has gone.
    ///
    /// - Returns: Whether the address loads in `tabID`.
    @discardableResult
    private func loadEditedAddress(_ url: URL, in tabID: AxoCore.Tab.ID) async -> Bool {
        guard shownTab?.id == tabID else {
            // The tab closed (or another Space showed) while the bar was open: what was typed
            // opens in a new tab rather than going nowhere.
            await openTab(url: url)
            return false
        }
        guard url != shownPageURL else { return false }
        pool.load(url, in: tabID)
        return true
    }

    /// Actions that make sense right now; for example, Pin Tab needs an unpinned selected tab.
    var availableActions: [CommandAction] {
        CommandAction.allCases.filter { action in
            switch action {
            case .pinTab: selectedTab.map { !$0.isPinned } ?? false
            case .unpinTab: selectedTab?.isPinned ?? false
            case .findInPage: selectedTabID != nil
            #if os(macOS)
            case .printPage: selectedTabID != nil
            #else
            // The Library is the Mac's only.
            case .printPage, .showHistory: false
            #endif
            case .makeDefaultBrowser: isDefaultBrowser == false
            case .importBrowserData: browserImporter != nil
            case .deleteSpace: spaces.count > 1
            case .renameFolder, .deleteFolder: selectedFolderID != nil
            case .addSplitView: canAddToSplit
            case .separateSplitView, .rotateSplitView: selectedSplit != nil
            case .translatePage: canTranslatePage
            case .showOriginalPage: selectedTranslation != nil
            case .summarizePage: canSummarizePage
            case .duplicateTab: selectedTab != nil
            case .closeOtherTabs: selectedTabID.map { !otherUnpinnedTabs(than: $0).isEmpty } ?? false
            case .closeTabsBelow: selectedTabID.map { !unpinnedTabs(below: $0).isEmpty } ?? false
            default: true
            }
        }
    }

    private func perform(_ action: CommandAction) async {
        switch action {
        case .newSpace: isCreatingSpace = true
        case .newFolder: beginNewFolder()
        case .reopenClosedTab: await reopenLastClosedTab()
        case .showHistory: showLibrary(.history)
        case .showDownloads: isShowingDownloads = true
        case .pinTab: if let id = selectedTabID { await setPinned(true, tabID: id) }
        case .unpinTab: if let id = selectedTabID { await setPinned(false, tabID: id) }
        case .findInPage: showFindBar()
        case .printPage: printSelectedTab()
        case .makeDefaultBrowser: await makeDefaultBrowser()
        case .importBrowserData: beginImport()
        case .renameSpace: beginRenameSpace()
        case .deleteSpace: beginDeleteSpace()
        case .renameFolder: renameSelectedFolder()
        case .deleteFolder: await deleteSelectedFolder()
        case .addSplitView: beginSplitWithNewTab()
        case .separateSplitView: await separateSelectedSplit()
        case .rotateSplitView: await toggleSplitOrientation()
        case .translatePage: await translateSelectedPage()
        case .showOriginalPage: await showOriginalPage()
        case .summarizePage: await summarizeSelectedPage()
        case .duplicateTab: if let id = selectedTab?.id { await duplicateTab(id) }
        case .closeOtherTabs: if let id = selectedTabID { await closeOtherTabs(than: id) }
        case .closeTabsBelow: if let id = selectedTabID { await closeTabs(below: id) }
        }
    }

    // MARK: Find and print

    /// Counts finds, so only the newest one's answer counts.
    private var findGeneration = 0

    /// Shows the find bar (or focuses it if it's already showing).
    public func showFindBar() {
        guard selectedTabID != nil else { return }
        hideLibrary(focusingPage: false)
        leaveCommandBar()
        isFindBarVisible = true
        findFocusRequest += 1
    }

    /// Hides the find bar and clears its highlight from the page.
    public func closeFindBar() {
        let wasVisible = isFindBarVisible
        isFindBarVisible = false
        findHasNoMatches = false
        findGeneration += 1
        if wasVisible { focusPage() }
        if let selectedTabID {
            let pool = pool
            Task { await pool.clearFind(in: selectedTabID) }
        }
    }

    /// Finds the next match of ``findText`` in the selected page.
    public func findNext() async {
        await find(backwards: false)
    }

    /// Finds the previous match of ``findText`` in the selected page.
    public func findPrevious() async {
        await find(backwards: true)
    }

    private func find(backwards: Bool) async {
        findGeneration += 1
        let generation = findGeneration
        guard let selectedTabID, !findText.isEmpty else {
            findHasNoMatches = false
            if let selectedTabID { await pool.clearFind(in: selectedTabID) }
            return
        }
        if !isFindBarVisible { showFindBar() }
        let found = await pool.find(findText, in: selectedTabID, backwards: backwards)
        // A newer find, or closing the bar, replaced this one. Chromium answers a replaced
        // find "no match", which mustn't show or be announced.
        guard generation == findGeneration else { return }
        if !found, !findHasNoMatches { announce("No matches") }
        findHasNoMatches = !found
    }

    /// Shows the print sheet for the selected page in its window. (Mac only for now.)
    public func printSelectedTab() {
        #if os(macOS)
        guard let selectedTabID,
              let operation = pool.printOperation(for: selectedTabID),
              let window = pool.livePage(for: selectedTabID)?.view.window else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        #endif
    }

    // MARK: Persistence

    private func markActive(_ ids: [AxoCore.Tab.ID]) {
        guard !ids.isEmpty else { return }
        let date = now()
        Task {
            for id in ids {
                try? await store.markActive(id: id, at: date)
            }
        }
    }

    private func observeTabs(in spaceID: Space.ID) {
        observationTask?.cancel()
        let observation = store.observeTabs(in: spaceID)
        observationTask = Task { [weak self] in
            do {
                for try await _ in observation {
                    // Re-read instead of using the observed list: a list observed before one of
                    // this model's own writes can arrive after it and would undo it briefly.
                    guard let self, self.space?.id == spaceID else { return }
                    let current = try await self.store.tabs(in: spaceID)
                    guard self.space?.id == spaceID else { return }
                    self.tabs = current
                    self.scheduleOrganizingPrune()
                    await self.loadSavedFavicons()
                }
            } catch {
                self?.logger.error("Tab observation failed: \(error)")
            }
        }
    }

    /// Reads saved icons for hosts in the sidebar (tabs, pinned tabs' home pages, and favorites,
    /// the shown Space's and the others') that don't have one yet.
    func loadSavedFavicons() async {
        // The other Spaces' rows too, so a swipe shows their icons.
        let previewTabs = spacePreviews.values.flatMap { preview in
            preview.rows.flatMap { row -> [AxoCore.Tab] in
                switch row {
                case .tab(let tab): [tab]
                case .split(_, let panes): panes
                }
            } + preview.splitPanes.values.flatMap(\.self) + PinnedNode.allTabs(in: preview.pinnedTree)
        }
        let allFavorites = favorites + spacePreviews.values.flatMap(\.favorites)
        let allTabs = tabs + previewTabs
        let homeKeys = allTabs.filter { $0.homeURL != nil }.map(\.id).map(Favicon.homeKey(for:))
            + allFavorites.map(\.id).map(Favicon.homeKey(for:))
        let urls = allTabs.map(\.url) + allTabs.compactMap(\.homeURL) + allFavorites.map(\.url)
        await loadSavedFavicons(forKeys: urls.compactMap(Favicon.key(for:)) + homeKeys)
    }

    /// Reads the saved icons of hosts (``Favicon/key(for:)``) that don't have one yet.
    func loadSavedFavicons(forKeys keys: [String]) async {
        let hosts = Set(keys).subtracting(lookedUpFaviconHosts)
        guard !hosts.isEmpty else { return }
        do {
            for (host, data) in try await store.favicons(forHosts: hosts) where favicons[host] == nil {
                favicons[host] = PlatformImage(data: data)
                lookedUpFaviconHosts.insert(host)
            }
        } catch {
            logger.error("Couldn't load favicons: \(error)")
        }
    }

    /// Keeps a page's icon for its host, and, for a pinned tab's or favorite's page at its home
    /// page, as its home icon too (``Favicon/homeKey(for:)``): that's the icon it shows with no
    /// page when its home host has none of its own, as when the home redirects elsewhere
    /// (gmail.com to mail.google.com). The page counts as at its home on the home's host, or
    /// with no history of its own (only redirects led there, never a link the person
    /// followed). A later home icon replaces an earlier one, so a wrong one (a login page the
    /// home redirected to) doesn't last.
    private func saveFavicon(_ data: Data, for pageURL: URL, tabID: AxoCore.Tab.ID? = nil) {
        guard let host = Favicon.key(for: pageURL), let image = PlatformImage(data: data) else { return }
        favicons[host] = image
        lookedUpFaviconHosts.insert(host)
        let homePage = tabID.flatMap { id -> (id: AxoCore.Tab.ID, url: URL)? in
            guard let home = homeURL(of: id) else { return nil }
            let atHome = Favicon.key(for: home) == host || pool.state(for: id)?.canGoBack == false
            return atHome ? (id, home) : nil
        }
        if let homePage {
            let key = Favicon.homeKey(for: homePage.id)
            favicons[key] = image
            lookedUpFaviconHosts.insert(key)
        }
        Task {
            do {
                try await store.saveFavicon(data, for: pageURL)
                if let homePage { try await store.saveHomeFavicon(data, for: homePage.id, home: homePage.url) }
            } catch {
                logger.error("Couldn't save favicon: \(error)")
            }
        }
    }

    /// The home page of a pinned tab or favorite, in any Space or of any profile the window has
    /// rows for, or `nil` for any other tab.
    private func homeURL(of tabID: AxoCore.Tab.ID) -> URL? {
        let favorite = (favorites + spacePreviews.values.flatMap(\.favorites)).first { $0.id == tabID }
        if let favorite { return favorite.url }
        if let tab = tabs.first(where: { $0.id == tabID }) { return tab.homeURL }
        return spacePreviews.values.lazy
            .compactMap { PinnedNode.allTabs(in: $0.pinnedTree).first { $0.id == tabID }?.homeURL }
            .first
    }

    /// Saves a page change to the tab and to the profile's history. A new URL counts as a
    /// visit; a title for the same URL only updates the title.
    ///
    /// Changes are saved strictly in order. A load usually reports its URL and then its title
    /// moments apart; saving them concurrently let both read the old URL and count two visits.
    private func persistPageChange(tabID: AxoCore.Tab.ID, url: URL, title: String) {
        let previousSave = pageChangeSave
        // Read now: another Space can show by the time it's saved.
        let place = visitPlace(of: tabID)
        pageChangeSave = Task {
            await previousSave?.value
            do {
                if isTemporaryPage(tabID) || isFavorite(tabID) {
                    // Peek, mini windows, and favorites aren't sidebar tabs, but their pages are
                    // history. A favorite keeps its home page.
                    guard let place else { return }
                    if lastRecordedURL[tabID] == url {
                        try await store.history.updateTitle(title, for: url, profileID: place.profileID)
                    } else {
                        lastRecordedURL[tabID] = url
                        try await store.history.recordVisit(to: url, title: title, profileID: place.profileID, spaceID: place.spaceID, at: now())
                        try await learnTypedVisit(to: url, in: tabID)
                    }
                    return
                }
                let previous = try await store.tab(id: tabID)
                try await store.updateTab(id: tabID, url: url, title: title)
                onTabEvent?(.changed(tabID))
                guard let previous,
                      let profileID = spaces.first(where: { $0.id == previous.spaceID })?.profileID else { return }
                if previous.url != url || !hasRecordedVisit.contains(tabID) {
                    hasRecordedVisit.insert(tabID)
                    try await store.history.recordVisit(to: url, title: title, profileID: profileID, spaceID: previous.spaceID, at: now())
                    try await learnTypedVisit(to: url, in: tabID)
                } else {
                    try await store.history.updateTitle(title, for: url, profileID: profileID)
                }
            } catch TabStoreError.tabNotFound {
                // The tab closed before its last page change was saved.
            } catch {
                logger.error("Couldn't save page change: \(error)")
            }
        }
    }

    /// Whose history a page outside the sidebar's tabs belongs to: the profile it was made with,
    /// never the shown Space's when that's another one, and a Space of that profile. Peek and
    /// mini windows belong to the Space they were opened in, a favorite to the one it shows in
    /// or last showed in.
    private func visitPlace(of tabID: AxoCore.Tab.ID) -> (profileID: Profile.ID, spaceID: Space.ID?)? {
        let mini = miniWindows.first { $0.id == tabID }
        let openedIn = (mini?.tab ?? peek.flatMap { $0.tab.id == tabID ? $0.tab : nil })?.spaceID
        guard let profileID = mini?.profileID ?? pool.liveProfileID(for: tabID)
                ?? (openedIn.flatMap { id in spaces.first { $0.id == id } } ?? space)?.profileID else { return nil }
        if isFavorite(tabID), let space, space.profileID == profileID, selectedTabID == tabID || favoriteSpaces[tabID] == nil {
            favoriteSpaces[tabID] = space.id
        }
        let spaceID = openedIn ?? favoriteSpaces[tabID]
        return (profileID, spaces.first { $0.id == spaceID && $0.profileID == profileID }?.id)
    }

    func report(_ error: Error, _ message: String) {
        logger.error("\(message) \(error)")
        alertMessage = message
    }
}

/// The tab bar with tabs at the top (#136): whether there is one, whether it's hidden, and a
/// request to hide or show it, which the window answers.
public struct TabBarState: Equatable, Sendable {
    /// Whether tabs are at the top, so the tab bar can be hidden or shown.
    public var isAvailable = false
    /// Whether the tab bar is hidden.
    public var isHidden = false
    /// Incremented to ask the window to hide or show the tab bar.
    public var toggleRequest = 0

    public init() {}
}

/// Which way a history menu goes (#112): Back's earlier pages or Forward's later ones.
public enum HistoryDirection: Hashable, Sendable {
    case back
    case forward
}
