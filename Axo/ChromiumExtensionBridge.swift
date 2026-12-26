import AppKit
import AxoChromium
import AxoCore
import AxoExtensions
import AxoUI
import AxoWeb
import Foundation
import GRDB
import Observation
import SwiftUI

/// Connects Axo's toolbar and Extensions window to extensions in the Chromium engine (Phase 2 of
/// `docs/chromium-engine.md`), as ``ExtensionBridge`` does for WebKit's.
///
/// Packages (`.crx`) install through Chrome's installer after Axo's prompt; unpacked folders
/// load in developer mode. Not yet with Chromium: site access settings and inspecting
/// background pages.
///
/// It also keeps each profile's bookmarks in the engine (`chrome.bookmarks`) in step with the
/// sidebar (``BookmarkTree``), and applies extensions' bookmark changes to it, and applies the
/// history changes the engine makes without a page visit (extensions adding visits or deleting
/// history) to Axo's history.
@Observable
final class ChromiumExtensionBridge: ExtensionToolbarProviding, ExtensionManaging, DeveloperToolsProviding {
    @ObservationIgnored private weak var model: BrowserModel?
    @ObservationIgnored private let engine: ChromiumEngine
    @ObservationIgnored private let store: TabStore
    /// Follows the profiles, and each profile's bookmark tree.
    @ObservationIgnored private var profilesTask: Task<Void, Never>?
    @ObservationIgnored private var bookmarkTasks: [Profile.ID: Task<Void, Never>] = [:]
    /// Bookmark trees to send and the engine's bookmark and history changes to apply, one after
    /// another, so a tree is never read while a change is half applied and changes apply in the
    /// order they came.
    @ObservationIgnored private var dataWork: Task<Void, Never>?
    /// Profiles whose tree is waiting in `dataWork` to be sent.
    @ObservationIgnored private var pendingBookmarkSends: Set<Profile.ID> = []
    /// The tree last sent to the engine for each profile, whose titles tell an extension's rename
    /// of a pinned tab's bookmark from the engine's older copy of a page's title (#80).
    @ObservationIgnored private var sentBookmarkTrees: [Profile.ID: BookmarkTree] = [:]
    /// Bumped when extensions or their buttons change, so views reading the toolbar update.
    private var revision = 0
    /// Shows an alert and calls back with the index of the button chosen. Tests replace it.
    @ObservationIgnored var presentAlert: @MainActor (PromptAlert, @escaping (Int) -> Void) -> Void = ChromiumExtensionBridge.showAlert
    /// The open popup and its popover's delegate, by extension.
    /// Installs the person was asked about, by prompt ID: what to install. A package is a private
    /// copy of the file the prompt described, so changing the file meanwhile changes nothing.
    @ObservationIgnored private var preparedInstalls: [String: (url: URL, isUnpacked: Bool)] = [:]
    @ObservationIgnored private(set) var popups: [String: (popup: ChromiumExtensionPopup, closer: PopoverCloser, popover: NSPopover)] = [:]
    /// Extensions whose popup is to be inspected when it opens, with when that was asked: those
    /// that open their popup themselves (`chrome.action.openPopup`, as 1Password does) open it a
    /// moment after the click, through the engine's popup request.
    @ObservationIgnored private var pendingInspections: [String: Date] = [:]
    /// Where Axo remembers which profiles' existing extensions it pinned once, when pins came
    /// (#131); `nil` skips that (tests that don't check it).
    @ObservationIgnored private let settings: UserDefaults?
    /// The profiles last listed, for pinning their existing extensions once the engine is ready.
    @ObservationIgnored private var knownProfileIDs: [Profile.ID] = []
    /// Profiles whose existing extensions were pinned (``pinnedOnceKey``), read once.
    @ObservationIgnored private lazy var pinnedOnce = Set(settings?.stringArray(forKey: Self.pinnedOnceKey) ?? [])

    /// The settings key listing profiles whose extensions were pinned once.
    static let pinnedOnceKey = "extensionsPinnedOnce"

