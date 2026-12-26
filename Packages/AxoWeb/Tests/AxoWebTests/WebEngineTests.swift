import AxoCore
import Foundation
import Testing
@testable import AxoWeb
import AxoWebTestSupport

/// The pool's logic on an engine with no browser behind it, so it doesn't depend on WebKit.
@MainActor
struct WebEngineTests {
    let engine = FakeEngine()
    let clock = TestClock()
    let pool: WebViewPool
    let profileID = UUID()
    let url = URL(string: "https://example.com/start")!

    init() {
        pool = WebViewPool.withFakeEngine(engine, clock: clock)
    }

    private func livePage(for tab: Tab) throws -> FakePage {
        try #require(pool.livePage(for: tab.id) as? FakePage)
    }

    // MARK: Pages

    @Test func aTabGetsOnePageThatLoadsItsURL() throws {
        let tab = Tab.testTab(url: url)
        #expect(pool.livePage(for: tab.id) == nil)

        let first = pool.page(for: tab, profileID: profileID)
        let second = pool.page(for: tab, profileID: profileID)

        #expect(first === second)
        #expect(engine.pages.count == 1)
        let page = try livePage(for: tab)
        #expect(page.profileID == profileID)
        #expect(page.loads == [url])
        #expect(page.delegate != nil, "The pool listens to its pages")
    }

    @Test func stateFollowsThePageAndChangesAreReported() throws {
        var changes: [String] = []
        pool.onPageChange = { _, url, title in changes.append("\(url.lastPathComponent) \(title)") }
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)

        page.canGoBack = true
        page.isLoading = true
        page.navigate(to: URL(string: "https://example.com/next")!, title: "Next")

        let state = try #require(pool.state(for: tab.id))
        #expect(state.url?.lastPathComponent == "next")
        #expect(state.title == "Next")
        #expect(state.canGoBack)
        #expect(state.isLoading)
        #expect(changes == ["next Next"])

