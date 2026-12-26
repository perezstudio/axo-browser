import AppKit
import AxoEngineAPI
import Foundation

/// Stand-ins for the engine framework's classes, written against the same protocols.
///
/// They depend only on AxoEngineAPI, so a test target that also gets AxoChromium through its host
/// app doesn't link a second copy of it; each test target builds `ChromiumEngineClasses` from
/// them. The real classes keep their state in class-level registries, so these do too; tests
/// reset them first and run serialized.
@MainActor
public enum FakeEngine {
    public static func reset() {
        FakeAXOEngine.apiVersionOverride = nil
        FakeAXOEngine.failure = nil
        FakeAXOEngine.configurations = []
        FakeProfile.made = [:]
        FakeProfile.removalError = FakeEngineError()
        FakeProfile.removed = []
        FakeProfile.resetLoads()
        FakePage.made = []
        FakeWindow.made = []
    }
}

public struct FakeEngineError: LocalizedError {
    public init() {}

    public var errorDescription: String? { "The fake engine refused to start." }
}

public final class FakeAXOEngine: NSObject, AXOEngine {
    public static var apiVersionOverride: Int?
    public static var failure: (any Error)?
    public static var configurations: [any AXOEngineConfiguration] = []

    public static var apiVersion: Int { apiVersionOverride ?? Int(AXO_ENGINE_API_VERSION) }
    public static var chromiumVersion: String { "156.0.0.0" }

    public static func run(with configuration: any AXOEngineConfiguration, ready: @escaping ((any AXOEngine)?, (any Error)?) -> Void) {
        configurations.append(configuration)
        if let failure {
            ready(nil, failure)
        } else {
            ready(FakeAXOEngine(), nil)
        }
    }

    public func shutdown() {}
}

public final class FakeConfiguration: NSObject, AXOEngineConfiguration {
    public var userDataDirectory = URL(fileURLWithPath: "/")
    public var ephemeral = false
    public var nativeMessagingHostFolders: [URL] = []
    public var additionalArguments: [String] = []
    public var downloadsFolder: URL?
}

public final class FakeProfile: NSObject, AXOProfile {
    public static var made: [UUID: FakeProfile] = [:]

    public let identifier: UUID
    public private(set) var clearCount = 0

    public init(identifier: UUID) {
        self.identifier = identifier
    }

    /// Whether loads wait for ``finishLoads()``, as the engine's do; otherwise they finish at once.
    public static var holdsLoads = false
    /// Why loads fail, if they do.
    public static var loadError: (any Error)?
    /// The profiles asked for, in order, and the loads waiting.
    public private(set) static var loads: [UUID] = []
    private static var held: [() -> Void] = []

    public static func loadProfile(withIdentifier identifier: UUID, completion: @escaping ((any AXOProfile)?, (any Error)?) -> Void) {
        loads.append(identifier)
        let finish = {
            if let loadError { return completion(nil, loadError) }
            let profile = made[identifier] ?? FakeProfile(identifier: identifier)
            made[identifier] = profile
            completion(profile, nil)
        }
        if holdsLoads { held.append(finish) } else { finish() }
    }

    /// Finishes the loads held so far.
    public static func finishLoads() {
        let finished = held
        held = []
        finished.forEach { $0() }
    }

    static func resetLoads() {
        holdsLoads = false
        loadError = nil
        loads = []
        held = []
    }

    public func clearWebsiteData(completion: @escaping () -> Void) {
        clearCount += 1
        completion()
    }

    /// What ``extensionSiteAccess(for:)`` answers (`AXOExtensionSiteAccess` raw values by ID),
    /// and the URLs it was asked about.
    public var siteAccess: [String: NSNumber] = [:]
    public private(set) var siteAccessURLs: [URL] = []

    public func extensionSiteAccess(for url: URL) -> [String: NSNumber] {
        siteAccessURLs.append(url)
        return siteAccess
    }

    /// The sites cleared with ``clearWebsiteData(forSite:completion:)``, in order.
    public private(set) var clearedSites: [URL] = []

    public func clearWebsiteData(forSite url: URL, completion: @escaping () -> Void) {
        clearedSites.append(url)
        completion()
    }

