import AxoCore
import OpalIcons
import SwiftUI
import Testing
@testable import AxoUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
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
            + NewSpaceSheet.icons + FirstRun.icons + SpaceIcon.all.map(\.symbol)
            + SitePermission.Kind.allCases.map { SiteSettingsView.symbol(for: $0) }
            + Self.syncStates.map { SyncSettings.symbol(for: $0) }
            + ["arrow.down.circle", "tray", "tray.full", "lock.fill", "exclamationmark.triangle"]
        let blank = names.filter {
            AxoSymbols.opal(for: $0) == nil && NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil
        }
        #expect(blank.isEmpty, "Draw nothing: \(blank)")
    }
    #elseif os(iOS)
    /// Opal's asset catalog resolves on iOS too.
    @MainActor
    @Test func everyMappedIconLoadsOnIOS() throws {
        for (systemName, opalName) in AxoSymbols.opalNames {
            let icon = try #require(OpalIcon.named(opalName))
            #expect(UIImage(opal: icon) != nil, "\(opalName), for \(systemName), doesn't load")
        }
    }
    #endif

    /// Opal ships unreviewed icons as they are; Axo uses none that are only mockups.
    @Test func noMappedIconIsAMockup() {
        let mockups = AxoSymbols.opalNames.filter { OpalIcon.named($0.value)?.status == .mockup }
        #expect(mockups.isEmpty, "Mockups: \(mockups)")
    }

    /// The states one control switches between come from one icon set, all Opal or all Apple's,
    /// so a state change never swaps the style: Settings' iCloud status, Downloads' button, and
    /// Site Settings' rows.
    @MainActor
    @Test func aControlsStatesShareOneIconSet() {
        let families = [
            Self.syncStates.map { SyncSettings.symbol(for: $0) },
            ["arrow.down.circle", "tray", "tray.full"],
            SitePermission.Kind.allCases.map { SiteSettingsView.symbol(for: $0) },
            // The theme editor's Automatic, Light, and Dark.
            ["sparkles", "sun.max", "moon"],
        ]
        for names in families {
            let opal = names.filter { AxoSymbols.opal(for: $0) != nil }
            #expect(opal.isEmpty || opal.count == names.count, "Mixed: \(names.map { ($0, AxoSymbols.opal(for: $0) != nil) })")
        }
    }

    /// A control that showed a state by filling its icon can't use Opal's outline for both
    /// states: the filled names stay out of the table, so they'd draw Apple's filled symbol.
    @Test(arguments: ["folder.fill", "pin.fill", "arrow.down.circle.fill"])
    func filledStatesAreNotFoldedIntoTheirOutline(systemName: String) {
        #expect(AxoSymbols.opal(for: systemName) == nil)
    }

    static let syncStates: [SyncStatus] = [.unavailable, .off, .settingUp, .upToDate(lastSynced: nil),
                                            .paused(.signedOut), .failed(details: "")]

    /// Matches that would lose their meaning stay SF Symbols: Opal's one lock can't tell a secure
    /// connection from a not-secure one, nor its pin Pin from Unpin.
    @Test(arguments: ["lock.fill", "lock.slash", "pin.slash", "star.slash", "folder.badge.plus", "folder.badge.minus"])
    func matchesThatLoseMeaningStaySFSymbols(systemName: String) {
        #expect(AxoSymbols.opal(for: systemName) == nil)
    }

    /// Icons Opal hasn't drawn, and Apple's own, stay SF Symbols.
    @Test(arguments: ["gamecontroller", "icloud", "safari", "platter.filled.top.iphone"])
    func unmappedNamesStaySFSymbols(systemName: String) {
        #expect(AxoSymbols.opal(for: systemName) == nil)
    }

    @Test func aMappedNameDrawsItsOpalIcon() {
        #expect(AxoSymbols.opal(for: "globe") == .browser)
        #expect(AxoSymbols.opal(for: "plus") == .add)
        #expect(AxoSymbols.opal(for: "chevron.backward") == .caretLeft)
        #expect(AxoSymbols.opal(for: "puzzlepiece.extension") == .extension)
    }
}