    init(model: BrowserModel, engine: ChromiumEngine, store: TabStore, settings: UserDefaults? = nil) {
        self.model = model
        self.engine = engine
        self.store = store
        self.settings = settings
        model.extensionToolbar = self
        model.extensionManagement = self
        model.developerTools = self
        engine.onExtensionsChange = { [weak self] profileID in
            self?.revision += 1
            self?.announceNewlyWaiting(profileID: profileID)
        }
        // Chrome's prompts (permissions, uninstalls, what to share) are Axo's alerts.
        engine.onExtensionPrompt = { [weak self] prompt, _, answer in
            guard let self else {
                answer(.cancel)
                return
            }
            let alert = Self.alert(for: prompt)
            self.presentAlert(alert) { answer(alert.answers.indices.contains($0) ? alert.answers[$0] : .cancel) }
        }
        // Extensions' side panels show beside the page.
        engine.onExtensionSidePanelOpen = { [weak model] panel, profileID in
            guard let model else {
                panel.close()
                return
            }
            panel.onClose = { [weak model] in model?.extensionSidePanelDidClose(panel.extensionID) }
            model.showExtensionSidePanel(ExtensionSidePanel(
                id: panel.extensionID, title: panel.title, view: panel.view, profileID: profileID,
                inspect: { panel.inspect() }, close: { panel.close() }
            ))
        }
        // DevTools undocked from a page, or for a worker, opens in a window of its own.
        engine.onDevToolsWindowOpen = { [weak self] devTools, _ in
            self?.showDevToolsWindow(devTools)
        }
        // Extensions that handle their own clicks (1Password) open their popup themselves.
        engine.onExtensionPopupRequest = { [weak self] popup, _ in
            guard let self else { return }
            present(popup, inspecting: takePendingInspection(popup.extensionID))
        }
        // Buttons appear once the engine is ready.
        let previous = engine.onStateChange
        engine.onStateChange = { [weak self] state in
            previous?(state)
            guard let self else { return }
            revision += 1
            if state == .ready { pinExistingExtensionsOnce() }
        }
        engine.onBookmarkChange = { [weak self] change, profileID in self?.apply(change, profileID: profileID) }
        engine.onHistoryChange = { [weak self, store] change, profileID in
            self?.enqueue { try? await Self.apply(change, to: store.history, profileID: profileID) }
        }
        // Visits extensions added just before history is deleted are recorded first, then deleted.
        model.engineHistoryChangesApplied = { [weak self] in await self?.dataWorkFinished() }
        profilesTask = Task { [weak self, store] in
            do {
                for try await list in store.observeProfiles() {
                    guard let self else { return }
                    followBookmarks(of: Set(list.map(\.id)))
                    knownProfileIDs = list.map(\.id)
                    pinExistingExtensionsOnce()
                }
            } catch {}
        }
    }

    // MARK: Pins

    /// Pins every extension of each known profile in use once, after pins came (#131): before
    /// then every extension had a button, and Chrome keeps new installs pinned but not ones from
    /// before. Profiles are remembered in ``settings``. Only profiles the engine already has
    /// loaded count, since asking another would load it; the rest are done when they're first
    /// shown (``toolbarItems(profileID:tabID:)``).
    func pinExistingExtensionsOnce() {
        for profileID in knownProfileIDs { pinExistingExtensions(of: profileID) }
    }

    /// Whether a profile's existing extensions still need pinning once.
    private func needsPinningOnce(_ profileID: Profile.ID) -> Bool {
        settings != nil && !pinnedOnce.contains(profileID.uuidString)
    }

    private func pinExistingExtensions(of profileID: Profile.ID) {
        guard let settings, needsPinningOnce(profileID), engine.state == .ready, engine.isFollowing(profileID) else { return }
        for item in engine.extensions(profileID: profileID) where !item.isPinned {
            engine.setExtension(item.id, pinned: true, profileID: profileID)
        }
        pinnedOnce.insert(profileID.uuidString)
        settings.set(pinnedOnce.sorted(), forKey: Self.pinnedOnceKey)
    }

    // MARK: Updates waiting for approval (#130)

    /// Each profile's extensions waiting for their update's new access, read when the profile's
    /// extensions change (not on every redraw), so only ones that start waiting are announced.
    /// A profile is first read without announcing, so ones already waiting at launch are quiet.
    @ObservationIgnored private var waitingByProfile: [Profile.ID: [WaitingExtension]] = [:]

    /// Reads which extensions wait, and tells VoiceOver about ones that just started; the
    /// Extensions menu and window show them too.
    private func announceNewlyWaiting(profileID: Profile.ID) {
        guard engine.isFollowing(profileID) else { return }
        let previous = waitingByProfile[profileID]
        let waiting = readWaiting(profileID: profileID)
        guard let previous else { return }
        let before = Set(previous.map(\.id))
        for item in waiting where !before.contains(item.id) {
            model?.announce("\(item.name) was turned off: its update asks for more access")
        }
    }