    /// The pages, and the ranges of time, deleted from the engine's history, in order.
    public private(set) var deletedPages: [[URL]] = []
    public private(set) var deletedRanges: [(start: Date?, end: Date?)] = []

    public func deleteHistory(of urls: [URL], before end: Date, completion: @escaping (Bool) -> Void) {
        deletedPages.append(urls)
        completion(true)
    }

    public func deleteHistory(from start: Date?, to end: Date?, completion: @escaping (Bool) -> Void) {
        deletedRanges.append((start, end))
        completion(true)
    }

    public private(set) var loadedExtensions: [URL] = []
    public private(set) var installedPackages: [URL] = []

    /// Each installed package's contents when it was installed.
    public private(set) var installedPackageData: [Data] = []

    public func installPackage(at url: URL, completion: @escaping (String?, (any Error)?) -> Void) {
        installedPackages.append(url)
        installedPackageData.append((try? Data(contentsOf: url)) ?? Data())
        completion("fake-package-id", nil)
    }
    public var extensions: [any AXOExtension] = []
    public var actions: [any AXOExtensionAction] = []
    public var onExtensionsChange: (() -> Void)?
    public var onExtensionPopupRequest: ((any AXOExtensionPopup) -> Void)?
    public var onExtensionWindowOpen: ((any AXOWindow, NSSize) -> Void)?
    public var onExtensionPrompt: ((any AXOExtensionPrompt, @escaping (AXOExtensionPromptAnswer) -> Void) -> Void)?
    public var onExtensionSidePanelOpen: ((any AXOExtensionSidePanel) -> Void)?
    public var onDevToolsWindowOpen: ((any AXODevToolsWindow) -> Void)?
    public var onBookmarkChange: ((any AXOBookmarkChange) -> Void)?
    public var onHistoryChange: ((any AXOHistoryChange) -> Void)?
    public var onDownload: ((any AXODownload) -> Void)?
    public private(set) var bookmarkBar: [any AXOBookmarkNode] = []
    public private(set) var otherBookmarks: [any AXOBookmarkNode] = []
    public private(set) var bookmarkSetCount = 0
    public func setBookmarks(bar: [any AXOBookmarkNode], other: [any AXOBookmarkNode]) {
        bookmarkBar = bar
        otherBookmarks = other
        bookmarkSetCount += 1
    }

    /// The lasting permission answers Axo set, in order: kind, origin, setting.
    public private(set) var permissionSettings: [(kind: AXOPermissionKind, origin: URL, setting: AXOPermissionSetting)] = []
    public func setPermission(_ kind: AXOPermissionKind, origin: URL, setting: AXOPermissionSetting) {
        permissionSettings.append((kind, origin, setting))
    }
    /// The defaults Axo set, in order: kind and setting.
    public private(set) var defaultPermissionSettings: [(kind: AXOPermissionKind, setting: AXOPermissionSetting)] = []
    public func setDefaultPermission(_ kind: AXOPermissionKind, setting: AXOPermissionSetting) {
        defaultPermissionSettings.append((kind, setting))
    }
    /// How many times Axo cleared every lasting answer.
    public private(set) var lastingPermissionClears = 0
    public func clearLastingPermissions() {
        lastingPermissionClears += 1
        permissionSettings.removeAll()
    }
    public var extensionCommands: [any AXOExtensionCommand] = []
    public private(set) var performedCommands: [(name: String, extensionID: String, page: any AXOPage)] = []

    public func performExtensionCommand(_ name: String, extension extensionID: String, on page: any AXOPage, window: any AXOWindow, completion: @escaping ((any AXOExtensionPopup)?) -> Void) {
        performedCommands.append((name, extensionID, page))
        completion(name == "_execute_action" ? nextPopup : nil)
    }
    public private(set) var enabledChanges: [(String, Bool)] = []
    public private(set) var uninstalled: [String] = []
    public private(set) var performed: [(extensionID: String, page: any AXOPage, window: any AXOWindow)] = []
    public var nextPopup: FakeExtensionPopup?

