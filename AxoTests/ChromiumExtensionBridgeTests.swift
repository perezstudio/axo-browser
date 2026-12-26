//
//  ChromiumExtensionBridgeTests.swift
//  AxoTests
//

import AppKit
import AxoChromium
import AxoChromiumTestSupport
import AxoCore
import AxoEngineAPI
import AxoExtensions
import AxoExtensionsTestSupport
import AxoUI
import AxoWeb
import Foundation
import SwiftUI
import Testing
@testable import Axo

/// The toolbar and Extensions window on the Chromium engine, with fake engine classes.
/// Serialized because the fakes keep class-level state, like the real framework.
@MainActor
@Suite(.serialized)
struct ChromiumExtensionBridgeTests {
    let engine: ChromiumEngine
    let model: BrowserModel
    let bridge: ChromiumExtensionBridge
    let profileID: Profile.ID
    let store: TabStore

    init() async throws {
        FakeEngine.reset()
        let classes = ChromiumEngineClasses(
            engine: FakeAXOEngine.self, configuration: FakeConfiguration.self,
            profile: FakeProfile.self, page: FakePage.self, window: FakeWindow.self
        )
        engine = ChromiumEngine(classes: classes, userDataDirectory: FileManager.default.temporaryDirectory) { $0() }
        engine.start()
        store = try TabStore.makeInMemory()
        model = BrowserModel(store: store, pool: WebViewPool(engine: engine))
        model.announce = { _ in }
        // The host's window is PageLayerTests', which run meanwhile: a popup there would close
        // their popovers.
        model.extensionPopupWindow = { nil }
        await model.start()
        bridge = ChromiumExtensionBridge(model: model, engine: engine, store: store)
        bridge.bringDevToolsForward = { $0.orderFront(nil) }
        profileID = try #require(model.space?.profileID)
    }

    @Test func theDevelopMenuOpensChromiumsDevToolsForTheSelectedTab() async throws {
        #expect(model.developerTools === bridge, "Develop › Show Web Inspector is available on Chromium")
        await model.openTab(url: URL(string: "https://example.com/first")!)
        let firstID = try #require(model.selectedTabID)
        await model.openTab(url: URL(string: "https://example.com/second")!)
        model.select(firstID)
        let firstPage = try #require(FakePage.made.first { $0.loads.last?.lastPathComponent == "first" })
        let secondPage = try #require(FakePage.made.first { $0.loads.last?.lastPathComponent == "second" })

        model.toggleWebInspector()
        model.showJavaScriptConsole()
        #expect(firstPage.devToolsToggles == 1, "The selected tab's page")
        #expect(firstPage.consoleShows == 1)
        #expect(secondPage.devToolsToggles == 0 && secondPage.consoleShows == 0)
        #expect(model.alertMessage == nil, "No fallback to Safari's Develop menu")
    }

    @Test func connectsToTheToolbarAndExtensionsWindow() {
        #expect(model.extensionToolbar === bridge)
        #expect(model.extensionManagement === bridge)
    }

    @Test func toolbarButtonsAreTheSelectedTabsActions() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        profile.actions = [FakeExtensionAction(extensionIdentifier: "abc", title: "Blocker", badgeText: "4")]
        profile.pinnedExtensionIDs = ["abc"]

