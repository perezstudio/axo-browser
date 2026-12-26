import AxoCore
import AxoEngineAPI
import AxoWeb
import Foundation
import OSLog

/// The Chromium engine as an AxoWeb ``WebEngine``: one Chromium profile per Axo profile, an
/// `AXOPage` per tab, and an `AXOWindow` per profile holding the current Space's tabs, which is
/// what Chrome's extension APIs see as the window.
///
/// The engine starts a moment after launch (see ``start()``), but the pool may make pages before
/// that. Those pages show an empty view and remember what they were asked to load; they attach
/// to Chromium as soon as the engine is ready.
@MainActor
public final class ChromiumEngine: WebEngine {
    /// Where the engine stands.
    public enum State: Equatable {
        /// ``start()`` hasn't been called.
        case notStarted
        /// Chromium is starting.
        case starting
        /// Pages can be made.
        case ready
        /// Chromium couldn't start, with the reason.
        case failed(String)
    }

    /// Where the engine stands.
    public private(set) var state = State.notStarted

    /// Called when ``state`` changes, for example to tell the person the engine failed.
    public var onStateChange: ((State) -> Void)?

    private let classes: ChromiumEngineClasses
    private let userDataDirectory: URL
    private let nativeMessagingHostFolders: [URL]
    private let downloadsFolder: URL?
    private let isEphemeral: Bool
    private let additionalArguments: [String]
    private let schedule: (@escaping @MainActor () -> Void) -> Void
    private var running: (any AXOEngine)?
    /// Pages made before the engine was ready, attached once it is.
    private var waitingPages: [ChromiumPage] = []

    public weak var delegate: (any WebEngineDelegate)?

    /// Each profile's engine window.
    private var windows: [Profile.ID: any AXOWindow] = [:]
    /// Window lists sent before the engine was ready, applied once it is.
    private var waitingWindowPages: [Profile.ID: (pages: [any EnginePage], active: (any EnginePage)?)] = [:]
    /// The Axo page wrapping each engine page, for events about engine pages.
    private let pagesByEnginePage = NSMapTable<AnyObject, ChromiumPage>.weakToWeakObjects()
    /// Hears the windows' events. Kept for the engine's lifetime.
    private lazy var windowEvents = WindowEvents(engine: self)

    /// Called when a profile's extensions or their toolbar buttons change, with the profile.
    public var onExtensionsChange: ((Profile.ID) -> Void)?
    /// Called when an extension's side panel opens (`chrome.sidePanel`), with its profile. Show it
    /// beside the page.
    public var onExtensionSidePanelOpen: ((ChromiumExtensionSidePanel, Profile.ID) -> Void)?
    /// Called when Chromium's DevTools opens in a window of its own (undocked, or for a worker),
    /// with its profile. Show it in a window. Without it, undocking keeps DevTools docked.
    public var onDevToolsWindowOpen: ((ChromiumDevToolsWindow, Profile.ID) -> Void)? {
        didSet {
            guard state == .ready else { return }
            for (profileID, profile) in loadedProfiles {
                followDevToolsWindows(of: profile, profileID: profileID)
            }
        }
    }

    /// Gives the profile a DevTools window handler while Axo shows DevTools windows, and none
    /// otherwise: the engine undocks DevTools only for a profile with one.
    private func followDevToolsWindows(of profile: any AXOProfile, profileID: Profile.ID) {
        guard onDevToolsWindowOpen != nil else {
            profile.onDevToolsWindowOpen = nil
            return
        }
        profile.onDevToolsWindowOpen = { [weak self] window in
            guard let handler = self?.onDevToolsWindowOpen else {
                window.close()
                return
            }
            handler(ChromiumDevToolsWindow(window), profileID)
        }
    }
    /// Called with each change an extension makes to a profile's bookmarks (`chrome.bookmarks`).
    /// Apply it, then set the tree again with ``setBookmarks(_:profileID:)``.
    public var onBookmarkChange: ((BookmarkChange, Profile.ID) -> Void)?
    /// Called when a profile's history changes other than by a page visit: an extension added a
    /// visit or deleted history. The engine keeps its own copy of history, for visited links and
    /// extensions; apply these to Axo's so the two stay in step.
    public var onHistoryChange: ((ChromiumHistoryChange, Profile.ID) -> Void)?