    public func setExtension(_ extensionID: String, enabled: Bool) { enabledChanges.append((extensionID, enabled)) }
    public private(set) var userScriptChanges: [(String, Bool)] = []
    public func setUserScriptsAllowed(_ allowed: Bool, forExtension extensionID: String) { userScriptChanges.append((extensionID, allowed)) }
    public func uninstallExtension(_ extensionID: String) { uninstalled.append(extensionID) }
    /// The pinned extensions, in toolbar order, as Chrome keeps them.
    public var pinnedExtensionIDs: [String] = []
    /// The pins Axo set, in order.
    public private(set) var pinChanges: [(String, Bool)] = []
    /// The extensions whose new permissions Axo approved, in order, with what it approved.
    public private(set) var approvedPermissions: [String] = []
    public private(set) var approvedRequests: [(apis: [String], hosts: [String])] = []
    /// Whether approving succeeds (as the engine refuses when the request changed meanwhile).
    public var approvalSucceeds = true
    public func approveNewPermissions(forExtension extensionID: String, apiPermissions: [String], hostPermissions: [String]) -> Bool {
        approvedPermissions.append(extensionID)
        approvedRequests.append((apiPermissions, hostPermissions))
        onExtensionsChange?()
        return approvalSucceeds
    }
    public func setExtension(_ extensionID: String, pinned: Bool) {
        pinChanges.append((extensionID, pinned))
        pinnedExtensionIDs.removeAll { $0 == extensionID }
        if pinned { pinnedExtensionIDs.append(extensionID) }
        onExtensionsChange?()
    }
    /// The moves Axo asked for, in order.
    public private(set) var pinMoves: [(String, Int)] = []
    public func movePinnedExtension(_ extensionID: String, to index: UInt) {
        pinMoves.append((extensionID, Int(index)))
        guard pinnedExtensionIDs.contains(extensionID) else { return }
        pinnedExtensionIDs.removeAll { $0 == extensionID }
        pinnedExtensionIDs.insert(extensionID, at: min(Int(index), pinnedExtensionIDs.count))
        onExtensionsChange?()
    }
    /// The extensions whose background Axo inspected, and those that have one to inspect.
    public private(set) var inspectedBackgrounds: [String] = []
    public var extensionsWithBackgrounds: Set<String> = []
    public func inspectExtensionBackground(_ extensionID: String) -> Bool {
        inspectedBackgrounds.append(extensionID)
        return extensionsWithBackgrounds.contains(extensionID)
    }
    public func extensionActions(for page: any AXOPage) -> [any AXOExtensionAction] { actions }

    public func performExtensionAction(_ extensionID: String, on page: any AXOPage, window: any AXOWindow, completion: @escaping ((any AXOExtensionPopup)?) -> Void) {
        performed.append((extensionID, page, window))
        completion(nextPopup)
    }

    public func loadUnpackedExtension(at url: URL, completion: @escaping (String?, (any Error)?) -> Void) {
        loadedExtensions.append(url)
        completion("fake-extension-id", nil)
    }

    /// What removing a profile answers; `nil` succeeds.
    public static var removalError: (any Error)? = FakeEngineError()
    public static var removed: [UUID] = []

    public static func removeProfile(withIdentifier identifier: UUID, completion: @escaping ((any Error)?) -> Void) {
        if removalError == nil {
            removed.append(identifier)
            made[identifier] = nil
        }
        completion(removalError)
    }
}

public final class FakePage: NSObject, AXOPage {
    public static var made: [FakePage] = []

    public let profile: FakeProfile
    public weak var delegate: (any AXOPageDelegate)?
    public let view = NSView()
    public var url: URL?
    public var title = ""
    public var isLoading = false
    public var estimatedProgress = 0.0
    public var canGoBack = false
    public var canGoForward = false
    public var navigationState: Data?
    public private(set) var loads: [URL] = []
    public private(set) var restored: [Data] = []
    public private(set) var isClosed = false
    public var findResult = true

    public init(profile: FakeProfile) {
        self.profile = profile
    }

    public static func page(with profile: any AXOProfile) -> any AXOPage {
        let page = FakePage(profile: profile as! FakeProfile)
        made.append(page)
        return page
    }