    @discardableResult
    private func readWaiting(profileID: Profile.ID) -> [WaitingExtension] {
        let waiting = engine.extensions(profileID: profileID).filter { $0.newPermissions != nil }.map {
            WaitingExtension(id: $0.id, name: $0.name)
        }
        waitingByProfile[profileID] = waiting
        return waiting
    }

    func extensionsAwaitingApproval(profileID: Profile.ID) -> [WaitingExtension] {
        _ = revision
        guard engine.isFollowing(profileID) else { return [] }
        if let waiting = waitingByProfile[profileID] { return waiting }
        // The profile's first look: what's already waiting, recorded without announcing.
        return readWaiting(profileID: profileID)
    }

    func approveNewAccess(_ extensionID: String, request: ExtensionAccessRequest, profileID: Profile.ID) async throws {
        let approved = engine.approveNewPermissions(
            forExtension: extensionID, request: ChromiumPermissionRequest(apis: request.apis, hosts: request.hosts), profileID: profileID
        )
        if !approved { throw ChromiumExtensionError.accessChanged }
    }

    // MARK: History

    /// Applies a history change the engine made to Axo's history.
    static func apply(_ change: ChromiumHistoryChange, to history: HistoryStore, profileID: Profile.ID) async throws {
        switch change {
        case .visited(let url, let title, let date):
            try await history.recordVisit(to: url, title: title, profileID: profileID, at: date)
        case .deleted(let urls, let range):
            try await history.delete(urls, lastVisitedIn: range, profileID: profileID)
        case .deletedAll:
            try await history.clear(profileID: profileID)
        }
    }

    // MARK: Bookmarks

    /// Sends each profile's bookmark tree to the engine whenever it changes.
    private func followBookmarks(of profileIDs: Set<Profile.ID>) {
        for (profileID, task) in bookmarkTasks where !profileIDs.contains(profileID) {
            task.cancel()
            bookmarkTasks[profileID] = nil
        }
        for profileID in profileIDs where bookmarkTasks[profileID] == nil {
            bookmarkTasks[profileID] = Task { [weak self, store] in
                do {
                    // Each value is a signal: an older one can arrive after a newer write.
                    for try await _ in store.observeBookmarkTree(profileID: profileID) {
                        guard let self else { return }
                        scheduleBookmarkSend(profileID: profileID)
                    }
                } catch {}
            }
        }
    }

