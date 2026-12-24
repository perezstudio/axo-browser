import AxoWeb
import SwiftUI

// Mac only for now; iPhone and iPad have their own chrome.
#if os(macOS)
/// The page column's toolbar: back, forward, reload, and the address field when the navigation
/// bar is above the page, and the extension, downloads, and summary buttons at the trailing edge.
struct NavigationToolbar: ToolbarContent {
    let model: BrowserModel
    let placement: NavigationBarPlacement
    /// Whether the page's tools (extensions, downloads, summary) are here. With the navigation
    /// bar in the sidebar they're in the sidebar while it shows (#67), and here while it's hidden.
    let showsPageTools: Bool

    var body: some ToolbarContent {
        // Above the page, only while the toolbar shows (window full screen): otherwise the page's
        // control bar has them, and a hidden copy would answer ⌘L and Site Settings too (#170).
        if placement == .page, showsPageTools {
            // Back and forward share one glass capsule; reload is its own circle (#67).
            ToolbarItemGroup(placement: .navigation) {
                BackForwardButtons(model: model)
            }
            ToolbarSpacer(.fixed, placement: .navigation)
            ToolbarItem(placement: .navigation) {
                ReloadButton(model: model).ownGlassCircle()
            }
            // macOS draws neighboring navigation items in one glass group, a spacer or not; reload
            // leaves it and draws its own circle.
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) {
                AddressBar(model: model, drawsFocusRing: true)
                    .frame(minWidth: 240, idealWidth: 520, maxWidth: 680)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pageAddressBar")
            }
        }
        if showsPageTools {
            // The spacer pushes the page's tools (extensions, downloads, summary) to the trailing
            // edge; without it, they sit at the leading edge when there's no address field in the middle.
            ToolbarSpacer(.flexible)
            ToolbarItemGroup {
                ExtensionToolbarButtons(model: model)
            }
            if model.pool.downloads.items.contains(where: { !$0.isFromEarlierLaunch }) || model.isShowingDownloads {
                ToolbarItem {
                    DownloadsButton(model: model)
                }
            }
            if model.pageSummarizer != nil {
                ToolbarItem {
                    SummaryButton(model: model)
                }
            }
        }
    }
}

/// The sidebar's toolbar when the navigation bar is in the sidebar: back and forward in one glass
/// capsule and reload in its own circle (#67), beside the sidebar toggle.
struct SidebarNavigationToolbar: ToolbarContent {
    let model: BrowserModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            BackForwardButtons(model: model)
        }
        ToolbarSpacer(.fixed, placement: .navigation)
        ToolbarItem(placement: .navigation) {
            ReloadButton(model: model).ownGlassCircle()
        }
        // macOS draws neighboring navigation items in one glass group, a spacer or not; reload
        // leaves it and draws its own circle.
        .sharedBackgroundVisibility(.hidden)
    }
}

extension View {
    /// A toolbar button in a glass circle of its own, the size of the toolbar's glass.
    func ownGlassCircle() -> some View {
        buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
    }
}

/// Back and forward.
struct BackForwardButtons: View {
    let model: BrowserModel

    var body: some View {
        HistoryButton(model: model, direction: .back)
        HistoryButton(model: model, direction: .forward)
    }
}

/// Back or Forward (#112): a click goes one page; a right-click shows the tab's earlier (or
/// later) pages as a menu, and a long press (or VoiceOver's Show History) shows them in a
/// popover, the nearest first; choosing one goes there directly.
private struct HistoryButton: View {
    let model: BrowserModel
    let direction: HistoryDirection
    @State private var isShowingHistory = false
    /// When a long press last showed the history, so the click its release ends doesn't also go
    /// one page. A time rather than a flag, so a release that never reaches the button (dragged
    /// off, or taken by the popover) can't swallow a later click.
    @State private var historyShownAt: Date?

