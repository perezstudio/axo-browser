#if os(macOS)
import AppKit
import AxoCore
import SwiftUI
import Testing
@testable import AxoUI
@testable import AxoWeb

/// The command bar's panel (#87): its place, its color, and what shows while it's open. The real
/// panel over the real window is checked by the app's `PageLayerTests`.
/// One at a time: an open panel is the whole app's (`CommandPanelFocus`).
@MainActor @Suite(.serialized)
struct CommandPanelTests {
    private let window = CGRect(x: 100, y: 50, width: 1300, height: 920)

    @Test func itSitsInTheMiddleAndGrowsDown() {
        let empty = CommandPanelLayout.frame(rows: 0, over: window)
        let five = CommandPanelLayout.frame(rows: 5, over: window)
        #expect(empty.height == CommandPanelLayout.fieldHeight)
        #expect(five.width == 748 && five.midX == window.midX)
        #expect(abs(five.midY - window.midY) <= 1)
        #expect(empty.maxY == five.maxY, "The field never moves")
        #expect(five.height - CommandPanelLayout.frame(rows: 4, over: window).height == 49)
        #expect(CommandPanelLayout.frame(rows: 20, over: window) == CommandPanelLayout.frame(rows: 8, over: window), "More rows scroll")
    }

    @Test func itStaysInsideASmallWindow() {
        let small = CGRect(x: 0, y: 0, width: 500, height: 300)
        let frame = CommandPanelLayout.frame(rows: 8, over: small)
        #expect(small.insetBy(dx: 24, dy: 24).contains(frame))
        #expect(CommandPanelLayout.frame(rows: 0, over: CGRect(x: 0, y: 0, width: 20, height: 20)).width == 0)
    }

    @Test(arguments: ["#6bb39b", "#ffe9a0", "#ffffff", "#101418", "#000000", "#7a3024", "#9b2a5c"])
    func whiteReadsOnTheHighlightedRow(hex: String) throws {
        let base = try #require(ThemeColor(hex: hex)), white = ThemeColor(red: 1, green: 1, blue: 1)
        for isDark in [false, true] {
            let color = CommandPanelColor.selection(base, isDark: isDark)
            #expect(color.contrast(with: white) >= 4.5)
            #expect(CommandPanelColor.selection(base, isDark: isDark, increaseContrast: true).contrast(with: white) >= 7)
            if isDark { #expect(color.contrast(with: CommandPanelColor.darkPanel) >= 1.8, "It shows on a dark panel") }
        }
    }

    /// New Tab's row is the active one only while ⌘T's bar is open, not while editing an address.
    @Test func newTabIsActiveWhileChoosingOne() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
        await model.openTab(url: URL(string: "http://127.0.0.1:9/page")!)
        #expect(!model.isChoosingNewTab)
        model.beginNewTab()
        #expect(model.isChoosingNewTab)
        var closed = 0
        model.closeCommandPanel = { closed += 1 }
        model.hideCommandBar()
        #expect(!model.isChoosingNewTab && closed == 1, "The panel closes with the model, not a turn later")
        model.editAddress()
        #expect(model.isCommandBarVisible && !model.isChoosingNewTab)
        model.hideCommandBar()
        model.beginSplitWithNewTab()
        #expect(model.isCommandBarVisible && !model.isChoosingNewTab)
    }

    // MARK: The panel over a window

    private func makeModel() async throws -> BrowserModel {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        model.announce = { _ in }
        await model.start()
        return model
    }

    /// Shows the command bar as the browser window does, with a field of its own.
    private struct Host: View {
        let model: BrowserModel
        var body: some View {
            CommandPanelPresenter(model: model, isShown: model.isCommandBarVisible && !model.isAddressEditedInSidebar,
                                  rows: model.commandResults.count, openCount: model.commandBarOpenCount)
        }
    }

    private func makeWindow(_ model: BrowserModel) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func panel(over window: NSWindow) -> CommandPanel? {
        window.childWindows?.lazy.compactMap { $0 as? CommandPanel }.first
    }

    /// Closed and asked for again before SwiftUI updates, with as many rows as before.
    @Test func itOpensAgainRightAfterClosing() async throws {
        let model = try await makeModel(), window = makeWindow(model)
        defer { window.close() }
        model.showCommandBar()
        try await waitUntil { panel(over: window) != nil }
        let first = panel(over: window)
        model.hideCommandBar()
        #expect(panel(over: window) == nil)
        model.showCommandBar()
        try await waitUntil { panel(over: window) != nil }
        #expect(panel(over: window) !== first)
    }