    /// Commits a navigation and tells the delegate.
    public func navigate(to url: URL, title: String) {
        self.url = url
        self.title = title
        delegate?.pageStateDidChange(self)
    }

    public func restoreNavigationState(_ state: Data) { restored.append(state) }

    /// Whether the page is discarded, and how many times it loaded again afterwards.
    public private(set) var isDiscarded = false
    public private(set) var discardedLoads = 0
    public func discard() -> Bool {
        guard !isDiscarded, !isClosed else { return false }
        isDiscarded = true
        delegate?.pageWasDiscarded?(self)
        return true
    }
    public func loadIfDiscarded() {
        guard isDiscarded else { return }
        isDiscarded = false
        discardedLoads += 1
    }
    public func load(_ url: URL) { loads.append(url) }
    /// How many times Axo went back and forward.
    public private(set) var backs = 0
    public private(set) var forwards = 0
    public func goBack() { backs += 1 }
    public func goForward() { forwards += 1 }
    /// The back and forward history the page reports (#112), nearest first, as the engine's
    /// dictionaries.
    public var backHistory: [[String: Any]] = []
    public var forwardHistory: [[String: Any]] = []
    /// The history jumps Axo asked for.
    public private(set) var historyOffsets: [Int] = []
    public func go(toHistoryOffset offset: Int) { historyOffsets.append(offset) }
    /// How many times it was reloaded.
    public private(set) var reloads = 0
    public func reload() { reloads += 1 }
    public func stopLoading() {}
    public private(set) var finds: [(text: String, backwards: Bool)] = []
    public func find(_ text: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        finds.append((text, backwards))
        completion(findResult)
    }
    public private(set) var stoppedFinding = 0
    public func stopFinding() { stoppedFinding += 1 }

    /// The scripts run, in order.
    public private(set) var scripts: [(body: String, arguments: [String: Any], world: String)] = []
    /// What scripts return, unless ``scriptError`` is set.
    public var scriptResult: Any?
    /// The error scripts fail with.
    public var scriptError: (any Error)?
    public func callFunctionBody(_ functionBody: String, arguments: [String: Any], inWorld world: String, completion: @escaping (Any?, (any Error)?) -> Void) {
        scripts.append((functionBody, arguments, world))
        if let scriptError {
            completion(nil, scriptError)
        } else {
            completion(scriptResult, nil)
        }
    }

    /// What snapshots return, and the widths asked for, in order.
    public var snapshotImage: NSImage?
    public private(set) var snapshotWidths: [CGFloat] = []
    public func snapshot(withWidth width: CGFloat, completion: @escaping (NSImage?) -> Void) {
        snapshotWidths.append(width)
        completion(snapshotImage)
    }
    /// The downloads Axo started (`startDownload(from:)`), in order.
    public private(set) var startedDownloads: [URL] = []
    public func startDownload(from url: URL) { startedDownloads.append(url) }
    /// How many times Axo toggled DevTools, and opened it on the Console.
    public private(set) var devToolsToggles = 0
    public private(set) var consoleShows = 0
    public func toggleDevTools() { devToolsToggles += 1 }
    public func showDevToolsConsole() { consoleShows += 1 }
    /// The docked DevTools to report, and the page's width while it's open: the page keeps the
    /// left of the bounds it's given, as with DevTools docked to the right.
    public var devToolsView: NSView?
    public var hasDevTools = false