    var body: some View {
        let isBack = direction == .back
        // The history isn't observable, so the menu reads it again whenever the page's address
        // or title changes, or history is deleted; otherwise its entries (and their indexes)
        // could be a page behind.
        let _ = (model.selectedPage?.url, model.selectedPage?.title, model.historyDeletionCount)
        Button(isBack ? "Back" : "Forward", axoSymbol: isBack ? "chevron.backward" : "chevron.forward") {
            if let shown = historyShownAt, Date().timeIntervalSince(shown) < 2 {
                historyShownAt = nil
            } else if isBack {
                model.goBack()
            } else {
                model.goForward()
            }
        }
        .disabled(isBack ? model.selectedPage?.canGoBack != true : model.selectedPage?.canGoForward != true)
        .help(isBack ? "Go back (hold for history)" : "Go forward (hold for history)")
        .accessibilityIdentifier(isBack ? "backButton" : "forwardButton")
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
            guard !model.history(direction).isEmpty else { return }
            historyShownAt = Date()
            isShowingHistory = true
        })
        .contextMenu {
            ForEach(Array(model.history(direction).enumerated()), id: \.offset) { index, entry in
                Button {
                    model.goToHistory(direction, index: index)
                } label: {
                    HistoryEntryLabel(model: model, entry: entry)
                }
            }
        }
        .accessibilityAction(named: "Show History") {
            if !model.history(direction).isEmpty { isShowingHistory = true }
        }
        .popover(isPresented: $isShowingHistory, arrowEdge: .bottom) {
            HistoryList(model: model, direction: direction) { isShowingHistory = false }
                .windowAppearance()
        }
    }
}

/// A page in a history menu: its site's icon and its title, or its address without one.
private struct HistoryEntryLabel: View {
    let model: BrowserModel
    let entry: HistoryEntry

    var body: some View {
        Label {
            Text(HistoryList.title(of: entry))
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            if let icon = model.favicon(for: entry.url) {
                Image(platformImage: icon)
            } else {
                Image(axoSymbol: "globe")
            }
        }
    }
}

/// The history popover's list (#112), the nearest page first.
struct HistoryList: View {
    let model: BrowserModel
    let direction: HistoryDirection
    let close: () -> Void

    /// The most characters an entry shows, since pages choose their titles and a `data:`
    /// address can hold a whole file.
    static let maxLength = 120

    /// What a history entry shows: its title, or its address when it has none, cut to
    /// ``maxLength``.
    static func title(of entry: HistoryEntry) -> String {
        cut(entry.title.isEmpty ? entry.url.absoluteString : entry.title, to: maxLength)
    }

    /// The entry's address for its tooltip, cut as hovered links are.
    static func address(of entry: HistoryEntry) -> String {
        cut(entry.url.absoluteString, to: 2048)
    }

    private static func cut(_ text: String, to length: Int) -> String {
        text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }

    var body: some View {
        let entries = model.history(direction)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                Button {
                    close()
                    model.goToHistory(direction, index: index)
                } label: {
                    HistoryEntryLabel(model: model, entry: entry)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .help(Self.address(of: entry))
                .accessibilityIdentifier("historyEntry")
            }
        }
        .padding(.vertical, 6)
        .frame(width: 280)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(direction == .back ? "Back History" : "Forward History")
        .accessibilityIdentifier("historyList")
    }
}

/// Reload, or Stop while the page loads.
struct ReloadButton: View {
    let model: BrowserModel

    var body: some View {
        let isLoading = model.selectedPage?.isLoading == true
        Button(isLoading ? "Stop" : "Reload", axoSymbol: isLoading ? "xmark" : "arrow.clockwise") {
            model.reloadOrStop()
        }
        .disabled(model.selectedTabID == nil)
        .help(isLoading ? "Stop loading this page" : "Reload this page")
        .accessibilityIdentifier("reloadButton")
    }
}

/// The address field and Site Settings, at the top of the sidebar or above the page.
struct AddressBar: View {
    let model: BrowserModel
    /// Whether it draws the focus ring around itself while the field has focus.
    var drawsFocusRing = false
    @State private var isFocused = false

    var body: some View {
        HStack(spacing: 6) {
            if let indicator = model.connectionIndicator {
                ConnectionButton(model: model, indicator: indicator)
            }
            AddressField(model: model)
            SiteSettingsButton(model: model)
        }
        // Inside the toolbar's capsule, so the address and the Site Settings button sit in from
        // its rounded ends rather than against them.
        .padding(.horizontal, 10)
        #if os(macOS)
        // In the window toolbar (window full screen), where nothing around it draws the focus
        // ring for the plain field; the control bar's capsule draws its own.
        .overlay {
            if drawsFocusRing, isFocused {
                Capsule()
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .onPreferenceChange(AddressFieldFocus.self) { isFocused = $0 }
        #endif
    }
}
#endif
