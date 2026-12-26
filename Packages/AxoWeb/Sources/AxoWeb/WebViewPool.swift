import AxoCore
import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

/// Owns every page in Axo and decides when each one lives or hibernates.
///
/// SwiftUI never creates or destroys pages; it asks the pool for a tab's page and mounts its view
/// with ``WebViewHost``. That keeps pages alive across view updates. The pool's ``engine`` makes
/// the pages (Chromium on the Mac, WebKit on iPhone and iPad; see `docs/chromium-engine.md`) and keeps each profile's website data
/// separate, so cookies and storage never leak between profiles.
///
/// A tab is in one of three states:
/// - **Live:** it has a page. Visible tabs are always live.
/// - **Hibernated:** its page's memory was freed, and its back and forward history kept so it
///   restores when shown again: an engine that can discard a page (Chromium) keeps the page
///   without its renderer, still in the engine's window; otherwise the page closes and its
///   ``EnginePage/interactionState`` is kept. Each kept page still costs some memory (Chrome's
///   tab, its history entries); a closed one costs only its snapshot.
/// - **Unloaded:** the pool knows nothing about it yet; it loads from the tab's URL when shown.
@MainActor
public final class WebViewPool {
    /// Tuning for the pool.
    public struct Configuration: Sendable {
        /// How long a hidden tab may stay live before it hibernates. Defaults to 30 minutes.
        public var hibernationTimeout: TimeInterval
        /// How often the pool checks for idle tabs once ``startHibernationTimer()`` runs.
        public var hibernationCheckInterval: Duration

        /// Creates a configuration.
        public init(hibernationTimeout: TimeInterval = 30 * 60, hibernationCheckInterval: Duration = .seconds(60)) {
            self.hibernationTimeout = hibernationTimeout
            self.hibernationCheckInterval = hibernationCheckInterval
        }
    }

    /// The pool's settings.
    public var configuration: Configuration

    /// The engine that makes the pool's pages.
    public let engine: any WebEngine

    /// Every download started from the pool's pages.
    public let downloads: DownloadManager

    /// Called when a live tab's URL or title changes, so the app can persist it with `TabStore`.
    public var onPageChange: ((Tab.ID, URL, String) -> Void)?

    /// Called with a page's icon as a normalized 64 px PNG after it loads, so the app can save it
    /// for the page's host. The URL is the page the icon belongs to.
    public var onFaviconChange: ((Tab.ID, URL, Data) -> Void)?

    /// Asked when a page wants the camera, microphone, or location. Return the person's answer.
    /// Requests are denied when this is `nil`. Each answer is remembered for the profile, origin,
    /// and kind until the pool is deallocated (that is, until Axo quits).
    public var onPermissionRequest: ((PermissionRequest) async -> PermissionDecision?)?

    /// Asked when a page calls `alert()`, `confirm()`, or `prompt()`. Return the person's answer.
    /// Dialogs are cancelled when this is `nil`.
    public var onJavaScriptDialog: ((JavaScriptDialog) async -> JavaScriptDialogResult)?

    /// Asked when a page's file input or File System Access picker wants files, or where to save
    /// one (``FileSelectionRequest/kind``). Return the chosen files, or `nil` to cancel. File
    /// selection is cancelled when this is `nil`.
    public var onFileSelection: ((FileSelectionRequest) async -> [URL]?)?
    /// Called when the engine gives up on a tab's file panel (its page navigated, was hidden, or
    /// closed): close it if it's still open, since its answer now goes nowhere.
    public var onFileSelectionDismissed: ((Tab.ID) -> Void)?
    /// Called when a page asks to open a link in another app (``ExternalLinkRequest``). Nothing
    /// opens unless this opens it.
    public var onExternalLink: ((ExternalLinkRequest) -> Void)?
    /// Asked a page's File System Access question (``FileAccessRequest``): `nil` is no answer
    /// (the question went away unanswered), which the engine doesn't record. Nothing is asked, and
    /// there's no answer, when this is `nil`.
    public var onFileAccess: ((FileAccessRequest) async -> Bool?)?

    /// Whether visible pages report their usage to Screen Time. Turn it off in tests, so test
    /// pages never count as the person's usage. Screen Time still blocks sites over their limit.
    public var reportsScreenTimeUsage = true

    /// Whether shown pages' colors are read (`WebTabState.pageColors`), for tinting the toolbar
    /// (#107). Off by default and while nothing shows the tint, since a page with no
    /// `theme-color` is snapshotted for it. Turning it on reads the shown pages.
    public var readsPageColors = false {
        didSet {
            guard readsPageColors, !oldValue else { return }
            for liveTab in live.values { refreshPageColors(of: liveTab) }
        }
    }

    /// Applies per-site custom CSS and JavaScript to every page: new ones, and live ones from
    /// their next page load (reload a page to see changes right away). Turned-off customizations
    /// are skipped.
    public func setSiteCustomizations(_ customizations: [SiteCustomization]) {
        engine.setSiteCustomizations(customizations)
    }

    /// Asked when the person clicks a link in a tab's page (main frame only, not downloads).
    /// Return `true` to handle the click yourself, for example to open the link in Peek; the page
    /// then doesn't navigate. Links that target a new window go to ``onOpenInNewTab`` instead.
    public var onLinkClick: ((LinkClick) -> Bool)?

    /// Called when a tab's page takes keyboard focus, for example when it's clicked. With
    /// several pages on screen (a split view), this says which one the person is using.
    public var onWebViewFocus: ((Tab.ID) -> Void)?

