import XCTest

/// Runs Xcode's accessibility audit on each part of Axo's interface.
final class AccessibilityAuditTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        AxoUITests.connectRunnerToWindowServer()
    }

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIApplication().terminate() }
        try await super.tearDown()
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launchArguments += ["-__WebInspectorPageGroupLevel1__.WebKit2InspectorStartsAttached", "YES"]
        // For the mini window screen (a closed loopback port, so nothing loads).
        app.launchEnvironment["AXO_UI_TESTING_EXTERNAL_URL"] = "http://localhost:9/from-another-app"
        app.launch()
        AxoUITests.bringToFront(app)
        return app
    }

    /// Audits the app now and fails on every issue except ones macOS itself creates.
    ///
    /// Contrast isn't audited: the sidebar's translucent material, system views like
    /// `ContentUnavailableView`, and web pages' own text all give unreliable readings, and Axo
    /// uses system colors throughout.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        let containerFrames = (app.windows.allElementsBoundByIndex + app.sheets.allElementsBoundByIndex
            + app.popovers.allElementsBoundByIndex).map(\.frame)
        let sliderFrames = app.sliders.allElementsBoundByIndex.filter { !$0.label.isEmpty }.map(\.frame)
        try app.performAccessibilityAudit(for: .all.subtracting(.contrast)) { issue in
            guard let element = issue.element else {
                // Reported with no element while a text field's system field editor has focus.
                return true
            }
            // Read everything from one snapshot: querying an element that disappeared mid-audit
            // (a loading bar, say) would fail the test, while a snapshot just throws.
            guard let snapshot = try? element.snapshot() else { return true }
            // The Touch Bar, the text input menu ("emoji & symbols"), and the Siri and Dictation
            // orb belong to macOS.
            if snapshot.elementType == .touchBar || snapshot.label == "emoji & symbols" { return true }
            @MainActor func containsSiriOrb(_ s: XCUIElementSnapshot) -> Bool {
                s.identifier == "siri" || s.children.contains(where: containsSiriOrb)
            }
            if containsSiriOrb(snapshot) { return true }
            // A tab row named by its page's host because the page has no title (a page that
            // couldn't load, such as 127.0.0.1 in the Can't Connect audit): the audit's word
            // check can't read an address, but VoiceOver reads it as written.
            if issue.auditType == .sufficientElementDescription, snapshot.identifier == "tabRow",
               URL(string: "http://\(snapshot.label)/")?.host() == snapshot.label { return true }
            // A tooltip window (help tag), shown wherever the pointer happens to rest, sometimes
            // with no text while it appears. The text belongs to the control's `.help`, which
            // VoiceOver reads on the control itself, and the audit checks those controls.
            if snapshot.elementType == .helpTag { return true }
            // A slider's thumb: AppKit's NSSlider exposes it as a value indicator child with no
            // description of its own. VoiceOver reads the slider, which has a label and value,
            // so only thumbs inside a labeled slider are let through.
            if snapshot.elementType == .valueIndicator,
               sliderFrames.contains(where: { $0.contains(snapshot.frame) }) { return true }
            // Containers SwiftUI creates and gives no way to label. VoiceOver moves straight into
            // unlabeled groups, so they don't get in the way.
            if snapshot.identifier.isEmpty, snapshot.label.isEmpty {
                // NSPopover itself, and hosting groups that fill a window, sheet, or popover.
                if snapshot.elementType == .popover { return true }
                if snapshot.elementType == .group,
                   containerFrames.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(snapshot.frame) && $0.width - snapshot.frame.width < 2 }) {
                    return true
                }
                // The same layer with no role (an element of type "other", with no children),
                // which SwiftUI makes for the page column's overlays in the tabs-at-the-top layout
                // (#136). It has nothing for VoiceOver to read. It spans the page card, which is
                // inset 8 pt from the window's sides.
                if snapshot.elementType == .other, snapshot.children.isEmpty,
                   containerFrames.contains(where: { container in
                       container.insetBy(dx: -1, dy: -1).contains(snapshot.frame)
                           && [0, 2 * 8].contains(where: { abs(container.width - $0 - snapshot.frame.width) < 2 })
                   }) {
                    return true
                }
                if snapshot.elementType == .group {
                    let children = snapshot.children
                    // HSplitView's and VSplitView's host for one pane of a split view.
                    if children.count == 1, children[0].identifier == "splitPane" { return true }
                    // The split view's sidebar column, which holds the address bar.
                    // The split view's sidebar column, which holds the address bar, or above the
                    // page (#170) the sidebar's top row without one.
                    if children.contains(where: { ["sidebarAddressBar", "sidebarAddressField", "addressField", "sidebarTopRow"].contains($0.identifier) }) { return true }
                    // Settings' sidebar column, which holds the window's controls and the list of
                    // panes in a scroll view, and the host of its search field. VoiceOver reads
                    // the controls, the list, and the field.
                    let besideControls = children.filter { $0.identifier != "settingsWindowControls" }
                    if besideControls.count == 1, besideControls[0].elementType == .scrollView,
                       besideControls[0].children.contains(where: { $0.identifier == "settingsPaneList" }) { return true }
                    if children.count == 1, children[0].elementType == .searchField { return true }
                    // A Settings pane that lists items beside a form (Spaces, Profiles), which
                    // fills the detail column. VoiceOver reads its list, buttons, and form.
                    let paneLists: Set<String> = ["spaceList", "profileList"]
                    if children.contains(where: { child in
                        paneLists.contains(child.identifier)
                            || child.children.contains(where: { paneLists.contains($0.identifier) })
                    }) { return true }
                    // A List section header row, which holds only its header text.
                    if children.count == 1, children[0].elementType == .staticText,
                       !children[0].label.isEmpty || !(children[0].value as? String ?? "").isEmpty {
                        return true
                    }
                }
            }
            @MainActor func describe(_ s: XCUIElementSnapshot, depth: Int) -> String {
                let own = "\(s.elementType.rawValue):\(s.identifier):\(s.label):\((s.value as? String) ?? "")"
                guard depth < 3, !s.children.isEmpty else { return own }
                return own + "[" + s.children.map { describe($0, depth: depth + 1) }.joined(separator: ", ") + "]"
            }
            print("AUDIT [\(screen)] \(issue.compactDescription): \(describe(snapshot, depth: 0)) frame=\(snapshot.frame)")
            return false
        }
    }

    /// Tabs at the top (#136): the tab bar with a tab, and the floating tab bar.
    @MainActor
    func testAuditTabsOnTop() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("data:text/html,<title>Pond</title><p>Axolotls.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)
        AxoUITests.selectSettingsPane("general", in: app)
        app.radioButtons["At the top"].click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["tabBar"].waitForExistence(timeout: 5))
        try audit(app, "tabs on top")

        app.buttons["tabBarToggleButton"].click()
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 3)).hover()
        XCTAssertTrue(app.descendants(matching: .any)["floatingTabBar"].waitForExistence(timeout: 5))
        try audit(app, "floating tab bar")
    }

    /// The page's control bar with the navigation bar above the page (#170), with the sidebar
    /// shown and hidden (when it holds the window's controls and Show Sidebar).
    @MainActor
    func testAuditControlBar() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        AxoUITests.selectSettingsPane("general", in: app)
        app.radioButtons["Above the page"].click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["controlBar"].waitForExistence(timeout: 5))
        AxoUITests.openPage("data:text/html,<title>Pond</title><p>Axolotls.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))
        try audit(app, "control bar")

        app.buttons["hideSidebarButton"].click()
        XCTAssertTrue(app.buttons["showSidebarButton"].waitForExistence(timeout: 5))
        try audit(app, "control bar, sidebar hidden")
    }

    /// The address edited in the sidebar (Settings › General › Edit the address in › Sidebar),
    /// with its suggestions below it.
    @MainActor
    func testAuditAddressEditedInTheSidebar() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("data:text/html,<title>Pond</title>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))

        app.typeKey(",", modifierFlags: .command)
        AxoUITests.selectSettingsPane("general", in: app)
        let inSidebar = app.radioButtons["Sidebar"]
        XCTAssertTrue(inSidebar.waitForExistence(timeout: 5))
        inSidebar.click()
        app.typeKey("w", modifierFlags: .command)

        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(app.textFields["sidebarAddressField"].waitForExistence(timeout: 5))
        app.typeText("pond")
        XCTAssertTrue(app.descendants(matching: .any)["addressSuggestions"].waitForExistence(timeout: 5))
        try audit(app, "address edited in the sidebar")
        app.typeKey(.escape, modifierFlags: [])

        // A notice with Undo, after closing the tab (#103).
        XCTAssertTrue(app.textFields["sidebarAddressField"].waitForNonExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["noticeUndoButton"].waitForExistence(timeout: 5))
        try audit(app, "notice")
    }

    /// A page that stopped working (#75): its place, with Reload, and its row's warning. The
    /// Testing menu ends the page's process, as a crash would.
    @MainActor
    func testAuditStoppedPage() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("data:text/html,<title>Pond</title><p>Axolotls.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["Testing"].click()
        app.menuBars.menuItems["End the Page’s Process"].click()
        XCTAssertTrue(app.descendants(matching: .any)["pageProblem"].waitForExistence(timeout: 10))
        try audit(app, "stopped page")
    }

    /// The ⌃⇥ switcher (#101), open as it is while ⌃ is held.
    @MainActor
    func testAuditRecentTabSwitcher() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        for title in ["Pond", "Lake"] {
            AxoUITests.openPage("data:text/html,<title>\(title)</title>", in: app)
            XCTAssertTrue(sidebar.staticTexts[title].waitForExistence(timeout: 10))
        }
        // XCUITest's held keys never reach the app as ⌃ going down, so the Testing menu opens it
        // as if ⌃ stayed down.
        app.menuBars.menuBarItems["Testing"].click()
        app.menuBars.menuItems["Hold the Recent Tab Switcher Open"].click()
        XCTAssertTrue(app.descendants(matching: .any)["recentTabSwitcher"].waitForExistence(timeout: 5))
        try audit(app, "recent tab switcher")
    }

    /// A tab row's hover card (#76).
    @MainActor
    func testAuditTabHoverCard() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("data:text/html,<title>Pond</title><p>Axolotls.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))
        sidebar.descendants(matching: .any).matching(identifier: "tabRow").firstMatch.hover()
        XCTAssertTrue(app.descendants(matching: .any)["tabPreviewCard"].waitForExistence(timeout: 5))
        try audit(app, "tab hover card")
    }

    /// Axo's Can't Connect page (#178), for a port on this Mac nothing listens on.
    @MainActor
    func testAuditCantConnectPage() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("http://127.0.0.1:\(try AxoUITests.closedPort())/", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["pageLoadError"].waitForExistence(timeout: 15))
        try audit(app, "Can't Connect page")
    }

    /// Site Settings (#110): the panel for the current site, with an extension that runs there
    /// and, after adding one, its customization's switch and Edit.
    @MainActor
    func testAuditSiteSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoAuditExtension-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try """
        {"name": "Axo Marker", "version": "1.0", "manifest_version": 3, "description": "Audit extension.",
         "action": {"default_title": "Axo Marker"},
         "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["mark.js"]}]}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "document.documentElement.dataset.axo = 'marked';".write(to: folder.appending(path: "mark.js"), atomically: true, encoding: .utf8)
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchEnvironment["AXO_UI_TESTING_EXTENSION"] = folder.path
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        AxoUITests.bringToFront(app)
        XCTAssertTrue(app.buttons.matching(identifier: "extensionButton").firstMatch.waitForExistence(timeout: 10))
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        AxoUITests.openPage("http://127.0.0.1:\(try AxoUITests.closedPort())/", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["pageLoadError"].waitForExistence(timeout: 15))
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Site Settings…"].click()
        XCTAssertTrue(app.descendants(matching: .any)["siteSettings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["siteExtensions"].waitForExistence(timeout: 5))
        try audit(app, "Site Settings")

        app.buttons["customizeSiteButton"].click()
        let css = app.textViews["customizationCSSEditor"]
        XCTAssertTrue(css.waitForExistence(timeout: 5))
        css.click()
        css.typeText("p { color: red }")
        app.buttons["saveCustomizationButton"].click()
        XCTAssertTrue(css.waitForNonExistence(timeout: 5))
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Site Settings…"].click()
        XCTAssertTrue(app.descendants(matching: .any)["siteCustomizationSwitch"].waitForExistence(timeout: 5))
        try audit(app, "Site Settings with a customization")
    }

    /// First run's steps (#175): the welcome and setting up the first Space (nothing to import
    /// in UI testing mode's empty folder).
    @MainActor
    func testAuditFirstRun() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchEnvironment["AXO_UI_TESTING_FIRST_RUN"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        AxoUITests.bringToFront(app)
        let getStarted = app.buttons["firstRunGetStarted"]
        XCTAssertTrue(getStarted.waitForExistence(timeout: 10))
        try audit(app, "first run's welcome")
        getStarted.click()
        XCTAssertTrue(app.buttons["firstRunCreateSpace"].waitForExistence(timeout: 5))
        try audit(app, "first run's Space setup")
    }

    /// The Extensions window with an extension chosen, its developer tools shown, and the
    /// Extensions menu's button (#131).
    @MainActor
    func testAuditExtensionsWindow() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AxoAuditExtension-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        {"name": "Axo Helper", "version": "1.0", "manifest_version": 3, "description": "Audit extension.",
         "permissions": ["tabs"], "action": {"default_title": "Axo Helper"}}
        """.write(to: folder.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        let app = XCUIApplication()
        app.launchEnvironment["AXO_UI_TESTING"] = "1"
        app.launchEnvironment["AXO_UI_TESTING_EXTENSION"] = folder.path
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        AxoUITests.bringToFront(app)
        XCTAssertTrue(app.descendants(matching: .any)["extensionsMenuButton"].waitForExistence(timeout: 10))
        try audit(app, "extensions menu button")

        app.typeKey("e", modifierFlags: [.command, .shift])
        let window = app.descendants(matching: .any)["extensionsWindow"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertTrue(window.descendants(matching: .any)["extensionOnSwitch"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Extensions window"
        shot.lifetime = .keepAlways
        add(shot)
        try audit(app, "extensions window")
        window.descendants(matching: .any)["extensionsDeveloperMode"].click()
        XCTAssertTrue(window.buttons["Inspect Axo Helper Background Page"].waitForExistence(timeout: 5))
        try audit(app, "extensions window in developer mode")
    }

    /// Settings › Search, its editor sheet, and a profile's engine picker (#132).
    @MainActor
    func testAuditSearchSettings() throws {
        let app = launchApp()
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        AxoUITests.selectSettingsPane("search", in: app)
        XCTAssertTrue(app.buttons["newSearchEngineButton"].waitForExistence(timeout: 5))
        try audit(app, "search settings")
        app.buttons["newSearchEngineButton"].click()
        XCTAssertTrue(app.textFields["searchEngineNameField"].waitForExistence(timeout: 5))
        try audit(app, "new search engine sheet")
        app.typeKey(.escape, modifierFlags: [])
        AxoUITests.selectSettingsPane("profiles", in: app)
        XCTAssertTrue(app.radioButtons["Google"].waitForExistence(timeout: 5))
        try audit(app, "profile search engine")
    }

    /// Software Update's window (#180), with the stand-in updater's offer and its status window,
    /// and its section in Settings › General.
    @MainActor
    func testAuditSoftwareUpdate() throws {
        let app = AxoUITests.makeApp()
        app.launchEnvironment["AXO_UI_TESTING_UPDATE"] = "available"
        app.launch()
        AxoUITests.bringToFront(app)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar"].waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["Axo"].click()
        app.menuBars.menuItems["Check for Updates…"].click()
        let update = app.descendants(matching: .any)["softwareUpdate"]
        XCTAssertTrue(update.buttons["installUpdateButton"].waitForExistence(timeout: 10))
        try audit(app, "software update offer")
        update.buttons["installUpdateButton"].click()
        XCTAssertTrue(update.buttons["installAndRelaunchButton"].waitForExistence(timeout: 10))
        try audit(app, "software update ready")
        update.buttons["installAndRelaunchButton"].click()
        XCTAssertTrue(update.waitForNonExistence(timeout: 5))

        app.typeKey(",", modifierFlags: .command)
        AxoUITests.selectSettingsPane("general", in: app)
        XCTAssertTrue(app.buttons["checkForUpdatesButton"].waitForExistence(timeout: 5))
        try audit(app, "software update settings")
    }

    @MainActor
    func testAuditEveryScreen() throws {
        let app = launchApp()
        let sidebar = app.descendants(matching: .any)["sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        try audit(app, "empty window")

        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.textFields["commandField"].waitForExistence(timeout: 5))
        try audit(app, "command bar")
        app.typeText("data:text/html,<title>Pond</title><p>Axolotls live in lakes.</p>\n")
        XCTAssertTrue(sidebar.staticTexts["Pond"].waitForExistence(timeout: 10))
        try audit(app, "page")

        // The sidebar hidden, floating in from the window's left edge (#67).
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(sidebar.waitForNonExistence(timeout: 5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0)).hover()
        XCTAssertTrue(app.descendants(matching: .any)["floatingSidebar"].waitForExistence(timeout: 5))
        try audit(app, "floating sidebar")
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(app.descendants(matching: .any)["sidebarTopRow"].waitForExistence(timeout: 5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).hover()

        // No button while the sidebar shows (#67): View › Summarize Page.
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Summarize Page"].click()
        XCTAssertTrue(app.staticTexts["summaryText"].waitForExistence(timeout: 10))
        try audit(app, "page summary")
        app.typeKey(.escape, modifierFlags: [])

        AxoUITests.openPage("data:text/html,<title>Lake</title><p>Still water.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Lake"].waitForExistence(timeout: 10))
        app.typeKey("=", modifierFlags: [.control, .shift])
        app.typeText("pond")
        let pond = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'commandResult' AND label CONTAINS 'Pond'")).firstMatch
        XCTAssertTrue(pond.waitForExistence(timeout: 5))
        // The first row searches for "pond"; the Pond tab is next. (Return is steadier than
        // clicking a row that may still be moving into place.)
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any)["splitView"].waitForExistence(timeout: 10))
        try audit(app, "split view")

        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(app.textFields["findField"].waitForExistence(timeout: 5))
        app.typeText("ocean")
        _ = app.staticTexts["findNoMatches"].waitForExistence(timeout: 5)
        try audit(app, "find bar")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("y", modifierFlags: .command)
        sleep(1)
        try audit(app, "library history")
        app.buttons["clearHistoryButton"].click()
        XCTAssertTrue(app.buttons["confirmClearHistory"].waitForExistence(timeout: 5))
        try audit(app, "clear history")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["confirmClearHistory"].waitForNonExistence(timeout: 5))
        app.buttons["librarySection.downloads"].click()
        sleep(1)
        try audit(app, "library downloads")
        app.buttons["librarySection.spaces"].click()
        sleep(1)
        try audit(app, "library spaces")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("e", modifierFlags: [.command, .shift])
        sleep(1)
        try audit(app, "extensions")
        app.typeKey(.escape, modifierFlags: [])

        app.buttons["newSpaceButton"].click()
        _ = app.textFields["spaceNameField"].waitForExistence(timeout: 5)
        try audit(app, "new space")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("n", modifierFlags: [.command, .control])
        _ = app.textFields["nameField"].waitForExistence(timeout: 5)
        try audit(app, "new folder")
        app.typeKey(.escape, modifierFlags: [])

        app.menuBars.menuItems["Import from Another Browser…"].click()
        sleep(1)
        try audit(app, "import")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("l", modifierFlags: [.command, .option])
        sleep(1)
        try audit(app, "downloads")
        app.typeKey(.escape, modifierFlags: [])

        // A favorite in the grid above the pinned tabs.
        AxoUITests.openPage("data:text/html,<title>Starred</title><p>Kept close.</p>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Starred"].waitForExistence(timeout: 10))
        sidebar.staticTexts["Starred"].rightClick()
        app.windows.firstMatch.menuItems["Add to Favorites"].click()
        XCTAssertTrue(app.buttons["favoriteTile"].waitForExistence(timeout: 5))
        try audit(app, "favorites")

        // Peek, from a link in a pinned tab (a closed loopback port, so nothing loads). Peek's
        // header shows the host while loading, and the audit doesn't count a bare IP address
        // as readable, so the link uses "localhost".
        AxoUITests.openPage("data:text/html,<title>Hub</title><a href='http://localhost:9/far'>Far away</a>", in: app)
        XCTAssertTrue(sidebar.staticTexts["Hub"].waitForExistence(timeout: 10))
        app.typeKey("p", modifierFlags: [.command, .control])
        let link = app.webViews.firstMatch.links["Far away"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.click()
        XCTAssertTrue(app.descendants(matching: .any)["peek"].waitForExistence(timeout: 5))
        try audit(app, "peek")
        app.typeKey(.escape, modifierFlags: [])

        // A mini window, for a link from another app (a closed loopback port, as above).
        AxoUITests.sendExternalLink(in: app)
        XCTAssertTrue(app.buttons["miniOpenInAxoButton"].waitForExistence(timeout: 10))
        try audit(app, "mini window")

        app.menuBars.menuItems["Settings…"].click()
        // Settings reopens on the last pane used, so choose one.
        AxoUITests.selectSettingsPane("linkRouting", in: app)
        XCTAssertTrue(app.buttons["addDomainRouteButton"].waitForExistence(timeout: 5))
        try audit(app, "settings")

        AxoUITests.selectSettingsPane("general", in: app)
        XCTAssertTrue(app.radioButtons["Above the page"].waitForExistence(timeout: 5))
        try audit(app, "general settings")

        AxoUITests.selectSettingsPane("profiles", in: app)
        XCTAssertTrue(app.textFields["profileNameField"].waitForExistence(timeout: 5))
        try audit(app, "profiles")
        // Website Permissions, in the profile's details (#133).
        let cameraRow = app.descendants(matching: .any)["websitePermission-camera"]
        if cameraRow.waitForExistence(timeout: 5) {
            cameraRow.click()
            XCTAssertTrue(app.descendants(matching: .any)["websitePermissionsSheet"].waitForExistence(timeout: 5))
            try audit(app, "website permissions")
            app.typeKey(.escape, modifierFlags: [])
        } else {
            XCTFail("The profile's Website Permissions rows are missing")
        }

        AxoUITests.selectSettingsPane("spaces", in: app)
        XCTAssertTrue(app.textFields["spaceNameSettingsField"].waitForExistence(timeout: 5))
        try audit(app, "spaces")

        // The Space theme editor, with a theme chosen so all its controls show (#137).
        app.buttons["editThemeSettingsButton"].click()
        let themeEditor = app.descendants(matching: .any)["spaceThemeEditor"]
        XCTAssertTrue(themeEditor.waitForExistence(timeout: 5))
        themeEditor.buttons["themePresetOcean"].click()
        XCTAssertTrue(themeEditor.sliders["themeGrainSlider"].waitForExistence(timeout: 5))
        try audit(app, "space theme")
        themeEditor.buttons["themeCancelButton"].click()
        XCTAssertTrue(themeEditor.waitForNonExistence(timeout: 5))

        AxoUITests.selectSettingsPane("siteCustomizations", in: app)
        XCTAssertTrue(app.buttons["addSiteCustomizationButton"].waitForExistence(timeout: 5))
        try audit(app, "site customizations")

        AxoUITests.selectSettingsPane("iCloud", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["syncToggle"].waitForExistence(timeout: 5))
        try audit(app, "iCloud")
        AxoUITests.selectSettingsPane("siteCustomizations", in: app)
        XCTAssertTrue(app.buttons["addSiteCustomizationButton"].waitForExistence(timeout: 5))
        app.buttons["addSiteCustomizationButton"].click()
        XCTAssertTrue(app.textFields["customizationDomainField"].waitForExistence(timeout: 5))
        try audit(app, "customization editor")
    }
}