    /// Sound and devices (#71, #74); ``simulateMedia(isPlayingAudio:capture:)`` reports a change
    /// as the engine would.
    public var isPlayingAudio = false
    public var audioMuted = false {
        didSet { if audioMuted != oldValue { delegate?.pageAudioStateDidChange?(self) } }
    }
    public var capture: AXOPageCapture = []
    /// The capture Axo asked the page to stop, in order.
    public private(set) var stopCaptureRequests: [AXOPageCapture] = []
    public func stopCapture(_ kinds: AXOPageCapture) {
        stopCaptureRequests.append(kinds)
        capture.subtract(kinds)
    }
    public func simulateMedia(isPlayingAudio: Bool? = nil, capture: AXOPageCapture? = nil) {
        if let isPlayingAudio {
            self.isPlayingAudio = isPlayingAudio
            delegate?.pageAudioStateDidChange?(self)
        }
        if let capture {
            self.capture = capture
            delegate?.pageCaptureDidChange?(self)
        }
    }
    /// Why the page stopped working (#75); ``simulateProblem(_:crashErrorCode:)`` reports a change
    /// as the engine would.
    public private(set) var problem: AXOPageProblem = .none
    public private(set) var crashErrorCode = 0
    public private(set) var waitsForResponse = 0
    public func simulateProblem(_ problem: AXOPageProblem, crashErrorCode: Int = 0) {
        self.problem = problem
        self.crashErrorCode = problem == .crashed ? crashErrorCode : 0
        delegate?.pageProblemDidChange?(self)
    }
    public func waitForResponse() {
        waitsForResponse += 1
    }
    /// Connection security (#96); ``simulateSecurity(_:certificates:)`` reports a change.
    public private(set) var security: AXOPageSecurity = .none
    public private(set) var certificateChain: [Any] = []
    public private(set) var certificateHasError = false
    public func simulateSecurity(_ security: AXOPageSecurity, certificates: [SecCertificate] = [],
                                 certificateHasError: Bool = false) {
        self.security = security
        certificateChain = certificates
        self.certificateHasError = certificateHasError
        delegate?.pageSecurityDidChange?(self)
    }
    /// Error pages and warnings (#178); ``simulateLoadError(code:name:url:)`` and
    /// ``simulateWarning(_:allowsVisiting:name:url:)`` report a change.
    public private(set) var loadErrorCode = 0
    public private(set) var loadErrorName: String?
    public private(set) var loadErrorURL: URL?
    public private(set) var warning: AXOPageWarning = .none
    public private(set) var warningAllowsVisiting = false
    public private(set) var warningActions: [String] = []
    public func simulateLoadError(code: Int, name: String?, url: URL?) {
        loadErrorCode = code
        loadErrorName = name
        loadErrorURL = url
        warning = .none
        delegate?.pageErrorDidChange?(self)
    }
    public func simulateWarning(_ warning: AXOPageWarning, allowsVisiting: Bool, name: String?, url: URL?) {
        self.warning = warning
        warningAllowsVisiting = allowsVisiting
        loadErrorCode = 0
        loadErrorName = name
        loadErrorURL = url
        delegate?.pageErrorDidChange?(self)
    }
    public func leaveWarning() { warningActions.append("leave") }
    public func visitDespiteWarning() { warningActions.append("visit") }
    public var devToolsPageWidth: CGFloat = 600
    public private(set) var devToolsLayoutBounds: [NSRect] = []
    public func devToolsPageFrame(inBounds bounds: NSRect) -> NSRect {
        devToolsLayoutBounds.append(bounds)
        guard devToolsView != nil else { return bounds }
        return NSRect(x: bounds.minX, y: bounds.minY, width: min(devToolsPageWidth, bounds.width), height: bounds.height)
    }

    public func printOperation(with printInfo: NSPrintInfo) -> NSPrintOperation {
        NSPrintOperation(view: view, printInfo: printInfo)
    }

    public private(set) var exitedFullscreen = 0
    public func exitFullscreen() { exitedFullscreen += 1 }
    public func close() { isClosed = true }
}

public final class FakeWindow: NSObject, AXOWindow {
    public static var made: [FakeWindow] = []

    public let profile: FakeProfile
    public weak var delegate: (any AXOWindowDelegate)?
    public var pages: [any AXOPage] = []
    public weak var activePage: (any AXOPage)?
    public var isActive = false
    public private(set) var isClosed = false

    public init(profile: FakeProfile) {
        self.profile = profile
    }

    public static func window(with profile: any AXOProfile) -> any AXOWindow {
        let window = FakeWindow(profile: profile as! FakeProfile)
        made.append(window)
        return window
    }

    public func close() { isClosed = true }
}

