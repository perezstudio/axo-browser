import AppKit
import AxoCore
import AxoUI
import AxoWeb
import Testing
import WebKit
@testable import Axo

/// Where the page sits in the real browser window (#67), which these tests host in: the page is a
/// card inset 8 pt from the window's edges and the sidebar, as in Arc, in every layout. With the
/// navigation bar in the sidebar the window has no toolbar, so the card starts 8 pt below the
/// window's top; with the sidebar's address bar hidden, the toolbar comes back and the page sits
/// below it, never under it (a visible toolbar takes every click in its 52 pt). Checked here
/// rather than in a UI test because the hosted runner's accessibility reports a web view's frame
/// without following the layout.
@MainActor
@Suite(.serialized)
struct PageLayerTests {
    @Test func thePageIsACardInsetFromTheWindowUnlessTheToolbarShows() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }

        let before = model.selectedTabID
        await model.openTab(url: URL(string: "data:text/html,<title>Layer</title>")!)
        // Closed at the end only if it's the one opened here, never a tab that was already there.
        let tabID = model.selectedTabID != before ? model.selectedTabID : nil
        #expect(tabID != nil, "A tab opened")
        let top = window.frame.height
        // In window coordinates, which count up from the bottom: the page's top is its maxY.
        let width = window.contentView?.bounds.width ?? window.frame.width
        let sidebarWidth = sidebar.viewController.view.frame.width
        // A card 8 pt from the window's top, right, and bottom edges, and from the sidebar.
        try await Self.waitUntil("the page is a card inset beside the sidebar") {
            Self.pageFrame(in: window).map {
                abs($0.maxY - (top - 8)) < 1 && abs($0.maxX - (width - 8)) < 1 && abs($0.minY - 8) < 1
                    && abs($0.minX - (sidebarWidth + 8)) < 2
            } ?? false
        }

        // Hidden, the sidebar floats in from the edge instead, and no toolbar comes back
        // (part 3 of #67).
        split.toggleSidebar(nil)
        try await Self.waitUntil("the sidebar collapses") { sidebar.isCollapsed }
        // Hidden, the card is inset 8 pt from every edge of the window, on the Space's theme,
        // whose margin moves the window.
        try await Self.waitUntil("the card is inset from the window's edges") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 8)) < 1 && abs($0.minX - 8) < 1 && abs($0.minY - 8) < 1 } ?? false
        }
        split.toggleSidebar(nil)
        try await Self.waitUntil("the sidebar shows again") { Self.isOnScreen(sidebar) }

        // With the sidebar's address bar hidden, the toolbar comes back, with the page below it.
        model.setSidebarAddressBarShown(false)
        try await Self.waitUntil("the page moves below the toolbar") {
            Self.pageFrame(in: window).map { $0.maxY <= top - 40 } ?? false
        }
        model.setSidebarAddressBarShown(true)
        try await Self.waitUntil("the card starts 8 pt below the top again") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 8)) < 1 } ?? false
        }
        if let tabID { await model.closeTab(tabID) }
    }

    /// The command bar (#87) is a panel over the middle of the window, sidebar included.
    /// (The menus working meanwhile is for the UI tests: the app isn't the active one here.)
    @Test func theCommandBarIsAPanelOverTheWindow() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        model.showCommandBar()
        try await Self.waitUntil("the panel opens") { !(window.childWindows ?? []).isEmpty }
        let panel = try #require(window.childWindows?.first)
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(abs(panel.frame.midX - window.frame.midX) <= 1)
        #expect(window.frame.contains(panel.frame))
        try await Self.waitUntil("the field takes typing, with no click") {
            (panel.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        // Everything in it says what it is: the accessibility audit (UI tests only) fails on the
        // view holding its content without this.
        let content = try #require(panel.contentView)
        #expect(content.accessibilityRole() == .group && content.accessibilityLabel() == "Command bar")
        let top = panel.frame.maxY

        // More rows make it taller, never moving the field.
        let height = panel.frame.height
        model.setCommandQuery("tab")
        try await Self.waitUntil("the panel fits its rows") { panel.frame.height > height }
        #expect(panel.frame.maxY == top)

        // It follows the window's size.
        let frame = window.frame
        window.setFrame(CGRect(x: frame.minX, y: frame.minY, width: frame.width - 60, height: frame.height), display: true)
        #expect(abs(panel.frame.midX - window.frame.midX) <= 1)
        window.setFrame(frame, display: true)

        panel.cancelOperation(nil)
        #expect(!model.isCommandBarVisible)
        #expect((window.childWindows ?? []).isEmpty && !panel.isVisible, "Closed at once")

        // Anything else taking the keyboard closes it too. It opens again even when asked for
        // right after closing.
        model.showCommandBar()
        try await Self.waitUntil("the panel opens again") { !(window.childWindows ?? []).isEmpty }
        let reopened = try #require(window.childWindows?.first)
        let origin = window.frame.origin, offset = reopened.frame.minX - origin.x
        window.setFrameOrigin(CGPoint(x: origin.x + 30, y: origin.y))
        #expect(reopened.frame.minX - window.frame.minX == offset, "It moves with the window")
        window.setFrameOrigin(origin)
        reopened.resignKey()
        #expect(!model.isCommandBarVisible)
    }

    /// Above the page (#170), the page's control bar sits at the top of the card, in place of the
    /// window toolbar, and the page starts right below it.
    @Test func thePageStartsBelowTheControlBarAboveThePage() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let settings = AppEnvironment.settings
        settings.set(NavigationBarPlacement.page.rawValue, forKey: NavigationBarPlacement.storageKey)
        defer { settings.removeObject(forKey: NavigationBarPlacement.storageKey) }

        let before = model.selectedTabID
        await model.openTab(url: URL(string: "data:text/html,<title>Below</title>")!)
        let tabID = model.selectedTabID != before ? model.selectedTabID : nil
        #expect(tabID != nil, "A tab opened")
        let top = window.frame.height
        try await Self.waitUntil("the page sits below the control bar") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 8 - 52)) < 1 } ?? false
        }
        // Below the control bar, not a toolbar: the window's title bar (where a toolbar would be,
        // with the window's own controls) is hidden.
        let titleBarControl = try #require(window.standardWindowButton(.closeButton))
        #expect(titleBarControl.isHiddenOrHasHiddenAncestor, "No toolbar above the page")
        settings.removeObject(forKey: NavigationBarPlacement.storageKey)
        try await Self.waitUntil("the card starts 8 pt below the top again in the sidebar layout") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 8)) < 1 } ?? false
        }
        if let tabID { await model.closeTab(tabID) }
    }

    /// Tabs at the top (#136): the tab bar (44 pt) sits on the theme above the card, the control
    /// bar (52 pt) at the card's top, in place of the window toolbar, and the page right below.
    @Test func thePageStartsBelowTheTabBarAndControlBar() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let settings = AppEnvironment.settings
        settings.set(TabsPlacement.top.rawValue, forKey: TabsPlacement.storageKey)
        defer { settings.removeObject(forKey: TabsPlacement.storageKey) }

        let before = model.selectedTabID
        await model.openTab(url: URL(string: "data:text/html,<title>Tabs</title>")!)
        let tabID = model.selectedTabID != before ? model.selectedTabID : nil
        #expect(tabID != nil, "A tab opened")
        let top = window.frame.height
        try await Self.waitUntil("the page sits below the tab bar and control bar") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 44 - 8 - 52)) < 1 } ?? false
        }
        let titleBarControl = try #require(window.standardWindowButton(.closeButton))
        #expect(titleBarControl.isHiddenOrHasHiddenAncestor, "No toolbar above the bars")
        settings.removeObject(forKey: TabsPlacement.storageKey)
        try await Self.waitUntil("the card starts 8 pt below the top again in the sidebar layout") {
            Self.pageFrame(in: window).map { abs($0.maxY - (top - 8)) < 1 } ?? false
        }
        if let tabID { await model.closeTab(tabID) }
    }

    /// The sidebar and the page card's margin are one flat surface: the split view's divider and
    /// the shadow the sidebar casts are see-through, also after hiding and showing the sidebar,
    /// which can make them anew. If a macOS release renames them this fails, so the line coming
    /// back is noticed.
    @Test func theSplitViewDrawsNoEdgeBetweenSidebarAndPage() async throws {
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        try await Self.waitUntil("the sidebar shows") { Self.isOnScreen(sidebar) }

        func edgeViews() -> [NSView] {
            // AppKit's own views for the divider and the shadow (AxoUI's `SplitViewEdge`).
            let names: Set<String> = ["NSSplitDividerView", "_NSSplitViewShadowView"]
            return split.splitView.subviews.filter { names.contains(NSStringFromClass(type(of: $0))) }
        }
        try await Self.waitUntil("the divider and the sidebar's shadow are see-through") {
            let views = edgeViews()
            return !views.isEmpty && views.allSatisfy { $0.alphaValue == 0 }
        }
        #expect(edgeViews().count >= 2, "Both the divider and the shadow were found")

        split.toggleSidebar(nil)
        try await Self.waitUntil("the sidebar collapses") { sidebar.isCollapsed }
        split.toggleSidebar(nil)
        try await Self.waitUntil("the sidebar shows again") { Self.isOnScreen(sidebar) }
        try await Self.waitUntil("the edge stays see-through after showing the sidebar again") {
            let views = edgeViews()
            return !views.isEmpty && views.allSatisfy { $0.alphaValue == 0 }
        }
    }

    /// A theme's background is one surface: the sidebar and the page card's margin each draw it
    /// the window's size, placed where the window is, so its patches and grain run on across the
    /// sidebar's edge rather than starting again there.
    @Test func theThemeIsOneSurfaceAcrossTheSidebarAndTheMargin() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        let space = try #require(model.space)
        let original = space.theme
        await model.setSpaceTheme(space.id, theme: SpaceTheme(colors: [ThemeColor(hex: "#a8432f")!, ThemeColor(hex: "#2a6f97")!], grain: 0.6))

        func materials(in view: NSView) -> [NSVisualEffectView] {
            ((view as? NSVisualEffectView).map { $0.material == .underWindowBackground ? [$0] : [] } ?? [])
                + view.subviews.flatMap(materials(in:))
        }
        let content = try #require(window.contentView)
        // Put the theme back even if the check fails: later tests share this Space.
        defer { Task { await model.setSpaceTheme(space.id, theme: original) } }
        try await Self.waitUntil("the sidebar's and the margin's backgrounds each cover the whole window") {
            let found = materials(in: content.superview ?? content).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
            guard found.count >= 2 else { return false }
            return found.allSatisfy { view in
                let frame = view.convert(view.bounds, to: nil)
                return abs(frame.minX) < 1 && abs(frame.minY) < 1 && abs(frame.width - content.bounds.width) < 1
                    && abs(frame.height - content.bounds.height) < 1
            }
        }
    }

    /// The sidebar's footer floats over the Space's list, which reaches the sidebar's bottom and
    /// scrolls under the footer; before, the footer took its space and the list stopped above it.
    @Test func theListGoesUnderTheFloatingFooter() async throws {
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        try await Self.waitUntil("the sidebar shows") { Self.isOnScreen(sidebar) }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { $0.documentView is NSTableView ? [$0] : [] } ?? [])
                + view.subviews.flatMap(scrollViews(in:))
        }
        try await Self.waitUntil("the shown Space's list reaches the sidebar's bottom, under the footer") {
            let column = sidebar.viewController.view
            let lists = scrollViews(in: column).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
            return lists.contains { list in
                // What the list shows, in the window's coordinates (origin at the bottom left):
                // it runs to the window's bottom edge, under the footer, which it leaves room
                // for at its end. Before, the footer's inset stopped it 52 pt above.
                let shown = list.convert(list.visibleRect, to: nil)
                // That room is an empty last row, as tall as the footer, not an inset.
                guard let table = list.documentView as? NSTableView, table.numberOfRows > 0 else { return false }
                let room = table.rect(ofRow: table.numberOfRows - 1).height
                return shown.minY < 2 && list.contentInsets.bottom == 0 && room > 40 && room < 80
            }
        }
    }

    /// A folder's caret is see-through, and the list makes its column (which the rows take back:
    /// 9 pt from the 16 pt rows start at without one) with or without folders, so rows never move
    /// when the first folder comes or the last one goes. The rows' padding (Arc's: the icon and the
    /// title's end 10 pt inside the fill) is worked out from where the list starts and ends them
    /// (`SidebarCaret.contentStart` and `contentEnd`, 25 and 16 pt), which this measures.
    @Test func foldersDrawNoCaretAndRowsKeepTheirPlace() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        func outlines(in view: NSView) -> [NSOutlineView] {
            (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines(in:))
        }
        /// Where the top-level rows' content starts, and the carets in the list.
        func start() -> CGFloat? {
            outlines(in: sidebar.viewController.view).first.flatMap { $0.numberOfRows > 1 ? $0.frameOfCell(atColumn: 0, row: 1).minX : nil }
        }
        func carets() -> [NSView] {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return outlines(in: sidebar.viewController.view).flatMap(all).filter { $0.identifier == NSOutlineView.disclosureButtonIdentifier }
        }
        try await Self.waitUntil("rows start past the caret's column without folders") { start() == 25 }
        let list = try #require(outlines(in: sidebar.viewController.view).first)
        #expect(list.bounds.width - list.frameOfCell(atColumn: 0, row: 1).maxX == 16, "And end 16 pt from the edge")
        await model.createFolder(named: "Caret")
        let folder = try #require(model.folders.first { $0.name == "Caret" })
        try await Self.waitUntil("its caret is there, see-through, and so is the last row's") {
            carets().count > 1 && carets().allSatisfy { $0.alphaValue == 0 }
        }
        #expect(start() == 25, "Rows stay where they were")
        await model.deleteFolder(folder.id)
        try await Self.waitUntil("the folder's caret goes with it") { carets().count == 1 }
        #expect(start() == 25)
    }

    /// Every sidebar row has something for VoiceOver to read, the empty last one (the room under
    /// the footer) too: SwiftUI gave that one an element with no description, hidden or not, which
    /// every accessibility audit failed. Still so after rows come and go, since the list reuses
    /// its views.
    @Test func everySidebarRowHasADescription() async throws {
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        func outline(in view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(outline(in:)).first
        }
        let list = try #require(outline(in: sidebar.viewController.view))

        // SwiftUI makes its elements only once an assistive app asks, which this stands in for.
        func setAssisted(_ on: Bool) {
            _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                              with: NSNumber(value: on), with: "AXEnhancedUserInterface")
        }
        setAssisted(true)
        defer { setAssisted(false) }

        func children(of element: NSObject) -> [NSObject] {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard element.responds(to: selector) else { return [] }
            return element.perform(selector, with: "AXChildren")?.takeUnretainedValue() as? [NSObject] ?? []
        }
        /// What each row drawn says, top to bottom: its elements' labels or values.
        func descriptions() -> [String] {
            func all(_ element: NSObject) -> [NSObject] { [element] + children(of: element).flatMap(all) }
            func text(_ element: NSObject, _ name: String) -> String? {
                guard element.responds(to: NSSelectorFromString(name)) else { return nil }
                return element.value(forKey: name) as? String
            }
            let rows = children(of: list).filter { String(describing: type(of: $0)) == "NSOutlineRow" }
            // The first is the section's own, with no height.
            return rows.dropFirst().map { row in
                all(row).filter { String(describing: type(of: $0)) == "AccessibilityNode" }
                    .compactMap { text($0, "accessibilityLabel") ?? text($0, "accessibilityValue") }.joined(separator: " ")
            }
        }
        func allDescribed(_ count: Int) -> Bool {
            let rows = descriptions()
            return rows.count == count && rows.allSatisfy { !$0.isEmpty } && rows.last == "End of tabs"
        }
        let model = try #require(AppEnvironment.browserModel)
        try await Self.waitUntil("every row says what it is") { allDescribed(list.numberOfRows - 1) }
        let rows = descriptions().count
        for _ in 0..<2 {
            await model.createFolder(named: "Read me")
            try await Self.waitUntil("so does a new folder's") {
                allDescribed(rows + 1) && descriptions().contains { $0.contains("Read me") }
            }
            await model.deleteFolder(try #require(model.folders.first { $0.name == "Read me" }).id)
            try await Self.waitUntil("and the rest once it's gone") { allDescribed(rows) }
        }
    }

    /// The list runs under the floating footer, but what's at the footer's buttons is the buttons,
    /// to VoiceOver and to the popovers that hang from them: while it was the list, the theme
    /// editor was on screen but not in the accessibility tree. The address
    /// bar is still read first.
    @Test func theFootersButtonsAreFoundOverTheListUnderThem() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        // SwiftUI makes its accessibility elements only once something asks for them.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func value(_ name: String, of object: Any?) -> Any? {
            let selector = NSSelectorFromString(name)
            guard let object = object as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        func identifier(_ object: Any?) -> String? { value("accessibilityIdentifier", of: object) as? String }
        func identifier(x: CGFloat, y: CGFloat) -> String? {
            identifier(window.accessibilityHitTest(NSPoint(x: window.frame.minX + x, y: window.frame.minY + y)))
        }
        // The middle of the footer's first button, 8 pt from the window's edges and 36 pt across.
        try await Self.waitUntil("the Library button is found") { identifier(x: 26, y: 26) == "libraryButton" }

        func popover() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && value("accessibilityRole", of: $0) as? String == NSAccessibility.Role.popover.rawValue }
        }
        defer { model.closeThemeEditor(save: false) }
        model.beginEditingTheme(for: try #require(model.space).id, in: .sidebar)
        /// Whether `object`'s accessibility parents lead to the window, so it's in the tree.
        func isInTree(_ object: Any?) -> Bool {
            var parent = value("accessibilityParent", of: object)
            for _ in 0..<30 where parent != nil {
                if parent as? NSWindow === window { return true }
                parent = value("accessibilityParent", of: parent)
            }
            return false
        }
        try await Self.waitUntil("the theme editor is in the window's tree") { isInTree(popover()) }
        model.closeThemeEditor(save: false)

        func identifiers(in object: Any?, depth: Int = 0) -> [String] {
            guard depth < 30 else { return [] }
            let children = value("accessibilityChildren", of: object) as? [Any] ?? []
            return [identifier(object) ?? ""] + children.flatMap { identifiers(in: $0, depth: depth + 1) }
        }
        let order = identifiers(in: sidebar.viewController.view)
        let top = try #require(order.firstIndex(of: "sidebarTopRow"))
        let address = try #require(order.firstIndex(of: "sidebarAddressBar"))
        let footer = try #require(order.firstIndex(of: "spaceSwitcher"))
        #expect(top < address && address < footer)
    }

    /// Hiding a Space's pinned tabs keeps a loaded tab from inside a folder in sight as one row: the
    /// list left its old row behind, highlighted and over New Tab, when the row moved out of its
    /// folder as the folder went.
    @Test func hidingPinnedTabsLeavesNoRowBehind() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        func outline(in view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(outline(in:)).first
        }
        let list = try #require(outline(in: sidebar.viewController.view))
        let rows = list.numberOfRows - 1 // But for the section's own, with no height.
        let before = model.selectedTabID
        await model.openTab(url: URL(string: "data:text/html,<title>Kept</title>")!)
        let tabID = try #require(model.selectedTabID != before ? model.selectedTabID : nil)
        await model.createFolder(named: "Ghost", moving: .tab(tabID))
        let folder = try #require(model.folders.first { $0.name == "Ghost" })
        let space = try #require(model.space)

        /// The rows drawn, top to bottom: none over another, each one the list knows, and as many
        /// as it has.
        func rowsAreSound(count: Int) -> Bool {
            let rows = list.subviews.filter { $0 is NSTableRowView && !$0.isHidden && $0.frame.height > 0 }
                .sorted { $0.frame.minY < $1.frame.minY }
            return rows.count == count && zip(rows, rows.dropFirst()).allSatisfy { $0.frame.maxY <= $1.frame.minY + 0.5 }
        }
        try await Self.waitUntil("the folder and its tab show") { rowsAreSound(count: rows + 2) }
        for _ in 0..<2 {
            model.togglePinnedCollapsed(space.id)
            try await Self.waitUntil("only the tab is left of the pinned rows") { rowsAreSound(count: rows + 1) }
            #expect(list.selectedRow == 2, "Its row is the selected one")
            model.togglePinnedCollapsed(space.id)
            try await Self.waitUntil("the folder comes back") { rowsAreSound(count: rows + 2) }
        }
        await model.deleteFolder(folder.id)
        await model.setPinned(false, tabID: tabID)
        await model.closeTab(tabID)
    }

    /// The sidebar's rows draw Arc's soft highlight themselves, so the sidebar list's own accent
    /// or gray highlight is off, also after a new tab is selected (SwiftUI updating the list).
    /// Tab rows are thicker than the system's, 40 pt in the list, as Dia's are, and New Tab's row
    /// follows the pinned tabs with only its hairline's room between them.
    @Test func theSidebarListDrawsNoHighlightOfItsOwn() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        try await Self.waitUntil("the sidebar shows") { Self.isOnScreen(sidebar) }

        func tables(in view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables(in:))
        }
        let before = model.selectedTabID
        await model.openTab(url: URL(string: "data:text/html,<title>Highlight</title>")!)
        let tabID = model.selectedTabID != before ? model.selectedTabID : nil
        try await Self.waitUntil("the sidebar's list has no highlight of its own") {
            let lists = tables(in: sidebar.viewController.view)
            return !lists.isEmpty && lists.allSatisfy { $0.selectionHighlightStyle == .none }
        }
        // The new tab is the last row (new tabs go at the end of the tabs section) but for the
        // empty one that leaves room for the footer.
        let list = try #require(tables(in: sidebar.viewController.view).first)
        try await Self.waitUntil("the new tab's row is 40 pt tall") {
            list.numberOfRows > 1 && abs(list.rect(ofRow: list.numberOfRows - 2).height - 40) < 0.5
        }
        // Pinned, it leaves the tabs: the pinned rows and New Tab's row (with the hairline at its
        // top, 16 pt) follow each other with no gap between sections, as in Arc.
        if let tabID {
            await model.setPinned(true, tabID: tabID)
            try await Self.waitUntil("New Tab's row follows the last pinned tab's with no gap") {
                // New Tab's is the one row 40 pt plus its divider's 16 pt tall; the row before it
                // is the last pinned tab's (whatever else the host's model has pinned).
                let rows = (0..<list.numberOfRows).map { list.rect(ofRow: $0) }.filter { $0.height > 0 }
                guard let newTab = rows.firstIndex(where: { abs($0.height - (40 + 16)) < 0.5 }), newTab > 0 else {
                    return false
                }
                return rows[newTab].minY == rows[newTab - 1].maxY
            }
            // Closing a pinned tab only resets it, so unpin it first: the host's model is shared.
            await model.setPinned(false, tabID: tabID)
            await model.closeTab(tabID)
        }
    }

    /// The close, minimize, and zoom buttons Axo draws in `window`'s content. The real ones live in
    /// the (hidden) title bar, outside it.
    private static func drawnControls(in window: NSWindow) -> [NSButton] {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let real = kinds.compactMap { window.standardWindowButton($0) }
        func controls(in view: NSView) -> [NSButton] {
            let own = view.subviews.compactMap { $0 as? NSButton }.filter { button in
                real.contains { type(of: $0) == type(of: button) } && !real.contains { $0 === button }
            }
            return own + view.subviews.flatMap(controls)
        }
        return window.contentView.map(controls) ?? []
    }

    /// The sidebar's top row draws the window's own controls (its title bar is hidden); each is
    /// aimed at its window, so a click on a window in the background never closes, minimizes,
    /// or zooms the key one.
    @Test func theTopRowsWindowControlsActOnTheirOwnWindow() throws {
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let buttons = Self.drawnControls(in: window)
        #expect(buttons.count == 3, "Close, minimize, and zoom")
        for button in buttons {
            #expect(button.target === window, "\(String(describing: button.action)) acts on its own window")
        }
    }

    /// The Settings window: every pane under a header in its card, as the page's control bar is,
    /// with no toolbar to take its clicks; one surface with no line beside the sidebar, rows as tall as the browser window's, and every pane within the window's width.
    @Test func settingsHasItsHeaderInACardOnOneSurface() async throws {
        let settings = AppEnvironment.settings
        settings.set(SettingsPane.general.rawValue, forKey: SettingsView.paneStorageKey)
        defer { settings.removeObject(forKey: SettingsView.paneStorageKey) }
        let menu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title.hasPrefix("Settings") }))
        // The window's saved frame and sidebar width are the person's too: put them back after.
        let defaults = UserDefaults.standard
        func saved() -> [String: Any] { defaults.dictionaryRepresentation().filter { $0.key.contains("SwiftUI_Settings") } }
        let original = saved()
        defer {
            saved().keys.forEach(defaults.removeObject(forKey:))
            original.forEach { defaults.set($0.value, forKey: $0.key) }
        }
        func opened() -> NSWindow? { NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible } }
        try await Self.waitUntil("Settings opens") { opened() != nil }
        let window = try #require(opened())
        window.setFrameAutosaveName("")
        defer { window.close() }

        // The window's controls hide with the toolbar; the sidebar's own act on this window.
        try await Self.waitUntil("the sidebar has the window's controls") { Self.drawnControls(in: window).count == 3 }
        #expect(Self.drawnControls(in: window).allSatisfy { $0.target === window })
        // Each does something: Minimize and zoom need the window to allow them.
        try await Self.waitUntil("it can be resized and minimized") { window.styleMask.isSuperset(of: [.closable, .miniaturizable, .resizable]) }
        // Where the browser window's are, with nothing over them.
        for (index, button) in Self.drawnControls(in: window).sorted(by: { $0.frame.minX < $1.frame.minX }).enumerated() {
            let place = button.convert(button.bounds, to: nil)
            #expect(abs(place.minX - (19 + 23 * CGFloat(index))) < 1 && abs(window.frame.height - place.midY - 26) < 1)
            let parent = try #require(window.contentView?.superview)
            let hit = parent.hitTest(parent.convert(CGPoint(x: place.midX, y: place.midY), from: nil))
            #expect(hit === button, "A click reaches \(String(describing: button.action))")
        }
        let split = try #require(Self.splitController(in: window.contentView))
        let edges = split.splitView.subviews.filter {
            ["NSSplitDividerView", "_NSSplitViewShadowView"].contains(NSStringFromClass(type(of: $0)))
        }
        #expect(edges.count == 2)
        try await Self.waitUntil("the sidebar's edge is see-through") { edges.allSatisfy { $0.alphaValue == 0 } }

        func table(in view: NSView?) -> NSTableView? {
            guard let view else { return nil }
            return view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        let panes = try #require(table(in: sidebar.viewController.view))
        #expect(panes.rect(ofRow: 0).height == 40)
        #expect(panes.selectionHighlightStyle == .none)

        // At its narrowest, with the sidebar as wide as it goes.
        window.setContentSize(SettingsView.minimumSize)
        let column = sidebar.viewController.view
        split.splitView.setPosition(120, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(column.frame.width >= 180, "The sidebar keeps its titles' room")
        split.splitView.setPosition(500, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect((200...280).contains(column.frame.width), "It leaves the pane room")
        for pane in SettingsPane.allCases where pane != .iCloud {
            settings.set(pane.rawValue, forKey: SettingsView.paneStorageKey)
            try await Self.waitUntil("\(pane) shows") { window.title == pane.title }
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.toolbar == nil, "\(pane) has no toolbar over its header")
            #expect(column.convert(column.bounds, to: nil).minX >= 0, "\(pane) leaves the sidebar in the window")
            // The Profiles and Spaces lists are styled as the sidebar's.
            if pane == .profiles || pane == .spaces {
                let detail = try #require(split.splitViewItems.last)
                let list = try #require(table(in: detail.viewController.view))
                #expect(list.rect(ofRow: 0).height == 40 && list.selectionHighlightStyle == .none)
                // Right under the header: the card's 8 pt margin, then a bar as tall as the page's.
                let scroll = try #require(list.enclosingScrollView)
                let top = scroll.convert(scroll.bounds, to: nil).maxY
                #expect(abs(window.frame.height - top - 60) < 1, "\(pane)'s list starts under its header")
            }
        }
    }

    /// The Library comes in over the sidebar and the page slides right for it, whole: it keeps
    /// its size, so nothing on it lays out again. Closing puts both back.
    @Test func theLibrarySlidesThePageAsideWithoutResizingIt() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        await model.openTab(url: URL(string: "data:text/html,<title>Library%20page</title><body>page")!)
        let tabID = try #require(model.selectedTabID)
        try await Self.waitUntil("the page is in the window") { Self.pageFrame(in: window) != nil }
        let before = try #require(Self.pageFrame(in: window))

        model.showLibrary(.history)
        try await Self.waitUntil("the page slid aside") { (Self.pageFrame(in: window)?.minX ?? 0) > before.minX + 40 }
        var last = CGRect.zero
        try await Self.waitUntil("it stopped moving") {
            defer { last = Self.pageFrame(in: window) ?? .zero }
            return Self.pageFrame(in: window) == last
        }
        let aside = try #require(Self.pageFrame(in: window))
        #expect(aside.size == before.size)
        #expect(aside.minY == before.minY)
        #expect(model.library.isOpen && model.arePagesCovered)
        // Its search field is in the window, at the top beside the window's controls.
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        let content = try #require(window.contentView)
        let field = try #require(fields(in: content).first { $0.isEditable && $0.placeholderString == "Search History" })
        // AppKit can place it a moment after the page stops.
        try await Self.waitUntil("the field is in its place") {
            let place = field.convert(field.bounds, to: nil)
            return place.minX > 100 && place.maxX < aside.minX && window.frame.height - place.midY < 40
        }
        try await Self.waitUntil("what's typed searches") { field.currentEditor() != nil }

        model.hideLibrary()
        try await Self.waitUntil("the page is back, and the Library gone") {
            Self.pageFrame(in: window) == before && !fields(in: content).contains { $0.placeholderString == "Search History" }
        }
        await model.closeTab(tabID)
    }

    /// A click on the history's filter opens its menu, every Space in it, and choosing one
    /// filters the list. With pages listed: their scroll view reaches up behind the filter, and
    /// took its clicks.
    @Test func theHistoryFilterOpensItsMenu() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let home = try #require(model.space)
        await model.createSpace(name: "Pond")
        let pond = try #require(model.space)
        await model.selectSpace(home.id)
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func filter() -> NSObject? { Self.element("historySpaceFilter", in: window) }
        /// Closes the menu a moment after it opens, and keeps it. Not at once: cancelled as it
        /// begins, it left the window taking no more clicks.
        final class MenuWatcher: NSObject {
            var menu: NSMenu?
            var isClosed = false
            @objc func opened(_ note: Notification) {
                menu = note.object as? NSMenu
                perform(#selector(close), with: nil, afterDelay: 0.3, inModes: [.common, .eventTracking])
            }
            @objc func close() { menu?.cancelTracking() }
            @objc func closed(_ note: Notification) { isClosed = true }
        }
        let watcher = MenuWatcher()
        NotificationCenter.default.addObserver(watcher, selector: #selector(MenuWatcher.opened), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(watcher, selector: #selector(MenuWatcher.closed), name: NSMenu.didEndTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(watcher) }

        let history = try #require(AppEnvironment.store).history
        for page in 0..<30 {
            let url = try #require(URL(string: "https://pond.example/\(page)"))
            try await history.recordVisit(to: url, title: "Page \(page)", profileID: home.profileID, spaceID: home.id)
        }
        model.showLibrary(.history)
        try await Self.waitUntil("its pages are listed") { Self.element("historyPages", in: window) != nil }
        let point = try await Self.restingMiddle(of: "historySpaceFilter", in: window)
        try Self.click(at: point, in: window)
        try await Self.waitUntil("its menu opens, and closes") { watcher.isClosed }
        let opened = try #require(watcher.menu)
        let titles = opened.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.first == "All Spaces" && titles.contains(home.name) && titles.contains("Pond"), "\(titles)")
        opened.performActionForItem(at: try #require(opened.items.firstIndex { $0.title == "Pond" }))
        try await Self.waitUntil("it's filtered") { Self.accessibility("accessibilityValue", of: filter()) as? String == "Pond" }
        model.hideLibrary()
        await model.deleteSpace(pond.id)
    }

    /// A click on Clear, beside the search over the downloads, reaches it with downloads listed
    /// (see ``theHistoryFilterOpensItsMenu()``).
    @Test func theLibrarysClearButtonTakesClicks() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let space = try #require(model.space), downloads = model.pool.downloads
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        let item = downloads.begin(sourceURL: URL(string: "https://pond.example/axolotl.zip"), sourceTabID: nil, profileID: space.profileID) {}
        item.reportFailed("Stopped")
        #expect(!item.isActive)
        model.showLibrary(.downloads)
        let point = try await Self.restingMiddle(of: "clearDownloadsButton", in: window)
        try Self.click(at: point, in: window)
        try await Self.waitUntil("the downloads are cleared") { downloads.items.isEmpty }
        model.hideLibrary()
    }

    /// A click on Clear…, beside the search over the history, opens the Clear History sheet with
    /// pages listed (see ``theHistoryFilterOpensItsMenu()``).
    @Test func theHistorysClearButtonOpensItsSheet() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let space = try #require(model.space)
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        let history = try #require(AppEnvironment.store).history
        for page in 0..<30 {
            let url = try #require(URL(string: "https://clear.example/\(page)"))
            try await history.recordVisit(to: url, title: "Page \(page)", profileID: space.profileID, spaceID: space.id)
        }
        model.showLibrary(.history)
        try await Self.waitUntil("its pages are listed") { Self.element("historyPages", in: window) != nil }
        let point = try await Self.restingMiddle(of: "clearHistoryButton", in: window)
        try Self.click(at: point, in: window)
        try await Self.waitUntil("the sheet opens") { model.historyClear != nil && window.attachedSheet != nil }
        model.historyClear = nil
        try await Self.waitUntil("the sheet closes") { window.attachedSheet == nil }
        await model.clearHistory(.all, profileID: space.profileID)
        try await Self.waitUntil("the list empties") { Self.element("historyPages", in: window) == nil }
        model.hideLibrary()
    }

    /// What `name`, an accessibility getter, answers for `object`. SwiftUI's elements have them
    /// without declaring the protocol.
    private static func accessibility(_ name: String, of object: Any?) -> Any? {
        let selector = NSSelectorFromString(name)
        guard let object = object as? NSObject, object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    /// The accessibility element with `identifier` under `object`.
    private static func element(_ identifier: String, in object: Any, depth: Int = 0) -> NSObject? {
        guard depth < 60 else { return nil }
        if accessibility("accessibilityIdentifier", of: object) as? String == identifier { return object as? NSObject }
        for child in accessibility("accessibilityChildren", of: object) as? [Any] ?? [] {
            if let found = element(identifier, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// The middle of the element with `identifier`, in the window, once it has stopped moving.
    private static func restingMiddle(of identifier: String, in window: NSWindow) async throws -> NSPoint {
        func middle() -> NSPoint? {
            guard let frame = (element(identifier, in: window) as? NSAccessibilityElementProtocol)?.accessibilityFrame(), !frame.isEmpty else { return nil }
            return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        }
        // Several looks in a row: it can stand still a moment before it starts to move.
        var last: NSPoint?, still = 0
        try await waitUntil("\(identifier) rests in place") {
            let now = middle()
            still = now != nil && now == last ? still + 1 : 0
            last = now
            return still >= 8
        }
        return try #require(last)
    }

    /// Clicks `point` in `window` with events sent to Axo alone.
    private static func click(at point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)), atStart: false)
        }
    }

    /// With the navigation bar in the sidebar, Show Downloads opens the Library on them.
    @Test func downloadsShowInTheLibrary() async throws {
        let model = try #require(AppEnvironment.browserModel)
        model.isShowingDownloads = true
        try await Self.waitUntil("the Library shows downloads") { model.library.isOpen && model.library.section == .downloads }
        #expect(!model.isShowingDownloads)
        model.hideLibrary()
    }

    /// The Spaces board takes all but a sliver of the page, and stays open under New Space's
    /// sheet, also with the sidebar hidden (which presents the sheet).
    @Test func theSpacesBoardTakesTheWindowAndKeepsUnderSheets() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        await model.openTab(url: URL(string: "data:text/html,<title>Board%20page</title><body>page")!)
        let tabID = try #require(model.selectedTabID)
        defer {
            model.isCreatingSpace = false
            model.hideLibrary()
            if sidebar.isCollapsed { split.toggleSidebar(nil) }
        }
        for hidden in [false, true] {
            if hidden { split.toggleSidebar(nil) }
            try await Self.waitUntil("the sidebar is \(hidden ? "hidden" : "shown")") { sidebar.isCollapsed == hidden && Self.pageFrame(in: window) != nil }
            model.showLibrary(.spaces)
            try await Self.waitUntil("80 pt of the page's side stay") {
                Self.pageFrame(in: window).map { abs($0.minX - (window.frame.width - 72)) < 1 } ?? false
            }
            // The theme editor hangs from a column, so it goes with the board.
            // Before the sheet: a window getting the keyboard back as one closes can take a
            // popover with it.
            model.beginEditingTheme(for: try #require(model.space).id, in: .board)
            try await Task.sleep(for: .milliseconds(300))
            #expect(model.themeEditing?.isOpen == true)
            model.showLibrary(.history)
            try await Self.waitUntil("the theme editor closes") { model.themeEditing == nil }
            model.showLibrary(.spaces)
            model.isCreatingSpace = true
            try await Self.waitUntil("New Space's sheet opens") { window.sheets.count == 1 }
            #expect(model.library.isOpen)
            model.isCreatingSpace = false
            try await Self.waitUntil("the sheet closes") { window.sheets.isEmpty }
            #expect(model.library.isOpen)
            // Site Settings hangs from what the Library covers.
            model.isShowingSiteSettings = true
            try await Self.waitUntil("the Library gives way") { !model.library.isOpen }
            model.isShowingSiteSettings = false
            // A popover still closing could take the next round's with it.
            try await Self.waitUntil("Site Settings' popover is gone") { (window.childWindows ?? []).isEmpty }
        }
        await model.closeTab(tabID)
    }

    /// Dragging a tab's row to another column of the Spaces board moves it there, without opening
    /// it, and a click still opens one. The mouse events go to Axo's window alone.
    @Test func draggingARowOnTheSpacesBoardMovesItsTab() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        let sidebar = try #require(split.splitViewItems.first { $0.behavior == .sidebar })
        if sidebar.isCollapsed { split.toggleSidebar(nil) }
        let home = try #require(model.space)
        await model.openTab(url: URL(string: "data:text/html,<title>Stays</title>")!)
        let stays = try #require(model.selectedTabID)
        await model.openTab(url: URL(string: "data:text/html,<title>Moves</title>")!)
        let moves = try #require(model.selectedTabID)
        func titled(_ titles: [String]) -> Bool { model.tabs.suffix(titles.count).map(\.title) == titles }
        try await Self.waitUntil("they have their titles") { titled(["Stays", "Moves"]) }
        await model.createSpace(name: "Drop here")
        let target = try #require(model.space)
        await model.openTab(url: URL(string: "data:text/html,<title>There</title>")!)
        try await Self.waitUntil("it has its title") { titled(["There"]) }
        await model.selectSpace(home.id)
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func value(_ name: String, of object: Any?) -> Any? {
            let selector = NSSelectorFromString(name)
            guard let object = object as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        /// The middle of the board's row titled so, in the window.
        func row(_ title: String, in object: Any? = nil, depth: Int = 0) -> NSPoint? {
            let object = object ?? window
            guard depth < 60 else { return nil }
            if value("accessibilityIdentifier", of: object) as? String == "boardTabRow", value("accessibilityLabel", of: object) as? String == title,
               let frame = (object as? NSAccessibilityElementProtocol)?.accessibilityFrame(), !frame.isEmpty {
                return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            }
            for child in value("accessibilityChildren", of: object) as? [Any] ?? [] {
                if let found = row(title, in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        func send(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            NSApp.postEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)), atStart: false)
        }
        model.showLibrary(.spaces)
        try await Self.waitUntil("the rows show") { row("Moves") != nil && row("There") != nil && row("Stays") != nil }
        // The Library has stopped moving.
        var last = NSPoint.zero
        try await Self.waitUntil("the board rests") {
            defer { last = row("There") ?? .zero }
            return row("There") == last
        }
        let start = try #require(row("Moves")), there = try #require(row("There"))
        #expect(abs(start.x - there.x) > 200, "In columns side by side")
        // Just above the middle of the row there: before it.
        let end = NSPoint(x: there.x, y: there.y + 8)
        try send(.leftMouseDown, start)
        for step in 1...10 {
            try await Task.sleep(for: .milliseconds(20))
            let part = CGFloat(step) / 10
            try send(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
        }
        try await Task.sleep(for: .milliseconds(200))
        try send(.leftMouseUp, end)
        try await Self.waitUntil("the tab moved") { !model.tabs.contains { $0.id == moves } }
        #expect(model.library.isOpen, "Letting go isn't a click")
        #expect(model.space?.id == home.id)
        try await Self.waitUntil("its notice, with Undo, shows") { model.notice?.canUndo == true }

        // A press and release is still a click.
        let click = try #require(row("Stays"))
        try send(.leftMouseDown, click)
        try send(.leftMouseUp, click)
        try await Self.waitUntil("the tab opens") { !model.library.isOpen && model.selectedTabID == stays }
        await model.selectSpace(target.id)
        #expect(model.tabs.map(\.title) == ["Moves", "There"], "Where it was dropped")
        await model.selectSpace(home.id)
        await model.deleteSpace(target.id)
        await model.closeTab(stays)
    }

    /// SwiftUI can add an element with no role for a modifier's layer, such as one over the
    /// address bar, which the accessibility audit (UI tests only) fails on every screen.
    @Test func everyElementInTheWindowHasARole() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        if split.splitViewItems.first(where: { $0.behavior == .sidebar })?.isCollapsed == true { split.toggleSidebar(nil) }
        // SwiftUI makes its accessibility elements only once something asks for them.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func value(_ name: String, of object: Any?) -> Any? {
            let selector = NSSelectorFromString(name)
            guard let object = object as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        var seen: Set<String> = []
        func unknown(in object: Any?, depth: Int = 0) -> [String] {
            guard depth < 40 else { return [] }
            let role = value("accessibilityRole", of: object) as? String
            if let identifier = value("accessibilityIdentifier", of: object) as? String { seen.insert(identifier) }
            let own = role == NSAccessibility.Role.unknown.rawValue ? ["\((object as? NSAccessibilityProtocol)?.accessibilityFrame() ?? .zero)"] : []
            return own + (value("accessibilityChildren", of: object) as? [Any] ?? []).flatMap { unknown(in: $0, depth: depth + 1) }
        }
        for section in [nil, LibrarySection.downloads, .history] {
            if let section { model.showLibrary(section) }
            let expected = section == nil ? "sidebarAddressBar" : "librarySearchField"
            try await Self.waitUntil("\(expected) is in the tree") {
                seen = []
                _ = unknown(in: window)
                return seen.contains(expected)
            }
            #expect(unknown(in: window).isEmpty, "With \(section?.rawValue ?? "the sidebar")")
            #expect(section == nil || !seen.contains("sidebarAddressBar"), "The Library hides the sidebar")
        }
        model.hideLibrary()
    }

    /// Closing a tab hands the keyboard to the next page a moment later; the Library opened in
    /// that moment keeps it, so what's typed searches.
    @Test func theLibrarysSearchKeepsTheKeyboardFromAPageAboutToTakeIt() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        await model.openTab(url: try #require(URL(string: "data:text/html,<title>Layer</title>")))
        model.focusPage()
        try await Self.waitUntil("the page is on screen") { window.firstResponder is WKWebView }
        model.focusPage()
        model.showLibrary(.history)
        defer { model.hideLibrary() }
        // Long enough for the page to have taken it.
        try await Task.sleep(for: .milliseconds(500))
        try await Self.waitUntil("the search field has the keyboard") {
            (window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
    }

    /// A real double-click on a favorite's tile takes its page back to the favorite's address, and
    /// a single click leaves it where it is.
    @Test func doubleClickingAFavoriteTakesItHome() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        let split = try #require(Self.splitController(in: window.contentView))
        if split.splitViewItems.first(where: { $0.behavior == .sidebar })?.isCollapsed == true { split.toggleSidebar(nil) }
        let home = URL(string: "data:text/html,<title>Home</title>")!
        let elsewhere = URL(string: "data:text/html,<title>Elsewhere</title>")!
        await model.openTab(url: home)
        let id = try #require(model.selectedTabID)
        await model.addToFavorites(id)
        #expect(model.favorites.map(\.id) == [id], "Its tile is the grid's only one")
        func state() -> WebTabState? { model.pool.state(for: id) }
        try await Self.waitUntil("the home page loads") { state()?.title == "Home" && state()?.isLoading == false }
        model.pool.load(elsewhere, in: id)
        try await Self.waitUntil("the other page loads") { state()?.title == "Elsewhere" && state()?.isLoading == false }

        func dropArea(in view: NSView?) -> NSView? {
            guard let view else { return nil }
            if String(describing: type(of: view)).contains("DropView"), !view.visibleRect.isEmpty { return view }
            return view.subviews.lazy.compactMap { dropArea(in: $0) }.first
        }
        try await Self.waitUntil("the tile shows") { (dropArea(in: window.contentView)?.frame.height ?? 0) > 40 }
        try await Task.sleep(for: .milliseconds(500))
        let area = try #require(dropArea(in: window.contentView))
        let point = area.convert(NSPoint(x: area.bounds.midX, y: area.bounds.midY), to: nil)
        func click(_ count: Int) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
                NSApp.postEvent(event, atStart: false)
            }
        }
        try click(1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(state()?.url == elsewhere)
        try click(1)
        try click(2)
        try await Self.waitUntil("the favorite is home") { state()?.url == home && state()?.title == "Home" }
        await model.removeFavorite(id)
    }

    /// Closed right after switching sections and opened again from a page, the search of the
    /// section showing has the keyboard, not that of the one left, which takes it along when it
    /// goes.
    @Test func theLibrarysSearchHasTheKeyboardAfterQuickChanges() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        defer { model.hideLibrary() }
        for delay in [0, 30, 60, 90, 120, 150] {
            model.showLibrary(.downloads)
            try await Task.sleep(for: .milliseconds(delay))
            model.showLibrary(.history)
            try await Task.sleep(for: .milliseconds(delay))
            model.hideLibrary()
            await model.openTab(url: try #require(URL(string: "data:text/html,<title>Quick</title>")))
            let tabID = try #require(model.selectedTabID)
            model.focusPage()
            try await Self.waitUntil("the page is on screen") { window.firstResponder is WKWebView }
            model.showLibrary(.history)
            // Long enough for a section left to have faded out, and taken the keyboard along.
            try await Task.sleep(for: .milliseconds(900))
            try await Self.waitUntil("the search has the keyboard, \(delay) ms between") {
                Self.searchWithKeyboard(in: window) == "Search History"
            }
            model.hideLibrary()
            await model.closeTab(tabID)
            try await Task.sleep(for: .milliseconds(600))
        }
    }

    /// The sidebar's list is out of reach under the open Library: it gives up the keyboard it
    /// had, the Library's search gets it, also after switching sections, and what the list writes
    /// to its selection never closes the Library. Closed, the list takes the keyboard again.
    @Test func theLibraryKeepsTheKeyboardFromTheListUnderIt() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        await model.openTab(url: try #require(URL(string: "data:text/html,<title>Under</title>")))
        let tabID = try #require(model.selectedTabID)
        func lists(in view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(lists)
        }
        // The shown Space's, the one with the tab just opened selected.
        var list: NSTableView?
        try await Self.waitUntil("the tab's row is selected") {
            list = window.contentView.flatMap { lists(in: $0).first { $0.selectedRow >= 0 && $0.visibleRect.width > 0 } }
            return list != nil
        }
        let shown = try #require(list)
        defer { model.hideLibrary() }
        for _ in 0..<2 {
            window.makeFirstResponder(shown)
            #expect(window.firstResponder === shown)
            model.showLibrary(.history)
            try await Self.waitUntil("the search has the keyboard") { Self.searchWithKeyboard(in: window) == "Search History" }
            for (section, prompt) in [(LibrarySection.downloads, "Search Downloads"), (.history, "Search History")] {
                model.showLibrary(section)
                try await Self.waitUntil("\(prompt) has the keyboard") { Self.searchWithKeyboard(in: window) == prompt }
            }
            window.makeFirstResponder(shown)
            #expect(window.firstResponder !== shown, "It turns the keyboard down")
            shown.deselectAll(nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(model.library.isOpen)
            #expect(model.selectedTabID == tabID)
            model.hideLibrary()
            try await Self.waitUntil("the list takes the keyboard again") { shown.acceptsFirstResponder }
            // Long enough for the Library to have slid away.
            try await Task.sleep(for: .milliseconds(500))
        }
        // The Spaces board has no search to take it.
        window.makeFirstResponder(shown)
        #expect(window.firstResponder === shown)
        model.showLibrary(.spaces)
        try await Self.waitUntil("the list gave up the keyboard") { window.firstResponder !== shown }
        model.hideLibrary()
        try await Task.sleep(for: .milliseconds(500))
        await model.closeTab(tabID)
    }

    /// The prompt of the search field that has the window's keyboard.
    private static func searchWithKeyboard(in window: NSWindow) -> String? {
        ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.placeholderString
    }

    /// A bare Esc closes the Library, in each section, whatever has the keyboard: the menu bar
    /// never gets it from a search field. Sent through the app, as a key press is.
    @Test func escapeClosesTheLibrary() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        defer { model.hideLibrary() }
        func pressEscape(_ flags: NSEvent.ModifierFlags = [], isARepeat: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                      isARepeat: isARepeat, keyCode: 53))
            NSApp.postEvent(event, atStart: false)
        }
        // As macOS adds its own to a full-screen window, for the toolbar.
        let child = NSWindow(contentRect: NSRect(x: window.frame.minX, y: window.frame.minY, width: 20, height: 20),
                             styleMask: .borderless, backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        window.addChildWindow(child, ordered: .above)
        defer {
            window.removeChildWindow(child)
            child.close()
        }
        for section in LibrarySection.allCases {
            model.showLibrary(section)
            try await Task.sleep(for: .milliseconds(700))
            try pressEscape(.shift)
            try pressEscape(isARepeat: true)
            try await Task.sleep(for: .milliseconds(200))
            #expect(model.library.isOpen, "Only a bare Esc, newly pressed, in \(section)")
            try pressEscape()
            try await Self.waitUntil("Esc closed \(section)") { !model.library.isOpen }
            try await Task.sleep(for: .milliseconds(500))
        }
        // The theme editor hanging from the board has Esc to itself.
        defer { model.closeThemeEditor(save: false) }
        model.showLibrary(.spaces)
        try await Task.sleep(for: .milliseconds(700))
        model.beginEditingTheme(for: try #require(model.space).id, in: .board)
        try await Task.sleep(for: .milliseconds(300))
        try pressEscape()
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.library.isOpen, "Esc went to the theme editor")
    }

    /// SwiftUI gives a lazy stack an element of its own, which the accessibility audit (UI tests
    /// only) fails when it has no name.
    @Test func theLibrarysListsHaveNames() async throws {
        let model = try #require(AppEnvironment.browserModel)
        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue.contains("browser") == true })
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func value(_ name: String, of object: Any?) -> Any? {
            let selector = NSSelectorFromString(name)
            guard let object = object as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        var seen: Set<String> = []
        func unnamed(in object: Any?, depth: Int = 0) -> Int {
            guard depth < 45 else { return 0 }
            if let identifier = value("accessibilityIdentifier", of: object) as? String { seen.insert(identifier) }
            let isLazyStack = value("accessibilityRole", of: object) as? String == "AXOpaqueProviderGroup"
            let own = isLazyStack && (value("accessibilityLabel", of: object) as? String ?? "").isEmpty ? 1 : 0
            return (value("accessibilityChildren", of: object) as? [Any] ?? []).reduce(own) { $0 + unnamed(in: $1, depth: depth + 1) }
        }
        let download = model.pool.downloads.begin(sourceURL: URL(string: "https://example.com/named.zip"), sourceTabID: nil, profileID: try #require(model.space).profileID) {}
        defer {
            model.hideLibrary()
            model.pool.downloads.cancel(download)
            model.pool.downloads.remove(download)
        }
        // One left open, for the board's columns.
        await model.openTab(url: try #require(URL(string: "data:text/html,<title>Column</title>")))
        let tabID = try #require(model.selectedTabID)
        // Only web pages are history, which tests never load.
        let profileID = try #require(model.space?.profileID)
        try await (try #require(AppEnvironment.store)).history.recordVisit(to: try #require(URL(string: "https://example.com/named")), title: "Named", profileID: profileID)
        for (section, row) in [(LibrarySection.history, "historyPageButton"), (.downloads, "downloadRow"), (.spaces, "boardTabRow")] {
            model.showLibrary(section)
            try await Self.waitUntil("\(row) is in the tree") {
                seen = []
                _ = unnamed(in: window)
                return seen.contains(row)
            }
            #expect(unnamed(in: window) == 0, "In \(section)")
        }
        model.hideLibrary()
        await model.closeTab(tabID)
    }

    /// The shown page's frame in window coordinates.
    private static func pageFrame(in window: NSWindow) -> CGRect? {
        func find(_ view: NSView) -> NSView? {
            if view is WKWebView, view.window != nil, !view.isHiddenOrHasHiddenAncestor { return view }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        return window.contentView.flatMap(find).map { $0.convert($0.bounds, to: nil) }
    }

    /// The browser window's split view controller.
    private static func splitController(in view: NSView?) -> NSSplitViewController? {
        guard let view else { return nil }
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController { return controller }
        for subview in view.subviews { if let found = splitController(in: subview) { return found } }
        return nil
    }

    /// Whether the sidebar shows: its item says so and AppKit didn't leave its view hidden, which
    /// `SidebarRepair` puts right a moment later.
    private static func isOnScreen(_ sidebar: NSSplitViewItem) -> Bool {
        !sidebar.isCollapsed && !sidebar.viewController.view.isHiddenOrHasHiddenAncestor
    }

    /// What the browser window shows, for a wait that timed out: these tests share one window,
    /// so a timeout often means an earlier test left it in another state.
    private static func windowState() -> String {
        guard let model = AppEnvironment.browserModel,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("browser") == true }) else { return "No browser window." }
        let sidebar = splitController(in: window.contentView)?.splitViewItems.first { $0.behavior == .sidebar }
        return [
            "Library open: \(model.library.isOpen)",
            "Space: \(model.space?.name ?? "none") of \(model.spaces.map(\.name))",
            "tabs: \(model.tabs.map(\.title)), selected: \(model.selectedTabID.map { id in model.tabs.first { $0.id == id }?.title ?? "a favorite" } ?? "none")",
            "sidebar collapsed: \(sidebar.map { "\($0.isCollapsed)" } ?? "no sidebar"), width: \(sidebar?.viewController.view.frame.width ?? -1), on screen: \(sidebar.map(isOnScreen) ?? false)",
            "floating sidebar: \(model.isFloatingSidebarShown), first run: \(model.firstRun != nil)",
            "window: \(window.frame), key: \(window.isKeyWindow), visible: \(window.isVisible)",
        ].joined(separator: "; ")
    }

    /// Attaches a picture of the browser window (Axo's window only) to the test that timed out.
    private static func recordWindowPicture(named name: String) {
        guard let view = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("browser") == true })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        Attachment.record(png, named: "\(name).png")
    }

    /// Waits for `condition`, failing after a limit that only guards against hangs.
    private static func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting until \(what). \(windowState())")
                recordWindowPicture(named: what)
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
