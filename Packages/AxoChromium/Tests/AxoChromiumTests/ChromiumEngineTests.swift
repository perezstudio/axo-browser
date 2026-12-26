import AppKit
import AxoCore
import AxoEngineAPI
import AxoWeb
import Foundation
import Testing
@testable import AxoChromium
import AxoChromiumTestSupport

/// The engine adapter, on fake engine classes. Serialized because the fakes keep class-level
/// state, like the real framework.
@MainActor
@Suite(.serialized)
struct ChromiumEngineTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "AxoChromiumTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let profileID = UUID()
    let url = URL(string: "https://example.com/")!

    init() {
        FakeEngine.reset()
    }

    /// An engine whose scheduled blocks run when `scheduled` is drained.
    private func makeEngine(scheduled: Scheduled) -> ChromiumEngine {
        ChromiumEngine(classes: FakeEngine.classes, userDataDirectory: directory) { scheduled.blocks.append($0) }
    }

    @MainActor
    final class Scheduled {
        var blocks: [@MainActor () -> Void] = []
        func run() {
            let pending = blocks
            blocks = []
            pending.forEach { $0() }
        }
    }

    // MARK: Loading the framework

    @Test func classesAreFoundAndTheirAPIVersionChecked() throws {
        let fakes: [String: AnyClass] = [
            "AXOEngine": FakeAXOEngine.self, "AXOEngineConfiguration": FakeConfiguration.self,
            "AXOProfile": FakeProfile.self, "AXOPage": FakePage.self, "AXOWindow": FakeWindow.self,
        ]
        let found = try ChromiumFramework.classes { fakes[$0] }.get()
        #expect(ObjectIdentifier(found.page) == ObjectIdentifier(FakePage.self))

        #expect(ChromiumFramework.classes { $0 == "AXOPage" ? nil : fakes[$0] }.failure == .missingClass("AXOPage"))
        FakeAXOEngine.apiVersionOverride = ChromiumFramework.apiVersion + 1
        #expect(ChromiumFramework.classes { fakes[$0] }.failure == .apiVersionMismatch(framework: ChromiumFramework.apiVersion + 1, axo: ChromiumFramework.apiVersion))
    }

    @Test func aBundleWithoutTheFrameworkSaysSo() {
        let empty = Bundle(url: FileManager.default.temporaryDirectory)!
        #expect(ChromiumFramework.load(from: empty).failure == .notEmbedded)
    }

    // MARK: Starting

    @Test func startingRunsTheEngineOnALaterTurnWithItsDataFolder() {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        var states: [ChromiumEngine.State] = []
        engine.onStateChange = { states.append($0) }

        engine.start()
        #expect(engine.state == .starting)
        #expect(FakeAXOEngine.configurations.isEmpty, "Nothing runs until the run loop turns")

        scheduled.run()
        #expect(engine.state == .ready)
        #expect(states == [.starting, .ready])
        #expect(FakeAXOEngine.configurations.first?.userDataDirectory == directory)
        #expect(FakeAXOEngine.configurations.first?.nativeMessagingHostFolders == [], "None unless the app asks")
        #expect(FakeAXOEngine.configurations.first?.ephemeral == false)

        engine.start()
        #expect(FakeAXOEngine.configurations.count == 1, "Starting twice does nothing")
    }

    @Test func testEnginesAreEphemeral() {
        let scheduled = Scheduled()
        let engine = ChromiumEngine(
            classes: FakeEngine.classes, userDataDirectory: directory, isEphemeral: true, additionalArguments: ["--v=1"]
        ) { scheduled.blocks.append($0) }
        engine.start()
        scheduled.run()
        #expect(FakeAXOEngine.configurations.first?.ephemeral == true, "Tests use a stand-in keychain and make no background requests")
        #expect(FakeAXOEngine.configurations.first?.additionalArguments == ["--v=1"])
    }

    @Test func nativeMessagingFoldersReachTheEngine() {
        let scheduled = Scheduled()
        let folders = [URL(fileURLWithPath: "/tmp/AxoChromiumTests-hosts", isDirectory: true)]
        let engine = ChromiumEngine(classes: FakeEngine.classes, userDataDirectory: directory, nativeMessagingHostFolders: folders) {
            scheduled.blocks.append($0)
        }
        engine.start()
        scheduled.run()
        #expect(FakeAXOEngine.configurations.first?.nativeMessagingHostFolders == folders)
    }

    @Test func extensionPopupWindowsReachThePoolAndCloseWithTheirPage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        var popups: [EnginePopupWindow] = []
        var closed: [Tab.ID] = []
        pool.onEnginePopupWindow = { popups.append($0) }
        pool.onEngineClosedTab = { closed.append($0) }
        let profile = try #require(engine.readyProfile(profileID) as? FakeProfile)
        let window = FakeWindow(profile: profile)
        let chromePage = FakePage(profile: profile)
        window.pages = [chromePage]

        let open = try #require(profile.onExtensionWindowOpen, "The engine handles extensions' popup windows")
        open(window, NSSize(width: 380, height: 600))
        let popup = try #require(popups.first)
        #expect(popup.size == CGSize(width: 380, height: 600))
        #expect(popup.profileID == profileID)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.adopt(popup.page, as: tab, profileID: profileID)
        #expect(pool.livePage(for: tab.id)?.view.subviews.first === chromePage.view)

        // chrome.windows.remove: Chrome closes the page, which closes the window.
        window.delegate?.window(window, didClose: chromePage)
        #expect(closed == [tab.id])
    }

    @Test func keysThePageDidNotUseGoToTheMenu() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let page = engine.makePage(profileID: profileID)
        let fake = try #require(FakePage.made.last)
        var handled: [String] = []
        let original = ChromiumPage.handleUnusedKeyEvent
        ChromiumPage.handleUnusedKeyEvent = { handled.append($0.charactersIgnoringModifiers ?? ""); return true }
        defer { ChromiumPage.handleUnusedKeyEvent = original }
        let shortcut = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37
        ))

        let used = fake.delegate?.page?(fake, didNotHandleKeyEvent: shortcut)
        #expect(used == true)
        #expect(handled == ["l"], "⌘L reaches Axo's menu while the page has focus")
        withExtendedLifetime(page) {}
    }

    @Test func promptsReachTheAppAndItsAnswerReturns() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let profile = try #require(engine.readyProfile(profileID) as? FakeProfile)
        let ask = try #require(profile.onExtensionPrompt, "The engine handles Chrome's prompts")
        var answers: [AXOExtensionPromptAnswer] = []

        ask(FakeExtensionPrompt(kind: .permissions, extensionName: "Notes"), { answers.append($0) })
        #expect(answers == [.cancel], "No handler: Cancel")

        var asked: [ChromiumExtensionPrompt] = []
        engine.onExtensionPrompt = { prompt, _, answer in
            asked.append(prompt)
            answer(prompt.kind == .screenCapture ? .window : .accept)
        }
        ask(FakeExtensionPrompt(kind: .uninstall, extensionName: "Notes", requestingExtensionName: "Cleaner"), { answers.append($0) })
        ask(FakeExtensionPrompt(kind: .screenCapture, extensionName: "meet.example.com"), { answers.append($0) })
        #expect(asked.map(\.kind) == [.uninstall(requestedBy: "Cleaner"), .screenCapture])
        #expect(answers == [.cancel, .accept, .window])
    }

    @Test func windowsAreActiveWhileTheAppIs() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        engine.setWindowPages([], active: nil, profileID: profileID)
        let window = try #require(FakeWindow.made.first)

        engine.setWindowsActive(true)
        #expect(window.isActive)
        engine.setWindowsActive(false)
        #expect(!window.isActive)
    }

    @Test func rightClicksBecomeAxosMenu() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.last)
        var menus: [(any PageContextMenu, Tab.ID)] = []
        pool.onContextMenu = { menu, tabID in
            menus.append((menu, tabID))
            return true
        }
        let engineMenu = FakeAXOContextMenu()
        engineMenu.linkURL = URL(string: "https://example.com/next")
        engineMenu.isEditable = true
        engineMenu.edits = [.copy, .paste]
        let fill = FakeAXOContextMenuItem(title: "Fill Password")
        engineMenu.extensionItems = [FakeAXOContextMenuItem(type: .submenu, title: "Passwords", children: [fill])]

        let shown = fake.delegate?.page?(fake, showContextMenu: engineMenu)
        #expect(shown == true)
        let (menu, tabID) = try #require(menus.first)
        #expect(tabID == tab.id)
        #expect(menu.linkURL == engineMenu.linkURL)
        #expect(menu.edits == [.copy, .paste])
        #expect(menu.extensionItems.first?.kind == .submenu)
        #expect(menu.extensionItems.first?.children.map(\.title) == ["Fill Password"])

        menu.perform(.pasteAndMatchStyle)
        menu.perform(try #require(menu.extensionItems.first?.children.first))
        #expect(engineMenu.performedEdits == [.pasteAndMatchStyle])
        #expect(engineMenu.performedItems.first === fill, "The engine runs its own item")

        // Inspect Element is the engine's (#173), when the page can dock DevTools.
        #expect(menu.canInspectElement)
        menu.inspectElement()
        #expect(engineMenu.inspected == 1)
        engineMenu.canInspectElement = false
        #expect(!menu.canInspectElement)
    }

    @Test func aFailedStartReportsWhy() {
        FakeAXOEngine.failure = FakeEngineError()
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        #expect(engine.state == .failed("The fake engine refused to start."))
    }

    // MARK: Pages

    @Test func pagesMadeBeforeTheEngineIsReadyAttachWhenItIs() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        let early = try #require(engine.makePage(profileID: profileID) as? ChromiumPage)
        early.load(url)
        let closed = engine.makePage(profileID: profileID)
        closed.close()
        #expect(FakePage.made.isEmpty)
        #expect(early.isLoading, "A page waiting for the engine counts as loading")

        scheduled.run()
        #expect(FakePage.made.count == 1, "Only the page still open attaches")
        let fake = try #require(FakePage.made.first)
        #expect(fake.loads == [url], "It loads what it was asked for while waiting")
        #expect(fake.profile.identifier == profileID)
        #expect(fake.view.superview === early.view)

        _ = engine.makePage(profileID: profileID)
        #expect(FakePage.made.count == 2, "Pages made once the engine is ready attach right away")
    }

    @Test func thePoolHearsThePagesEvents() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        var clicks: [LinkClick] = []
        var newTabs: [URL] = []
        pool.onLinkClick = { clicks.append($0); return true }
        pool.onOpenInNewTab = { url, _ in newTabs.append(url) }
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)

        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        #expect(fake.loads == [url])
        fake.canGoBack = true
        fake.navigate(to: URL(string: "https://example.com/next")!, title: "Next")
        #expect(pool.state(for: tab.id)?.title == "Next")
        #expect(pool.state(for: tab.id)?.canGoBack == true)

        let link = URL(string: "https://elsewhere.example/")!
        let delegate = try #require(fake.delegate)
        #expect(delegate.page(fake, shouldHandleLinkTo: link, modifiers: [.command, .shift]))
        #expect(clicks.first?.modifiers == [.command, .shift])
        delegate.page(fake, wantsToOpenURLInNewTab: link)
        #expect(newTabs == [link])
    }

    @Test func permissionRequestsReachThePool() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        pool.onPermissionRequest = { request in request.kind == .camera ? .allow : .deny }
        pool.page(for: Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial), profileID: profileID)
        let fake = try #require(FakePage.made.first)
        let delegate = try #require(fake.delegate)

        let allowed = await withCheckedContinuation { continuation in
            delegate.page(fake, requestsPermission: .camera, origin: URL(string: "https://meet.example.com")!) { continuation.resume(returning: $0) }
        }
        #expect(allowed == .allow)
        let denied = await withCheckedContinuation { continuation in
            delegate.page(fake, requestsPermission: .location, origin: URL(string: "https://meet.example.com")!) { continuation.resume(returning: $0) }
        }
        #expect(denied == .block)
        // Axo doesn't ask for origins it can't name (an extension's page): no answer, nothing kept.
        let unasked = await withCheckedContinuation { continuation in
            delegate.page(fake, requestsPermission: .notifications, origin: URL(string: "chrome-extension://abc/options.html")!) { continuation.resume(returning: $0) }
        }
        #expect(unasked == .ask)
    }

    @Test func notificationAndClipboardRequestsReachThePoolAsThemselves() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        var asked: [PermissionKind] = []
        pool.onPermissionRequest = { request in
            asked.append(request.kind)
            return .allow
        }
        pool.page(for: Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial), profileID: profileID)
        let fake = try #require(FakePage.made.first)
        let delegate = try #require(fake.delegate)
        let site = URL(string: "https://news.example.com")!

        for kind in [AXOPermissionKind.notifications, .clipboard] {
            let allowed = await withCheckedContinuation { continuation in
                delegate.page(fake, requestsPermission: kind, origin: site) { continuation.resume(returning: $0) }
            }
            #expect(allowed == .allow)
        }
        // A kind from a newer engine is refused, never taken for another.
        let unknown = await withCheckedContinuation { continuation in
            delegate.page(fake, requestsPermission: AXOPermissionKind(rawValue: 99)!, origin: site) { continuation.resume(returning: $0) }
        }
        #expect(unknown == .ask, "No answer, so nothing lasting")
        #expect(asked == [.notifications, .clipboard])
    }

    @Test func lastingAnswersReachAProfileOnceItsInUse() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let news = PageOrigin(scheme: "https", host: "news.example.com")
        engine.setLastingPermission(.notifications, origin: news, decision: .allow, profileID: profileID)
        engine.start()
        scheduled.run()
        engine.setLastingPermission(.clipboard, origin: news, decision: .deny, profileID: profileID)
        engine.setLastingPermission(.camera, origin: news, decision: .allow, profileID: profileID)
        #expect(FakeProfile.made[profileID] == nil, "A profile nothing uses isn't loaded for its answers")

        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        let given = profile.permissionSettings.map { "\($0.kind.rawValue) \($0.origin.absoluteString) \($0.setting.rawValue)" }
        #expect(Set(given) == [
            "\(AXOPermissionKind.notifications.rawValue) https://news.example.com \(AXOPermissionSetting.allow.rawValue)",
            "\(AXOPermissionKind.clipboard.rawValue) https://news.example.com \(AXOPermissionSetting.block.rawValue)",
        ], "Not the camera, which is asked about each time")

        engine.setLastingPermission(.notifications, origin: news, decision: nil, profileID: profileID)
        #expect(profile.permissionSettings.last?.setting == .ask, "Cleared at once for a profile in use")
    }

    /// Website Permissions' defaults (#133) reach Chrome once the profile is in use, only for
    /// the kinds Chrome keeps; a cleared default is Ask.
    @Test func defaultsReachAProfileOnceItsInUse() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        engine.setDefaultPermission(.notifications, decision: .deny, profileID: profileID)
        engine.setDefaultPermission(.camera, decision: .deny, profileID: profileID)
        #expect(FakeProfile.made[profileID] == nil, "A profile nothing uses isn't loaded for its defaults")

        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        #expect(profile.defaultPermissionSettings.map(\.kind) == [.notifications], "Not the camera, which Axo answers")
        #expect(profile.defaultPermissionSettings.first?.setting == .block)
        engine.setDefaultPermission(.clipboard, decision: .allow, profileID: profileID)
        engine.setDefaultPermission(.notifications, decision: nil, profileID: profileID)
        #expect(profile.defaultPermissionSettings.suffix(2).map(\.kind) == [.clipboard, .notifications])
        #expect(profile.defaultPermissionSettings.suffix(2).map(\.setting) == [.allow, .ask])
    }

    /// Stopping a page's capture asks Chrome for the camera, microphone, and location, never
    /// the screen.
    @Test func stoppingCaptureNamesTheDevices() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let page = engine.makePage(profileID: profileID)
        let fake = try #require(FakePage.made.last)
        page.stopCapture([.camera, .screen])
        page.stopCapture([.screen])
        page.stopCapture([.microphone, .location])
        #expect(fake.stopCaptureRequests == [.camera, [.microphone, .location]], "The screen alone asks nothing")
    }

    @Test func replacingLastingAnswersClearsChromesOwnFirst() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let news = PageOrigin(scheme: "https", host: "news.example.com")
        let local = PageOrigin(scheme: "http", host: "::1", port: 8000)
        engine.start()
        scheduled.run()
        engine.replaceLastingPermissions([LastingPermission(kind: .notifications, origin: news, decision: .deny)], profileID: profileID)
        #expect(FakeProfile.made[profileID] == nil, "Not loaded for it")

        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        #expect(profile.lastingPermissionClears == 1, "Chrome's own answers go first")
        #expect(profile.permissionSettings.map(\.setting) == [.block])

        engine.replaceLastingPermissions([LastingPermission(kind: .clipboard, origin: local, decision: .allow)], profileID: profileID)
        #expect(profile.lastingPermissionClears == 2)
        #expect(profile.permissionSettings.map { $0.origin.absoluteString } == ["http://[::1]:8000"], "An IPv6 site keeps its brackets")
    }

    @Test func aPageAskingToBeShownReachesThePool() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        var asked: [Tab.ID] = []
        pool.onPageWantsToBeShown = { asked.append($0) }

        try #require(fake.delegate).pageWantsToBeShown?(fake)
        #expect(asked == [tab.id])
    }

    @Test func soundAndDevicesReachTheTabAndMutingReachesThePage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        fake.simulateMedia(isPlayingAudio: true)
        #expect(pool.state(for: tab.id)?.media.isPlayingAudio == true)
        fake.simulateMedia(capture: [.camera, .microphone, .screen, .location])
        #expect(pool.state(for: tab.id)?.media.capture == [.camera, .microphone, .screen, .location])

        pool.setMuted(true, tabID: tab.id)
        #expect(fake.audioMuted)
        #expect(pool.state(for: tab.id)?.media.isMuted == true)
        pool.setMuted(false, tabID: tab.id)
        #expect(!fake.audioMuted)
    }

    @Test func crashedAndHungPagesReachTheTabAndWaitReachesThePage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        let page = pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        fake.simulateProblem(.crashed, crashErrorCode: 11)
        #expect(pool.state(for: tab.id)?.problem == .crashed(errorCode: 11))
        fake.simulateProblem(.outOfMemory)
        #expect(pool.state(for: tab.id)?.problem == .outOfMemory)
        fake.simulateProblem(.unresponsive)
        #expect(pool.state(for: tab.id)?.problem == .unresponsive)
        page.waitForResponse()
        #expect(fake.waitsForResponse == 1)
        fake.simulateProblem(.none)
        #expect(pool.state(for: tab.id)?.problem == nil)
    }

    @Test func connectionSecurityAndCertificatesReachTheTab() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        fake.url = URL(string: "https://bank.example/")!
        fake.simulateSecurity(.broken, certificates: [Self.testCertificate], certificateHasError: true)
        #expect(pool.state(for: tab.id)?.security
                == PageSecurity(level: .broken, certificates: [Self.testCertificate], hasCertificateError: true))
        fake.simulateSecurity(.broken, certificates: [Self.testCertificate])
        #expect(pool.state(for: tab.id)?.security.hasCertificateError == false, "Broken for http content only")
        fake.simulateSecurity(.secure, certificates: [Self.testCertificate])
        #expect(pool.state(for: tab.id)?.security.level == .secure)
        fake.simulateSecurity(.notSecure)
        #expect(pool.state(for: tab.id)?.security == PageSecurity(level: .notSecure))
        // A page with nothing to show passes on no certificates, whatever the engine sent.
        fake.simulateSecurity(.none, certificates: [Self.testCertificate])
        #expect(pool.state(for: tab.id)?.security == PageSecurity())
        // Chrome calls a data: page not secure; it isn't on the web, so there's nothing to show.
        fake.url = URL(string: "data:text/html,hi")!
        fake.simulateSecurity(.notSecure)
        #expect(pool.state(for: tab.id)?.security == PageSecurity())
    }

    /// A self-signed certificate ("Axo Test Site", public part only), as the engine would hand
    /// over.
    static let testCertificate: SecCertificate = {
        SecCertificateCreateWithData(nil, Data(base64Encoded: "MIICEzCCAboCCQCJOpEx6U6H7jAKBggqhkjOPQQDAjAYMRYwFAYDVQQDDA1BeG8gVGVzdCBTaXRlMB4XDTI2MTExODAyMzIxMVoXDTM2MTExNTAyMzIxMVowGDEWMBQGA1UEAwwNQXhvIFRlc3QgU2l0ZTCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAAT9+4dE6Yfj0gxd8/wqgrDUOHrwbWhDvwE2UiibJLPfgp6Rorhum031EXSCQp/yIlb7835UO07p7/+kRsy+rQtoMAoGCCqGSM49BAMCA0cAMEQCIF8Hk+L/Sids5JlGL6c54bjHTjYqasQ9TITWrSzxpBkQAiB/1RjL/zhUspx0xMo7Rk2YkBuqTY1mMCuLiHiFF+lpzw==")! as CFData)!
    }()

    @Test func errorPagesAndWarningsReachTheTabAndItsAnswersReachThePage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        let page = pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        let failed = URL(string: "https://shop.example/")!
        fake.simulateLoadError(code: -105, name: "ERR_NAME_NOT_RESOLVED", url: failed)
        #expect(pool.state(for: tab.id)?.loadError == PageLoadError(kind: .serverNotFound, code: "ERR_NAME_NOT_RESOLVED", url: failed))
        #expect(pool.state(for: tab.id)?.warning == nil)

        fake.simulateWarning(.certificate, allowsVisiting: true, name: "ERR_CERT_AUTHORITY_INVALID", url: failed)
        #expect(pool.state(for: tab.id)?.loadError == nil, "A warning isn't a failed load")
        #expect(pool.state(for: tab.id)?.warning
                == PageWarning(kind: .certificate, url: failed, code: "ERR_CERT_AUTHORITY_INVALID", allowsVisiting: true))
        page.visitDespiteWarning()
        page.leaveWarning()
        #expect(fake.warningActions == ["visit", "leave"])

        fake.simulateWarning(.deceptiveSite, allowsVisiting: true, name: nil, url: failed)
        #expect(pool.state(for: tab.id)?.warning?.kind == .deceptiveSite)
        fake.simulateLoadError(code: 0, name: nil, url: nil)
        #expect(pool.state(for: tab.id)?.warning == nil)
        #expect(pool.state(for: tab.id)?.loadError == nil)
    }

    @Test func aPagesFilePickerReachesThePoolAsARequest() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        var requests: [FileSelectionRequest] = []
        let chosen = URL(filePath: "/tmp/notes.txt")
        pool.onFileSelection = { requests.append($0); return [chosen] }
        let delegate = try #require(fake.delegate)

        let answer: [URL]? = await withCheckedContinuation { continuation in
            delegate.page?(
                fake, showsFilePanel: .save, title: "From the page", suggestedName: "notes.txt",
                directory: URL(filePath: "/tmp", directoryHint: .isDirectory), extensions: ["txt"]
            ) { continuation.resume(returning: $0) }
        }
        #expect(answer == [chosen])
        let request = try #require(requests.first)
        #expect(request.tabID == tab.id)
        #expect(request.kind == .save)
        #expect(request.suggestedName == "notes.txt")
        #expect(request.directory?.path == "/tmp")
        #expect(request.allowedExtensions == ["txt"])
    }

    @Test func aPagesFileAccessQuestionsAndDismissedPanelsReachThePool() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        let delegate = try #require(fake.delegate)
        var requests: [FileAccessRequest] = []
        var dismissed: [Tab.ID] = []
        var answer: Bool? = true
        pool.onFileAccess = { requests.append($0); return answer }
        pool.onFileSelectionDismissed = { dismissed.append($0) }
        let ask = { (kind: AXOFileAccessKind, url: URL?, origin: URL) async -> AXOFileAccessAnswer in
            await withCheckedContinuation { continuation in
                delegate.page?(fake, asksAboutFileAccess: kind, url: url, isDirectory: true, origin: origin) {
                    continuation.resume(returning: $0)
                }
            }
        }

        let site = URL(string: "https://editor.example.com")!
        #expect(await ask(.viewAndEdit, URL(filePath: "/tmp/Photos", directoryHint: .isDirectory), site) == .yes)
        #expect(await ask(.dangerousFile, nil, site) == .yes)
        #expect(requests.map(\.kind) == [.viewAndEdit, .dangerousFile])
        #expect(requests.first?.name == "Photos")
        #expect(requests.first?.origin == PageOrigin(scheme: "https", host: "editor.example.com"))
        #expect(requests.allSatisfy { $0.tabID == tab.id })

        #expect(await ask(.view, nil, URL(string: "about:blank")!) == .none, "No site to name: no answer, so nothing is recorded")
        #expect(requests.count == 2)
        answer = false
        #expect(await ask(.edit, nil, site) == .no)
        answer = nil
        #expect(await ask(.edit, nil, site) == .none, "A question that went away unanswered")

        delegate.pageDismissesFilePanel?(fake)
        #expect(dismissed == [tab.id])
    }

    @Test func aPagesLinkToAnotherAppReachesThePool() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        var links: [ExternalLinkRequest] = []
        pool.onExternalLink = { links.append($0) }

        try #require(fake.delegate).page?(fake, opensExternalURL: URL(string: "mailto:a@example.com")!, origin: URL(string: "https://example.com/"), userGesture: true)
        try #require(fake.delegate).page?(fake, opensExternalURL: URL(string: "zoommtg:join")!, origin: nil, userGesture: false)
        #expect(links == [
            ExternalLinkRequest(tabID: tab.id, url: URL(string: "mailto:a@example.com")!, origin: PageOrigin(scheme: "https", host: "example.com"), userGesture: true),
            ExternalLinkRequest(tabID: tab.id, url: URL(string: "zoommtg:join")!, origin: nil, userGesture: false),
        ])
    }

    @Test func fileKindsMatchTheEngines() {
        #expect(FilePanel.Kind(.openFile) == .openFile)
        #expect(FilePanel.Kind(.openFiles) == .openFiles)
        #expect(FilePanel.Kind(.folder) == .folder)
        #expect(FilePanel.Kind(.save) == .save)
        #expect(FileAccessRequest.Kind(.view) == .view)
        #expect(FileAccessRequest.Kind(.edit) == .edit)
        #expect(FileAccessRequest.Kind(.viewAndEdit) == .viewAndEdit)
        #expect(FileAccessRequest.Kind(.restricted) == .restricted)
        #expect(FileAccessRequest.Kind(.dangerousFile) == .dangerousFile)
        #expect(FileAccessRequest.Kind(AXOFileAccessKind(rawValue: 99)!) == nil, "A newer engine's question has no answer")
        #expect(FilePanel.Kind(AXOFilePanelKind(rawValue: 99)!) == nil, "A newer engine's panel is cancelled")
    }

    @Test func downloadsReportToThePoolsList() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine, downloads: DownloadManager(directory: directory))
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        let download = FakeDownload(sourceURL: URL(string: "https://example.com/report.pdf"))

        fake.delegate?.page(fake, didStart: download)
        let item = try #require(pool.downloads.items.first)
        #expect(item.sourceTabID == tab.id)
        let destination = try #require(download.observer?.download(download, destinationForSuggestedFilename: "report.pdf", expectedLength: 10))
        #expect(destination.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)

        let second = FakeDownload(sourceURL: nil)
        fake.delegate?.page(fake, didStart: second)
        pool.downloads.cancel(try #require(pool.downloads.items.first))
        #expect(second.isCancelled, "Cancelling in Axo cancels Chromium's download")

        // A download outlives its tab: the engine holds its observer weakly, so Axo must keep it.
        pool.discard(tab.id)
        download.observer?.download(download, didReceiveBytes: 5, ofTotal: 10)
        #expect(item.fractionCompleted == 0.5, "Progress still arrives after the tab closed")
        download.observer?.download(download, didFailWithMessage: "The network went away.")
        #expect(item.state == .failed("The network went away."))
        #expect(download.observer == nil, "The observer goes once the download ends")
    }

    @Test func downloadsAxoStartsGoToTheEnginesPage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine, downloads: DownloadManager(directory: directory))
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        let file = URL(string: "https://example.com/report.pdf")!

        pool.startDownload(file, in: tab.id)
        #expect(fake.startedDownloads == [file])

        // The page menu's Download Linked File and Download Image download through the menu.
        let engineMenu = FakeAXOContextMenu()
        ChromiumContextMenu(engineMenu).download(file)
        #expect(engineMenu.downloads == [file])
    }

    @Test func downloadsWithoutATabShowInThePoolsList() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine, downloads: DownloadManager(directory: directory))
        pool.page(for: Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial), profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        // An extension's background download: the engine reports it to the profile, not a page.
        let download = FakeDownload(sourceURL: URL(string: "https://example.com/export.csv"))

        let handler = try #require(profile.onDownload)
        handler(download)
        let item = try #require(pool.downloads.items.first)
        #expect(item.sourceTabID == nil)
        let destination = try #require(download.observer?.download(download, destinationForSuggestedFilename: "export.csv", expectedLength: 3))
        #expect(destination.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
        download.observer?.download(download, didFailWithMessage: "The connection failed.")
        #expect(item.state == .failed("The connection failed."))
        #expect(download.observer == nil, "The observer goes once the download ends")

        let second = FakeDownload(sourceURL: nil)
        handler(second)
        pool.downloads.cancel(try #require(pool.downloads.items.first))
        #expect(second.isCancelled, "Cancelling in Axo cancels Chromium's download")
    }

    @Test func downloadsFolderReachesTheEngine() {
        let scheduled = Scheduled()
        let folder = URL(fileURLWithPath: "/tmp/AxoChromiumTests-downloads", isDirectory: true)
        let engine = ChromiumEngine(classes: FakeEngine.classes, userDataDirectory: directory, downloadsFolder: folder) {
            scheduled.blocks.append($0)
        }
        engine.start()
        scheduled.run()
        #expect(FakeAXOEngine.configurations.first?.downloadsFolder == folder)
    }

    @Test func hibernatedPagesAreDiscardedAndWakeInPlace() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let first = try #require(FakePage.made.first)

        #expect(await pool.hibernate(tab.id))
        #expect(first.isDiscarded, "Discarded as Chrome discards tabs, keeping its history")
        #expect(!first.isClosed)
        pool.setWindowTabs([tab.id], selected: nil, profileID: profileID)
        #expect(FakeWindow.made.last?.pages.first === first, "Still in the engine's window, for extensions")

        pool.page(for: tab, profileID: profileID)
        #expect(FakePage.made.count == 1, "Woken in place")
        #expect(first.discardedLoads == 1)
        #expect(first.loads == [url], "Not loaded from the tab's URL again")
    }

    // MARK: Windows

    @Test func windowListsSentBeforeTheEngineIsReadyApplyOnceItIs() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        let first = engine.makePage(profileID: profileID), second = engine.makePage(profileID: profileID)
        engine.setWindowPages([second, first], active: first, profileID: profileID)
        #expect(FakeWindow.made.isEmpty)

        scheduled.run()
        let window = try #require(FakeWindow.made.first)
        #expect(window.profile.identifier == profileID)
        let pages = FakePage.made
        #expect(window.pages.map { ObjectIdentifier($0) } == [pages[1], pages[0]].map { ObjectIdentifier($0) })
        #expect(window.activePage === pages[0])

        engine.setWindowPages([first], active: nil, profileID: profileID)
        #expect(FakeWindow.made.count == 1, "One window per profile")
        #expect(window.pages.map { ObjectIdentifier($0) } == [ObjectIdentifier(pages[0])])
    }

    @Test func tabsChromeOpensClosesAndSelectsReachThePool() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        pool.setWindowTabs([tab.id], selected: tab.id, profileID: profileID)
        let window = try #require(FakeWindow.made.first)
        var opened: [EngineOpenedPage] = []
        var closed: [Tab.ID] = [], activated: [Tab.ID] = []
        pool.onEngineOpenedPage = { opened.append($0) }
        pool.onEngineClosedTab = { closed.append($0) }
        pool.onEngineActivatedTab = { activated.append($0) }

        // An extension opens a tab: Chrome made its page, and Axo adopts it.
        let chromePage = FakePage(profile: FakeProfile.made[profileID]!)
        chromePage.url = URL(string: "https://example.com/opened")
        window.delegate?.window(window, didOpen: chromePage, at: 1)
        let event = try #require(opened.first)
        #expect(event.after == tab.id)
        #expect(event.profileID == profileID)
        let adopted = Tab(id: event.tabID, spaceID: tab.spaceID, url: chromePage.url!, sortKey: SortKey.initial)
        pool.adopt(event.page, as: adopted, profileID: profileID)
        #expect(pool.livePage(for: adopted.id)?.view.subviews.first === chromePage.view, "Its view is the page Chrome made")

        window.delegate?.window(window, didActivate: chromePage)
        #expect(activated == [adopted.id])

        window.delegate?.window(window, didClose: chromePage)
        #expect(closed == [adopted.id])
        #expect(!chromePage.isClosed, "Chrome already closed it")
    }

    // MARK: Extensions

    @Test func extensionsAndButtonsComeFromTheProfile() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let page = engine.makePage(profileID: profileID)
        #expect(engine.extensions(profileID: profileID).isEmpty, "Nothing before the engine is ready")
        #expect(engine.toolbarButtons(profileID: profileID, page: page).isEmpty)

        engine.start()
        scheduled.run()
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensions = [FakeExtension(identifier: "abc", name: "Blocker", isEnabled: false)]
        profile.actions = [FakeExtensionAction(extensionIdentifier: "abc", title: "Blocker", badgeText: "3")]

        #expect(engine.extensions(profileID: profileID) == [ChromiumExtension(id: "abc", name: "Blocker", version: "1.0", isEnabled: false, isUnpacked: true)])
        let button = try #require(engine.toolbarButtons(profileID: profileID, page: page).first)
        #expect(button.extensionID == "abc" && button.title == "Blocker" && button.badge == "3" && button.hasPopup)

        engine.setExtension("abc", enabled: true, profileID: profileID)
        engine.uninstallExtension("abc", profileID: profileID)
        #expect(profile.enabledChanges.map(\.0) == ["abc"] && profile.enabledChanges.map(\.1) == [true])
        #expect(profile.uninstalled == ["abc"])

        // An update waiting for new permissions, and Chrome's other reasons (#130).
        profile.extensions = [
            FakeExtension(identifier: "upd", name: "Updated", isEnabled: false, disableReasons: [.newPermissions, .byPerson],
                          addedAPIPermissions: ["bookmarks"], addedHostPermissions: ["https://*.example.com/*"]),
            FakeExtension(identifier: "bad", name: "Damaged", isEnabled: false, disableReasons: .other),
            FakeExtension(identifier: "off", name: "Off", isEnabled: false, disableReasons: .byPerson),
        ]
        let listed = Dictionary(uniqueKeysWithValues: engine.extensions(profileID: profileID).map { ($0.id, $0) })
        #expect(listed["upd"]?.newPermissions == ChromiumPermissionRequest(apis: ["bookmarks"], hosts: ["https://*.example.com/*"]))
        #expect(listed["upd"]?.isOffForOtherReason == false)
        #expect(listed["bad"]?.newPermissions == nil && listed["bad"]?.isOffForOtherReason == true)
        #expect(listed["off"]?.newPermissions == nil && listed["off"]?.isOffForOtherReason == false)
        let request = try #require(listed["upd"]?.newPermissions)
        #expect(engine.approveNewPermissions(forExtension: "upd", request: request, profileID: profileID))
        #expect(profile.approvedPermissions == ["upd"])
        #expect(profile.approvedRequests.first?.apis == ["bookmarks"] && profile.approvedRequests.first?.hosts == ["https://*.example.com/*"])
        profile.approvalSucceeds = false
        #expect(!engine.approveNewPermissions(forExtension: "upd", request: request, profileID: profileID), "The engine's refusal comes back")
    }

    @Test func clickingAButtonReturnsItsPopup() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let page = engine.makePage(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        let fakePopup = FakeExtensionPopup(extensionIdentifier: "abc")
        profile.nextPopup = fakePopup

        let popup = try #require(await engine.performExtensionAction("abc", profileID: profileID, page: page))
        let performed = try #require(profile.performed.first)
        #expect(performed.extensionID == "abc")
        #expect(performed.page === FakePage.made.first)
        #expect(performed.window === FakeWindow.made.first, "Against the profile's engine window")
        #expect(popup.view === fakePopup.view)

        var sizes: [NSSize] = []
        var closed = false
        var loaded = false
        popup.onResize = { sizes.append($0) }
        popup.onClose = { closed = true }
        popup.onLoad = { loaded = true }
        fakePopup.onResize?(NSSize(width: 220, height: 120))
        fakePopup.onLoad?()
        fakePopup.onClose?()
        #expect(sizes == [NSSize(width: 220, height: 120)])
        #expect(loaded)
        #expect(closed)
        popup.focus()
        #expect(fakePopup.focusCount == 1, "Focusing reaches the engine")
        popup.inspect()
        #expect(fakePopup.inspectCount == 1, "Inspecting reaches the engine")
        popup.close()
        #expect(fakePopup.isClosed)

        profile.nextPopup = nil
        #expect(await engine.performExtensionAction("abc", profileID: profileID, page: page) == nil, "No popup: the extension handled the click")
    }

    @Test func extensionChangesAreReportedPerProfile() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        var changed: [Profile.ID] = []
        engine.onExtensionsChange = { changed.append($0) }
        _ = engine.extensions(profileID: profileID)

        FakeProfile.made[profileID]?.onExtensionsChange?()
        #expect(changed == [profileID])
    }

    @Test func bookmarksGoToTheEngineAndExtensionsChangesComeBack() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let space = UUID(), mail = UUID(), folder = UUID()
        let tree = BookmarkTree(
            bar: [BookmarkItem(id: mail, title: "Mail", url: url)],
            other: [BookmarkItem(id: space, title: "Home", children: [BookmarkItem(id: folder, title: "Team")])]
        )
        engine.setBookmarks(tree, profileID: profileID)
        engine.start()
        scheduled.run()
        engine.setBookmarks(tree, profileID: profileID)
        #expect(FakeProfile.made[profileID] == nil, "A profile nothing uses isn't loaded for its bookmarks")

        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        #expect(profile.bookmarkSetCount == 1, "Its bookmarks arrive once it's in use")
        engine.setBookmarks(tree, profileID: profileID)
        #expect(profile.bookmarkSetCount == 2)
        #expect(profile.bookmarkBar.map(\.identifier) == [mail.uuidString.lowercased()])
        #expect(profile.bookmarkBar.first?.url == url)
        #expect(profile.otherBookmarks.first?.title == "Home")
        #expect(profile.otherBookmarks.first?.children.first?.url == nil, "A folder")

        var changes: [BookmarkChange] = []
        engine.onBookmarkChange = { change, id in
            #expect(id == profileID)
            changes.append(change)
        }
        let made = UUID()
        profile.onBookmarkChange?(FakeBookmarkChange(kind: .created, identifier: made.uuidString.lowercased(), parentIdentifier: folder.uuidString, index: 2, title: "Wiki", url: url))
        profile.onBookmarkChange?(FakeBookmarkChange(kind: .moved, identifier: mail.uuidString, parentRoot: .bar, index: 1))
        profile.onBookmarkChange?(FakeBookmarkChange(kind: .removed, identifier: space.uuidString, parentRoot: .other))
        profile.onBookmarkChange?(FakeBookmarkChange(kind: .removed, identifier: "not-a-uuid", parentRoot: .other))
        #expect(changes == [
            BookmarkChange(kind: .created, id: made, place: .inside(folder), index: 2, title: "Wiki", url: url),
            BookmarkChange(kind: .moved, id: mail, place: .bar, index: 1, title: "", url: nil),
            BookmarkChange(kind: .removed, id: space, place: .other, index: 0, title: "", url: nil),
        ], "Changes that name nothing Axo could have are dropped")
    }

    @Test func historyChangesComeBackFromTheEngine() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        var changes: [ChromiumHistoryChange] = []
        engine.onHistoryChange = { change, id in
            #expect(id == profileID)
            changes.append(change)
        }
        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        let date = Date(timeIntervalSince1970: 1_000)
        profile.onHistoryChange?(FakeHistoryChange(kind: .visited, urls: [url], title: "Added", date: date))
        profile.onHistoryChange?(FakeHistoryChange(kind: .deleted, urls: [url]))
        profile.onHistoryChange?(FakeHistoryChange(kind: .deletedAll))
        profile.onHistoryChange?(FakeHistoryChange(kind: .deleted, urls: [url], date: date, endDate: date.addingTimeInterval(60)))
        #expect(changes == [
            .visited(url, title: "Added", at: date), .deleted([url], in: nil), .deletedAll,
            .deleted([url], in: date...date.addingTimeInterval(60)),
        ])
    }

    @Test func inspectingAnExtensionsBackgroundAsksTheProfile() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        #expect(!engine.inspectExtensionBackground("abc", profileID: profileID), "Not before the engine is ready")
        engine.start()
        scheduled.run()
        _ = engine.makePage(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensionsWithBackgrounds = ["abc"]
        #expect(engine.inspectExtensionBackground("abc", profileID: profileID))
        #expect(!engine.inspectExtensionBackground("theme", profileID: profileID), "One without a background says so")
        #expect(profile.inspectedBackgrounds == ["abc", "theme"])
    }

    @Test func devToolsWindowsReachTheAppOnlyWhenItShowsThem() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        _ = engine.makePage(profileID: profileID)
        let without = try #require(FakeProfile.made[profileID])
        #expect(without.onDevToolsWindowOpen == nil, "Without a handler, the engine keeps DevTools docked")

        let otherProfile = UUID()
        var openedWindow: ChromiumDevToolsWindow?
        var openedProfile: Profile.ID?
        engine.onDevToolsWindowOpen = { window, profileID in
            openedWindow = window
            openedProfile = profileID
        }
        _ = engine.makePage(profileID: otherProfile)
        let profile = try #require(FakeProfile.made[otherProfile])
        let fake = FakeDevToolsWindow()
        let open = try #require(profile.onDevToolsWindowOpen)
        open(fake)
        let window = try #require(openedWindow)
        #expect(openedProfile == otherProfile)
        #expect(window.view === fake.view)
        #expect(window.title == fake.title)
        var closed = false
        window.onClose = { closed = true }
        fake.onClose?()
        #expect(closed)
        window.close()
        #expect(fake.isClosed)

        // Setting the handler after a profile is in use gives it one; clearing it takes it away.
        engine.onDevToolsWindowOpen = { _, _ in }
        #expect(without.onDevToolsWindowOpen != nil, "Profiles already in use get the handler too")
        let handler = try #require(profile.onDevToolsWindowOpen)
        engine.onDevToolsWindowOpen = nil
        #expect(profile.onDevToolsWindowOpen == nil && without.onDevToolsWindowOpen == nil)
        // A window that opens through a handler the app dropped meanwhile closes.
        let late = FakeDevToolsWindow()
        handler(late)
        #expect(late.isClosed)
    }

    @Test func threeFingerSwipesGoBackAndForward() throws {
        #expect(ChromiumPage.swipeNavigation(deltaX: 1) == .back, "Toward the right, as Chrome maps it")
        #expect(ChromiumPage.swipeNavigation(deltaX: -1) == .forward)
        #expect(ChromiumPage.swipeNavigation(deltaX: 0) == nil, "Up or down")

        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        let page = try #require(pool.page(for: tab, profileID: profileID) as? ChromiumPage)
        let fake = try #require(FakePage.made.first)

        page.swiped(deltaX: 1)
        page.swiped(deltaX: -1)
        #expect(fake.backs == 0 && fake.forwards == 0, "Nowhere to go yet")
        fake.canGoBack = true
        fake.canGoForward = true
        page.swiped(deltaX: 1)
        page.swiped(deltaX: -1)
        page.swiped(deltaX: 0)
        #expect(fake.backs == 1 && fake.forwards == 1)
    }

    @Test func historyMenusReadAndJumpThroughThePagesHistory() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        let page = try #require(pool.page(for: tab, profileID: profileID) as? ChromiumPage)
        let fake = try #require(FakePage.made.first)
        let one = try #require(URL(string: "https://one.example/"))
        let two = try #require(URL(string: "https://two.example/"))
        let three = try #require(URL(string: "https://three.example/"))
        fake.backHistory = [["title": "Two", "url": two], ["title": "", "url": one], ["title": "No address"]]
        fake.forwardHistory = [["title": "Three", "url": three]]

        #expect(page.backHistory == [HistoryEntry(title: "Two", url: two), HistoryEntry(title: "", url: one),
                                     HistoryEntry(title: "No address", url: URL(string: "about:blank")!)],
                "Nearest first, every entry kept so each one's place is its offset")
        #expect(page.forwardHistory == [HistoryEntry(title: "Three", url: three)])
        #expect(pool.backHistory(for: tab.id) == page.backHistory)
        pool.goToHistoryOffset(-2, in: tab.id)
        pool.goToHistoryOffset(1, in: tab.id)
        #expect(fake.historyOffsets == [-2, 1])
    }

    @Test func devToolsDocksInThePagesViewBesideThePage() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        let page = pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        page.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        #expect(fake.view.frame == page.view.bounds, "Without DevTools, the page fills its view")

        #expect(page.toggleDevTools(), "Chromium has its own DevTools")
        #expect(page.showDevToolsConsole())
        #expect(fake.devToolsToggles == 1 && fake.consoleShows == 1, "Both reach the engine's page")

        // DevTools opens: it fills the view, below the page, which goes where DevTools puts it.
        let devTools = NSView()
        fake.devToolsView = devTools
        fake.devToolsPageWidth = 600
        try #require(fake.delegate).pageDevToolsDidChange?(fake)
        #expect(fake.devToolsLayoutBounds.last == page.view.bounds, "Asks for the page's place in the whole view")
        #expect(devTools.superview === page.view)
        #expect(devTools.frame == page.view.bounds)
        #expect(page.view.subviews.firstIndex(of: devTools)! < page.view.subviews.firstIndex(of: fake.view)!,
                "DevTools is below the page")
        #expect(fake.view.frame == NSRect(x: 0, y: 0, width: 600, height: 700))
        #expect(fake.view.autoresizingMask == [], "DevTools places the page, not autoresizing")

        // The person drags DevTools' divider, then the window resizes.
        fake.devToolsPageWidth = 500
        fake.delegate?.pageDevToolsDidChange?(fake)
        #expect(fake.view.frame.width == 500)
        fake.devToolsPageWidth = 700
        page.view.setFrameSize(NSSize(width: 1200, height: 800))
        #expect(fake.devToolsLayoutBounds.last == NSRect(x: 0, y: 0, width: 1200, height: 800))
        #expect(fake.view.frame == NSRect(x: 0, y: 0, width: 700, height: 800), "Laid out again as the view resizes")
        #expect(devTools.frame.size == NSSize(width: 1200, height: 800))

        // DevTools closes: the page fills the view again.
        fake.devToolsView = nil
        fake.delegate?.pageDevToolsDidChange?(fake)
        #expect(devTools.superview == nil)
        #expect(fake.view.frame == page.view.bounds)
        #expect(fake.view.autoresizingMask == [.width, .height])

        // Undocked: Chrome moves DevTools' view into its own window. The page doesn't take it back
        // while it's there.
        fake.devToolsView = devTools
        fake.delegate?.pageDevToolsDidChange?(fake)
        let undockedWindow = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        undockedWindow.addSubview(devTools)
        devTools.frame = undockedWindow.bounds
        fake.devToolsView = nil
        fake.delegate?.pageDevToolsDidChange?(fake)
        #expect(devTools.superview === undockedWindow, "Left in DevTools' own window")
        #expect(fake.view.frame == page.view.bounds)
        // Docked again: Chrome reuses the same view, still sized for the window it left.
        fake.devToolsView = devTools
        fake.devToolsPageWidth = 500
        fake.delegate?.pageDevToolsDidChange?(fake)
        #expect(devTools.superview === page.view, "Taken back from the window it left")
        #expect(devTools.frame == page.view.bounds, "Sized for the page's view again")
        #expect(fake.view.frame.width == 500)

        // Closing the tab takes open DevTools with it.
        fake.devToolsView = devTools
        fake.delegate?.pageDevToolsDidChange?(fake)
        page.close()
        #expect(devTools.superview == nil)
    }

    @Test func pagesAPageOpensArriveConnectedAndFullScreenAndHoveredLinksPassThrough() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        var opened: [OpenedPage] = []
        pool.onPageOpened = { page, source in
            #expect(source == tab.id)
            opened.append(page)
        }
        var fullscreen: [Bool] = []
        pool.onPageFullscreen = { _, on in fullscreen.append(on) }

        let chromePage = FakePage(profile: FakeProfile.made[profileID]!)
        let target = URL(string: "https://accounts.example.com/")!
        try #require(fake.delegate).page?(fake, didOpen: chromePage, url: target, popup: true, size: NSSize(width: 400, height: 500), inBackground: false)
        let event = try #require(opened.first)
        #expect(event.url == target)
        #expect(event.kind == .popup(size: CGSize(width: 400, height: 500)))
        #expect(event.page.view.subviews.first === chromePage.view, "The page Chromium made, with its opener")

        try #require(fake.delegate).page?(fake, setsFullscreen: true)
        #expect(fullscreen == [true])
        pool.exitFullscreen(tab.id)
        #expect(fake.exitedFullscreen == 1)

        // The link under the pointer reaches the tab's state, for the status label.
        let link = URL(string: "https://example.com/axolotl")!
        try #require(fake.delegate).page?(fake, hoversLinkTo: link)
        #expect(pool.state(for: tab.id)?.hoveredLink == link)
        try #require(fake.delegate).page?(fake, hoversLinkTo: nil)
        #expect(pool.state(for: tab.id)?.hoveredLink == nil)
    }

    @Test func findGoesToTheEnginesPage() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        #expect(await pool.find("axolotl", in: tab.id, backwards: true))
        fake.findResult = false
        #expect(await pool.find("platypus", in: tab.id) == false)
        #expect(fake.finds.map(\.text) == ["axolotl", "platypus"])
        #expect(fake.finds.map(\.backwards) == [true, false])

        await pool.clearFind(in: tab.id)
        #expect(fake.stoppedFinding == 1, "Chromium clears its own highlight")
    }

    @Test func hiddenTabsAreSnapshottedByTheEngineForHibernation() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        fake.snapshotImage = NSImage(size: NSSize(width: 64, height: 40), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }

        pool.beginShowing(tab.id)
        pool.endShowing(tab.id)
        // Taken as the tab is hidden, before it hibernates.
        for _ in 0..<200 where fake.snapshotWidths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.snapshotWidths == [640], "At the pool's width")
        #expect(await pool.hibernate(tab.id))
        #expect(fake.snapshotWidths == [640], "Hibernating used that snapshot")
        #expect(pool.snapshot(for: tab.id) != nil)
    }

    @Test func pageScriptsRunInTheEnginesPage() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)

        // Translation and summaries read the page's text through the engine's isolated world.
        fake.scriptResult = ["Axolotls", "live in lakes."]
        #expect(try await pool.pageTextSegments(in: tab.id, limit: 10) == ["Axolotls", "live in lakes."])
        fake.scriptResult = "Axolotls live in lakes."
        #expect(try await pool.readablePageText(in: tab.id, limit: 100) == "Axolotls live in lakes.")
        #expect(fake.scripts.map(\.world) == ["AxoPageText", "AxoPageText"])
        #expect(fake.scripts.map { $0.arguments["limit"] as? Int } == [10, 100])

        fake.scriptError = FakeEngineError()
        await #expect(throws: (any Error).self) { try await pool.readablePageText(in: tab.id) }
    }

    @Test func faviconsAreReadThroughTheEnginesPage() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let pool = WebViewPool(engine: engine)
        let tab = Tab(spaceID: UUID(), url: url, sortKey: SortKey.initial)
        pool.page(for: tab, profileID: profileID)
        let fake = try #require(FakePage.made.first)
        var icons: [Data] = []
        pool.onFaviconChange = { _, _, icon in icons.append(icon) }

        // The page declares a data: icon, so nothing is fetched from the network.
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let png = try #require(image?.representation(using: .png, properties: [:]))
        fake.scriptResult = [["data:image/png;base64,\(png.base64EncodedString())", "icon", "16x16", "image/png"]]
        fake.navigate(to: url, title: "Iconic")
        try #require(fake.delegate).pageDidFinishLoad(fake)
        for _ in 0..<200 where icons.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(icons.count == 1)
        #expect(fake.scripts.last?.world == "AxoFavicons")
    }

    @Test func profileDataGoesToTheEngine() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        _ = await engine.clearWebsiteData(for: profileID)
        #expect(FakeProfile.made.isEmpty, "Nothing to clear when the engine never runs")

        // Clearing while the engine starts waits for it.
        engine.start()
        let clearing = Task { _ = await engine.clearWebsiteData(for: profileID) }
        await Task.yield()
        scheduled.run()
        await clearing.value
        #expect(FakeProfile.made[profileID]?.clearCount == 1)
        await #expect(throws: FakeEngineError.self) { try await engine.removeWebsiteData(for: profileID) }
    }

    // MARK: Loading profiles (#57)

    /// A profile's files are read off the main thread, so its first use answers before it's there.
    @Test func aProfileLoadsOnceAndWhatWaitedForItFollows() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        var changed: [Profile.ID] = []
        engine.onExtensionsChange = { changed.append($0) }
        FakeProfile.holdsLoads = true
        engine.setBookmarks(BookmarkTree(bar: [], other: []), profileID: profileID)

        let first = engine.makePage(profileID: profileID), second = engine.makePage(profileID: profileID)
        first.load(url)
        #expect(first.isLoading)
        engine.setWindowPages([first], active: first, profileID: profileID)
        engine.setWindowPages([second, first], active: second, profileID: profileID)
        #expect(engine.extensions(profileID: profileID).isEmpty)
        let clearing = Task { _ = await engine.clearWebsiteData(for: profileID) }
        await Task.yield()
        #expect(FakeProfile.loads == [profileID], "They share one load")
        #expect(FakePage.made.isEmpty && FakeWindow.made.isEmpty && !engine.isFollowing(profileID))

        FakeProfile.finishLoads()
        await clearing.value
        #expect(FakePage.made.count == 2)
        #expect(FakePage.made.first?.loads == [url])
        let window = try #require(FakeWindow.made.first)
        #expect(window.pages.map { ObjectIdentifier($0) } == [FakePage.made[1], FakePage.made[0]].map { ObjectIdentifier($0) }, "The latest list")
        #expect(FakeProfile.made[profileID]?.clearCount == 1)
        #expect(changed == [profileID], "The toolbar asks again now that it's there")
        #expect(engine.isFollowing(profileID))
        _ = engine.makePage(profileID: profileID)
        #expect(FakePage.made.count == 3 && FakeProfile.loads.count == 1, "A loaded profile's pages attach at once")
    }

    @Test func aPageClosedWhileItsProfileLoadsNeverOpens() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        FakeProfile.holdsLoads = true
        engine.makePage(profileID: profileID).close()
        FakeProfile.finishLoads()
        #expect(FakePage.made.isEmpty)
    }

    /// Deleted while it loads: nothing brings it back, and nobody is left waiting.
    @Test func aProfileRemovedWhileItLoadsIsntUsed() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        FakeProfile.holdsLoads = true
        FakeProfile.removalError = nil
        let page = engine.makePage(profileID: profileID)
        let clearing = Task { _ = await engine.clearWebsiteData(for: profileID) }
        await Task.yield()
        try await engine.removeWebsiteData(for: profileID)
        FakeProfile.finishLoads()
        await clearing.value
        #expect(FakePage.made.isEmpty && FakeWindow.made.isEmpty)
        #expect(!engine.isFollowing(profileID))
        #expect(FakeProfile.made[profileID]?.clearCount == 0)
        #expect(page.loadError != nil, "Never blank, should the profile come back through iCloud")
        #expect(FakeProfile.removed == [profileID])
    }

    /// A profile Chromium can't load shows its pages as failed, with Try Again, rather than blank.
    @Test func aProfileThatCantLoadSaysSoAndTryAgainTriesAgain() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        FakeProfile.loadError = FakeEngineError()
        let page = engine.makePage(profileID: profileID)
        page.load(url)
        let other = engine.makePage(profileID: profileID)
        engine.setWindowPages([page, other], active: page, profileID: profileID)
        #expect(page.loadError == PageLoadError(kind: .other, code: "AXO_PROFILE_NOT_LOADED", url: url))
        #expect(!page.isLoading)
        #expect(await engine.deleteHistory(from: nil, to: nil, profileID: profileID) == false)
        await #expect(throws: ChromiumEngineError.self) { try await engine.installPackage(at: url, profileID: profileID) }
        let loads = FakeProfile.loads.count
        for _ in 0..<5 { _ = engine.extensions(profileID: profileID) }
        #expect(FakeProfile.loads.count == loads, "Redrawing the toolbar doesn't keep trying")

        page.retryFailedLoad()
        #expect(page.loadError != nil, "Still not")
        #expect(await engine.clearWebsiteData(for: profileID) == false, "Nothing was cleared")
        #expect(await engine.clearWebsiteData(forSite: url, profileID: profileID) == false)
        page.reload()
        let next = URL(string: "https://example.com/next")!
        page.load(next)
        #expect(FakeProfile.loads.count == loads + 5, "Reloading and a new address try again too")
        #expect(page.loadError?.url == next)
        FakeProfile.loadError = nil
        page.retryFailedLoad()
        #expect(page.loadError == nil)
        #expect(FakePage.made.first?.loads == [next], "It loads what it was asked to last")
        #expect(FakePage.made.first?.reloads == 0, "Once, not reloaded as well")
        #expect(other.loadError == nil && FakePage.made.count == 2, "The profile's other pages come back too")
        #expect(FakeWindow.made.first?.pages.count == 2, "Both in its window")
    }

    @Test func aProfileIsntRemovedByAnEngineThatIsntRunning() async {
        let engine = makeEngine(scheduled: Scheduled())
        FakeProfile.removalError = nil
        await #expect(throws: ChromiumEngineError.self) { try await engine.removeWebsiteData(for: profileID) }
        #expect(FakeProfile.removed.isEmpty)
    }

    /// Clearing one site (#110) hands the engine the site's address; the engine works out the site.
    @Test func aSitesDataGoesToTheEngine() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let site = URL(string: "https://news.example.com")!
        _ = await engine.clearWebsiteData(forSite: site, profileID: profileID)
        #expect(FakeProfile.made.isEmpty, "Nothing to clear when the engine never runs")

        engine.start()
        let clearing = Task { _ = await engine.clearWebsiteData(forSite: site, profileID: profileID) }
        await Task.yield()
        scheduled.run()
        await clearing.value
        #expect(FakeProfile.made[profileID]?.clearedSites == [site])
        #expect(FakeProfile.made[profileID]?.clearCount == 0, "Never the whole profile")
    }

    /// Deleting Axo's history deletes the engine's copy (#59).
    @Test func deletedHistoryGoesFromTheEnginesCopy() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let page = URL(string: "https://example.com/")!, start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(await engine.deleteHistory(of: [page], before: start, profileID: profileID) == false, "Not done by an engine that isn't running")
        engine.start()
        let deleting = Task {
            let pages = await engine.deleteHistory(of: [page], before: start, profileID: profileID)
            let range = await engine.deleteHistory(from: start, to: nil, profileID: profileID)
            return pages && range
        }
        await Task.yield()
        scheduled.run()
        #expect(await deleting.value)
        let profile = try #require(FakeProfile.made[profileID])
        #expect(profile.deletedPages == [[page]])
        #expect(profile.deletedRanges.map(\.start) == [start] && profile.deletedRanges.map(\.end) == [nil])
    }

    /// Extensions' access to a site (#110) is Chrome's, read from the profile once the engine runs.
    @Test func extensionSiteAccessComesFromTheEngine() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        let url = URL(string: "https://news.example.com/")!
        #expect(engine.extensionSiteAccess(for: url, profileID: profileID).isEmpty, "Nothing before the engine runs")
        engine.start()
        scheduled.run()
        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        profile.siteAccess = ["a": NSNumber(value: AXOExtensionSiteAccess.granted.rawValue),
                              "b": NSNumber(value: AXOExtensionSiteAccess.withheld.rawValue),
                              "c": NSNumber(value: AXOExtensionSiteAccess.none.rawValue)]
        #expect(engine.extensionSiteAccess(for: url, profileID: profileID) == ["a": .granted, "b": .withheld])
        #expect(profile.siteAccessURLs == [url])
    }

    @Test func aRemovedProfileIsNeverLoadedAgain() async throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        let tree = BookmarkTree(bar: [], other: [])
        engine.setBookmarks(tree, profileID: profileID)
        _ = engine.extensions(profileID: profileID)
        #expect(FakeProfile.made[profileID] != nil)

        FakeProfile.removalError = nil
        try await engine.removeWebsiteData(for: profileID)
        #expect(FakeProfile.removed == [profileID])

        // Late calls for the profile, such as a bookmark send already on its way.
        engine.setBookmarks(tree, profileID: profileID)
        #expect(engine.extensions(profileID: profileID).isEmpty)
        _ = await engine.clearWebsiteData(for: profileID)
        #expect(FakeProfile.made[profileID] == nil, "It isn't created again")
    }

    @Test func historyKindsAxoDoesntKnowAreIgnored() throws {
        let scheduled = Scheduled()
        let engine = makeEngine(scheduled: scheduled)
        engine.start()
        scheduled.run()
        var changes: [ChromiumHistoryChange] = []
        engine.onHistoryChange = { change, _ in changes.append(change) }
        _ = engine.extensions(profileID: profileID)
        let profile = try #require(FakeProfile.made[profileID])
        profile.onHistoryChange?(FakeHistoryChange(kind: AXOHistoryChangeKind(rawValue: 99)!, urls: [url]))
        profile.onHistoryChange?(FakeHistoryChange(kind: .visited))
        #expect(changes.isEmpty, "Never a deletion Axo didn't understand")
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}

extension FakeEngine {
    /// The fake classes as the engine's class set.
    static var classes: ChromiumEngineClasses {
        ChromiumEngineClasses(engine: FakeAXOEngine.self, configuration: FakeConfiguration.self, profile: FakeProfile.self, page: FakePage.self, window: FakeWindow.self)
    }
}