        let items = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        #expect(items == [ExtensionToolbarItem(id: "abc", label: "Blocker", icon: nil, badge: "4", isEnabled: true, hasPopup: true)])
    }

    @Test func clickingAButtonRunsItOnTheSelectedPage() async throws {
        await model.openTab(url: URL(string: "https://example.com/first")!)
        let firstID = try #require(model.selectedTabID)
        await model.openTab(url: URL(string: "https://example.com/second")!)
        model.select(firstID)
        let profile = try #require(FakeProfile.made[profileID])
        let firstPage = try #require(FakePage.made.first { $0.loads.last?.lastPathComponent == "first" })
        bridge.performAction(extensionID: "abc", profileID: profileID, tabID: model.selectedTabID)
        try await waitUntil { !profile.performed.isEmpty }
        #expect(profile.performed.first?.extensionID == "abc")
        #expect(profile.performed.first?.page === firstPage, "The selected tab's page, not the newest")
    }

    @Test func extensionShortcutsBecomeMenuShortcutsAndRunOnTheSelectedPage() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensions = [FakeExtension(identifier: "onepassword", name: "1Password")]
        profile.extensionCommands = [
            FakeExtensionCommand(extensionIdentifier: "onepassword", name: "_execute_action", title: "1Password", keyEquivalent: "X", modifierFlags: .command),
            FakeExtensionCommand(extensionIdentifier: "onepassword", name: "lock", title: "Lock the extension", keyEquivalent: "l", modifierFlags: [.command, .option]),
        ]

        let shortcuts = bridge.shortcuts(profileID: profileID)
        #expect(shortcuts.map(\.title) == ["1Password", "1Password: Lock the extension"])
        #expect(shortcuts.first?.key == "x" && shortcuts.first?.modifiers == [.command, .shift], "An uppercase key equivalent means Shift")
        #expect(shortcuts.last?.key == "l" && shortcuts.last?.modifiers == [.command, .option])

        bridge.performShortcut(try #require(shortcuts.last), profileID: profileID, tabID: model.selectedTabID)
        try await waitUntil { !profile.performedCommands.isEmpty }
        #expect(profile.performedCommands.map(\.name) == ["lock"])
        #expect(profile.performedCommands.first?.page === FakePage.made.last, "On the selected tab's page")
    }

    @Test func theSidebarIsTheEnginesBookmarks() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        let mail = try await store.favorites.add(url: URL(string: "https://mail.example/")!, title: "Mail", profileID: profileID)
        try await waitUntil { profile.bookmarkBar.map(\.identifier) == [mail.id.uuidString.lowercased()] }
        let spaceID = try #require(model.space?.id)
        #expect(profile.otherBookmarks.map(\.identifier) == [spaceID.uuidString.lowercased()], "Spaces are folders in the other bookmarks")
    }

    @Test func extensionsBookmarkChangesReachTheSidebarAndWhatItCantHoldIsUndone() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        let spaceID = try #require(model.space?.id)
        let docs = UUID()
        profile.onBookmarkChange?(FakeBookmarkChange(
            kind: .created, identifier: docs.uuidString.lowercased(), parentIdentifier: spaceID.uuidString.lowercased(),
            title: "Docs", url: URL(string: "https://docs.example/")!
        ))
        try await waitUntil { profile.otherBookmarks.first?.children.map(\.identifier) == [docs.uuidString.lowercased()] }
        let tab = try #require(try await store.tab(id: docs))
        #expect(tab.isPinned && tab.title == "Docs", "A bookmark in a Space is a pinned tab")

        // The bar holds no folders. Nothing in the sidebar changes, so only the bridge sending the
        // tree back undoes it in the engine.
        let mail = try await store.favorites.add(url: URL(string: "https://mail.example/")!, title: "Mail", profileID: profileID)
        try await waitUntil { profile.bookmarkBar.count == 1 }
        await bridge.dataWorkFinished()
        let sent = profile.bookmarkSetCount
        profile.onBookmarkChange?(FakeBookmarkChange(kind: .created, identifier: UUID().uuidString, parentRoot: .bar, index: 1, title: "A folder"))
        await bridge.dataWorkFinished()
        #expect(profile.bookmarkSetCount == sent + 1, "The tree goes back after the change")
        #expect(profile.bookmarkBar.map(\.identifier) == [mail.id.uuidString.lowercased()])
        #expect(try await store.folders(in: spaceID).isEmpty)
    }

    @Test func aTreeIsNeverSentHalfwayThroughAChange() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        let spaceID = try #require(model.space?.id)
        try await waitUntil { profile.bookmarkSetCount > 0 }
        // A sidebar change queues a send, then an extension's change arrives before it runs.
        _ = try await store.favorites.add(url: URL(string: "https://mail.example/")!, title: "Mail", profileID: profileID)
        let docs = UUID()
        profile.onBookmarkChange?(FakeBookmarkChange(
            kind: .created, identifier: docs.uuidString, parentIdentifier: spaceID.uuidString, title: "Docs", url: URL(string: "https://docs.example/")!
        ))
        await bridge.dataWorkFinished()
        #expect(profile.otherBookmarks.first?.children.map(\.identifier) == [docs.uuidString.lowercased()], "The last tree sent has the new bookmark")
    }

    @Test func extensionsHistoryChangesReachAxosHistory() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        let history = store.history
        let added = URL(string: "https://added.example/")!
        try await history.recordVisit(to: URL(string: "https://kept.example/")!, title: "Kept", profileID: profileID, at: .distantPast)

        profile.onHistoryChange?(FakeHistoryChange(kind: .visited, urls: [added], title: "Added", date: Date()))
        try await waitUntil(async: { try await history.recent(profileID: profileID).first?.url == added })
        #expect(try await history.recent(profileID: profileID).first?.title == "Added")

        // An extension deletes the last minute: the page Axo last saw long ago keeps its history.
        let kept = URL(string: "https://kept.example/")!
        profile.onHistoryChange?(FakeHistoryChange(
            kind: .deleted, urls: [kept, added], date: Date().addingTimeInterval(-60), endDate: Date().addingTimeInterval(60)
        ))
        try await waitUntil(async: { try await history.recent(profileID: profileID).map(\.url) == [URL(string: "https://kept.example/")!] })

        profile.onHistoryChange?(FakeHistoryChange(kind: .deletedAll))
        try await waitUntil(async: { try await history.recent(profileID: profileID).isEmpty })
    }

    /// Clearing history (#59) waits for visits extensions added just before, so none comes back.
    @Test func clearingHistoryTakesVisitsStillOnTheirWay() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        for number in 0..<20 {
            profile.onHistoryChange?(FakeHistoryChange(kind: .visited, urls: [URL(string: "https://added.example/\(number)")!], title: "Added", date: Date()))
        }
        await model.clearHistory(.all, profileID: profileID)
        await bridge.dataWorkFinished()
        #expect(try await store.history.recent(profileID: profileID).isEmpty)
        #expect(profile.deletedRanges.count == 1)
    }

    @Test func historyChangesApplyInTheOrderTheyCame() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        let page = URL(string: "https://added.example/")!
        for _ in 0..<20 {
            profile.onHistoryChange?(FakeHistoryChange(kind: .visited, urls: [page], title: "Added", date: Date()))
            profile.onHistoryChange?(FakeHistoryChange(kind: .deletedAll))
        }
        profile.onHistoryChange?(FakeHistoryChange(kind: .visited, urls: [page], title: "Last", date: Date()))
        await bridge.dataWorkFinished()
        let items = try await store.history.recent(profileID: profileID)
        #expect(items.map(\.title) == ["Last"])
        #expect(items.first?.visitCount == 1, "Every earlier visit was deleted after it")
    }

    @Test func theUserScriptsSwitchIsOnlyForExtensionsThatUseThem() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensions = [
            FakeExtension(identifier: "manager", name: "Script Manager", usesUserScripts: true, userScriptsAllowed: false),
            FakeExtension(identifier: "notes", name: "Notes"),
        ]

        let installed = await bridge.installedExtensions(profileID: profileID)
        #expect(installed.map(\.allowsUserScripts) == [false, nil])

        try await bridge.setAllowsUserScripts(true, extensionID: "manager", profileID: profileID)
        #expect(profile.userScriptChanges.map(\.0) == ["manager"])
        #expect(profile.userScriptChanges.map(\.1) == [true])
    }

    @Test func sidePanelsShowBesideThePageAndCloseInTheEngine() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        let open = try #require(profile.onExtensionSidePanelOpen)
        let panel = FakeExtensionSidePanel(extensionIdentifier: "notes", title: "Notes")

        open(panel)
        #expect(model.extensionSidePanel?.title == "Notes")
        #expect(model.extensionSidePanel?.view === panel.view)

        model.closeExtensionSidePanel()
        #expect(panel.isClosed, "The close button closes it in the engine")

        let second = FakeExtensionSidePanel(extensionIdentifier: "notes", title: "Notes")
        open(second)
        second.onClose?()
        #expect(model.extensionSidePanel == nil, "Closing it from the extension hides it")
    }

    @Test func extensionsBackgroundsPopupsAndSidePanelsCanBeInspected() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID] ?? {
            _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
            return FakeProfile.made[profileID]
        }())

        // The Extensions window's Inspect: the engine's answer comes back.
        profile.extensionsWithBackgrounds = ["blocker"]
        #expect(await bridge.inspectBackgroundPage("blocker", profileID: profileID))
        #expect(!(await bridge.inspectBackgroundPage("theme", profileID: profileID)))
        #expect(profile.inspectedBackgrounds == ["blocker", "theme"])

        // Toolbar buttons with popups offer Inspect Popup.
        profile.actions = [FakeExtensionAction(extensionIdentifier: "blocker", title: "Blocker", badgeText: "")]
        #expect(bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID).first?.hasPopup == true)
        #expect(bridge.canInspectPopups)

        // A plain click: a transient popover, not inspected.
        let clicked = FakeExtensionPopup(extensionIdentifier: "blocker")
        profile.nextPopup = clicked
        bridge.performAction(extensionID: "blocker", profileID: profileID, tabID: model.selectedTabID)
        try await waitUntil { self.bridge.popups["blocker"]?.popup.view === clicked.view }
        #expect(bridge.popups["blocker"]?.popover.behavior == .transient)
        clicked.onLoad?()
        #expect(clicked.inspectCount == 0)

        // Inspect Popup: it opens, stays open until its DevTools closes, and is inspected once loaded.
        let inspected = FakeExtensionPopup(extensionIdentifier: "blocker")
        profile.nextPopup = inspected
        bridge.inspectPopup(extensionID: "blocker", profileID: profileID, tabID: model.selectedTabID)
        try await waitUntil { self.bridge.popups["blocker"]?.popup.view === inspected.view }
        #expect(bridge.popups["blocker"]?.popover.behavior == .applicationDefined, "Clicks elsewhere don't close it, or its DevTools")
        #expect(inspected.onInspectorClose != nil, "Its DevTools closing closes it")
        #expect(clicked.onInspectorClose == nil, "A popup that isn't inspected doesn't wait for DevTools")
        #expect(inspected.inspectCount == 0, "Not before it loads")
        inspected.onLoad?()
        #expect(inspected.inspectCount == 1)

        // An extension that opens its popup itself (1Password): the click opens nothing directly,
        // and the popup it asks for a moment later is the one inspected.
        let request = try #require(profile.onExtensionPopupRequest)
        profile.nextPopup = nil
        bridge.inspectPopup(extensionID: "onepassword", profileID: profileID, tabID: model.selectedTabID)
        try await waitUntil { profile.performed.contains { $0.extensionID == "onepassword" } }
        let ownPopup = FakeExtensionPopup(extensionIdentifier: "onepassword")
        request(ownPopup)
        #expect(bridge.popups["onepassword"]?.popover.behavior == .applicationDefined)
        ownPopup.onLoad?()
        #expect(ownPopup.inspectCount == 1)
        // Its next popup, without asking, is an ordinary one.
        let later = FakeExtensionPopup(extensionIdentifier: "onepassword")
        request(later)
        #expect(bridge.popups["onepassword"]?.popover.behavior == .transient)
        later.onLoad?()
        #expect(later.inspectCount == 0)

        // Side panels offer Inspect Side Panel.
        let open = try #require(profile.onExtensionSidePanelOpen)
        let panel = FakeExtensionSidePanel(extensionIdentifier: "notes", title: "Notes")
        open(panel)
        let shown = try #require(model.extensionSidePanel)
        let inspect = try #require(shown.inspect)
        inspect()
        #expect(panel.inspectCount == 1)
    }

    @Test func undockedDevToolsOpensInAWindowOfItsOwn() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        let open = try #require(profile.onDevToolsWindowOpen, "Axo shows DevTools windows, so undocking is allowed")

        // DevTools opens undocked: a window titled like DevTools, showing its view.
        let devTools = FakeDevToolsWindow()
        open(devTools)
        let controller = try #require(bridge.devToolsWindows.first)
        defer { controller.window.close() }
        #expect(controller.window.title == "DevTools - example.com/")
        #expect(controller.window.isVisible)
        #expect(!controller.window.isKeyWindow, "Never takes the keyboard from the window other tests use")
        #expect(devTools.view.superview === controller.window.contentView)
        #expect(devTools.view.frame == controller.window.contentView?.bounds)
        devTools.title = "DevTools - example.com/next"
        devTools.onTitleChange?()
        #expect(controller.window.title == "DevTools - example.com/next")

        // DevTools docks again (or its page closes): the window closes, without closing it again.
        devTools.onClose?()
        #expect(!controller.window.isVisible)
        #expect(bridge.devToolsWindows.isEmpty)
        #expect(!devTools.isClosed, "DevTools already left")

        // Closing the window closes DevTools.
        let second = FakeDevToolsWindow()
        open(second)
        let secondWindow = try #require(bridge.devToolsWindows.first).window
        secondWindow.close()
        #expect(second.isClosed)
        #expect(bridge.devToolsWindows.isEmpty)

        // ⌘W in DevTools closes its window (Caps Lock or not); other shortcuts go to Axo's menu.
        let third = FakeDevToolsWindow()
        open(third)
        let thirdController = try #require(bridge.devToolsWindows.first)
        #expect(third.focusCount == 1, "A new window gives DevTools the keyboard")
        var menuKeys: [String] = []
        thirdController.performMenuKey = { event in
            menuKeys.append(event.charactersIgnoringModifiers ?? "")
            return true
        }
        let commandL = try #require(Self.keyEvent("l", flags: .command, window: thirdController.window))
        #expect(third.onUnusedKeyEvent?(commandL) == true)
        #expect(menuKeys == ["l"], "Other shortcuts go to Axo's menu")
        #expect(!third.isClosed)
        third.onActivate?()
        #expect(thirdController.window.isVisible, "DevTools asking to come forward shows its window")
        let commandW = try #require(Self.keyEvent("w", flags: [.command, .capsLock], window: thirdController.window))
        #expect(third.onUnusedKeyEvent?(commandW) == true)
        #expect(third.isClosed, "⌘W closes the window, even with Caps Lock on")
        #expect(menuKeys == ["l"], "⌘W never reaches the menu's Close Tab")
        #expect(bridge.devToolsWindows.isEmpty)
    }

    private static func keyEvent(_ key: String, flags: NSEvent.ModifierFlags, window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
        )
    }

    @Test func aSecondDevToolsWindowCascadesFromTheFirst() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let open = try #require(FakeProfile.made[profileID]?.onDevToolsWindowOpen)
        open(FakeDevToolsWindow())
        open(FakeDevToolsWindow())
        let windows = bridge.devToolsWindows.map(\.window)
        defer { windows.forEach { $0.close() } }
        #expect(windows.count == 2)
        #expect(windows[1].frame.origin != windows[0].frame.origin, "Not stacked exactly on the first")
    }

    @Test func devToolsWindowsDontSaveTheirFrameInTestRuns() {
        #expect(DevToolsWindowController.frameAutosaveName(isTestRun: true) == nil)
        #expect(DevToolsWindowController.frameAutosaveName(isTestRun: false) == "AxoDevToolsWindow")
    }

    @Test func chromesPromptsAreAxosAlerts() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        var shown: [ChromiumExtensionBridge.PromptAlert] = []
        // The button the person picks, set before each question.
        final class Choice { var index = 0 }
        let chosen = Choice()
        bridge.presentAlert = { alert, answer in
            shown.append(alert)
            answer(chosen.index)
        }
        let ask = try #require(profile.onExtensionPrompt)
        var answers: [AXOExtensionPromptAnswer] = []

        ask(FakeExtensionPrompt(kind: .permissions, extensionName: "Notes", details: ["Read your clipboard"]), { answers.append($0) })
        #expect(shown.last?.title == "“Notes” wants more access")
        #expect(shown.last?.message == "If you allow it, it can:\n• Read your clipboard")
        #expect(shown.last?.buttons == ["Allow", "Don’t Allow"])

        chosen.index = 1
        ask(FakeExtensionPrompt(kind: .uninstall, extensionName: "Notes", requestingExtensionName: "Cleaner"), { answers.append($0) })
        #expect(shown.last?.title == "Remove “Notes”?")
        #expect(shown.last?.message == "“Cleaner” asked to remove it. Its data in Axo is deleted too.")
        #expect(shown.last?.isDestructive == true)

        ask(FakeExtensionPrompt(kind: .screenCapture, extensionName: "meet.example.com"), { answers.append($0) })
        #expect(shown.last?.buttons == ["Entire Screen", "A Window", "Cancel"])

        #expect(answers == [.accept, .cancel, .window], "Each button gives its answer")
    }

    @Test func popupsExtensionsOpenThemselvesShowLikeClickedOnes() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        let popup = FakeExtensionPopup(extensionIdentifier: "onepassword")

        let request = try #require(profile.onExtensionPopupRequest, "The engine passes chrome.action.openPopup on")
        request(popup)
        #expect(Array(bridge.popups.keys) == ["onepassword"])

        // Opened again (its shortcut, or openPopup) while the first is open.
        let second = FakeExtensionPopup(extensionIdentifier: "onepassword")
        request(second)
        #expect(popup.isClosed, "The first popup's page closes")
        #expect(!second.isClosed)
        #expect(bridge.popups["onepassword"]?.popup.view === second.view, "The new one is the extension's popup")
    }

    @Test func popupsGetFocusOnceTheirPopoverShowsAndTheirPageLoads() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        _ = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        let profile = try #require(FakeProfile.made[profileID])
        let request = try #require(profile.onExtensionPopupRequest)

        // Loaded, then shown. The popover is real but has no window to show in, so the test
        // reports it showing.
        let loadedFirst = FakeExtensionPopup(extensionIdentifier: "bitwarden")
        request(loadedFirst)
        let first = try #require(bridge.popups["bitwarden"])
        #expect(first.popover.delegate === first.closer, "The popover reports showing to the closer")
        loadedFirst.onLoad?()
        #expect(!first.popover.isShown, "Never in the window other tests use")
        #expect(loadedFirst.focusCount == 0, "Not before the popover shows")
        first.closer.popoverDidShow(Notification(name: NSPopover.didShowNotification))
        #expect(loadedFirst.focusCount == 1)

        // Shown first, then loaded.
        let shownFirst = FakeExtensionPopup(extensionIdentifier: "onepassword")
        request(shownFirst)
        let second = try #require(bridge.popups["onepassword"])
        second.closer.popoverDidShow(Notification(name: NSPopover.didShowNotification))
        #expect(shownFirst.focusCount == 0, "Not before the page loads")
        shownFirst.onLoad?()
        #expect(shownFirst.focusCount == 1)
    }

    @Test func popupFocusWaitsForBoth() {
        var focused = 0
        let loadedFirst = PopupFocus { focused += 1 }
        loadedFirst.loaded()
        #expect(focused == 0, "Not before the popover shows")
        loadedFirst.shown()
        #expect(focused == 1)

        focused = 0
        let shownFirst = PopupFocus { focused += 1 }
        shownFirst.shown()
        #expect(focused == 0, "Not before the page loads")
        shownFirst.loaded()
        #expect(focused == 1)
    }

    @Test func unpackedFoldersShowWhatTheyCanDoThenLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoTests-Extension-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"manifest_version": 3, "name": "Tab Tidy", "version": "2.1", "permissions": ["tabs"], "host_permissions": ["<all_urls>"]}"#
            .write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)

        let prompt = try await bridge.prepareInstall(from: folder, profileID: profileID)
        #expect(prompt.name == "Tab Tidy" && prompt.version == "2.1" && prompt.isUnpacked)
        #expect(prompt.lines == PermissionDescriptions.lines(permissions: ["tabs"], matchPatterns: ["<all_urls>"]), "As WebKit's prompt describes them")
        #expect(!prompt.lines.isEmpty)

        try await bridge.confirmInstall(prompt.id, profileID: profileID)
        #expect(FakeProfile.made[profileID]?.loadedExtensions.map(\.standardizedFileURL.path) == [folder.standardizedFileURL.path])
    }

    @Test func packagesAreCheckedBeforeThePromptAndInstallThroughTheEngine() async throws {
        _ = bridge.toolbarItems(profileID: profileID, tabID: nil)
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bogus = folder.appending(path: "bogus.crx")
        try Data("not a package".utf8).write(to: bogus)
        await #expect(throws: (any Error).self, "A file that isn't a signed CRX3 package never reaches the prompt") {
            try await bridge.prepareInstall(from: bogus, profileID: profileID)
        }
        await #expect(throws: ChromiumExtensionError.self, "Nothing installs without a prompt describing it") {
            try await bridge.confirmInstall(bogus.path, profileID: profileID)
        }

        let package = folder.appending(path: "Notes.crx")
        let packageData = try CRXBuilder().build(zip: sampleExtensionZip(name: "Notes"))
        try packageData.write(to: package)
        let prompt = try await bridge.prepareInstall(from: package, profileID: profileID)
        #expect(prompt.name == "Notes")
        // The file changes while the prompt is open.
        try Data("something else".utf8).write(to: package)
        try await bridge.confirmInstall(prompt.id, profileID: profileID)

        let installed = try #require(FakeProfile.made[profileID]?.installedPackages.first)
        #expect(installed != package, "Chrome's installer gets Axo's copy of what the prompt described")
        #expect(FakeProfile.made[profileID]?.installedPackageData == [packageData], "Exactly the package the prompt described")
        #expect(!FileManager.default.fileExists(atPath: installed.path), "The copy is deleted afterwards")
        await #expect(throws: ChromiumExtensionError.self, "A prompt installs once") {
            try await bridge.confirmInstall(prompt.id, profileID: profileID)
        }
    }

    @Test func installedExtensionsListAndToggle() async throws {
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensions = [FakeExtension(identifier: "abc", name: "Blocker", isEnabled: false)]

        let listed = await bridge.installedExtensions(profileID: profileID)
        #expect(listed.map(\.id) == ["abc"] && listed.first?.isEnabled == false && listed.first?.isUnpacked == true)

        try await bridge.setEnabled(true, extensionID: "abc", profileID: profileID)
        try await bridge.uninstall("abc", profileID: profileID)
        #expect(profile.enabledChanges.first?.0 == "abc" && profile.enabledChanges.first?.1 == true)
        #expect(profile.uninstalled == ["abc"])
        await #expect(throws: ChromiumExtensionError.self) {
            try await bridge.setReachesAllRequestedSites(false, extensionID: "abc", profileID: profileID)
        }
    }

    /// Pins are Chrome's (#131): buttons follow its pinned order, and pinning goes to the engine.
    @Test func toolbarButtonsFollowChromesPinsAndPinningGoesToTheEngine() async throws {
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        profile.actions = [
            FakeExtensionAction(extensionIdentifier: "a", title: "Alpha", badgeText: ""),
            FakeExtensionAction(extensionIdentifier: "b", title: "Beta", badgeText: ""),
            FakeExtensionAction(extensionIdentifier: "c", title: "Gamma", badgeText: ""),
        ]
        profile.extensions = profile.actions.map { FakeExtension(identifier: $0.extensionIdentifier, name: $0.title) }
        profile.pinnedExtensionIDs = ["c", "a"]

        var items = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        #expect(items.map(\.id) == ["c", "a", "b"])
        #expect(items.map(\.isPinned) == [true, true, false])
        let listed = await bridge.installedExtensions(profileID: profileID)
        #expect(Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0.isPinned) }) == ["a": true, "b": false, "c": true])

        model.setExtensionPinned(true, extensionID: "b", name: "Beta", profileID: profileID)
        model.moveExtensionButton("b", name: "Beta", to: 0, profileID: profileID)
        model.setExtensionPinned(false, extensionID: "c", name: "Gamma", profileID: profileID)
        #expect(profile.pinChanges.map(\.0) == ["b", "c"] && profile.pinChanges.map(\.1) == [true, false])
        #expect(profile.pinMoves.first?.0 == "b" && profile.pinMoves.first?.1 == 0)
        items = bridge.toolbarItems(profileID: profileID, tabID: model.selectedTabID)
        #expect(items.map(\.id) == ["b", "a", "c"])
        #expect(items.map(\.isPinned) == [true, true, false])
    }

    /// Site Settings' extensions (#110): Chrome's access for the page's address, granted or
    /// withheld (asking), joined with the toolbar's names and pins.
    @Test func siteSettingsListChromesAccessForThePage() async throws {
        let url = URL(string: "https://news.example.com/today")!
        await model.openTab(url: url)
        let profile = try #require(FakeProfile.made[profileID])
        profile.actions = [
            FakeExtensionAction(extensionIdentifier: "a", title: "Alpha", badgeText: ""),
            FakeExtensionAction(extensionIdentifier: "b", title: "Beta", badgeText: ""),
            FakeExtensionAction(extensionIdentifier: "c", title: "Gamma", badgeText: ""),
        ]
        profile.pinnedExtensionIDs = ["b"]
        profile.siteAccess = ["a": NSNumber(value: AXOExtensionSiteAccess.withheld.rawValue),
                              "b": NSNumber(value: AXOExtensionSiteAccess.granted.rawValue),
                              "x": NSNumber(value: 99)]

        #expect(bridge.siteAccess(to: url, profileID: profileID) == ["a": .asking, "b": .granted], "An unknown value isn't access")
        await model.showSiteSettings()
        #expect(profile.siteAccessURLs.last == URL(string: "https://news.example.com/"), "The site's root")
        #expect(model.siteExtensions.map(\.item.id) == ["b", "a"])
        #expect(model.siteExtensions.map(\.item.isPinned) == [true, false])
    }

    /// An update that asks for more access waits for the person (#130): the window describes
    /// only the new access, the Extensions menu lists it, VoiceOver hears when one starts
    /// waiting, and allowing it goes to the engine.
    @Test func updatesAskingForMoreAccessWaitForApproval() async throws {
        var said: [String] = []
        model.announce = { said.append($0) }
        await model.openTab(url: URL(string: "https://example.com/")!)
        let profile = try #require(FakeProfile.made[profileID])
        #expect(engine.isFollowing(profileID))
        // One already waiting when the profile is first read isn't announced.
        profile.extensions = [
            FakeExtension(identifier: "a", name: "Alpha"),
            FakeExtension(identifier: "w", name: "Waiting", isEnabled: false, disableReasons: .newPermissions, addedAPIPermissions: ["history"]),
        ]
        #expect(bridge.extensionsAwaitingApproval(profileID: profileID) == [WaitingExtension(id: "w", name: "Waiting")])
        #expect(said.isEmpty)

        profile.extensions = [
            FakeExtension(identifier: "a", name: "Alpha", isEnabled: false, disableReasons: .newPermissions, addedAPIPermissions: ["bookmarks"]),
            FakeExtension(identifier: "b", name: "Beta", isEnabled: false, disableReasons: .other),
        ]
        profile.onExtensionsChange?()
        #expect(said == ["Alpha was turned off: its update asks for more access"])
        #expect(bridge.extensionsAwaitingApproval(profileID: profileID) == [WaitingExtension(id: "a", name: "Alpha")])
        let listed = Dictionary(uniqueKeysWithValues: await bridge.installedExtensions(profileID: profileID).map { ($0.id, $0) })
        #expect(listed["a"]?.newAccess?.lines == PermissionDescriptions.lines(permissions: ["bookmarks"], matchPatterns: []))
        #expect(listed["a"]?.newAccess?.lines.isEmpty == false)
        #expect(listed["a"]?.newAccess?.apis == ["bookmarks"])
        #expect(listed["b"]?.newAccess == nil && listed["b"]?.isBlocked == true)
        // Still waiting: not announced again.
        profile.onExtensionsChange?()
        #expect(said.count == 1)

        let request = try #require(listed["a"]?.newAccess)
        await model.approveNewAccess("a", name: "Alpha", request: request, profileID: profileID)
        #expect(profile.approvedPermissions == ["a"])
        #expect(profile.approvedRequests.first?.apis == ["bookmarks"], "Only what was shown is sent")
        #expect(said.last == "Turned on Alpha with its new access")
        // The engine refusing (it asks for something else now) is said, not announced as done.
        profile.approvalSucceeds = false
        await model.approveNewAccess("a", name: "Alpha", request: request, profileID: profileID)
        #expect(model.alertMessage?.contains("changed since you reviewed it") == true)
    }

    /// Extensions installed before pins came had buttons; they're pinned once per profile, and
    /// an extension unpinned afterwards stays unpinned at later launches.
    @Test func existingExtensionsArePinnedOncePerProfile() async throws {
        let suite = "AxoTests.pins.\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let profile = try #require(FakeProfile.made[profileID])
        profile.extensions = [FakeExtension(identifier: "a", name: "Alpha"), FakeExtension(identifier: "b", name: "Beta")]
        profile.pinnedExtensionIDs = ["b"]

        // A profile nothing has shown yet isn't loaded just for this.
        let work = try await store.createProfile(name: "Work")
        let pinning = ChromiumExtensionBridge(model: model, engine: engine, store: store, settings: settings)
        try await waitUntil { profile.pinnedExtensionIDs == ["b", "a"] }
        #expect(settings.stringArray(forKey: ChromiumExtensionBridge.pinnedOnceKey) == [profileID.uuidString])
        #expect(!engine.isFollowing(work.id), "Work wasn't loaded")
        #expect(FakeProfile.made[work.id] == nil)

        profile.setExtension("a", pinned: false)
        pinning.pinExistingExtensionsOnce()
        #expect(profile.pinnedExtensionIDs == ["b"], "Done once; the person's unpin stays")
        let later = ChromiumExtensionBridge(model: model, engine: engine, store: store, settings: settings)
        later.pinExistingExtensionsOnce()
        #expect(profile.pinnedExtensionIDs == ["b"], "Not again at a later launch")
    }
}

/// A wait that ran out of time, naming where it was.
private struct WaitTimedOut: Error, CustomStringConvertible {
    let location: SourceLocation
    var description: String { "Waited five seconds at \(location) and the condition never held." }
}

/// Waits up to five seconds for `condition`.
@MainActor
private func waitUntil(async condition: () async throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
        guard ContinuousClock.now < deadline else { throw WaitTimedOut(location: sourceLocation) }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw WaitTimedOut(location: sourceLocation) }
        try await Task.sleep(for: .milliseconds(20))
    }
}