    /// Going elsewhere leaves the keyboard there; Esc gives it to the page.
    @Test func onlyEscGivesThePageFocus() async throws {
        let model = try await makeModel(), window = makeWindow(model)
        defer { window.close() }
        model.showCommandBar()
        try await waitUntil { panel(over: window) != nil }
        let requests = model.pageFocusRequestCount
        panel(over: window)?.resignKey()
        #expect(!model.isCommandBarVisible && model.pageFocusRequestCount == requests)
        model.showCommandBar()
        try await waitUntil { panel(over: window) != nil }
        panel(over: window)?.cancelOperation(nil)
        #expect(!model.isCommandBarVisible && model.pageFocusRequestCount == requests + 1)
    }

    /// Two windows of one model: one panel, and closing its window closes the bar.
    @Test func oneWindowShowsItAndTakesItAlong() async throws {
        let model = try await makeModel(), windows = [makeWindow(model), makeWindow(model)]
        defer { windows.forEach { $0.close() } }
        model.showCommandBar()
        try await waitUntil { windows.contains { panel(over: $0) != nil } }
        for _ in 0..<5 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        let showing = windows.filter { panel(over: $0) != nil }
        #expect(showing.count == 1)
        #expect(CommandPanelFocus.shared.model === model)
        showing.first?.close()
        #expect(!model.isCommandBarVisible)
        #expect(CommandPanelFocus.shared.model !== model)
    }

    /// Window commands are for the browser window, enabled as they are there.
    @Test func windowCommandsGoToTheWindow() async throws {
        let model = try await makeModel(), window = makeWindow(model)
        defer { window.close() }
        model.showCommandBar()
        try await waitUntil { panel(over: window) != nil }
        let bar = try #require(panel(over: window))
        for action in [#selector(NSWindow.performMiniaturize(_:)), #selector(NSWindow.performZoom(_:))] {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            #expect(bar.validateMenuItem(item) && bar.validateUserInterfaceItem(item))
        }
        let frame = window.frame
        bar.performZoom(nil)
        #expect(!model.isCommandBarVisible)
        try await waitUntil { window.frame != frame }
    }

    /// ⌘F and ⌘L move the keyboard to a field in the window, so the bar goes.
    @Test func otherFieldsCloseIt() async throws {
        let model = try await makeModel()
        await model.openTab(url: URL(string: "http://127.0.0.1:9/page")!)
        let requests = model.pageFocusRequestCount
        model.showCommandBar()
        model.showFindBar()
        #expect(!model.isCommandBarVisible && model.isFindBarVisible)
        model.showCommandBar()
        model.focusAddressField()
        #expect(!model.isCommandBarVisible)
        #expect(model.pageFocusRequestCount == requests, "The field gets the keyboard, not the page")
    }

    /// Rows say where they lead where a title alone could mislead.
    @Test func rowsShowTheirSite() {
        let space = UUID()
        func tab(_ title: String, _ url: String) -> CommandResult {
            .tab(AxoCore.Tab(id: UUID(), spaceID: space, url: URL(string: url)!, title: title, sortKey: "a"))
        }
        let inbox = tab("Inbox", "https://mail.example/a"), other = tab("Inbox", "https://work.example/b"), news = tab("News", "https://news.example")
        #expect(CommandPanelRow.site(of: inbox, among: [inbox, news]) == nil)
        #expect(CommandPanelRow.site(of: inbox, among: [inbox, other, news]) == "mail.example")
        #expect(CommandPanelRow.site(of: news, among: [inbox, other, news]) == nil)
    }
}

/// A history row's site stays in view however long the page made its title.
@MainActor
struct CommandPanelRowTests {
    @Test func aLongTitleDoesntHideTheSite() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        func pixels(_ url: String) throws -> Data {
            let item = HistoryItem(profileID: UUID(), url: URL(string: url)!, title: String(repeating: "Your bank, safely signed in ", count: 12), visitCount: 1, lastVisitedAt: .now)
            let renderer = ImageRenderer(content: CommandPanelRow(model: model, result: .history(item), isSelected: false).frame(width: 728))
            return try #require(renderer.cgImage?.dataProvider?.data as Data?)
        }
        #expect(try pixels("https://bank.example/") != pixels("https://evil.example/"))
        #expect(try pixels("https://bank.example/") == pixels("https://bank.example/"))
    }
}
#endif