        page.delegate?.pageStateDidChange(page)
        #expect(changes == ["next Next"], "Only real URL or title changes are reported")
    }

    @Test func enginesWithoutTheirOwnDevToolsSaySo() {
        let page = FakePage(profileID: profileID)
        #expect(!page.toggleDevTools(), "Axo opens WebKit's Web Inspector itself, through AxoInspector")
        #expect(!page.showDevToolsConsole())
    }

    @Test func navigationGoesToTheTabsPage() throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)

        pool.goBack(in: tab.id)
        pool.goForward(in: tab.id)
        pool.reload(tab.id)
        pool.stopLoading(tab.id)
        let next = URL(string: "https://example.com/other")!
        pool.load(next, in: tab.id)
        pool.startDownload(next, in: tab.id)

        #expect(page.navigation == ["back", "forward", "reload", "stop"])
        #expect(page.loads == [url, next])
        #expect(page.downloadRequests == [next])
    }

    @Test func findSkipsEmptyTextAndClearFindEndsTheEnginesFind() async throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)

        #expect(await pool.find("", in: tab.id) == false)
        #expect(await pool.find("axolotl", in: tab.id, backwards: true))
        await pool.clearFind(in: tab.id)

        #expect(page.finds.map(\.text) == ["axolotl"])
        #expect(page.finds.first?.backwards == true)
        #expect(page.endedFinds == 1, "Each engine clears its own way")
    }

    // MARK: Hibernation

    @Test func hibernationClosesThePageAndWakingRestoresItsHistory() async throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let sleeping = try livePage(for: tab)
        sleeping.navigate(to: URL(string: "https://example.com/deep")!, title: "Deep")

        #expect(await pool.hibernate(tab.id))
        #expect(sleeping.isClosed)
        #expect(sleeping.delegate == nil)
        #expect(pool.isHibernated(tab.id))

        pool.page(for: tab, profileID: profileID)
        let woken = try livePage(for: tab)
        #expect(woken !== sleeping)
        #expect(woken.restoredState == "history:https://example.com/deep")
        #expect(woken.loads.isEmpty, "It restores history instead of loading the tab's URL")
    }

    @Test func idleTabsWithDevToolsOpenStayAwake() async throws {
        let inspected = Tab.testTab(url: url)
        let other = Tab.testTab(url: URL(string: "https://example.com/other")!)
        pool.page(for: inspected, profileID: profileID)
        pool.page(for: other, profileID: profileID)
        try livePage(for: inspected).hasDevTools = true

        clock.advance(by: pool.configuration.hibernationTimeout + 1)
        #expect(await pool.hibernateIdleTabs() == [other.id], "Its undocked DevTools window is still in use")
        #expect(pool.isLive(inspected.id))

        try livePage(for: inspected).hasDevTools = false
        #expect(await pool.hibernateIdleTabs() == [inspected.id], "Once DevTools closes, it hibernates as usual")
    }

    @Test func discardingClosesThePage() throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)

        pool.discard(tab.id)

        #expect(page.isClosed)
        #expect(!pool.isLive(tab.id))
    }

    // MARK: Events

    @Test func linkClicksAndNewTabRequestsNameTheirTab() throws {
        var clicks: [LinkClick] = []
        var newTabs: [(URL, Tab.ID)] = []
        pool.onLinkClick = { clicks.append($0); return true }
        pool.onOpenInNewTab = { newTabs.append(($0, $1)) }
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)
        page.navigate(to: url, title: "Start")
        let link = URL(string: "https://elsewhere.example/")!

        let handled = page.delegate?.page(page, shouldHandleLinkTo: link, modifiers: .command)
        page.delegate?.page(page, wantsToOpenInNewTab: link)

        #expect(handled == true)
        #expect(clicks.first?.tabID == tab.id)
        #expect(clicks.first?.sourceURL == url)
        #expect(clicks.first?.modifiers == .command)
        #expect(newTabs.first?.0 == link)
        #expect(newTabs.first?.1 == tab.id)
    }

    @Test func focusIsReportedForTheTab() throws {
        var focused: [Tab.ID] = []
        pool.onWebViewFocus = { focused.append($0) }
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)

        page.delegate?.pageDidTakeFocus(page)

        #expect(focused == [tab.id])
    }

    @Test func permissionAnswersAreRememberedPerOrigin() async throws {
        var asked = 0
        pool.onPermissionRequest = { _ in asked += 1; return .allow }
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)
        let origin = PageOrigin(scheme: "https", host: "meet.example.com")

        let first = await page.delegate?.page(page, requestsPermission: .camera, origin: origin)
        let second = await page.delegate?.page(page, requestsPermission: .camera, origin: origin)

        #expect(first == .allow)
        #expect(second == .allow)
        #expect(asked == 1)
    }

    @Test func downloadsJoinThePoolsListAndCancelThroughTheEngine() throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let page = try livePage(for: tab)
        var cancelled = false
        let source = URL(string: "https://example.com/report.pdf")!

        let item = try #require(page.delegate?.page(page, didStartDownloadFrom: source) { cancelled = true })

        #expect(pool.downloads.items.first === item)
        #expect(item.sourceTabID == tab.id)
        #expect(item.filename == "report.pdf")
        pool.downloads.cancel(item)
        #expect(cancelled)
        #expect(item.state == .cancelled)
    }

    // MARK: Profiles and customizations

    @Test func profileDataGoesThroughTheEngine() async throws {
        let other = UUID()
        let mine = Tab.testTab(url: url), theirs = Tab.testTab(url: url)
        pool.page(for: mine, profileID: profileID)
        pool.page(for: theirs, profileID: other)
        let theirPage = try livePage(for: theirs)

        await pool.clearWebsiteData(for: profileID)
        await pool.clearWebsiteData(forSite: url, profileID: profileID)
        #expect(await pool.removeWebsiteData(for: other))
        engine.removalError = CancellationError()
        #expect(await pool.removeWebsiteData(for: UUID()) == false, "It says when the data may still be there")

        #expect(engine.clearedProfiles == [profileID])
        #expect(engine.removedProfiles == [other])
        #expect(engine.clearedSites.map(\.url) == [url] && engine.clearedSites.map(\.profileID) == [profileID])
        #expect(theirPage.isClosed, "A removed profile's pages close first")
        #expect(pool.isLive(mine.id))
    }

    @Test func siteCustomizationsGoToTheEngine() {
        let customization = SiteCustomization(domain: "example.com", css: "body { color: red }")
        pool.setSiteCustomizations([customization])
        #expect(engine.siteCustomizations.map(\.domain) == ["example.com"])
    }

    // MARK: Windows

    @Test func aLivePageNamesItsProfile() {
        let tab = Tab.testTab(url: url)
        #expect(pool.liveProfileID(for: tab.id) == nil)
        pool.page(for: tab, profileID: profileID)
        #expect(pool.liveProfileID(for: tab.id) == profileID)
        pool.discard(tab.id)
        #expect(pool.liveProfileID(for: tab.id) == nil)
    }

    @Test func aPageAskingToBeShownNamesItsTab() throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        var asked: [Tab.ID] = []
        pool.onPageWantsToBeShown = { asked.append($0) }

        try livePage(for: tab).askToBeShown()
        #expect(asked == [tab.id])
    }

    @Test func onlyAnswersTheEngineKeepsReachIt() {
        let site = PageOrigin(scheme: "https", host: "news.example.com")
        for kind in PermissionKind.allCases {
            pool.setLastingPermission(kind, origin: site, decision: .allow, profileID: profileID)
        }
        pool.setLastingPermission(.notifications, origin: site, decision: nil, profileID: profileID)

        #expect(engine.lastingPermissions.map(\.kind) == [.notifications, .clipboard, .notifications])
        #expect(engine.lastingPermissions.map(\.decision) == [.allow, .allow, nil])
        #expect(engine.lastingPermissions.allSatisfy { $0.origin == site && $0.profileID == profileID })
    }

    @Test func onlyLiveTabsReachTheEnginesWindowInOrder() throws {
        let first = Tab.testTab(url: url), unloaded = Tab.testTab(url: url), second = Tab.testTab(url: url)
        pool.page(for: first, profileID: profileID)
        pool.page(for: second, profileID: profileID)

        pool.setWindowTabs([second.id, unloaded.id, first.id], selected: first.id, profileID: profileID)

        let window = try #require(engine.windowPages[profileID])
        #expect(window.pages.map { ObjectIdentifier($0) } == [second, first].map { ObjectIdentifier(pool.livePage(for: $0.id)!) })
        #expect(window.active === pool.livePage(for: first.id))
    }

    @Test func pagesTheEngineOpensAreAdoptedWithoutReloading() throws {
        let existing = Tab.testTab(url: url)
        pool.page(for: existing, profileID: profileID)
        pool.setWindowTabs([existing.id], selected: existing.id, profileID: profileID)
        var opened: [EngineOpenedPage] = []
        pool.onEngineOpenedPage = { opened.append($0) }
        let page = FakePage(profileID: profileID)
        page.navigate(to: URL(string: "https://example.com/from-an-extension")!, title: "New")

        engine.openPageOnItsOwn(page, profileID: profileID, at: 1)
        let event = try #require(opened.first)
        #expect(event.page === page)
        #expect(event.after == existing.id, "It goes after the tab before it in the window")

        #expect(pool.livePage(for: event.tabID) === page, "Live under its tab's ID at once")
        #expect(pool.isAwaitingAdoption(event.tabID))
        let tab = Tab(id: event.tabID, spaceID: UUID(), url: page.url!, sortKey: SortKey.initial)
        pool.adopt(page, as: tab, profileID: profileID)
        #expect(!pool.isAwaitingAdoption(tab.id))
        #expect(pool.livePage(for: tab.id) === page)
        #expect(pool.state(for: tab.id)?.title == "New")
        #expect(page.loads.isEmpty, "Adopting doesn't reload it")
        #expect(pool.page(for: tab, profileID: profileID) === page)
    }

    @Test func openedPagesWithoutAHandlerOpenTheirURL() throws {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        let source = try livePage(for: tab)
        var newTabs: [URL] = []
        pool.onOpenInNewTab = { url, _ in newTabs.append(url) }
        var fullscreen: [Bool] = []
        pool.onPageFullscreen = { _, on in fullscreen.append(on) }

        let opened = FakePage(profileID: profileID)
        source.open(opened, url: URL(string: "https://example.com/opened")!, as: .tab(inBackground: false))
        #expect(opened.isClosed, "Nothing takes the page, so it closes")
        #expect(newTabs == [URL(string: "https://example.com/opened")!], "Its URL opens the old way")

        source.setFullscreen(true)
        pool.exitFullscreen(tab.id)
        #expect(fullscreen == [true])
        #expect(source.exitedFullscreen == 1)
    }

    @Test func aPageAdoptedUnderAnotherIDMovesThere() throws {
        var opened: [EngineOpenedPage] = []
        pool.onEngineOpenedPage = { opened.append($0) }
        let page = FakePage(profileID: profileID)
        engine.openPageOnItsOwn(page, profileID: profileID, at: 0)
        let event = try #require(opened.first)

        let tab = Tab.testTab(url: url)
        pool.adopt(page, as: tab, profileID: profileID)
        #expect(pool.livePage(for: tab.id) === page)
        #expect(pool.livePage(for: event.tabID) == nil, "Not live twice")
        #expect(!pool.isAwaitingAdoption(event.tabID))
        #expect(!page.isClosed)
    }

    @Test func pagesTheEngineOpensCloseWithoutAHandler() {
        let page = FakePage(profileID: profileID)
        engine.openPageOnItsOwn(page, profileID: profileID, at: 0)
        #expect(page.isClosed)
    }

    @Test func tabsTheEngineClosesOrSelectsAreReported() throws {
        let tab = Tab.testTab(url: url), other = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        pool.page(for: other, profileID: profileID)
        let page = try livePage(for: tab)
        var closed: [Tab.ID] = [], activated: [Tab.ID] = []
        pool.onEngineClosedTab = { closed.append($0) }
        pool.onEngineActivatedTab = { activated.append($0) }

        engine.activatePageOnItsOwn(try livePage(for: other))
        engine.closePageOnItsOwn(page)

        #expect(activated == [other.id])
        #expect(closed == [tab.id])
        #expect(!pool.isLive(tab.id), "The pool forgets it")
        #expect(!page.isClosed, "The engine already closed it, so the pool doesn't again")
    }

    @Test func webKitOnlyAccessorsAreEmptyWithAnotherEngine() {
        let tab = Tab.testTab(url: url)
        pool.page(for: tab, profileID: profileID)
        #expect(pool.webKitEngine == nil)
        #expect(pool.liveWebView(for: tab.id) == nil)
    }
}