public final class FakeExtension: NSObject, AXOExtension {
    public let identifier: String, name: String, version: String
    public let isEnabled: Bool, isUnpacked: Bool
    public let usesUserScripts: Bool, userScriptsAllowed: Bool
    public var isPinned: Bool
    public var disableReasons: AXOExtensionDisableReason
    public var addedAPIPermissions: [String]
    public var addedHostPermissions: [String]

    public init(identifier: String, name: String, version: String = "1.0", isEnabled: Bool = true, isUnpacked: Bool = true, usesUserScripts: Bool = false, userScriptsAllowed: Bool = false, isPinned: Bool = false, disableReasons: AXOExtensionDisableReason = [], addedAPIPermissions: [String] = [], addedHostPermissions: [String] = []) {
        self.isPinned = isPinned
        self.disableReasons = disableReasons
        self.addedAPIPermissions = addedAPIPermissions
        self.addedHostPermissions = addedHostPermissions
        self.identifier = identifier
        self.name = name
        self.version = version
        self.isEnabled = isEnabled
        self.isUnpacked = isUnpacked
        self.usesUserScripts = usesUserScripts
        self.userScriptsAllowed = userScriptsAllowed
    }
}

public final class FakeExtensionAction: NSObject, AXOExtensionAction {
    public let extensionIdentifier: String, title: String, badgeText: String
    public let icon: NSImage? = nil
    public let isEnabled = true, hasPopup = true

    public init(extensionIdentifier: String, title: String, badgeText: String) {
        self.extensionIdentifier = extensionIdentifier
        self.title = title
        self.badgeText = badgeText
    }
}

public final class FakeExtensionCommand: NSObject, AXOExtensionCommand {
    public let extensionIdentifier: String
    public let name: String
    public let title: String
    public let keyEquivalent: String
    public let modifierFlags: NSEvent.ModifierFlags

    public init(extensionIdentifier: String, name: String, title: String, keyEquivalent: String, modifierFlags: NSEvent.ModifierFlags) {
        self.extensionIdentifier = extensionIdentifier
        self.name = name
        self.title = title
        self.keyEquivalent = keyEquivalent
        self.modifierFlags = modifierFlags
    }
}

public final class FakeExtensionPrompt: NSObject, AXOExtensionPrompt {
    public let kind: AXOExtensionPromptKind
    public let extensionIdentifier: String
    public let extensionName: String
    public let title: String
    public let details: [String]
    public let requestingExtensionName: String?
    public let allowsScreen: Bool
    public let allowsWindow: Bool

    public init(kind: AXOExtensionPromptKind, extensionIdentifier: String = "ext", extensionName: String, title: String = "", details: [String] = [], requestingExtensionName: String? = nil) {
        self.kind = kind
        self.extensionIdentifier = extensionIdentifier
        self.extensionName = extensionName
        self.title = title
        self.details = details
        self.requestingExtensionName = requestingExtensionName
        allowsScreen = kind == .screenCapture
        allowsWindow = kind == .screenCapture
    }
}

public final class FakeAXOContextMenuItem: NSObject, AXOContextMenuItem {
    public let type: AXOContextMenuItemType
    public let title: String
    public let isEnabled = true
    public let isChecked: Bool
    public let children: [any AXOContextMenuItem]

    public init(type: AXOContextMenuItemType = .command, title: String, checked: Bool = false, children: [any AXOContextMenuItem] = []) {
        self.type = type
        self.title = title
        isChecked = checked
        self.children = children
    }
}

public final class FakeAXOContextMenu: NSObject, AXOContextMenu {
    public var linkURL: URL?
    public var linkText = ""
    public var media = AXOContextMenuMedia.none
    public var sourceURL: URL?
    public var hasImageContents = false
    public var selectionText = ""
    public var isEditable = false
    public var edits: AXOContextMenuEdits = []
    public var misspelledWord = ""
    public var suggestions: [String] = []
    public var pageURL = URL(string: "https://example.com/")!
    public var location = NSPoint(x: 10, y: 20)
    public var extensionItems: [any AXOContextMenuItem] = []
    public private(set) var performedEdits: [AXOContextMenuEdit] = []
    public private(set) var performedItems: [any AXOContextMenuItem] = []
    public private(set) var isClosed = false