    /// Called when a page asks to open a link in a new tab or window (for example
    /// `target="_blank"` or `window.open`). The second argument is the tab that asked.
    public var onOpenInNewTab: ((URL, Tab.ID) -> Void)?
    /// Called when a page opened another that's already loading and connected to it (Chromium's
    /// `window.open`), with the tab that opened it. Without a handler, the new page closes and
    /// its URL goes to ``onOpenInNewTab``.
    public var onPageOpened: ((OpenedPage, Tab.ID) -> Void)?
    /// Called when a tab's page asks to be shown (after a click on one of its notifications, but
    /// also when entering full screen, and other times the person didn't start): select the tab
    /// only when that's what the person meant (AxoUI does it while Axo is active).
    public var onPageWantsToBeShown: ((Tab.ID) -> Void)?
    /// Called when a tab's page stops working or works again (#75), with its problem (`nil` once
    /// it works), after the tab's ``WebTabState/problem`` changed.
    public var onPageProblem: ((Tab.ID, PageProblem?) -> Void)?
    /// Called when a tab's page shows a failed load or a warning, or neither again (#178), after
    /// the tab's ``WebTabState/loadError`` or ``WebTabState/warning`` changed.
    public var onPageError: ((Tab.ID) -> Void)?
    /// Called when a tab's page asks to fill the screen, or to stop (Chromium's
    /// `element.requestFullscreen()`).
    public var onPageFullscreen: ((Tab.ID, Bool) -> Void)?

    /// Called when a page is right-clicked, for engines that leave the menu to Axo (Chromium).
    /// Show the menu and return `true`; without a handler, no menu shows.
    public var onContextMenu: ((any PageContextMenu, Tab.ID) -> Bool)?

    /// Called when the engine opened a page on its own (an extension's `chrome.tabs.create`).
    /// Make a tab for it and call ``adopt(_:as:profileID:)``; without a handler the page closes.
    public var onEngineOpenedPage: ((EngineOpenedPage) -> Void)?

    /// Called when the engine opened a page in a popup window of its own (an extension's
    /// `chrome.windows.create`). Show it in a small window and call ``adopt(_:as:profileID:)``;
    /// without a handler the page closes. ``onEngineClosedTab`` reports when the engine closes it.
    public var onEnginePopupWindow: ((EnginePopupWindow) -> Void)?

    /// Called when the engine closed a tab's page on its own (an extension's `chrome.tabs.remove`).
    /// The page is already gone; close the tab.
    public var onEngineClosedTab: ((Tab.ID) -> Void)?

    /// Called when the engine selected a tab on its own (an extension's `chrome.tabs.update`).
    public var onEngineActivatedTab: ((Tab.ID) -> Void)?

    /// The tabs each profile's window last showed, as sent to ``setWindowTabs(_:selected:profileID:)``.
    private var windowTabs: [Profile.ID: [Tab.ID]] = [:]
    /// Pages the engine opened that are live under their tab ID but not yet adopted into the
    /// sidebar, with their profile. They stay in the engine's window meanwhile.
    private var awaitingAdoption: [Tab.ID: Profile.ID] = [:]

    private let now: () -> Date
    private var live: [Tab.ID: LiveTab] = [:] {
        didSet { scheduleLivenessUpdate() }
    }
    /// Which tabs have a live page, observable per tab, for the sidebar (dimmed rows, loading
    /// spinners). It follows the pool a turn later, since pages are made while SwiftUI updates
    /// views.
    public let liveness = PageLiveness()
    private var isLivenessUpdatePending = false

    /// The observable liveness of one tab, which a view reading it redraws for only when that
    /// tab becomes live or not, its page is replaced, or its page starts or stops loading.
    public func liveness(for tabID: Tab.ID) -> TabLiveness {
        liveness.entry(for: tabID) { [live] in live[tabID]?.state }
    }
    private var hibernated: [Tab.ID: HibernatedTab] = [:]
    private var visibleCounts: [Tab.ID: Int] = [:]
    /// Saves permission answers across launches. Set by the app. When it's `nil`, answers are
    /// remembered in memory until Axo quits.
    public var permissionStore: (any PermissionDecisionStore)?
    /// Permission answers for this session, by profile, origin, and kind, when there's no
    /// ``permissionStore``.
    private var permissionDecisions: [PermissionKey: PermissionDecision] = [:]
    /// Normalized icons by icon URL, so tabs on the same site don't refetch them.
    private var faviconCache: [URL: Data] = [:]
    private var hibernationTask: Task<Void, Never>?

    /// Creates a pool.
    ///
    /// - Parameters:
    ///   - engine: Makes the pool's pages and owns each profile's website data.
    ///   - configuration: Hibernation settings.
    ///   - downloads: Tracks downloads and decides where files go. Defaults to the user's
    ///     Downloads folder.
    ///   - now: The current time. Override in tests.
    public init(
        engine: any WebEngine,
        configuration: Configuration = Configuration(),
        downloads: DownloadManager = DownloadManager(),
        now: @escaping () -> Date = Date.init
    ) {
        self.engine = engine
        self.configuration = configuration
        self.downloads = downloads
        self.now = now
        engine.delegate = self
    }

    isolated deinit {
        hibernationTask?.cancel()
    }

    // MARK: Pages

    /// Returns the tab's page, creating or waking it if needed.
    ///
    /// A new page loads `tab.url`. A hibernated one shows its snapshot while it wakes: a page the
    /// engine kept (``EnginePage/discard()``) loads again, with its history; otherwise a new page
    /// restores the saved history, or loads `tab.url` when there's none.
    ///
    /// - Parameters:
    ///   - tab: The tab to show.
    ///   - profileID: The profile of the tab's Space, which decides its website data.
    @discardableResult
    public func page(for tab: Tab, profileID: Profile.ID) -> any EnginePage {
        if let existing = live[tab.id] {
            // A page of another profile (the tab moved to another profile's Space, here or on
            // another device through iCloud) is never shown with this one: it closes, and a new
            // page loads with this profile's website data (hard rule 6).
            guard existing.profileID == profileID else {
                discard(tab.id)
                return page(for: tab, profileID: profileID)
            }
            existing.lastUsed = now()
            return existing.page
        }
        var saved = hibernated.removeValue(forKey: tab.id)
        // A page kept for another profile (the tab's Space moved meanwhile) never wakes with that
        // profile's website data: a new page loads instead.
        if let kept = saved?.kept, kept.profileID != profileID {
            kept.tearDown()
            saved = nil
        }
        // Nor does another profile's history or picture of the tab carry over.
        if let other = saved?.profileID, other != profileID {
            saved = nil
        }
        if let kept = saved?.kept {
            kept.lastUsed = now()
            live[tab.id] = kept
            // Only while it loads again: a page something else reloaded meanwhile is ready.
            if kept.page.isDiscarded {
                kept.state.restoringSnapshot = saved?.snapshot.flatMap(PlatformImage.init(data:))
                kept.page.loadIfDiscarded()
            }
            return kept.page
        }

        let page = engine.makePage(profileID: profileID)
        let liveTab = LiveTab(tabID: tab.id, profileID: profileID, page: page, pool: self, lastUsed: now())
        live[tab.id] = liveTab

        if let saved {
            liveTab.state.restoringSnapshot = saved.snapshot.flatMap(PlatformImage.init(data:))
            // Kept in case the tab hibernates again before a newer one is taken.
            liveTab.snapshot = saved.snapshot
        }
        if let interactionState = saved?.interactionState {
            page.restore(interactionState: interactionState)
        } else {
            page.load(tab.url)
        }
        return page
    }

