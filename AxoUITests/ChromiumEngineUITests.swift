//
//  ChromiumEngineUITests.swift
//  AxoUITests
//

import AppKit
import XCTest

/// Axo running its tabs on the Chromium engine (Phase 1 of docs/chromium-engine.md).
///
/// Opt-in, like the real-extension tests: it needs a Debug build with the engine embedded (a
/// built axo-chromium checkout; see scripts/embed-chromium-engine.sh). Run it with
/// `TEST_RUNNER_AXO_CHROMIUM_UI_TESTS=1 xcodebuild … test -only-testing:AxoUITests/ChromiumEngineUITests`.
final class ChromiumEngineUITests: XCTestCase {
    override class func setUp() {
        super.setUp()
        AxoUITests.connectRunnerToWindowServer()
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["AXO_CHROMIUM_UI_TESTS"] == "1",
            "Set AXO_CHROMIUM_UI_TESTS=1 (TEST_RUNNER_AXO_CHROMIUM_UI_TESTS for xcodebuild) with the engine embedded."
        )
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIApplication().terminate() }
        try await super.tearDown()
    }

    /// Launches Axo in UI testing mode on the Chromium engine.
    @MainActor
    private func launchChromiumApp(extensionFolder: URL? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchEnvironment["AXO_UI_TESTING_CHROMIUM"] = "1"
        if let extensionFolder {
            app.launchEnvironment["AXO_UI_TESTING_EXTENSION"] = extensionFolder.path
        }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        AxoUITests.bringToFront(app)
        return app
    }

    /// An extension's toolbar button shows its badge, and clicking it opens its popup, with
    /// Chromium running the extension. The same extension as the WebKit test
    /// (testExtensionToolbarButtonOpensItsPopup).
    @MainActor
    func testExtensionToolbarButtonOpensItsPopupInChromium() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestExtension-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Helper", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "action": {"default_title": "Axo Helper", "default_popup": "popup.html"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "chrome.action.setBadgeText({ text: '3' });".write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>Helper</title><body style='width:240px'><p>Hello from Axo Helper</p></body>"
            .write(to: folder.appending(path: "popup.html"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))
        // Toolbar buttons belong to a page, so open one.
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)

        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Helper'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        expectation(for: NSPredicate(format: "label CONTAINS '3'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)

        button.click()
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.popovers.firstMatch.staticTexts["Hello from Axo Helper"].waitForExistence(timeout: 15))
    }

    /// An extension's keyboard shortcuts (chrome.commands) are menu items under Tabs › Extension
    /// Shortcuts, and pressing them while the page has keyboard focus runs them: ⌘⇧Y reaches the
    /// extension's chrome.commands.onCommand (which sets its badge), and ⌘⇧U opens its popup.
    @MainActor
    func testExtensionShortcutsRunWhileThePageHasFocus() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestShortcuts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Shortcuts", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "action": {"default_title": "Axo Shortcuts", "default_popup": "popup.html"},
         "background": {"service_worker": "bg.js"},
         "commands": {
           "_execute_action": {"suggested_key": {"default": "Ctrl+Shift+U"}},
           "mark": {"suggested_key": {"default": "Ctrl+Shift+Y"}, "description": "Mark the button"}}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "chrome.commands.onCommand.addListener(() => chrome.action.setBadgeText({ text: 'OK' }));"
            .write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>Shortcuts</title><body style='width:240px'><p>Opened by a shortcut</p></body>"
            .write(to: folder.appending(path: "popup.html"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Shortcuts'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))

        let markItem = app.menuBars.menuItems["Axo Shortcuts: Mark the button"]
        XCTAssertTrue(markItem.waitForExistence(timeout: 10), "The shortcut is a menu item")

        // Keyboard focus in the page, where Chromium sees key presses first.
        app.webViews.firstMatch.exists ? app.webViews.firstMatch.click() : app.windows.firstMatch.click()
        app.typeKey("y", modifierFlags: [.command, .shift])
        expectation(for: NSPredicate(format: "label CONTAINS 'OK'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)

        app.typeKey("u", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.popovers.firstMatch.staticTexts["Opened by a shortcut"].waitForExistence(timeout: 15))
    }

    /// An extension's permission request (chrome.permissions.request) is Axo's alert, not
    /// Chrome's dialog, and choosing Allow grants it.
    @MainActor
    func testExtensionPermissionRequestsAreAxosAlerts() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestPermissions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Asker", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "action": {"default_title": "Axo Asker"}, "background": {"service_worker": "bg.js"},
         "optional_permissions": ["clipboardRead"]}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try """
        chrome.action.onClicked.addListener(async () => {
          const granted = await chrome.permissions.request({ permissions: ['clipboardRead'] });
          chrome.action.setBadgeText({ text: granted ? 'YES' : 'NO' });
        });
        """.write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Asker'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))

        button.click()
        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "Axo's alert, not Chrome's dialog")
        XCTAssertTrue(alert.staticTexts["“Axo Asker” wants more access"].exists)
        alert.buttons["Allow"].click()

        expectation(for: NSPredicate(format: "label CONTAINS 'YES'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)
    }

    /// Right-clicking a page shows Axo's own menu (not Chromium's), with extensions' items, and
    /// choosing an extension's item runs it.
    @MainActor
    func testRightClickShowsAxosMenuWithExtensionItems() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestMenu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Marker", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "permissions": ["contextMenus"], "action": {"default_title": "Axo Marker"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try """
        chrome.runtime.onInstalled.addListener(() =>
          chrome.contextMenus.create({ id: 'mark', title: 'Mark This Page', contexts: ['all'] }));
        chrome.contextMenus.onClicked.addListener(() => chrome.action.setBadgeText({ text: 'OK' }));
        """.write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p style='font-size:60px'>Right-click me</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Marker'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))

        // The page column's middle, away from the sidebar.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).rightClick()
        let mark = app.menuItems["Mark This Page"]
        XCTAssertTrue(mark.waitForExistence(timeout: 10), "Axo's menu has the extension's item")
        XCTAssertTrue(app.menuItems["Reload"].exists, "and Axo's own items")
        mark.click()

        expectation(for: NSPredicate(format: "label CONTAINS 'OK'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)
    }

    /// A link with a `download` attribute saves the file through Axo's downloads list on
    /// Chromium, as on WebKit (testDownloadingAFileShowsItInTheDownloadsList).
    @MainActor
    func testPageDownloadsShowInAxosList() throws {
        let app = launchChromiumApp()
        _ = openPage(
            "<title>Files</title><body style='margin:0'><a href='data:text/plain,hello' download='hello.txt' style='display:block;width:100vw;height:100vh'>Get hello</a></body>",
            titled: "Files", in: app
        )
        clickPage(in: app)
        assertDownloadListed("hello.txt", in: app)
    }

    /// The page menu's Download Linked File saves the link through Axo's downloads list, named
    /// by the link's `download` attribute.
    @MainActor
    func testDownloadLinkedFileShowsInAxosList() throws {
        let app = launchChromiumApp()
        _ = openPage(
            "<title>Files</title><body style='margin:0'><a href='data:text/plain,hello' download='linked.txt' style='display:block;width:100vw;height:100vh'>Get linked</a></body>",
            titled: "Files", in: app
        )
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)).rightClick()
        let item = app.windows.firstMatch.menuItems["Download Linked File"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.click()
        assertDownloadListed("linked.txt", in: app)
    }

    /// Opens the downloads list and checks it has a finished row for `filename`: not failed,
    /// cancelled, or still running (whose status reads "5 bytes of 5 bytes").
    @MainActor
    private func assertDownloadListed(_ filename: String, in app: XCUIApplication) {
        let downloadsButton = app.buttons["downloadsButton"]
        XCTAssertTrue(downloadsButton.waitForExistence(timeout: 15))
        // The footer's Downloads is always there (#67); "None" changes once the download arrives.
        expectation(for: NSPredicate(format: "value != 'None'"), evaluatedWith: downloadsButton)
        waitForExpectations(timeout: 15)
        downloadsButton.click()
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'downloadRow' AND label CONTAINS %@", filename))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "The list names the file")
        let finished = rows.matching(NSPredicate(
            format: "NOT (label CONTAINS 'Failed' OR label CONTAINS 'Cancelled' OR label CONTAINS ' of ')"
        )).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 10), "The download finished: \(rows.firstMatch.label)")
    }

    /// An extension's side panel (chrome.sidePanel) shows beside the page in Axo's window when
    /// its toolbar button is clicked, and its close button hides it.
    @MainActor
    func testExtensionSidePanelShowsBesideThePage() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestPanel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Panel", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "permissions": ["sidePanel"], "action": {"default_title": "Axo Panel"},
         "side_panel": {"default_path": "panel.html"}, "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });"
            .write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>Panel</title><p>Hello from the side panel</p>"
            .write(to: folder.appending(path: "panel.html"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Panel'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))

        button.click()
        let panel = app.descendants(matching: .any)["extensionSidePanel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 15), "The panel shows in Axo's window")
        XCTAssertTrue(panel.staticTexts["Axo Panel"].exists, "Titled with the extension's name")
        XCTAssertTrue(panel.staticTexts["Hello from the side panel"].waitForExistence(timeout: 15), "Showing its page")

        panel.buttons["closeExtensionSidePanel"].click()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: panel)
        waitForExpectations(timeout: 10)
    }

    /// The Extensions window's Allow User Scripts switch, shown for an extension that uses
    /// chrome.userScripts, makes the API available to it.
    @MainActor
    func testAllowUserScriptsTurnsOnTheAPI() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestScripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Scripter", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "permissions": ["userScripts"], "action": {"default_title": "Axo Scripter"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "chrome.action.onClicked.addListener(() => chrome.action.setBadgeText({ text: chrome.userScripts ? 'YES' : 'NO' }));"
            .write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Scripter'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        button.click()
        expectation(for: NSPredicate(format: "label CONTAINS 'NO'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)

        app.typeKey("e", modifierFlags: [.command, .shift])
        let window = app.descendants(matching: .any)["extensionsWindow"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let allow = window.checkBoxes["allowUserScripts"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "Shown for an extension that uses user scripts")
        allow.click()
        let done = app.sheets.firstMatch.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The Extensions window stays open")
        done.click()

        button.click()
        expectation(for: NSPredicate(format: "label CONTAINS 'YES'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)
    }

    /// Extensions see the sidebar as bookmarks (chrome.bookmarks): the Space is a folder in the
    /// other bookmarks, and a bookmark an extension creates there becomes a pinned tab. The
    /// extension names the Space in its badge, then adds the bookmark, which isn't loaded.
    @MainActor
    func testExtensionsSeeTheSidebarAsBookmarks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestBookmarks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Bookmarker", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "permissions": ["bookmarks"], "action": {"default_title": "Axo Bookmarker"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try """
        chrome.action.onClicked.addListener(async () => {
          const [root] = await chrome.bookmarks.getTree();
          const space = root.children[1].children[0];
          await chrome.action.setBadgeText({ text: space.title });
          await chrome.bookmarks.create({ parentId: space.id, title: 'Axo Docs', url: 'https://docs.example/' });
        });
        """.write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Bookmarker'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        button.click()

        expectation(for: NSPredicate(format: "label CONTAINS 'Home'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)
        XCTAssertTrue(sidebar.staticTexts["Axo Docs"].waitForExistence(timeout: 15), "The new bookmark is a pinned tab")
    }

    /// History an extension adds (chrome.history.addUrl) reaches Axo's history, so the command
    /// bar finds it. The engine keeps its own copy of history for visited links and extensions.
    @MainActor
    func testExtensionsHistoryReachesAxosHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestHistory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Historian", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "permissions": ["history"], "action": {"default_title": "Axo Historian"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try """
        chrome.action.onClicked.addListener(async () => {
          await chrome.history.addUrl({ url: 'https://axo-historian.example/' });
          await chrome.action.setBadgeText({ text: 'ADD' });
        });
        """.write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Historian'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        button.click()
        expectation(for: NSPredicate(format: "label CONTAINS 'ADD'"), evaluatedWith: button)
        waitForExpectations(timeout: 15)

        app.typeKey("t", modifierFlags: .command)
        let commandField = app.textFields["commandField"]
        XCTAssertTrue(commandField.waitForExistence(timeout: 5))
        commandField.typeText("axo-historian")
        let result = app.descendants(matching: .any)["commandBar"].buttons
            .matching(NSPredicate(format: "label CONTAINS 'axo-historian.example'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), "The command bar finds the page in Axo's history")
    }

    /// Clicks the middle of the page, right of the sidebar. (Chromium's page view has its own
    /// accessibility, so it doesn't keep Axo's "webContent" identifier.)
    @MainActor
    private func clickPage(in app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)).click()
    }

    /// Opens a page in a new tab and waits for its title in the sidebar.
    @MainActor
    private func openPage(_ html: String, titled title: String, in app: XCUIApplication) -> XCUIElement {
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,\(html)", in: app)
        XCTAssertTrue(sidebar.staticTexts[title].waitForExistence(timeout: 30))
        return sidebar
    }

    /// A page's confirm() is Axo's alert, and the answer reaches the page.
    @MainActor
    func testJavaScriptDialogsAreAxosAlerts() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Asking</title><script>setTimeout(() => document.title = confirm('Keep going?') ? 'Confirmed' : 'Declined', 300)</script>",
            titled: "Asking", in: app
        )
        let ok = app.sheets.firstMatch.buttons["OK"]
        XCTAssertTrue(ok.waitForExistence(timeout: 15), "Axo's alert shows the dialog")
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Keep going?"].exists)
        ok.click()
        XCTAssertTrue(sidebar.staticTexts["Confirmed"].waitForExistence(timeout: 10))
    }

    /// A page's file field opens Axo's Open panel; cancelling reaches the page.
    @MainActor
    func testFileUploadsUseAxosOpenPanel() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Upload</title><label style='display:block;width:100vw;height:100vh'><input type=file id=f style='width:100%;height:100%' oncancel=\"document.title='Cancelled'\" onchange=\"document.title='Chosen'\"></label>",
            titled: "Upload", in: app
        )
        clickPage(in: app)
        let cancel = app.sheets.firstMatch.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "Axo's Open panel appears")
        cancel.click()
        XCTAssertTrue(sidebar.staticTexts["Cancelled"].waitForExistence(timeout: 10))
    }

    /// A page asking to fill the screen shows alone, without the sidebar or toolbar; Esc ends it,
    /// and the page knows. (The window going full screen isn't checked: macOS doesn't make
    /// windows full screen while UI tests drive the app, even from the green button.)
    @MainActor
    func testPagesFillTheWindowUntilEscape() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Video</title><body style='margin:0' onclick='document.documentElement.requestFullscreen()'><div style='width:100vw;height:100vh'></div><script>document.onfullscreenchange = () => document.title = document.fullscreenElement ? 'Full' : 'Back'</script></body>",
            titled: "Video", in: app
        )
        clickPage(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["fullscreenPage"].waitForExistence(timeout: 15), "Only the page shows")
        XCTAssertFalse(sidebar.exists)
        XCTAssertFalse(app.buttons["backButton"].exists, "The toolbar is hidden too")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sidebar.staticTexts["Back"].waitForExistence(timeout: 15), "The page left full screen, and the sidebar is back")
    }

    /// Chromium pages stay below the window toolbar whenever it shows (#167, first seen on
    /// Chromium): a red bar at the page's very top shows just under the toolbar, through hiding and
    /// showing the sidebar, a Space switch, and the command bar. Pixels, since Chromium draws here.
    @MainActor
    func testPagesStayBelowTheToolbar() throws {
        let app = launchChromiumApp()
        let sidebar = openPage("<title>Bar</title><body style='margin:0'><div style='height:30px;background:rgb(255,0,0)'></div></body>",
                               titled: "Bar", in: app)
        let window = app.windows.firstMatch
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Hide Address Bar in Sidebar"].click()

        func redBarShowsBelowTheToolbar(_ step: String) {
            let toolbar = window.toolbars.firstMatch
            XCTAssertTrue(toolbar.waitForExistence(timeout: 5), "\(step): the toolbar shows")
            sleep(1)
            let shot = window.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = step
            attachment.lifetime = .keepAlways
            add(attachment)
            guard let image = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return XCTFail("No picture") }
            let scale = CGFloat(image.width) / window.frame.width
            // The page column's middle, a few points under the toolbar's bottom edge.
            let pageMidX = (max(sidebar.exists ? sidebar.frame.maxX : window.frame.minX, window.frame.minX) + window.frame.maxX) / 2
            let point = CGPoint(x: (pageMidX - window.frame.minX) * scale, y: (toolbar.frame.maxY - window.frame.minY + 6) * scale)
            var pixel = [UInt8](repeating: 0, count: 4)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: -point.x, y: point.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
            XCTAssertTrue(pixel[0] > 200 && pixel[1] < 80 && pixel[2] < 80,
                          "\(step): the page's red top bar shows under the toolbar, got \(pixel.prefix(3))")
        }

        redBarShowsBelowTheToolbar("With the address bar hidden")
        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(sidebar.waitForNonExistence(timeout: 5))
        redBarShowsBelowTheToolbar("Sidebar hidden")
        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        redBarShowsBelowTheToolbar("Sidebar shown again")
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.textFields["commandField"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.textFields["commandField"].waitForNonExistence(timeout: 5))
        redBarShowsBelowTheToolbar("After the command bar")
    }

    /// window.open keeps the new page connected to its opener: it's a sidebar tab whose page can
    /// reach window.opener.
    @MainActor
    func testWindowOpenKeepsTheOpener() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Opener</title><script>function go() { const w = window.open(''); w.document.title = w.opener === window ? 'Has opener' : 'No opener' }</script><body style='margin:0' onclick='go()'><div style='width:100vw;height:100vh'></div></body>",
            titled: "Opener", in: app
        )
        clickPage(in: app)
        XCTAssertTrue(sidebar.staticTexts["Has opener"].waitForExistence(timeout: 15), "A tab connected to the page that opened it")
    }

    /// Links that open a new tab, the ways pages do it: a target="_blank" link, ⌘-click, and a
    /// window opened blank whose address the page sets afterwards. Each must become a sidebar tab
    /// showing the link's site. Links point at a closed loopback port, so nothing leaves the
    /// machine; the tabs show Can't Connect, titled by their host.
    @MainActor
    func testNewTabLinksOpenAsTabs() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Links</title><body style='margin:0'><a id=blank target=_blank href='http://127.0.0.1:9/blank' style='display:block;height:33vh'>Blank</a><a id=plain href='http://127.0.0.1:9/plain' style='display:block;height:33vh'>Plain</a><div id=late style='height:34vh' onclick=\"const w = window.open('about:blank'); w.location = 'http://127.0.0.1:9/late'\">Late</div></body>",
            titled: "Links", in: app
        )
        let window = app.windows.firstMatch
        let rows = { sidebar.staticTexts.matching(NSPredicate(format: "value == '127.0.0.1' OR label == '127.0.0.1'")).count }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        // target="_blank": a new tab, selected.
        // The page takes a moment to take clicks after its title shows.
        sleep(1)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.12)).click()
        let opened = expectation(for: NSPredicate { _, _ in rows() >= 1 }, evaluatedWith: nil)
        wait(for: [opened], timeout: 15)
        shot("After target=_blank")
        let address = app.descendants(matching: .any)["sidebarAddressBar"]
        XCTAssertTrue((address.value as? String ?? "").contains("127.0.0.1:9/blank"), "The new tab is selected: \(address.value ?? "none")")

        // Back to the links page; ⌘-click opens in the background.
        sidebar.staticTexts["Links"].click()
        XCTAssertTrue(sidebar.staticTexts["Links"].waitForExistence(timeout: 5))
        sleep(1)
        XCUIElement.perform(withKeyModifiers: .command) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.45)).click()
        }
        let second = expectation(for: NSPredicate { _, _ in rows() >= 2 }, evaluatedWith: nil)
        wait(for: [second], timeout: 15)
        shot("After command-click")
        XCTAssertTrue((address.value as? String ?? "").contains("data:text/html"), "⌘-click stays on the page: \(address.value ?? "none")")

        // A window opened blank, then sent somewhere.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8)).click()
        let third = expectation(for: NSPredicate { _, _ in rows() >= 3 }, evaluatedWith: nil)
        wait(for: [third], timeout: 15)
        shot("After a late window.open")
        let late = expectation(for: NSPredicate(format: "value CONTAINS '127.0.0.1:9/late'"), evaluatedWith: address)
        wait(for: [late], timeout: 15)
    }

    /// X's links: anchors with rel="noopener noreferrer", and window.open with "noopener".
    @MainActor
    func testNoopenerLinksOpenAsTabs() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Noopener</title><body style='margin:0'><a target=_blank rel='noopener noreferrer nofollow' href='http://127.0.0.1:9/anchor' style='display:block;height:50vh'>Anchor</a><div style='height:50vh' onclick=\"window.open('http://127.0.0.1:9/script', '_blank', 'noopener')\">Script</div></body>",
            titled: "Noopener", in: app
        )
        let window = app.windows.firstMatch
        let address = app.descendants(matching: .any)["sidebarAddressBar"]
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        sleep(1)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.25)).click()
        let anchor = expectation(for: NSPredicate(format: "value CONTAINS '127.0.0.1:9/anchor'"), evaluatedWith: address)
        wait(for: [anchor], timeout: 15)
        shot("After noopener anchor")
        XCTAssertEqual(app.sheets.count, 0, "No alert")
        sidebar.staticTexts["Noopener"].click()
        sleep(2)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.75)).click()
        let script = expectation(for: NSPredicate(format: "value CONTAINS '127.0.0.1:9/script'"), evaluatedWith: address)
        wait(for: [script], timeout: 15)
        shot("After noopener window.open")
        XCTAssertEqual(app.sheets.count, 0, "No alert")
    }

    /// A new-tab link on a favorite's page opens a tab after the Space's tabs (#234); it showed
    /// "Axo couldn't open a new tab", since a favorite isn't one of the Space's tabs.
    @MainActor
    func testNewTabLinksFromAFavorite() throws {
        let app = launchChromiumApp()
        _ = openPage(
            "<title>Fave</title><body style='margin:0'><a target=_blank href='http://127.0.0.1:9/fromfave' style='display:block;height:100vh'>Go</a></body>",
            titled: "Fave", in: app
        )
        app.menuBars.menuItems["Add to Favorites"].click()
        let tile = app.buttons["favoriteTile"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.click()
        sleep(2)
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()
        let address = app.descendants(matching: .any)["sidebarAddressBar"]
        let opened = expectation(for: NSPredicate(format: "value CONTAINS '127.0.0.1:9/fromfave'"), evaluatedWith: address)
        wait(for: [opened], timeout: 15)
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "After a favorite's new-tab link"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(app.sheets.count, 0, "No \"Axo couldn't open a new tab\" alert")
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].staticTexts["127.0.0.1"].exists, "A tab in the sidebar")
    }

    /// A link leaving a pinned tab's site opens in Peek, and the pinned tab stays where it was:
    /// Chromium asks Axo before following a link click, as WebKit does. The link points at a
    /// closed loopback port, so nothing leaves the machine.
    @MainActor
    func testLinksFromPinnedTabsOpenInPeek() throws {
        let app = launchChromiumApp()
        let sidebar = openPage(
            "<title>Home</title><body style='margin:0'><a href='http://127.0.0.1:9/far' style='display:block;width:100vw;height:100vh'>Far away</a></body>",
            titled: "Home", in: app
        )
        app.typeKey("p", modifierFlags: [.command, .control])
        XCTAssertTrue(sidebar.descendants(matching: .any)["pinnedSection"].waitForExistence(timeout: 5))

        clickPage(in: app)
        let peek = app.descendants(matching: .any)["peek"]
        XCTAssertTrue(peek.waitForExistence(timeout: 10), "The link opens in Peek")
        XCTAssertTrue(peek.staticTexts["127.0.0.1"].waitForExistence(timeout: 10), "Peek shows the clicked link")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(peek.waitForNonExistence(timeout: 5), "Esc closes Peek")
        // Long enough for a navigation that wasn't stopped to reach the closed port and fail.
        sleep(2)
        XCTAssertTrue(sidebar.staticTexts["Home"].exists, "The pinned tab stayed on its page")
        XCTAssertFalse(sidebar.staticTexts["127.0.0.1"].exists, "The pinned tab didn't navigate to the link")
    }

    /// Find in page works on Chromium pages: a word on the page is found, one that isn't says
    /// "No matches", and Esc closes the find bar.
    @MainActor
    func testFindInPage() throws {
        let app = launchChromiumApp()
        // The word is far down the page, and the page renames itself when the find scrolls to it.
        let sidebar = openPage(
            "<title>Pond</title><script>onscroll = () => document.title = 'Scrolled'</script><p>Axolotls</p><div style='height:4000px'></div><p>They live in lakes.</p>",
            titled: "Pond", in: app
        )

        app.typeKey("f", modifierFlags: .command)
        let field = app.textFields["findField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeText("lakes")
        XCTAssertTrue(sidebar.staticTexts["Scrolled"].waitForExistence(timeout: 10), "The find goes to the word")
        // Typing replaced each earlier find, whose "no match" answers don't show.
        XCTAssertTrue(app.staticTexts["findNoMatches"].waitForNonExistence(timeout: 3))

        app.typeKey("a", modifierFlags: .command)
        app.typeText("ocean")
        XCTAssertTrue(app.staticTexts["findNoMatches"].waitForExistence(timeout: 5))

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    /// Summarize Page reads a Chromium page's text through the engine's isolated world. UI tests
    /// use a predictable stand-in for the on-device model, which repeats the title and text.
    @MainActor
    func testSummarizePageReadsChromiumPages() throws {
        let app = launchChromiumApp()
        _ = openPage("<title>Story</title><p>Axolotls regrow limbs.</p>", titled: "Story", in: app)

        // No button while the sidebar shows (#67): View › Summarize Page.
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Summarize Page"].click()
        let summary = app.staticTexts["summaryText"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(summary.value as? String, "• Story: Axolotls regrow limbs.")
    }

    /// ⌥⌘I opens Chromium's DevTools docked in Axo's window, beside the page, which makes room
    /// rather than drawing under it; its Console runs code in the page; and ⌥⌘I closes it, giving
    /// the page the whole column back. The Chromium version of testWebInspectorOpens.
    @MainActor
    func testDevToolsDocksBesideThePage() throws {
        let app = launchChromiumApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Inspect</title><h1>Inspect me</h1>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Inspect"].waitForExistence(timeout: 15))
        let page = app.webViews.matching(NSPredicate(format: "label == 'Inspect'")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        let fullPage = page.frame

        app.typeKey("i", modifierFlags: [.command, .option])

        let elements = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Elements' OR title == 'Elements' OR value == 'Elements'"))
            .firstMatch
        XCTAssertTrue(elements.waitForExistence(timeout: 20), "DevTools' front end loaded")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(elements.frame), "Docked inside Axo's window, not a window of its own")
        let shrunk = NSPredicate { _, _ in page.frame.width < fullPage.width - 100 || page.frame.height < fullPage.height - 50 }
        wait(for: [expectation(for: shrunk, evaluatedWith: nil)], timeout: 10)
        XCTAssertFalse(page.frame.contains(elements.frame), "The page makes room for DevTools")

        let screenshot = app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Docked DevTools"
        attachment.lifetime = .keepAlways
        add(attachment)

        let console = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Console' OR title == 'Console'")).firstMatch
        XCTAssertTrue(console.waitForExistence(timeout: 5))
        console.click()
        let prompt = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Console prompt' OR identifier == 'console-prompt'")).firstMatch
        if prompt.waitForExistence(timeout: 5) { prompt.click() }
        app.typeText("document.title + ' from the console'\n")
        let output = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Inspect from the console' OR value CONTAINS 'Inspect from the console'"))
            .firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 10), "The console ran code in the page")

        // Pressed while DevTools' Console has keyboard focus: it reaches Axo's menu.
        app.typeKey("i", modifierFlags: [.command, .option])
        let restored = NSPredicate { _, _ in page.frame == fullPage }
        wait(for: [expectation(for: restored, evaluatedWith: nil)], timeout: 10)
        XCTAssertFalse(elements.exists, "DevTools closed")
    }

    /// The Extensions window's "Inspect Background Page" opens DevTools for an extension's service
    /// worker in a window of Axo's own, and Develop › Inspect Extension Popup inspects its popup (#45).
    @MainActor
    func testExtensionsServiceWorkerAndPopupCanBeInspected() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoUITestInspect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Inspected", "version": "1.0", "manifest_version": 3, "description": "UI test extension.",
         "action": {"default_title": "Axo Inspected", "default_popup": "popup.html"},
         "background": {"service_worker": "bg.js"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "chrome.action.setBadgeText({ text: '1' });".write(to: folder.appending(path: "bg.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>Inspected popup</title><p>Popup</p>".write(to: folder.appending(path: "popup.html"), atomically: true, encoding: .utf8)

        let app = launchChromiumApp(extensionFolder: folder)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Page</title><p>Page</p>", in: app)
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'extensionButton' AND label CONTAINS 'Axo Inspected'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))

        app.typeKey("e", modifierFlags: [.command, .shift])
        let window = app.descendants(matching: .any)["extensionsWindow"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        // Inspect is a developer tool (#131).
        let developerMode = window.descendants(matching: .any)["extensionsDeveloperMode"]
        XCTAssertTrue(developerMode.waitForExistence(timeout: 10))
        developerMode.click()
        let inspect = window.buttons["Inspect Axo Inspected Background Page"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 10))
        inspect.click()
        let devTools = app.windows.matching(NSPredicate(format: "title BEGINSWITH 'DevTools'")).firstMatch
        XCTAssertTrue(devTools.waitForExistence(timeout: 20), "The service worker's DevTools opens in a window of Axo's")
        devTools.typeKey("w", modifierFlags: .command)
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: devTools)
        waitForExpectations(timeout: 10)
        let done = app.sheets.firstMatch.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The Extensions window stays open")
        done.click()
        let nothingToInspect = NSPredicate(format: "label CONTAINS 'no background page' OR value CONTAINS 'no background page'")
        XCTAssertFalse(app.descendants(matching: .any).matching(nothingToInspect).firstMatch.exists, "No 'nothing to inspect' message")

        // Develop › Inspect Extension Popup › the extension (the toolbar button's menu has it too).
        let develop = app.menuBars.menuBarItems["Develop"]
        develop.click()
        let submenu = app.menuBars.menuItems["Inspect Extension Popup"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5))
        submenu.hover()
        let inspectPopup = submenu.menuItems["Axo Inspected"]
        XCTAssertTrue(inspectPopup.waitForExistence(timeout: 5))
        inspectPopup.click()
        let popupDevTools = app.windows.matching(NSPredicate(format: "title CONTAINS 'popup.html'")).firstMatch
        XCTAssertTrue(popupDevTools.waitForExistence(timeout: 20), "The popup's DevTools opens in a window of Axo's")
        // DevTools taking focus, and clicks elsewhere, leave the popup open: closing it would end
        // its DevTools.
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        app.windows.matching(NSPredicate(format: "title BEGINSWITH 'DevTools'")).firstMatch.click()
        sleep(1)
        XCTAssertTrue(popover.exists, "The inspected popup stays open")
        XCTAssertTrue(popupDevTools.exists, "And so does its DevTools")
        // Closing its DevTools closes the popup.
        popupDevTools.typeKey("w", modifierFlags: .command)
        expectation(for: closed, evaluatedWith: popover)
        waitForExpectations(timeout: 10)
    }

    /// A tab loads its page in Chromium. The page names the engine from its user agent, which
    /// says "Chrome/" only in Chromium, so the test can't pass on WebKit.
    @MainActor
    func testATabLoadsInChromium() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchEnvironment["AXO_UI_TESTING_CHROMIUM"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        AxoUITests.bringToFront(app)

        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))
        AxoUITests.openPage("data:text/html,<title>Loading</title><h1>Hello from Axo</h1><script>document.title = navigator.userAgent.includes('Chrome/') ? 'Chromium page' : 'WebKit page'</script>", in: app)

        let chromium = sidebar.staticTexts["Chromium page"]
        let webKit = sidebar.staticTexts["WebKit page"]
        let loaded = NSPredicate { _, _ in chromium.exists || webKit.exists }
        wait(for: [expectation(for: loaded, evaluatedWith: nil)], timeout: 30)
        XCTAssertTrue(chromium.exists, "The tab ran in Chromium, not WebKit")
        XCTAssertFalse(webKit.exists)
    }
}