/// Engines report downloads through ``DownloadItem``.
@MainActor
struct DownloadReportingTests {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "AxoWebTests-Reporting-\(UUID().uuidString)", directoryHint: .isDirectory)
    let profileID = Profile.ID()

    /// A store that has the tests' profile.
    private func makeStore() async throws -> TabStore {
        let store = try TabStore.makeInMemory()
        try await store.database.writer.write { [profileID] db in try Profile(id: profileID, name: "Personal").insert(db) }
        return store
    }

    @Test func destinationsAreUniqueAndFinishingQuarantinesAndReports() throws {
        let manager = DownloadManager(directory: directory)
        var ended: [DownloadState] = []
        manager.onEnd = { ended.append($0.state) }
        let item = manager.begin(sourceURL: URL(string: "https://example.com/a.txt"), sourceTabID: nil, profileID: profileID) {}

        let destination = try #require(item.chooseDestination(suggestedFilename: "a.txt", expectedLength: 4))
        #expect(item.totalBytes == 4)
        try "data".write(to: destination, atomically: true, encoding: .utf8)
        item.reportProgress(completedBytes: 2, totalBytes: 4)
        #expect(item.fractionCompleted == 0.5)
        item.reportFinished()

        #expect(item.state == .finished)
        #expect(item.completedBytes == 4)
        #expect(ended == [.finished])
        item.reportFailed("late")
        #expect(item.state == .finished, "A stopped download ignores later reports")

        let second = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: profileID) {}
        let next = try #require(second.chooseDestination(suggestedFilename: "a.txt", expectedLength: nil))
        #expect(next.lastPathComponent == "a 2.txt")
    }

    @Test func failuresAreReportedOnce() {
        let manager = DownloadManager(directory: directory)
        var ended = 0
        manager.onEnd = { _ in ended += 1 }
        let item = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: profileID) {}

        item.reportFailed("The network went away.")
        item.reportFailed("Again")

        #expect(item.state == .failed("The network went away."))
        #expect(ended == 1)
        #expect(item.chooseDestination(suggestedFilename: "x", expectedLength: nil) == nil)
    }

    /// Quitting right after a download finishes can miss saving that; the whole file says so.
    @Test func aWholeFileFinishedBeforeAxoQuit() async throws {
        let store = try await makeStore().downloads
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, text) in [("whole.txt", "data"), ("part.txt", "da")] {
            let file = directory.appending(path: name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try await store.save(DownloadRecord(id: UUID(), profileID: profileID, filename: name, path: file.path, state: .inProgress, byteCount: 4,
                                                startedAt: Date(timeIntervalSince1970: name == "whole.txt" ? 2 : 1)))
        }
        let manager = DownloadManager(directory: directory)
        manager.remember(in: store)
        await manager.storeWork?.value
        #expect(manager.items.map(\.state) == [.finished, .failed("Axo quit before it finished.")])
    }

    @Test func clearingBeforeTheListIsReadClearsItToo() async throws {
        let store = try await makeStore().downloads
        try await store.save(DownloadRecord(id: UUID(), profileID: profileID, filename: "old", state: .finished, startedAt: Date()))
        let manager = DownloadManager(directory: directory)
        manager.remember(in: store)
        manager.clearInactive()
        await manager.storeWork?.value
        #expect(manager.items.isEmpty)
        #expect(try await store.all().isEmpty)
    }

    /// The list comes back in the next launch, after what that launch started.
    @Test func downloadsAreRememberedAcrossLaunches() async throws {
        let store = try await makeStore().downloads
        let first = DownloadManager(directory: directory)
        let early = first.begin(sourceURL: URL(string: "https://example.com/early.txt"), sourceTabID: nil, profileID: profileID) {}
        first.remember(in: store)
        let done = first.begin(sourceURL: URL(string: "https://example.com/done.txt"), sourceTabID: nil, profileID: profileID) {}
        let destination = try #require(done.chooseDestination(suggestedFilename: "done.txt", expectedLength: nil))
        try "data".write(to: destination, atomically: true, encoding: .utf8)
        done.reportFinished()
        let failed = first.begin(sourceURL: URL(string: "data:text/plain,secret"), sourceTabID: nil, profileID: profileID) {}
        failed.reportFailed("The network went away.")
        let removed = first.begin(sourceURL: nil, sourceTabID: nil, profileID: profileID) {}
        first.remove(removed)
        await first.storeWork?.value

        let next = DownloadManager(directory: directory)
        let new = next.begin(sourceURL: nil, sourceTabID: nil, profileID: profileID) {}
        next.remember(in: store)
        await next.storeWork?.value
        #expect(next.items.map(\.id) == [new.id, failed.id, done.id, early.id])
        #expect(next.items.map(\.isFromEarlierLaunch) == [false, true, true, true])
        #expect(next.activeCount == 1, "Nothing from before still runs")
        #expect(next.items[1].state == .failed("The network went away."))
        #expect(next.items[1].sourceURL == nil, "Only web addresses are kept")
        #expect(next.items[1].filename == "Download", "A data: address's contents never are")
        #expect(next.items[2].state == .finished && next.items[2].totalBytes == 4 && next.items[2].destination?.path == destination.path)
        #expect(!next.items[2].isFileMissing)
        try FileManager.default.removeItem(at: destination)
        #expect(next.items[2].isFileMissing)
        guard case .failed = next.items[3].state else {
            Issue.record("One cut off by quitting didn't finish")
            return
        }

        next.clearInactive()
        await next.storeWork?.value
        #expect(next.items.map(\.id) == [new.id])
        #expect(try await store.all().map(\.id) == [new.id], "Cleared for good")
    }

    /// A deleted profile's downloads leave the list and the store, running ones cancelled; files
    /// and other profiles' downloads stay.
    @Test func downloadsGoWithTheirProfile() async throws {
        let tabs = try await makeStore()
        let other = try await tabs.createProfile(name: "Work").id
        let manager = DownloadManager(directory: directory)
        manager.remember(in: tabs.downloads)
        let kept = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: profileID) {}
        let done = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: other) {}
        let file = try #require(done.chooseDestination(suggestedFilename: "done.txt", expectedLength: nil))
        try "data".write(to: file, atomically: true, encoding: .utf8)
        done.reportFinished()
        var isCancelled = false
        _ = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: other) { isCancelled = true }
        await manager.storeWork?.value

        try await tabs.deleteProfile(id: other)
        #expect(try await tabs.downloads.all().map(\.id) == [kept.id], "Gone from disk with the profile")
        await manager.removeDownloads(ofDeletedProfiles: [other])
        #expect(manager.items.map(\.id) == [kept.id])
        #expect(isCancelled && kept.isActive)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// iCloud's first sync can merge a profile into another, moving its downloads.
    @Test func downloadsMovedToAnotherProfileStay() async throws {
        let tabs = try await makeStore()
        let other = try await tabs.createProfile(name: "Work").id
        let manager = DownloadManager(directory: directory)
        manager.remember(in: tabs.downloads)
        let item = manager.begin(sourceURL: nil, sourceTabID: nil, profileID: other) {}
        await manager.storeWork?.value
        try await tabs.database.writer.write { [profileID] db in
            try db.execute(sql: "UPDATE download SET profileID = ?", arguments: [profileID])
        }
        try await tabs.deleteProfile(id: other)
        await manager.removeDownloads(ofDeletedProfiles: [other])
        #expect(manager.items.map(\.profileID) == [profileID] && item.isActive)
        item.reportFailed("Later")
        await manager.storeWork?.value
        #expect(try await tabs.downloads.all().map(\.state) == [.failed], "It's still saved")
    }
}