    /// Runs `work` after everything already in `dataWork`.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = dataWork
        dataWork = Task {
            await previous?.value
            await work()
        }
    }

    /// Sends a profile's tree once the work before it is done, reading it then.
    private func scheduleBookmarkSend(profileID: Profile.ID) {
        guard pendingBookmarkSends.insert(profileID).inserted else { return }
        enqueue { [weak self] in
            guard let self else { return }
            pendingBookmarkSends.remove(profileID)
            guard let tree = try? await store.bookmarkTree(profileID: profileID) else { return }
            sentBookmarkTrees[profileID] = tree
            engine.setBookmarks(tree, profileID: profileID)
        }
    }

    /// Applies an extension's bookmark change to the sidebar, then sends the tree back, which
    /// undoes in the engine what the sidebar can't hold.
    func apply(_ change: BookmarkChange, profileID: Profile.ID) {
        enqueue { [store, weak model, weak self] in
            let spaces = (try? await store.spaces()) ?? []
            let shown = model?.space.flatMap { $0.profileID == profileID ? $0.id : nil }
            if let spaceID = shown ?? spaces.first(where: { $0.profileID == profileID })?.id {
                // What the engine's copy said, so a page's newer title isn't taken for a rename.
                let sentTitle = self?.sentBookmarkTrees[profileID]?.title(of: change.id)
                try? await store.applyBookmarkChange(change, profileID: profileID, currentSpaceID: spaceID, sentTitle: sentTitle)
            }
        }
        // A send already queued runs before the change; this one runs after it.
        pendingBookmarkSends.remove(profileID)
        scheduleBookmarkSend(profileID: profileID)
    }

    /// Waits for the bookmark and history work queued so far.
    func dataWorkFinished() async {
        await dataWork?.value
    }

    // MARK: ExtensionToolbarProviding

    func toolbarItems(profileID: Profile.ID, tabID: AxoCore.Tab.ID?) -> [ExtensionToolbarItem] {
        _ = revision
        // A profile shown for the first time since pins came: pin what it had, after this read
        // (the pins come back through onExtensionsChange).
        if needsPinningOnce(profileID) {
            Task { [weak self] in self?.pinExistingExtensions(of: profileID) }
        }
        let items = engine.toolbarButtons(profileID: profileID, page: page(for: tabID)).map {
            ExtensionToolbarItem(
                id: $0.extensionID, label: $0.title, icon: $0.icon, badge: $0.badge, isEnabled: $0.isEnabled, hasPopup: $0.hasPopup
            )
        }
        return ExtensionToolbarItem.arranged(items, pinnedIDs: engine.pinnedExtensionIDs(profileID: profileID))
    }

    func siteAccess(to url: URL, profileID: Profile.ID) -> [String: SiteExtensionAccess] {
        engine.extensionSiteAccess(for: url, profileID: profileID).mapValues { $0 == .granted ? .granted : .asking }
    }

    func setPinned(_ pinned: Bool, extensionID: String, profileID: Profile.ID) {
        // Chrome keeps pins; the change comes back through onExtensionsChange.
        engine.setExtension(extensionID, pinned: pinned, profileID: profileID)
    }

    func movePinned(extensionID: String, to index: Int, profileID: Profile.ID) {
        engine.movePinnedExtension(extensionID, to: index, profileID: profileID)
    }

    func performAction(extensionID: String, profileID: Profile.ID, tabID: AxoCore.Tab.ID?) {
        let page = page(for: tabID)
        Task {
            guard let popup = await engine.performExtensionAction(extensionID, profileID: profileID, page: page) else { return }
            present(popup)
        }
    }

    var canInspectPopups: Bool { true }

    /// Opens the popup, as clicking its button does, and inspects it once it loads. The popover
    /// stays open until its DevTools closes (or the button is clicked again), as Chrome keeps an
    /// inspected popup open: closing the popup would end its DevTools.
    func inspectPopup(extensionID: String, profileID: Profile.ID, tabID: AxoCore.Tab.ID?) {
        let page = page(for: tabID)
        // An extension that opens its popup itself does so a moment after the click.
        pendingInspections[extensionID] = Date()
        Task {
            guard let popup = await engine.performExtensionAction(extensionID, profileID: profileID, page: page) else { return }
            present(popup, inspecting: takePendingInspection(extensionID))
        }
    }

    /// Whether the extension's popup opening now was asked to be inspected, in the last few
    /// seconds; forgets the ask.
    private func takePendingInspection(_ extensionID: String) -> Bool {
        guard let asked = pendingInspections.removeValue(forKey: extensionID) else { return false }
        return Date().timeIntervalSince(asked) < 5
    }

    func shortcuts(profileID: Profile.ID) -> [ExtensionShortcut] {
        _ = revision
        let names = Dictionary(engine.extensions(profileID: profileID).map { ($0.id, $0.name) }) { first, _ in first }
        return engine.extensionCommands(profileID: profileID).compactMap { command in
            guard let shortcut = Self.shortcut(for: command) else { return nil }
            var result = shortcut
            // Named commands say what they do; say which extension they belong to as well.
            if !command.isActionCommand, let name = names[command.extensionID] {
                result.title = "\(name): \(command.title)"
            }
            return result
        }
    }

    func performShortcut(_ shortcut: ExtensionShortcut, profileID: Profile.ID, tabID: AxoCore.Tab.ID?) {
        let page = page(for: tabID)
        Task {
            guard let popup = await engine.performExtensionCommand(shortcut.name, extensionID: shortcut.extensionID, profileID: profileID, page: page) else { return }
            present(popup)
        }
    }

    /// A menu item's shortcut for an extension's command. `NSMenuItem` key equivalents mean Shift
    /// with an uppercase letter; SwiftUI wants the lowercase letter and Shift.
    static func shortcut(for command: ChromiumExtensionCommand) -> ExtensionShortcut? {
        guard command.keyEquivalent.count == 1, let key = command.keyEquivalent.first else { return nil }
        var modifiers: EventModifiers = []
        if command.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if command.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if command.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if command.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        var lowered = key
        if key.isUppercase, let lower = key.lowercased().first {
            lowered = lower
            modifiers.insert(.shift)
        }
        return ExtensionShortcut(extensionID: command.extensionID, name: command.name, title: command.title, key: lowered, modifiers: modifiers)
    }

    private func page(for tabID: AxoCore.Tab.ID?) -> (any EnginePage)? {
        tabID.flatMap { model?.pool.livePage(for: $0) }
    }

    /// Shows a popup under its toolbar button in a popover that follows the popup's size. An
    /// inspected popup gets its DevTools once it loads, and stays open until DevTools closes.
    private func present(_ popup: ChromiumExtensionPopup, inspecting: Bool = false) {
        let extensionID = popup.extensionID
        // The extension's open popup, if any, goes away first: its page and its popover.
        if let previous = popups.removeValue(forKey: extensionID) {
            previous.popup.close()
            previous.popover.close()
        }
        let controller = NSViewController()
        controller.view = popup.view
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = inspecting ? .applicationDefined : .transient
        if inspecting {
            popup.onInspectorClose = { [weak popover] in popover?.close() }
        }
        popover.contentSize = popup.preferredSize
        popup.onResize = { [weak popover] size in popover?.contentSize = size }
        popup.onClose = { [weak popover] in popover?.close() }
        let focus = PopupFocus { [weak popup] in popup?.focus() }
        popup.onLoad = { [weak popup] in
            focus.loaded()
            if inspecting { popup?.inspect() }
        }
        // Only this popup's entry: a newer popup of the same extension may have replaced it.
        let closer = PopoverCloser(onShow: { focus.shown() }) { [weak self, weak popup] in
            guard let self, let popup, popups[extensionID]?.popup === popup else { return }
            popups.removeValue(forKey: extensionID)
            popup.close()
        }
        popover.delegate = closer
        popups[extensionID] = (popup, closer, popover)
        model?.presentExtensionPopup(popover, extensionID: extensionID)
    }

    // MARK: DeveloperToolsProviding

    /// The DevTools windows open now.
    private(set) var devToolsWindows: [DevToolsWindowController] = []
    /// How a DevTools window comes forward, when not as usual (unit tests never take the keyboard).
    @ObservationIgnored var bringDevToolsForward: ((NSWindow) -> Void)?

    /// Shows DevTools in a window of its own, kept until it closes.
    func showDevToolsWindow(_ devTools: ChromiumDevToolsWindow) {
        let controller = DevToolsWindowController(
            devTools: devTools, isTestRun: AppEnvironment.isTestRun, cascadingFrom: devToolsWindows.last?.window
        )
        controller.onClosed = { [weak self] closed in
            self?.devToolsWindows.removeAll { $0 === closed }
        }
        devToolsWindows.append(controller)
        if let bringDevToolsForward { controller.bringForward = bringDevToolsForward }
        controller.show()
    }

    /// Chromium's DevTools, docked beside the page in its view (`EnginePage.toggleDevTools()`).
    func toggleInspector(for tabID: AxoCore.Tab.ID) -> Bool {
        model?.pool.livePage(for: tabID)?.toggleDevTools() ?? true
    }

    func showConsole(for tabID: AxoCore.Tab.ID) -> Bool {
        model?.pool.livePage(for: tabID)?.showDevToolsConsole() ?? true
    }

    // MARK: ExtensionManaging

    func prepareInstall(from url: URL, profileID: Profile.ID) async throws -> ExtensionInstallPrompt {
        var source = url
        if !Self.isFolder(url) {
            source = FileManager.default.temporaryDirectory.appending(path: "AxoPendingInstall-\(UUID().uuidString).crx")
            try FileManager.default.copyItem(at: url, to: source)
        }
        do {
            let preview = try InstallPreview(url: source, displayName: url, profileID: profileID)
            let id = UUID().uuidString
            preparedInstalls[id] = (source, preview.isUnpacked)
            return ExtensionInstallPrompt(
                id: id, name: preview.name, version: preview.version, lines: preview.lines, isUnpacked: preview.isUnpacked
            )
        } catch {
            if source != url { try? FileManager.default.removeItem(at: source) }
            throw error
        }
    }

    /// Installs what a prompt described, once. Anything else is refused.
    func confirmInstall(_ extensionID: String, profileID: Profile.ID) async throws {
        guard let prepared = preparedInstalls.removeValue(forKey: extensionID) else {
            throw ChromiumExtensionError.notPrepared
        }
        if prepared.isUnpacked {
            _ = try await engine.loadUnpackedExtension(at: prepared.url, profileID: profileID)
        } else {
            defer { try? FileManager.default.removeItem(at: prepared.url) }
            _ = try await engine.installPackage(at: prepared.url, profileID: profileID)
        }
    }

    // MARK: Prompts

    /// An alert for one of Chrome's prompts: its text, and buttons with the answer each gives.
    struct PromptAlert: Equatable {
        var title: String
        var message: String
        var buttons: [String]
        var answers: [ChromiumExtensionPrompt.Answer]
        /// Whether the first button deletes something.
        var isDestructive = false
    }

    /// The alert for a prompt, in Axo's words.
    static func alert(for prompt: ChromiumExtensionPrompt) -> PromptAlert {
        let name = prompt.extensionName
        let list = prompt.details.map { "• \($0)" }.joined(separator: "\n")
        switch prompt.kind {
        case .permissions:
            return PromptAlert(
                title: "“\(name)” wants more access", message: list.isEmpty ? "" : "If you allow it, it can:\n\(list)",
                buttons: ["Allow", "Don’t Allow"], answers: [.accept, .cancel]
            )
        case .install:
            return PromptAlert(
                title: "Add “\(name)”?", message: list.isEmpty ? "" : "It can:\n\(list)",
                buttons: ["Add Extension", "Cancel"], answers: [.accept, .cancel]
            )
        case .uninstall(let requester):
            let reason = requester.map { "“\($0)” asked to remove it. " } ?? ""
            return PromptAlert(
                title: "Remove “\(name)”?", message: "\(reason)Its data in Axo is deleted too.",
                buttons: ["Remove", "Cancel"], answers: [.accept, .cancel], isDestructive: true
            )
        case .screenCapture:
            return PromptAlert(
                title: "Share your screen with “\(name)”?",
                message: "Choose whether to share a whole screen or one window. macOS asks which one next.",
                buttons: ["Entire Screen", "A Window", "Cancel"], answers: [.screen, .window, .cancel]
            )
        }
    }

    /// Shows an alert as a sheet on Axo's window, or on its own when there's no window.
    static func showAlert(_ prompt: PromptAlert, answer: @escaping (Int) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        for button in prompt.buttons { alert.addButton(withTitle: button) }
        alert.buttons.first?.hasDestructiveAction = prompt.isDestructive
        // NSAlert numbers its buttons from .alertFirstButtonReturn.
        let index = { (response: NSApplication.ModalResponse) in response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue }
        if let window = NSApp.mainWindow ?? NSApp.keyWindow {
            alert.beginSheetModal(for: window) { answer(index($0)) }
        } else {
            answer(index(alert.runModal()))
        }
    }

    static func isFolder(_ url: URL) -> Bool {
        url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    func uninstall(_ extensionID: String, profileID: Profile.ID) async throws {
        engine.uninstallExtension(extensionID, profileID: profileID)
    }

    func installedExtensions(profileID: Profile.ID) async -> [ExtensionSummary] {
        engine.extensions(profileID: profileID).map {
            // Chrome grants the sites an extension asks for when it installs.
            ExtensionSummary(
                id: $0.id, name: $0.name, version: $0.version, isEnabled: $0.isEnabled, isUnpacked: $0.isUnpacked,
                reachesAllRequestedSites: true, lines: [], listsAccess: false, loadError: nil,
                allowsUserScripts: $0.usesUserScripts ? $0.userScriptsAllowed : nil,
                isPinned: $0.isPinned,
                newAccess: $0.newPermissions.map {
                    ExtensionAccessRequest(lines: PermissionDescriptions.lines(permissions: $0.apis, matchPatterns: $0.hosts), apis: $0.apis, hosts: $0.hosts)
                },
                isBlocked: $0.isOffForOtherReason
            )
        }
    }

    func setEnabled(_ enabled: Bool, extensionID: String, profileID: Profile.ID) async throws {
        engine.setExtension(extensionID, enabled: enabled, profileID: profileID)
    }

    func setAllowsUserScripts(_ allowed: Bool, extensionID: String, profileID: Profile.ID) async throws {
        engine.setUserScriptsAllowed(allowed, extensionID: extensionID, profileID: profileID)
    }

    func setReachesAllRequestedSites(_ all: Bool, extensionID: String, profileID: Profile.ID) async throws {
        throw ChromiumExtensionError.siteAccessNotSupported
    }

    /// The extension's service worker or background page, in a DevTools window
    /// (``showDevToolsWindow(_:)``).
    func inspectBackgroundPage(_ extensionID: String, profileID: Profile.ID) async -> Bool {
        engine.inspectExtensionBackground(extensionID, profileID: profileID)
    }
}