    /// Called when something needs the person's answer that Chrome would ask in its own dialog:
    /// permission requests, installs and uninstalls, and what to share when recording the screen.
    /// Ask, then call the closure once. Without a handler, everything is answered Cancel.
    public var onExtensionPrompt: ((ChromiumExtensionPrompt, Profile.ID, @escaping (ChromiumExtensionPrompt.Answer) -> Void) -> Void)?

    /// Called when an extension opens its own popup (`chrome.action.openPopup`), as some do when
    /// their toolbar button is clicked, with its profile. Show it under the extension's button.
    public var onExtensionPopupRequest: ((ChromiumExtensionPopup, Profile.ID) -> Void)?
    /// Observers of the app becoming active and inactive, made with the first window.
    private var activationObservers: [any NSObjectProtocol] = []
    /// Extensions' popup windows that are open, kept until Chrome closes their page.
    private var popupWindows: [any AXOWindow] = []
    /// The profiles in use, loaded and with their callbacks set.
    private var loadedProfiles: [Profile.ID: any AXOProfile] = [:]
    /// Who waits for each profile being loaded, in order.
    private var profileWaiters: [Profile.ID: [@MainActor ((any AXOProfile)?) -> Void]] = [:]
    /// Profiles the engine couldn't load the last time.
    private var failedProfiles: Set<Profile.ID> = []
    /// Pages whose profile couldn't be loaded, which attach once any of them gets it loaded.
    private let failedPages = NSHashTable<ChromiumPage>.weakObjects()
    private let logger = Logger(subsystem: "com.perezstudio.Axo", category: "Chromium")
    /// Each profile's bookmarks, given to its engine profile once that's in use.
    var bookmarkTrees: [Profile.ID: BookmarkTree] = [:]
    /// Each profile's lasting permission answers (notifications, the clipboard) from Axo's site
    /// settings, given to the engine once the profile is in use; `nil` clears one.
    var lastingPermissions: [Profile.ID: [LastingPermissionKey: PermissionDecision?]] = [:]
    /// Each profile's defaults for kinds Chrome keeps answers for (#133), given to the engine once
    /// the profile is in use; `nil` is Ask.
    var defaultPermissions: [Profile.ID: [PermissionKind: PermissionDecision?]] = [:]
    /// Profiles whose lasting answers in Chrome are cleared before Axo's are given, once in use.
    var clearsLastingPermissions: Set<Profile.ID> = []
    /// Profiles whose data was removed. They're never loaded again, so a late call can't bring
    /// one back.
    private var removedProfiles: Set<Profile.ID> = []
    /// Calls waiting for the engine to be ready or to fail, with whether it's ready.
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []

    /// Creates an engine.
    ///
    /// - Parameters:
    ///   - classes: The engine's classes, from ``ChromiumFramework/load(from:)``.
    ///   - userDataDirectory: Where profiles keep their data, one folder per profile.
    ///   - nativeMessagingHostFolders: More folders to find native messaging hosts in, after
    ///     Chromium's own, such as Google Chrome's, where apps like 1Password register theirs.
    ///   - downloadsFolder: Axo's downloads folder (the pool's `DownloadManager`'s), where the
    ///     engine keeps partial files until Axo chooses a download's destination. `nil` leaves
    ///     Chrome's default, the person's Downloads folder.
    ///   - isEphemeral: For tests: the engine uses a stand-in keychain (never the person's) and
    ///     makes no background requests of its own.
    ///   - additionalArguments: More Chromium switches, for debugging.
    ///   - schedule: Runs a block on a later turn of the main run loop. Tests replace it.
    public init(
        classes: ChromiumEngineClasses,
        userDataDirectory: URL,
        nativeMessagingHostFolders: [URL] = [],
        downloadsFolder: URL? = nil,
        isEphemeral: Bool = false,
        additionalArguments: [String] = [],
        schedule: @escaping (@escaping @MainActor () -> Void) -> Void = ChromiumEngine.onNextRunLoopTurn
    ) {
        self.classes = classes
        self.userDataDirectory = userDataDirectory
        self.nativeMessagingHostFolders = nativeMessagingHostFolders
        self.downloadsFolder = downloadsFolder
        self.isEphemeral = isEphemeral
        self.additionalArguments = additionalArguments
        self.schedule = schedule
    }