    /// Makes `page`, which the engine opened on its own, the live page of `tab`, without
    /// loading anything. Call it from ``onEngineOpenedPage`` once the tab exists.
    public func adopt(_ page: any EnginePage, as tab: Tab, profileID: Profile.ID) {
        awaitingAdoption[tab.id] = nil
        if let kept = hibernated.removeValue(forKey: tab.id)?.kept, kept.page !== page {
            kept.tearDown()
        }
        if let existing = live[tab.id] {
            // A page the engine opened is already live under its tab's ID.
            if existing.page === page { return }
            existing.tearDown()
        }
        // The page live under another ID (adopted under a new one) moves, without closing.
        for (otherID, other) in live where other.page === page {
            other.snapshotTask?.cancel()
            other.snapshotTask = nil
            live[otherID] = nil
            awaitingAdoption[otherID] = nil
        }
        for (otherID, saved) in hibernated where saved.kept?.page === page {
            hibernated[otherID] = nil
        }
        live[tab.id] = LiveTab(tabID: tab.id, profileID: profileID, page: page, pool: self, lastUsed: now())
    }

    /// Whether `tabID` is a page the engine opened that isn't in the sidebar yet.
    public func isAwaitingAdoption(_ tabID: Tab.ID) -> Bool {
        awaitingAdoption[tabID] != nil
    }

    /// Tells the engine which tabs a window shows, in sidebar order, and which is selected: the
    /// Space's tabs. Only tabs with a page are passed on: live ones, and hibernated ones whose
    /// discarded page the engine kept (so Chromium's extensions still list them, as discarded).
    /// Engines with a window model (Chromium's extension APIs) show them as that window's tabs.
    public func setWindowTabs(_ tabIDs: [Tab.ID], selected: Tab.ID?, profileID: Profile.ID) {
        // Pages waiting to join the sidebar stay in the window until they do.
        let waiting = awaitingAdoption.filter { $0.value == profileID && !tabIDs.contains($0.key) }.keys.sorted { $0.uuidString < $1.uuidString }
        let ids = (tabIDs + waiting).filter { windowPage(for: $0) != nil }
        windowTabs[profileID] = ids
        engine.setWindowPages(
            ids.compactMap(windowPage(for:)),
            active: selected.flatMap { live[$0]?.page },
            profileID: profileID
        )
    }

    /// The tab's page for the engine's window: its live page, or the discarded one it kept.
    private func windowPage(for tabID: Tab.ID) -> (any EnginePage)? {
        live[tabID]?.page ?? hibernated[tabID]?.kept?.page
    }

    /// The tab whose page is `page`, live or kept while it hibernates.
    private func tabID(of page: any EnginePage) -> Tab.ID? {
        live.first { $0.value.page === page }?.key
            ?? hibernated.first { $0.value.kept?.page === page }?.key
    }