    public func perform(_ edit: AXOContextMenuEdit) { performedEdits.append(edit) }
    public func replaceMisspelling(with word: String) {}
    public func copyImage() {}
    /// The links and images the menu downloaded, in order.
    public private(set) var downloads: [URL] = []
    public func download(_ url: URL) { downloads.append(url) }
    public func lookUpSelection() {}
    public var canInspectElement = true
    public private(set) var inspected = 0
    public func inspectElement() { inspected += 1 }
    public func performExtensionItem(_ item: any AXOContextMenuItem) { performedItems.append(item) }
    public func closed(followingLink url: URL?) { isClosed = true }
}

public final class FakeExtensionSidePanel: NSObject, AXOExtensionSidePanel {
    public let extensionIdentifier: String
    public let title: String
    public let view = NSView()
    public var onClose: (() -> Void)?
    public private(set) var isClosed = false

    public private(set) var inspectCount = 0

    public init(extensionIdentifier: String, title: String) {
        self.extensionIdentifier = extensionIdentifier
        self.title = title
    }

    public func inspect() { inspectCount += 1 }
    public func close() { isClosed = true }
}

public final class FakeExtensionPopup: NSObject, AXOExtensionPopup {
    public let extensionIdentifier: String
    public let view = NSView()
    public var title = "Popup"
    public var preferredSize = NSSize(width: 25, height: 25)
    public var onResize: ((NSSize) -> Void)?
    public var onLoad: (() -> Void)?
    public var onClose: (() -> Void)?
    public private(set) var isClosed = false
    /// How many times Axo focused the popup's page.
    public private(set) var focusCount = 0

    public init(extensionIdentifier: String) {
        self.extensionIdentifier = extensionIdentifier
    }

    public func focus() { focusCount += 1 }
    public private(set) var inspectCount = 0
    public var onInspectorClose: (() -> Void)?
    public func inspect() { inspectCount += 1 }
    public func close() { isClosed = true }
}

public final class FakeDevToolsWindow: NSObject, AXODevToolsWindow {
    public let view = NSView()
    public var title = "DevTools - example.com/"
    public var inspectedPage: (any AXOPage)?
    public var onTitleChange: (() -> Void)?
    public var onClose: (() -> Void)?
    public var onUnusedKeyEvent: ((NSEvent) -> Bool)?
    public var onActivate: (() -> Void)?
    public private(set) var isClosed = false
    /// How many times Axo gave DevTools keyboard focus.
    public private(set) var focusCount = 0

    public override init() {}

    public func focus() { focusCount += 1 }

    public func close() { isClosed = true }
}

public final class FakeDownload: NSObject, AXODownload {
    public let sourceURL: URL?
    public weak var observer: (any AXODownloadObserver)?
    public private(set) var isCancelled = false

    public init(sourceURL: URL?) {
        self.sourceURL = sourceURL
    }

    public func cancel() { isCancelled = true }
}

public final class FakeBookmarkChange: NSObject, AXOBookmarkChange {
    public let kind: AXOBookmarkChangeKind
    public let identifier: String
    public let parentRoot: AXOBookmarkRoot
    public let parentIdentifier: String?
    public let index: UInt
    public let title: String
    public let url: URL?

    public init(kind: AXOBookmarkChangeKind, identifier: String, parentRoot: AXOBookmarkRoot = .none, parentIdentifier: String? = nil, index: UInt = 0, title: String = "", url: URL? = nil) {
        self.kind = kind
        self.identifier = identifier
        self.parentRoot = parentRoot
        self.parentIdentifier = parentIdentifier
        self.index = index
        self.title = title
        self.url = url
    }
}

public final class FakeHistoryChange: NSObject, AXOHistoryChange {
    public let kind: AXOHistoryChangeKind
    public let urls: [URL]
    public let title: String
    public let date: Date?
    public let endDate: Date?

    public init(kind: AXOHistoryChangeKind, urls: [URL] = [], title: String = "", date: Date? = nil, endDate: Date? = nil) {
        self.kind = kind
        self.urls = urls
        self.title = title
        self.date = date
        self.endDate = endDate
    }
}