    /// Runs `block` on a later turn of the main run loop, as a run-loop callout rather than a
    /// main-queue block. Chromium's loop runs nested inside the call that starts it, and a nested
    /// loop inside a main-queue block would stall the main queue, and with it the main actor.
    public nonisolated static func onNextRunLoopTurn(_ block: @escaping @MainActor () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            // CFRunLoopPerformBlock on the main run loop runs on the main thread.
            MainActor.assumeIsolated { block() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Starts Chromium on a later turn of the main run loop. Call once, after creating the app's
    /// `NSApp` with ``ChromiumFramework/makeApplication()``.
    ///
    /// Chromium then runs until the app quits; the call that runs it doesn't return before that.
    public func start() {
        guard state == .notStarted else { return }
        setState(.starting)
        schedule { [self] in
            guard let configuration = classes.configuration.init() as? any AXOEngineConfiguration else {
                setState(.failed("The Chromium engine's configuration class is unusable."))
                return
            }
            configuration.userDataDirectory = userDataDirectory
            configuration.nativeMessagingHostFolders = nativeMessagingHostFolders
            configuration.downloadsFolder = downloadsFolder
            configuration.ephemeral = isEphemeral
            configuration.additionalArguments = additionalArguments
            classes.engine.run(with: configuration) { [self] engine, error in
                if let engine {
                    running = engine
                    setState(.ready)
                    let pages = waitingPages, windowPages = waitingWindowPages
                    waitingPages = []
                    waitingWindowPages = [:]
                    // Every page before the windows that hold them.
                    pages.forEach(attach)
                    for (profileID, request) in windowPages {
                        setWindowPages(request.pages, active: request.active, profileID: profileID)
                    }
                } else {
                    setState(.failed(error?.localizedDescription ?? "Chromium didn't start."))
                }
            }
        }
    }

    private func setState(_ newState: State) {
        state = newState
        onStateChange?(newState)
        switch newState {
        case .notStarted, .starting:
            break
        case .ready, .failed:
            let waiters = readyWaiters
            readyWaiters = []
            waiters.forEach { $0.resume(returning: newState == .ready) }
        }
    }

    /// Waits until the engine is ready, returning `false` if it failed or never started.
    private func whenReady() async -> Bool {
        switch state {
        case .ready: return true
        case .failed, .notStarted: return false
        case .starting: return await withCheckedContinuation { readyWaiters.append($0) }
        }
    }

    /// Attaches `page` to an engine page once its profile is loaded, or tells it that can't be.
    private func attach(_ page: ChromiumPage) {
        load(page.profileID) { [self] profile in
            guard !page.isClosed else { return }
            guard let profile else {
                // Said for a deleted profile too: iCloud can bring one back, which the engine
                // loads again only once Axo has been reopened.
                failedPages.add(page)
                page.failToAttach { [weak self] in self?.attach($0) }
                return
            }
            let enginePage = classes.page.page(with: profile)
            pagesByEnginePage.setObject(page, forKey: enginePage)
            page.attach(enginePage)
        }
    }

    // MARK: Profiles

    /// The engine's profile for `profileID`, if it's loaded. If it isn't, this starts loading it
    /// and answers `nil`: the engine reads a profile's files off the main thread (#57), and
    /// ``onExtensionsChange`` says when it's there. Work that must wait uses
    /// ``loadedProfile(_:)``.
    func readyProfile(_ profileID: Profile.ID) -> (any AXOProfile)? {
        // Asked for on every redraw, so a profile that couldn't be loaded isn't tried again here,
        // only for a new page or something the person does.
        if loadedProfiles[profileID] == nil, !failedProfiles.contains(profileID) { load(profileID) { _ in } }
        return loadedProfiles[profileID]
    }

    /// Waits for the engine and the profile, answering `nil` when either can't be loaded.
    func loadedProfile(_ profileID: Profile.ID) async -> (any AXOProfile)? {
        guard await whenReady() else { return nil }
        await withCheckedContinuation { continuation in
            load(profileID) { _ in continuation.resume() }
        }
        return loadedProfiles[profileID]
    }

    /// Loads a profile, then calls `completion` with it: at once when it's loaded already, and
    /// with `nil` when it can't be. Callers share one load, and hear in the order they asked.
    private func load(_ profileID: Profile.ID, completion: @escaping @MainActor ((any AXOProfile)?) -> Void) {
        if let profile = loadedProfiles[profileID] { return completion(profile) }
        guard state == .ready, !removedProfiles.contains(profileID) else { return completion(nil) }
        guard profileWaiters[profileID] == nil else {
            profileWaiters[profileID]?.append(completion)
            return
        }
        profileWaiters[profileID] = [completion]
        failedProfiles.remove(profileID)
        var hasReturned = false
        classes.profile.loadProfile(withIdentifier: profileID) { [self] profile, error in
            let waiters = profileWaiters.removeValue(forKey: profileID) ?? []
            // Removed while it loaded: the engine deletes it next.
            let profile = removedProfiles.contains(profileID) ? nil : profile
            if let profile {
                loadedProfiles[profileID] = profile
                setUp(profile, profileID: profileID)
            } else if !removedProfiles.contains(profileID) {
                failedProfiles.insert(profileID)
                logger.error("Couldn't load a profile: \(error?.localizedDescription ?? "no reason given", privacy: .public)")
            }
            waiters.forEach { $0(profile) }
            guard profile != nil else { return }
            for page in failedPages.allObjects where page.profileID == profileID {
                failedPages.remove(page)
                page.attachAgain()
            }
            // Its pages are attached now, so its window can hold them.
            if let request = waitingWindowPages.removeValue(forKey: profileID) {
                setWindowPages(request.pages, active: request.active, profileID: profileID)
            }
            // Whoever asked for its extensions meanwhile got none.
            if hasReturned { onExtensionsChange?(profileID) }
        }
        hasReturned = true
    }

    /// Follows a newly loaded profile's changes, and gives it its bookmarks and permissions.
    private func setUp(_ profile: any AXOProfile, profileID: Profile.ID) {
        profile.onExtensionsChange = { [weak self] in self?.onExtensionsChange?(profileID) }
        profile.onExtensionPopupRequest = { [weak self] popup in
            self?.onExtensionPopupRequest?(ChromiumExtensionPopup(popup), profileID)
        }
        profile.onExtensionWindowOpen = { [weak self] window, size in
            self?.popupWindowOpened(window, size: size, profileID: profileID)
        }
        profile.onExtensionSidePanelOpen = { [weak self] panel in
            self?.onExtensionSidePanelOpen?(ChromiumExtensionSidePanel(panel), profileID)
        }
        followDevToolsWindows(of: profile, profileID: profileID)
        profile.onBookmarkChange = { [weak self] change in
            guard let change = BookmarkChange(change) else { return }
            self?.onBookmarkChange?(change, profileID)
        }
        // Downloads with no tab to report to, such as an extension's background download.
        profile.onDownload = { [weak self] download in
            guard let self, let delegate else {
                download.cancel()
                return
            }
            let item = delegate.engine(self, didStartDownloadFrom: download.sourceURL, profileID: profileID) { download.cancel() }
            ChromiumPage.follow(download, reportingTo: item)
        }
        profile.onHistoryChange = { [weak self] change in
            guard let change = ChromiumHistoryChange(change) else { return }
            self?.onHistoryChange?(change, profileID)
        }
        if let tree = bookmarkTrees[profileID] {
            profile.setBookmarks(tree)
        }
        if clearsLastingPermissions.remove(profileID) != nil {
            profile.clearLastingPermissions()
        }
        for (key, decision) in lastingPermissions[profileID] ?? [:] {
            profile.setLastingPermission(key, decision: decision)
        }
        for (kind, decision) in defaultPermissions[profileID] ?? [:] {
            profile.setDefaultPermission(kind, decision: decision)
        }
        profile.onExtensionPrompt = { [weak self] prompt, answer in
            guard let handler = self?.onExtensionPrompt else {
                answer(.cancel)
                return
            }
            handler(ChromiumExtensionPrompt(prompt), profileID) { answer($0.engineAnswer) }
        }
    }

    /// Whether the profile is in use in the engine (loaded, with its callbacks set). Asking a
    /// profile that isn't anything through the engine loads it.
    public func isFollowing(_ profileID: Profile.ID) -> Bool {
        loadedProfiles[profileID] != nil
    }

    /// Whether the profile can still be loaded (its data wasn't removed).
    func readyProfileIsAllowed(_ profileID: Profile.ID) -> Bool {
        !removedProfiles.contains(profileID)
    }

    /// The profile's engine window, for extension popups; `nil` until the profile is loaded.
    func engineWindow(for profileID: Profile.ID) -> (any AXOWindow)? {
        window(for: profileID)
    }

    /// The profile's engine window, made on first use once the profile is loaded.
    private func window(for profileID: Profile.ID) -> (any AXOWindow)? {
        if let window = windows[profileID] { return window }
        guard let profile = readyProfile(profileID) else { return nil }
        let window = classes.window.window(with: profile)
        window.delegate = windowEvents
        // Extension calls that need the active window work while Axo is the active app.
        followAppActivation()
        window.isActive = NSApp?.isActive ?? false
        windows[profileID] = window
        return window
    }

    /// Keeps the engine's windows active while Axo is the active app, and not otherwise.
    private func followAppActivation() {
        guard activationObservers.isEmpty else { return }
        for (name, active) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
            activationObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setWindowsActive(active) }
            })
        }
    }

    /// Marks every engine window active or not, as the app becomes active or inactive.
    func setWindowsActive(_ active: Bool) {
        windows.values.forEach { $0.isActive = active }
    }

    public func setWindowPages(_ pages: [any EnginePage], active: (any EnginePage)?, profileID: Profile.ID) {
        guard readyProfileIsAllowed(profileID) else { return }
        guard state == .ready, let window = window(for: profileID) else {
            // Applied once the engine is ready and the profile loaded; the latest one counts.
            waitingWindowPages[profileID] = (pages, active)
            return
        }
        window.pages = pages.compactMap { ($0 as? ChromiumPage)?.page }
        window.activePage = (active as? ChromiumPage)?.page
    }

    // MARK: Window events

    /// An extension's popup window: its first page goes to the pool, which shows it in a small
    /// window. Others close; popup windows show one page.
    private func popupWindowOpened(_ window: any AXOWindow, size: NSSize, profileID: Profile.ID) {
        guard let first = window.pages.first else {
            window.close()
            return
        }
        window.pages.dropFirst().forEach { $0.close() }
        window.delegate = windowEvents
        popupWindows.append(window)
        let page = makeChromiumPage(profileID: profileID)
        pagesByEnginePage.setObject(page, forKey: first)
        page.attach(first)
        delegate?.engine(self, didOpenPopupWindowWith: page, size: CGSize(width: size.width, height: size.height), profileID: profileID)
    }

    fileprivate func window(_ window: any AXOWindow, didOpen enginePage: any AXOPage, at index: Int) {
        guard let profileID = windows.first(where: { $0.value === window })?.key else {
            enginePage.close()
            return
        }
        delegate?.engine(self, didOpen: wrap(enginePage, profileID: profileID), profileID: profileID, at: index)
    }

    /// A ``ChromiumPage`` for a page the engine made itself, attached to it.
    func wrap(_ enginePage: any AXOPage, profileID: Profile.ID) -> ChromiumPage {
        let page = makeChromiumPage(profileID: profileID)
        pagesByEnginePage.setObject(page, forKey: enginePage)
        page.attach(enginePage)
        return page
    }

    private func makeChromiumPage(profileID: Profile.ID) -> ChromiumPage {
        let page = ChromiumPage(profileID: profileID)
        page.engine = self
        return page
    }

    fileprivate func window(_ window: any AXOWindow, didClose enginePage: any AXOPage) {
        // A popup window goes once Chrome closed its page.
        popupWindows.removeAll { $0 === window }
        guard let page = pagesByEnginePage.object(forKey: enginePage) else { return }
        page.closedByEngine()
        delegate?.engine(self, didClose: page)
    }

    fileprivate func window(_ window: any AXOWindow, didActivate enginePage: any AXOPage) {
        guard let page = pagesByEnginePage.object(forKey: enginePage) else { return }
        delegate?.engine(self, didActivate: page)
    }

    // MARK: WebEngine

    public func makePage(profileID: Profile.ID) -> any EnginePage {
        let page = makeChromiumPage(profileID: profileID)
        if state == .ready {
            attach(page)
        } else {
            waitingPages.append(page)
        }
        return page
    }

    /// Not supported by the Chromium engine yet (Phase 3); customizations are ignored.
    public func setSiteCustomizations(_ customizations: [SiteCustomization]) {}

    public func waitUntilStarted() async { _ = await whenReady() }

    /// Clears a profile's website data (not its history, which is Axo's), once the engine is
    /// ready. False when the engine or the profile can't be loaded.
    public func clearWebsiteData(for profileID: Profile.ID) async -> Bool {
        guard let profile = await loadedProfile(profileID) else { return false }
        await profile.clearWebsiteData()
        return true
    }

    /// Removes one site's website data in a profile, once the engine is ready: the registrable
    /// domain of `url` and its subdomains (the engine works out the site).
    /// False when the engine or the profile can't be loaded.
    public func clearWebsiteData(forSite url: URL, profileID: Profile.ID) async -> Bool {
        guard let profile = await loadedProfile(profileID) else { return false }
        await profile.clearWebsiteData(forSite: url)
        return true
    }

    /// Deletes these pages' visits before `end` from the engine's copy of a profile's history,
    /// once it's ready, so their links stop showing as visited and extensions no longer find them
    /// (#59). False when the engine failed or is shutting down.
    public func deleteHistory(of urls: [URL], before end: Date, profileID: Profile.ID) async -> Bool {
        guard let profile = await loadedProfile(profileID) else { return false }
        return await profile.deleteHistory(of: urls, before: end)
    }

    /// Deletes a range of visits from the engine's copy of a profile's history, once it's ready.
    public func deleteHistory(from start: Date?, to end: Date?, profileID: Profile.ID) async -> Bool {
        guard let profile = await loadedProfile(profileID) else { return false }
        return await profile.deleteHistory(from: start, to: end)
    }

    /// Deletes a profile's engine data for good, once the engine is ready: its cookies, history,
    /// extensions, and the rest of its folder (#57). The profile is never loaded again. Throws
    /// when it isn't certain to go, including when the engine isn't running; ask again later.
    public func removeWebsiteData(for profileID: Profile.ID) async throws {
        removedProfiles.insert(profileID)
        loadedProfiles[profileID] = nil
        failedProfiles.remove(profileID)
        bookmarkTrees[profileID] = nil
        lastingPermissions[profileID] = nil
        defaultPermissions[profileID] = nil
        clearsLastingPermissions.remove(profileID)
        waitingWindowPages[profileID] = nil
        guard await whenReady() else { throw ChromiumEngineError.notReady }
        windows.removeValue(forKey: profileID)?.close()
        try await classes.profile.removeProfile(withIdentifier: profileID)
    }
}

/// Passes `AXOWindowDelegate` events to the engine. A separate object, because the protocol needs
/// an `NSObject`.
@MainActor
private final class WindowEvents: NSObject, AXOWindowDelegate {
    private weak var engine: ChromiumEngine?

    init(engine: ChromiumEngine) {
        self.engine = engine
    }

    func window(_ window: any AXOWindow, didOpen page: any AXOPage, at index: Int) {
        engine?.window(window, didOpen: page, at: index)
    }

    func window(_ window: any AXOWindow, didClose page: any AXOPage) {
        engine?.window(window, didClose: page)
    }

    func window(_ window: any AXOWindow, didActivate page: any AXOPage) {
        engine?.window(window, didActivate: page)
    }

    /// Not passed on yet: placing an extension's move among Axo's pinned tabs, folders, and splits
    /// needs its own design.
    func window(_ window: any AXOWindow, didMove page: any AXOPage, to index: Int) {}
}