/// What the Chromium engine can't or won't do with extensions, said plainly.
enum ChromiumExtensionError: Error, LocalizedError {
    case siteAccessNotSupported
    /// An install that no prompt described.
    case notPrepared
    /// What an update asks for changed since the person reviewed it, or something else keeps
    /// the extension off.
    case accessChanged

    var errorDescription: String? {
        switch self {
        case .siteAccessNotSupported:
            "The Chromium engine can't change which sites an extension reaches yet."
        case .notPrepared:
            "Axo can only add an extension after showing what it can do."
        case .accessChanged:
            "What it asks for changed since you reviewed it, or something else keeps it off. Review it again."
        }
    }
}

/// What the install prompt shows for a package or folder: its name, version, and what it can do.
///
/// A package is checked the way the WebKit installer checks it (its CRX3 signature, and a safe
/// unpack into a temporary folder that's deleted afterwards); Chrome's installer checks it again
/// when it installs. Permissions are described with ``PermissionDescriptions``, as in WebKit's
/// prompt.
struct InstallPreview {
    var name: String
    var version: String
    var lines: [String]
    var isUnpacked: Bool

    /// - Parameters:
    ///   - url: The package or folder to describe.
    ///   - displayName: The file the person chose, whose name stands in for a localized one.
    init(url: URL, displayName: URL, profileID: Profile.ID) throws {
        let folder: URL
        var temporary: URL?
        defer { temporary.map { try? FileManager.default.removeItem(at: $0) } }
        if ChromiumExtensionBridge.isFolder(url) {
            folder = try ExtensionInstaller(root: url.deletingLastPathComponent()).inspectUnpacked(at: url).folder
            isUnpacked = true
        } else {
            let root = FileManager.default.temporaryDirectory.appending(path: "AxoInstallPreview-\(UUID().uuidString)", directoryHint: .isDirectory)
            temporary = root
            folder = try ExtensionInstaller(root: root).install(crx: Data(contentsOf: url), for: profileID).folder
            isUnpacked = false
        }

        // The installer already checked the manifest; read what the prompt shows from it.
        let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json")))) as? [String: Any] ?? [:]
        let declared = json["name"] as? String ?? ""
        // Localized names ("__MSG_name__") need the extension's locales; the file name will do.
        name = declared.isEmpty || declared.hasPrefix("__MSG_") ? displayName.deletingPathExtension().lastPathComponent : declared
        version = json["version"] as? String ?? ""
        let permissions = json["permissions"] as? [String] ?? []
        let contentScriptMatches = (json["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
        let hosts = (json["host_permissions"] as? [String] ?? []) + contentScriptMatches
        lines = PermissionDescriptions.lines(permissions: permissions, matchPatterns: hosts)
    }
}

/// Runs closures when a popover shows and closes, so the popup inside it gets focus and closes
/// with it.
final class PopoverCloser: NSObject, NSPopoverDelegate {
    private let onShow: () -> Void
    private let onClose: () -> Void

    init(onShow: @escaping () -> Void = {}, onClose: @escaping () -> Void) {
        self.onShow = onShow
        self.onClose = onClose
    }

    func popoverDidShow(_ notification: Notification) {
        onShow()
    }

    func popoverDidClose(_ notification: Notification) {
        onClose()
    }
}

/// Focuses a popup's page once its popover has shown and its page has loaded, whichever comes
/// last, as Chrome does when its popup appears. Without it, a field the popup focuses shows no
/// caret or focus ring.
final class PopupFocus {
    private var isShown = false
    private var isLoaded = false
    private let focus: () -> Void

    init(focus: @escaping () -> Void) {
        self.focus = focus
    }

    /// The popover is showing.
    func shown() {
        isShown = true
        focusIfReady()
    }

    /// The popup's page loaded (the engine reports only its first load).
    func loaded() {
        isLoaded = true
        focusIfReady()
    }

    private func focusIfReady() {
        if isShown && isLoaded { focus() }
    }
}