    /// Brings ``liveness`` up to date on the next turn, once however many changes come first.
    private func scheduleLivenessUpdate() {
        guard !isLivenessUpdatePending else { return }
        isLivenessUpdatePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLivenessUpdatePending = false
            self.liveness.update { self.live[$0]?.state }
        }
    }

    /// The tab's page if it is live, without creating one.
    public func livePage(for tabID: Tab.ID) -> (any EnginePage)? {
        live[tabID]?.page
    }

    /// The observable state of the tab's page, or `nil` if it isn't live.
    public func state(for tabID: Tab.ID) -> WebTabState? {
        live[tabID]?.state
    }

    /// The profile whose website data the tab's live page uses, or `nil` if it isn't live.
    public func liveProfileID(for tabID: Tab.ID) -> Profile.ID? {
        live[tabID]?.profileID
    }

    /// Whether the tab currently has a page.
    public func isLive(_ tabID: Tab.ID) -> Bool {
        live[tabID] != nil
    }

    /// Gives `tabID`, a new tab with no page yet, a copy of `sourceID`'s back and forward
    /// history (Duplicate Tab), so its page restores that history when first shown instead of
    /// loading the tab's URL. Returns whether there was history to copy: none for a tab not
    /// loaded since launch, which then loads its URL as usual. The copy shows the original's
    /// picture while it restores, but only one of the page as it is now. Restoring trusts the
    /// engine to read its own history: one it can't read leaves the copy empty, as a hibernated
    /// tab would be.
    @discardableResult
    public func copyHistory(from sourceID: Tab.ID, to tabID: Tab.ID) -> Bool {
        guard live[tabID] == nil, hibernated[tabID] == nil else { return false }
        let source = live[sourceID] ?? hibernated[sourceID]?.kept
        guard let state = source?.page.interactionState ?? hibernated[sourceID]?.interactionState else { return false }
        // A live page's picture only if it's of the page as it is now, as for hibernating;
        // otherwise none, rather than an earlier page's.
        let snapshot: Data? = if let liveSource = live[sourceID] {
            liveSource.snapshotVersion == liveSource.contentVersion ? liveSource.snapshot : nil
        } else {
            hibernated[sourceID]?.snapshot
        }
        hibernated[tabID] = HibernatedTab(kept: nil, interactionState: state, snapshot: snapshot,
                                          profileID: source?.profileID ?? hibernated[sourceID]?.profileID)
        return true
    }

    /// Whether the tab's page was discarded and its history saved for later.
    public func isHibernated(_ tabID: Tab.ID) -> Bool {
        hibernated[tabID] != nil
    }

    /// The hibernated tab's JPEG snapshot, or `nil` if it isn't hibernated or the engine couldn't
    /// capture one.
    public func snapshot(for tabID: Tab.ID) -> Data? {
        hibernated[tabID]?.snapshot
    }

    /// A picture of the tab's page for its hover preview card (#76), as JPEG: a hibernated tab's
    /// snapshot, or a live page's current one. A hidden page whose snapshot is out of date is
    /// snapshotted now, and the snapshot kept, for when it hibernates. A page showing is pictured
    /// without keeping it, so hiding it still takes the snapshot hibernation uses, with whatever
    /// changed since. A page that's loading or stopped working (#75) offers nothing rather than a
    /// picture of the page before (as hibernation never keeps one). A tab with no page has none:
    /// no page is ever made just for a picture.
    public func previewSnapshot(for tabID: Tab.ID) async -> Data? {
        if let hibernated = hibernated[tabID] { return hibernated.snapshot }
        guard let liveTab = live[tabID] else { return nil }
        while let taking = liveTab.snapshotTask { await taking.value }
        guard live[tabID] === liveTab else { return nil }
        if liveTab.snapshotVersion == liveTab.contentVersion, let snapshot = liveTab.snapshot { return snapshot }
        guard !liveTab.page.isLoading, !liveTab.state.isCovered else { return nil }
        if isVisible(tabID) { return await PageSnapshot.capture(liveTab.page) }
        let version = liveTab.contentVersion
        liveTab.snapshotTask = Task { @MainActor in
            let captured = await PageSnapshot.capture(liveTab.page)
            // Whoever cancelled it cleared the handle, which may be a newer capture's by now.
            guard !Task.isCancelled else { return }
            liveTab.snapshotTask = nil
            if let captured {
                liveTab.snapshot = captured
                liveTab.snapshotVersion = version
            }
        }
        while let taking = liveTab.snapshotTask { await taking.value }
        return liveTab.snapshotVersion == version ? liveTab.snapshot : nil
    }

    /// The IDs of every tab with a live page.
    public var liveTabIDs: Set<Tab.ID> {
        Set(live.keys)
    }

    // MARK: Navigation

    /// The tab's back history, the nearest first (#112); empty without a live page.
    public func backHistory(for tabID: Tab.ID) -> [HistoryEntry] {
        live[tabID]?.page.backHistory ?? []
    }

    /// The tab's forward history, the nearest first.
    public func forwardHistory(for tabID: Tab.ID) -> [HistoryEntry] {
        live[tabID]?.page.forwardHistory ?? []
    }

    /// Goes `offset` entries back (negative) or forward in the tab's history at once.
    public func goToHistoryOffset(_ offset: Int, in tabID: Tab.ID) {
        live[tabID]?.page.goToHistoryOffset(offset)
    }

    /// Loads `url` in the tab's live page. Does nothing if the tab isn't live.
    public func load(_ url: URL, in tabID: Tab.ID) {
        live[tabID]?.page.load(url)
    }

    /// Downloads `url` using the tab's page (and so its profile's cookies). Does nothing if the
    /// tab isn't live.
    public func startDownload(_ url: URL, in tabID: Tab.ID) {
        live[tabID]?.page.startDownload(url)
    }

    /// Goes back in the tab's history.
    public func goBack(in tabID: Tab.ID) {
        live[tabID]?.page.goBack()
    }

    /// Goes forward in the tab's history.
    public func goForward(in tabID: Tab.ID) {
        live[tabID]?.page.goForward()
    }

    /// Reloads the tab's current page.
    public func reload(_ tabID: Tab.ID) {
        live[tabID]?.page.reload()
    }

    /// Stops loading the tab's current page.
    public func stopLoading(_ tabID: Tab.ID) {
        live[tabID]?.page.stopLoading()
    }

    // MARK: Find and print

    /// Finds the next (or previous) occurrence of `text` in the tab's page, highlights it, and
    /// scrolls to it. Matching ignores case and wraps around the page.
    ///
    /// - Returns: Whether a match was found. `false` if the tab isn't live or `text` is empty.
    public func find(_ text: String, in tabID: Tab.ID, backwards: Bool = false) async -> Bool {
        guard !text.isEmpty, let page = live[tabID]?.page else { return false }
        return await page.find(text, backwards: backwards)
    }

    /// Removes the highlight a find left on the tab's page.
    public func clearFind(in tabID: Tab.ID) async {
        await live[tabID]?.page.endFind()
    }

    #if os(macOS)
    /// A print operation for the tab's page, titled with the page title, or `nil` if the tab
    /// isn't live. Run it modally for the tab's window to show the print sheet.
    public func printOperation(for tabID: Tab.ID) -> NSPrintOperation? {
        guard let page = live[tabID]?.page else { return nil }
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        let operation = page.printOperation(with: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.jobTitle = page.title.isEmpty ? (page.url?.host() ?? "Page") : page.title
        return operation
    }
    #endif

    // MARK: Visibility and hibernation

    /// Marks a tab as shown on screen. Visible tabs never hibernate.
    ///
    /// Calls are counted, so a tab shown in two places stays visible until both call
    /// ``endShowing(_:)``. ``WebViewHost`` calls these for you.
    public func beginShowing(_ tabID: Tab.ID) {
        visibleCounts[tabID, default: 0] += 1
        live[tabID]?.lastUsed = now()
        if let liveTab = live[tabID] { refreshPageColors(of: liveTab) }
    }

    /// Marks a tab as no longer shown in one place. Its idle timer starts now.
    ///
    /// Once it's shown nowhere, the pool snapshots the page while its last frame is fresh, for
    /// when the tab hibernates (as Chrome snapshots a tab it hides), unless nothing has changed
    /// since the last snapshot.
    public func endShowing(_ tabID: Tab.ID) {
        guard let count = visibleCounts[tabID] else { return }
        if count <= 1 {
            visibleCounts[tabID] = nil
            if let liveTab = live[tabID] { refreshSnapshot(of: liveTab) }
        } else {
            visibleCounts[tabID] = count - 1
        }
        live[tabID]?.lastUsed = now()
    }

    /// Snapshots the tab's page unless its snapshot is current or one is being taken. Only the
    /// latest snapshot is kept. A page that changed while its snapshot was taken, and is still
    /// hidden, is snapshotted again once that one is done.
    ///
    /// A page still loading isn't snapshotted: its picture would be blank or half drawn, and could
    /// replace a good one. Hibernation snapshots it if it finishes loading while hidden. Nor is a
    /// page that stopped working (#75), whose picture is blank or frozen.
    private func refreshSnapshot(of liveTab: LiveTab) {
        guard liveTab.snapshotTask == nil, liveTab.snapshotVersion != liveTab.contentVersion,
              !liveTab.page.isLoading, !liveTab.state.isCovered else { return }
        let version = liveTab.contentVersion
        liveTab.snapshotTask = Task { [weak self] in
            let snapshot = await PageSnapshot.capture(liveTab.page)
            // Whoever cancelled it cleared the handle, which may be a newer capture's by now.
            guard !Task.isCancelled else { return }
            liveTab.snapshotTask = nil
            if let snapshot {
                liveTab.snapshot = snapshot
                liveTab.snapshotVersion = version
            }
            // Only for a change during the capture, so a page that can't be snapshotted isn't
            // asked again and again.
            guard let self, liveTab.contentVersion != version, self.live[liveTab.tabID] === liveTab,
                  !self.isVisible(liveTab.tabID) else { return }
            self.refreshSnapshot(of: liveTab)
        }
    }

    /// Whether a snapshot of the tab's page is being taken, for tests.
    func isSnapshotting(_ tabID: Tab.ID) -> Bool {
        live[tabID]?.snapshotTask != nil
    }

    /// Whether the tab is shown anywhere.
    public func isVisible(_ tabID: Tab.ID) -> Bool {
        visibleCounts[tabID] != nil
    }

    /// Frees the tab's page and keeps its history and latest snapshot so it can wake later. An
    /// engine that can discard the page (Chromium) keeps it, with its history and its place in the
    /// engine's window, so extensions still see the tab; otherwise (WebKit) the page closes and
    /// its ``EnginePage/interactionState`` is kept. The snapshot is the one taken when the tab was
    /// last hidden, unless the page has changed since (it loaded in the background) or has none,
    /// when it's taken now.
    ///
    /// Does nothing if the tab isn't live or is visible. If the tab is shown, closed, or
    /// hibernated again while the snapshot is taken, the page is kept.
    ///
    /// - Returns: Whether the tab hibernated.
    @discardableResult
    public func hibernate(_ tabID: Tab.ID) async -> Bool {
        guard !isVisible(tabID), let liveTab = live[tabID] else { return false }
        // A snapshot being taken, and any retake it starts for a page that changed meanwhile.
        while let taking = liveTab.snapshotTask { await taking.value }
        // A page that stopped working draws nothing worth keeping (#75), so its earlier snapshot
        // stays; it loads again when it wakes.
        if !liveTab.state.isCovered,
           liveTab.snapshot == nil || liveTab.snapshotVersion != liveTab.contentVersion {
            let version = liveTab.contentVersion
            if let captured = await PageSnapshot.capture(liveTab.page) {
                liveTab.snapshot = captured
                liveTab.snapshotVersion = version
            }
        }
        let snapshot = liveTab.snapshot
        guard live[tabID] === liveTab, !isVisible(tabID) else { return false }
        live[tabID] = nil
        // An engine that can discard the page keeps it, with its history and its place in the
        // engine's window. Hibernated first, so the engine reporting the discard finds it so.
        hibernated[tabID] = HibernatedTab(kept: liveTab, interactionState: nil, snapshot: snapshot, profileID: liveTab.profileID)
        liveTab.isBeingDiscarded = true
        let discarded = liveTab.page.discard()
        liveTab.isBeingDiscarded = false
        if discarded { return true }
        hibernated[tabID] = HibernatedTab(kept: nil, interactionState: liveTab.page.interactionState, snapshot: snapshot,
                                          profileID: liveTab.profileID)
        liveTab.tearDown()
        return true
    }

    /// A kept page that loaded again while its tab hibernated (an extension reloaded or navigated
    /// it) is live again, so it hibernates again once it's idle.
    func keptPageMayHaveWoken(_ liveTab: LiveTab) {
        guard !liveTab.isBeingDiscarded, hibernated[liveTab.tabID]?.kept === liveTab,
              !liveTab.page.isDiscarded else { return }
        hibernated[liveTab.tabID] = nil
        live[liveTab.tabID] = liveTab
        liveTab.lastUsed = now()
    }

    /// The engine discarded a tab's page on its own (Chrome, for an extension's
    /// `chrome.tabs.discard` or under memory pressure): a hidden tab hibernates, keeping the page;
    /// a tab that's showing loads again at once.
    func pageWasDiscarded(_ liveTab: LiveTab) {
        // A page waiting for its tab loads again when it's shown.
        guard live[liveTab.tabID] === liveTab, awaitingAdoption[liveTab.tabID] == nil else { return }
        if isVisible(liveTab.tabID) {
            liveTab.page.loadIfDiscarded()
            return
        }
        liveTab.snapshotTask?.cancel()
        liveTab.snapshotTask = nil
        live[liveTab.tabID] = nil
        // A snapshot from before the page last changed would show another page.
        let snapshot = liveTab.snapshotVersion == liveTab.contentVersion ? liveTab.snapshot : nil
        hibernated[liveTab.tabID] = HibernatedTab(kept: liveTab, interactionState: nil, snapshot: snapshot, profileID: liveTab.profileID)
    }

    /// Hibernates every hidden tab that has been idle longer than the timeout, except tabs whose
    /// page has developer tools open (``EnginePage/hasDevTools``).
    ///
    /// - Returns: The IDs of the tabs that hibernated.
    @discardableResult
    public func hibernateIdleTabs() async -> Set<Tab.ID> {
        await hibernateHiddenTabs(idleSince: now().addingTimeInterval(-configuration.hibernationTimeout))
    }

    /// Hibernates every hidden tab now, however recently it was used, as the idle timer would once
    /// they'd been idle long enough; tabs whose page has developer tools open are left alone. For
    /// Develop › Hibernate Background Tabs, to check hibernation by hand.
    ///
    /// - Returns: The IDs of the tabs that hibernated.
    @discardableResult
    public func hibernateHiddenTabs() async -> Set<Tab.ID> {
        await hibernateHiddenTabs(idleSince: .distantFuture)
    }

    private func hibernateHiddenTabs(idleSince cutoff: Date) async -> Set<Tab.ID> {
        let idle = live.values
            .filter { !isVisible($0.tabID) && $0.lastUsed <= cutoff && !$0.page.hasDevTools && !$0.isInUse }
            .map(\.tabID)
        var hibernatedIDs: Set<Tab.ID> = []
        for tabID in idle where await hibernate(tabID) {
            hibernatedIDs.insert(tabID)
        }
        return hibernatedIDs
    }

    /// Starts checking for idle tabs every ``Configuration/hibernationCheckInterval``.
    ///
    /// Calling it again restarts the timer. The timer stops when the pool is deallocated.
    public func startHibernationTimer() {
        hibernationTask?.cancel()
        let interval = configuration.hibernationCheckInterval
        hibernationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.hibernateIdleTabs()
            }
        }
    }

    /// Stops the idle check started by ``startHibernationTimer()``.
    public func stopHibernationTimer() {
        hibernationTask?.cancel()
        hibernationTask = nil
    }

    /// Takes a tab's page out of full screen (it asked for it; the person left another way).
    public func exitFullscreen(_ tabID: Tab.ID) {
        live[tabID]?.page.exitFullscreen()
    }

    /// The tabs muted (#71). Muting lasts while the tab is open, through hibernation and its
    /// page being replaced, but not across launches, as in Arc.
    public private(set) var mutedTabs: Set<Tab.ID> = []

    /// Records muting the engine or an extension did on its own (`chrome.tabs.update`), so a
    /// later page for the tab follows it.
    func pageChangedMuting(_ muted: Bool, tabID: Tab.ID) {
        if muted { mutedTabs.insert(tabID) } else { mutedTabs.remove(tabID) }
    }

    /// Mutes a tab's sound, or unmutes it, now and for any page it gets later.
    public func setMuted(_ muted: Bool, tabID: Tab.ID) {
        if muted { mutedTabs.insert(tabID) } else { mutedTabs.remove(tabID) }
        for liveTab in [live[tabID], hibernated[tabID]?.kept].compactMap(\.self) {
            liveTab.page.setAudioMuted(muted)
            liveTab.pageMediaDidChange(liveTab.page)
        }
    }

    /// Brings a tab's shrunk bar back in full (#182), as tapping its pill does.
    public func expandChrome(for tabID: Tab.ID) {
        live[tabID]?.expandChrome()
    }

    /// Forgets a tab entirely, for example when it closes. Its page and saved history are
    /// discarded.
    public func discard(_ tabID: Tab.ID) {
        awaitingAdoption[tabID] = nil
        mutedTabs.remove(tabID)
        hibernated.removeValue(forKey: tabID)?.kept?.tearDown()
        visibleCounts[tabID] = nil
        live.removeValue(forKey: tabID)?.tearDown()
    }

    // MARK: Permissions

    /// Returns the remembered answer for this profile, origin, and kind, or asks the app and
    /// remembers its answer, or `nil` when there's no answer (no handler, or the prompt went away
    /// unanswered, as when its tab closed), which is remembered nowhere. An answer for a kind the
    /// engine keeps itself also goes to the engine, in case the engine stopped waiting for it.
    func decidePermission(
        _ kind: PermissionKind,
        origin: PageOrigin,
        tabID: Tab.ID,
        profileID: Profile.ID
    ) async -> PermissionDecision? {
        let key = PermissionKey(profileID: profileID, origin: origin, kind: kind)
        if let permissionStore {
            if let saved = await permissionStore.savedDecision(for: kind, origin: origin, profileID: profileID) {
                return saved
            }
        } else if let remembered = permissionDecisions[key] {
            return remembered
        }
        guard let handler = onPermissionRequest,
              let decision = await handler(PermissionRequest(tabID: tabID, origin: origin, kind: kind)) else { return nil }
        if let permissionStore {
            await permissionStore.saveDecision(decision, for: kind, origin: origin, profileID: profileID)
        } else {
            permissionDecisions[key] = decision
        }
        setLastingPermission(kind, origin: origin, decision: decision, profileID: profileID)
        return decision
    }

    /// The remembered answer for a profile, origin, and kind, if any.
    public func rememberedPermission(_ kind: PermissionKind, origin: PageOrigin, profileID: Profile.ID) -> PermissionDecision? {
        permissionDecisions[PermissionKey(profileID: profileID, origin: origin, kind: kind)]
    }

    /// Keeps the engine's own copy of a site's answer in step with Axo's, for kinds the engine
    /// keeps itself (``PermissionKind/lastsInEngine``: notifications and the clipboard, on
    /// Chromium). `nil` clears it, so the site asks again. Does nothing for other kinds.
    public func setLastingPermission(_ kind: PermissionKind, origin: PageOrigin, decision: PermissionDecision?, profileID: Profile.ID) {
        guard kind.lastsInEngine else { return }
        engine.setLastingPermission(kind, origin: origin, decision: decision, profileID: profileID)
    }

    /// Sets what sites without an answer get in the engine, for kinds it keeps answers for itself
    /// (#133). Does nothing for other kinds, which Axo answers from its own defaults.
    public func setDefaultPermission(_ kind: PermissionKind, decision: PermissionDecision?, profileID: Profile.ID) {
        guard kind.lastsInEngine else { return }
        engine.setDefaultPermission(kind, decision: decision, profileID: profileID)
    }

    /// The sites of a profile's open pages, for stopping the ones whose answer is now deny.
    public func liveOrigins(profileID: Profile.ID) -> Set<PageOrigin> {
        Set(live.values.filter { $0.profileID == profileID }.compactMap { $0.page.url.flatMap(PageOrigin.init(url:)) })
    }

    /// Stops pages of a site in a profile using the camera, the microphone, or location, for
    /// when the person's answer for the site changes to deny (#133): the site's open tabs,
    /// showing or hidden. Returns how many pages were asked to stop.
    @discardableResult
    public func stopCapture(_ kinds: PageCapture, origin: PageOrigin, profileID: Profile.ID) -> Int {
        var stopped = 0
        // Every page of the site, capturing or paused: engines do nothing for one that isn't.
        for liveTab in live.values where liveTab.profileID == profileID {
            guard let url = liveTab.page.url, PageOrigin(url: url) == origin else { continue }
            liveTab.page.stopCapture(kinds)
            stopped += 1
        }
        return stopped
    }

    /// Replaces every lasting answer the engine keeps for a profile with Axo's (at launch, and after
    /// clearing website data, which clears the engine's copy too).
    public func replaceLastingPermissions(_ answers: [LastingPermission], profileID: Profile.ID) {
        engine.replaceLastingPermissions(answers.filter(\.kind.lastsInEngine), profileID: profileID)
    }

    /// The kinds of permission the engine asks Axo about.
    public var askedPermissionKinds: Set<PermissionKind> {
        engine.askedPermissionKinds
    }

    /// Forgets every remembered permission answer, so pages ask again.
    public func forgetPermissionDecisions() {
        permissionDecisions.removeAll()
    }

    // MARK: Favicons

    /// Finds, fetches, and reports the icon of the tab's current page.
    func loadFavicon(for tabID: Tab.ID) {
        guard let liveTab = live[tabID], let pageURL = liveTab.page.url else { return }
        Task { [weak self] in
            let candidates = await FaviconLoader.candidates(in: liveTab.page)
            guard let self, let iconURL = FaviconLoader.bestIconURL(from: candidates, pageURL: pageURL) else { return }
            let icon: Data
            if let cached = self.faviconCache[iconURL] {
                icon = cached
            } else {
                guard let downloaded = await FaviconLoader.download(iconURL),
                      let normalized = FaviconLoader.normalize(downloaded) else { return }
                self.faviconCache[iconURL] = normalized
                icon = normalized
            }
            self.onFaviconChange?(tabID, pageURL, icon)
        }
    }

    // MARK: Page colors

    /// Reads the colors a shown tab's page offers for the toolbar (#107) into its state, once
    /// per load: when the page finishes loading while shown, or when it's shown after loading
    /// hidden (a hidden page may never have been drawn, so it has no top color to read). A read
    /// for an earlier load, or for a page the tab no longer has, is dropped. The colors stay
    /// until a later load's read replaces them.
    func refreshPageColors(of liveTab: LiveTab) {
        guard readsPageColors, isVisible(liveTab.tabID), live[liveTab.tabID] === liveTab, liveTab.colorsTask == nil,
              liveTab.finishedLoads > 0, liveTab.colorsLoad != liveTab.finishedLoads else { return }
        let load = liveTab.finishedLoads
        liveTab.colorsTask = Task { [weak self] in
            let read = await PageColors.read(from: liveTab.page)
            liveTab.colorsTask = nil
            guard !Task.isCancelled, let self, self.live[liveTab.tabID] === liveTab else { return }
            guard liveTab.finishedLoads == load else {
                // The page loaded again meanwhile: read that load instead.
                self.refreshPageColors(of: liveTab)
                return
            }
            guard let read else { return }
            if liveTab.state.pageColors != read.colors { liveTab.state.pageColors = read.colors }
            // A page that couldn't be drawn for its top color is read again when next shown.
            if read.isComplete { liveTab.colorsLoad = load }
        }
    }

    /// Whether the tab's page colors are being read, for tests.
    func isReadingPageColors(_ tabID: Tab.ID) -> Bool {
        live[tabID]?.colorsTask != nil
    }

    // MARK: Profiles

    /// Removes a profile's cookies, caches, and other website data, signing it out of sites.
    /// Its open pages keep what they already loaded. Returns whether it's done.
    @discardableResult
    public func clearWebsiteData(for profileID: Profile.ID) async -> Bool {
        await engine.clearWebsiteData(for: profileID)
    }

    /// Removes one site's cookies, caches, and other website data in a profile: `url`'s site (its
    /// registrable domain and subdomains), signing the profile out of it. Open pages keep what
    /// they already loaded. Returns whether it's done.
    @discardableResult
    public func clearWebsiteData(forSite url: URL, profileID: Profile.ID) async -> Bool {
        await engine.clearWebsiteData(forSite: url, profileID: profileID)
    }

    /// Returns once the engine has started, or can't.
    public func waitUntilEngineStarted() async {
        await engine.waitUntilStarted()
    }

    /// Deletes the visits to these pages before `end` from the engine's own copy of a profile's
    /// history, if it keeps one. Call it whenever Axo deletes pages from its history (#59).
    /// Returns whether it's done; a failed or closing engine isn't.
    public func deleteHistory(of urls: [URL], before end: Date, profileID: Profile.ID) async -> Bool {
        guard !urls.isEmpty else { return true }
        return await engine.deleteHistory(of: urls, before: end, profileID: profileID)
    }

    /// Deletes the visits from `start` (`nil` for the beginning) to `end` (`nil` for no end) from
    /// the engine's own copy of a profile's history, if it keeps one (#59). Returns whether it's done.
    public func deleteHistory(from start: Date?, to end: Date?, profileID: Profile.ID) async -> Bool {
        await engine.deleteHistory(from: start, to: end, profileID: profileID)
    }

    /// Deletes a deleted profile's website data for good, after discarding any page still
    /// using it. Returns whether it's certain to go; if not (the engine isn't running, or
    /// refused), ask again later.
    @discardableResult
    public func removeWebsiteData(for profileID: Profile.ID) async -> Bool {
        for (tabID, liveTab) in live where liveTab.profileID == profileID {
            discard(tabID)
        }
        for (tabID, saved) in hibernated where saved.kept?.profileID == profileID {
            discard(tabID)
        }
        do {
            try await engine.removeWebsiteData(for: profileID)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Engine events

extension WebViewPool: WebEngineDelegate {
    public func engine(_ engine: any WebEngine, didOpen page: any EnginePage, profileID: Profile.ID, at index: Int) {
        guard let handler = onEngineOpenedPage else {
            page.close()
            return
        }
        let window = windowTabs[profileID] ?? []
        let previous = index > 0 && index - 1 < window.count ? window[index - 1] : nil
        // Live under its tab's ID at once, so the engine activating it next (as it does for a new
        // active tab) finds it.
        let tabID = Tab.ID()
        live[tabID] = LiveTab(tabID: tabID, profileID: profileID, page: page, pool: self, lastUsed: now())
        awaitingAdoption[tabID] = profileID
        handler(EngineOpenedPage(page: page, profileID: profileID, after: previous, tabID: tabID))
    }

    public func engine(_ engine: any WebEngine, didClose page: any EnginePage) {
        guard let tabID = tabID(of: page) else { return }
        // The engine already closed the page; forget it without closing it again.
        awaitingAdoption[tabID] = nil
        if let removed = live.removeValue(forKey: tabID) {
            removed.snapshotTask?.cancel()
            removed.snapshotTask = nil
        }
        hibernated.removeValue(forKey: tabID)?.kept?.page.delegate = nil
        visibleCounts[tabID] = nil
        onEngineClosedTab?(tabID)
    }

    public func engine(_ engine: any WebEngine, didActivate page: any EnginePage) {
        guard let tabID = tabID(of: page) else { return }
        onEngineActivatedTab?(tabID)
    }

    public func engine(_ engine: any WebEngine, didStartDownloadFrom sourceURL: URL?, profileID: Profile.ID, cancel: @escaping @MainActor () -> Void) -> DownloadItem {
        downloads.begin(sourceURL: sourceURL, sourceTabID: nil, profileID: profileID, cancel: cancel)
    }

    public func engine(_ engine: any WebEngine, didOpenPopupWindowWith page: any EnginePage, size: CGSize, profileID: Profile.ID) {
        guard let handler = onEnginePopupWindow else {
            page.close()
            return
        }
        handler(EnginePopupWindow(page: page, profileID: profileID, size: size))
    }
}

/// A popup window the engine opened on its own, for ``WebViewPool/onEnginePopupWindow``.
public struct EnginePopupWindow {
    /// The window's page, already loading. Pass it to ``WebViewPool/adopt(_:as:profileID:)``.
    public let page: any EnginePage
    /// The profile it opened in.
    public let profileID: Profile.ID
    /// The size the window asked for, in points, or zero when it didn't say.
    public let size: CGSize

    /// Creates the description of a popup window.
    public init(page: any EnginePage, profileID: Profile.ID, size: CGSize) {
        self.page = page
        self.profileID = profileID
        self.size = size
    }
}

/// A page the engine opened on its own, for ``WebViewPool/onEngineOpenedPage``.
public struct EngineOpenedPage {
    /// The page, already loading. Pass it to ``WebViewPool/adopt(_:as:profileID:)``.
    public let page: any EnginePage
    /// The profile whose window it opened in.
    public let profileID: Profile.ID
    /// The tab before it in the window, if any, so it can go next to it in the sidebar.
    public let after: Tab.ID?
    /// The ID its sidebar tab must have: the page is already live under it. If it doesn't join
    /// the sidebar, ``WebViewPool/discard(_:)`` it.
    public let tabID: Tab.ID

    /// Creates the description of an opened page.
    public init(page: any EnginePage, profileID: Profile.ID, after: Tab.ID?, tabID: Tab.ID = Tab.ID()) {
        self.page = page
        self.profileID = profileID
        self.after = after
        self.tabID = tabID
    }
}

/// Identifies a remembered permission answer.
private struct PermissionKey: Hashable {
    var profileID: Profile.ID
    var origin: PageOrigin
    var kind: PermissionKind
}

/// What the pool keeps for a hibernated tab.
private struct HibernatedTab {
    /// The tab's page, discarded but kept with its history, for engines that can
    /// (``EnginePage/discard()``); `nil` when the page closed.
    var kept: LiveTab?
    /// The page's opaque back and forward state, from ``EnginePage/interactionState``.
    var interactionState: Any?
    /// A JPEG of the page from when it was last hidden, or when it hibernated.
    var snapshot: Data?
    /// The profile its page was made with: its history and picture are that profile's browsing.
    var profileID: Profile.ID?
}

/// A link the person clicked in a tab's page.
public struct LinkClick: Sendable {
    /// The tab whose page has the link.
    public var tabID: Tab.ID
    /// Where the link goes.
    public var url: URL
    /// The page the link is on, if it has finished loading one.
    public var sourceURL: URL?
    /// Keys held while clicking, such as Command.
    public var modifiers: LinkModifiers

    /// Creates a click.
    public init(tabID: Tab.ID, url: URL, sourceURL: URL?, modifiers: LinkModifiers = []) {
        self.tabID = tabID
        self.url = url
        self.sourceURL = sourceURL
        self.modifiers = modifiers
    }

    /// Whether the link leads to another site than the page it's on: a different host (ignoring
    /// a leading "www."), or any web link from a page without a host.
    public var leavesSite: Bool {
        func site(_ url: URL?) -> String? {
            guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return site(url) != site(sourceURL)
    }
}

/// Which tabs have a live page (not hibernated, unloaded, or never loaded), observable per tab
/// (``TabLiveness``), so a view redraws only when its own tab changes, not when any tab does.
@MainActor
public final class PageLiveness {
    private var entries: [Tab.ID: TabLiveness] = [:]

    nonisolated init() {}

    /// The tab's entry, made on first use with its current state.
    func entry(for tabID: Tab.ID, current: () -> WebTabState?) -> TabLiveness {
        if let entry = entries[tabID] { return entry }
        let entry = TabLiveness(state: current())
        entries[tabID] = entry
        return entry
    }

    /// Brings every entry up to date, changing only those whose page changed.
    func update(state: (Tab.ID) -> WebTabState?) {
        for (tabID, entry) in entries {
            let now = state(tabID)
            if entry.state !== now { entry.state = now }
        }
    }

    /// Whether `tabID` has a live page, as of the last update.
    public func isLive(_ tabID: Tab.ID) -> Bool { entries[tabID]?.isLive ?? false }
}

/// One tab's liveness: whether it has a live page, and that page's state.
@MainActor
@Observable
public final class TabLiveness {
    /// The live page's state, or `nil` without a live page. Replaced when the page is.
    public internal(set) var state: WebTabState?

    init(state: WebTabState?) { self.state = state }

    /// Whether the tab has a live page.
    public var isLive: Bool { state != nil }
    /// Whether its page is loading. Reads only the loading flag, never progress.
    public var isLoading: Bool { state?.isLoading ?? false }
}
