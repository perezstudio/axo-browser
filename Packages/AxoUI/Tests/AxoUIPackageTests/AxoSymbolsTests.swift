import OpalIcons
import SwiftUI
import Testing
@testable import AxoUI
#if os(macOS)
import AppKit
#endif

/// Axo's icons: SF Symbols names drawn as Opal Icons, with the SF Symbol where Opal has none.
struct AxoSymbolsTests {
    /// Every entry names an icon Opal has, so none silently falls back.
    @Test func everyMappedIconIsAnOpalIcon() {
        let missing = AxoSymbols.opalNames.filter { OpalIcon.named($0.value) == nil }
        #expect(missing.isEmpty, "Not in Opal: \(missing)")
    }

    #if os(macOS)
    /// Every mapped icon's symbol is in the package's bundle, so it draws (an asset catalog left
    /// out of the build would leave every icon blank).
    @MainActor
    @Test func everyMappedIconLoadsFromOpalsBundle() throws {
        for (systemName, opalName) in AxoSymbols.opalNames {
            let icon = try #require(OpalIcon.named(opalName))
            #expect(NSImage.opal(icon) != nil, "\(opalName), for \(systemName), doesn't load")
        }
    }

    /// The table's keys are real SF Symbols names, so a typo can't leave an icon unmapped.
    @Test func everyKeyIsAnSFSymbol() {
        let unknown = AxoSymbols.opalNames.keys.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        #expect(unknown.isEmpty, "Not SF Symbols: \(unknown.sorted())")
    }

    /// Every name Axo's own lists draw (Settings panes, commands, the iPhone's menu, the icons
    /// offered for a Space) draws something: its Opal icon, or a real SF Symbol.
    @MainActor
    @Test func everyIconAxoListsDraws() {
        let names = SettingsPane.allCases.map(\.systemImage)
            + CommandAction.allCases.map(\.systemImage)
            + [MobileMenuItem.back, .forward, .reload, .stop, .share, .findOnPage, .copyLink, .summarize,
               .addToPinned, .removeFromPinned, .siteSettings, .addressBarPlacement(.top), .addressBarPlacement(.bottom)]
                .map(\.systemImage)
            + NewSpaceSheet.icons + FirstRun.icons
        let blank = names.filter {
            AxoSymbols.opal(for: $0) == nil && NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        #expect(blank.isEmpty, "Draw nothing: \(blank)")
    }
    #endif

    /// Matches that would lose their meaning stay SF Symbols: Opal's one lock can't tell a secure
    /// connection from a not-secure one, nor its pin Pin from Unpin.
    @Test(arguments: ["lock.fill", "lock.slash", "pin.slash", "star.slash", "folder.badge.plus", "folder.badge.minus"])
    func matchesThatLoseMeaningStaySFSymbols(systemName: String) {
        #expect(AxoSymbols.opal(for: systemName) == nil)
    }

    /// Icons Opal hasn't drawn, and Apple's own, stay SF Symbols.
    @Test(arguments: ["chevron.backward", "chevron.forward", "puzzlepiece.extension", "icloud", "safari", "translate"])
    func unmappedNamesStaySFSymbols(systemName: String) {
        #expect(AxoSymbols.opal(for: systemName) == nil)
    }

    @Test func aMappedNameDrawsItsOpalIcon() {
        #expect(AxoSymbols.opal(for: "globe") == .browser)
        #expect(AxoSymbols.opal(for: "plus") == .add)
    }
}
