#if os(macOS)
import AppKit
import AxoCore
import SwiftUI
import Testing
@testable import AxoUI
@testable import AxoWeb

/// The command bar's panel (#87): its place, its color, and what shows while it's open. The real
/// panel over the real window is checked by the app's `PageLayerTests`.
@MainActor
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
}
#endif
