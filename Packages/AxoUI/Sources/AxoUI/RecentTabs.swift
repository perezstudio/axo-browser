import AxoCore
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// One place ⌃⇥ can go (#101): a sidebar row of the shown Space (a split's row stands for its
/// panes) or one of the profile's favorites.
public struct RecentTabItem: Identifiable, Equatable, Sendable {
    /// The row's tab, or the favorite.
    public let id: UUID
    /// What choosing it shows: a split's pane used last, or the row's tab or the favorite.
    public let target: UUID
    /// The name it goes by in the sidebar.
    public let title: String
    /// Its page's address.
    public let url: URL
    /// Whether it's a favorite rather than a tab.
    public let isFavorite: Bool

    /// The site shown after the title, or the start of an address without one.
    public var site: String { url.host() ?? String(url.absoluteString.prefix(80)) }
}

/// The ⌃⇥ switcher while it's open: the places it lists, most recently used first, and which
/// one releasing ⌃ goes to.
public struct RecentTabSwitcher: Equatable, Sendable {
    /// The places, most recently used first; the first is the one showing.
    public internal(set) var items: [RecentTabItem]
    /// The highlighted place's index in ``items``.
    public internal(set) var highlighted: Int
    /// Whether the panel is drawn. It waits a moment, so a quick ⌃⇥ between two tabs never
    /// flashes it.
    public internal(set) var isShown = false
    /// Where the pointer was when the highlight last followed it (or the switcher opened), in
    /// screen coordinates. Rows only take the highlight from a pointer that has moved since, so
    /// the panel appearing under a resting pointer, or scrolling rows under it, never does.
    var pointerLocation: CGPoint?

    /// The highlighted place.
    public var highlightedItem: RecentTabItem { items[highlighted] }

    /// Moves the highlight by `offset`, going round at either end.
    mutating func move(by offset: Int) {
        highlighted = ((highlighted + offset) % items.count + items.count) % items.count
    }
}

/// How ⌃⇥ orders the places it lists.
enum RecentTabOrder {
    /// Each row and favorite once, as `(row, target)`: the ones used this launch, most recent
    /// first (`recentlyUsed`, which can hold panes, other Spaces' tabs, and closed tabs, mapped to
    /// their rows by `row(for:)`), then the rest of the rows by when they were last shown, then the
    /// remaining favorites in the grid's order. The place showing (`shown`) always comes first.
    static func order(
        recentlyUsed: [UUID], shown: UUID?, rows: [AxoCore.Tab], favorites: [Favorite],
        row: (UUID) -> UUID?
    ) -> [(row: UUID, target: UUID)] {
        var result: [(row: UUID, target: UUID)] = []
        var seen = Set<UUID>()
        for id in [shown].compactMap(\.self) + recentlyUsed {
            guard let rowID = row(id), seen.insert(rowID).inserted else { continue }
            result.append((rowID, id))
        }
        let rest = rows.filter { !seen.contains($0.id) }
            .enumerated()
            .sorted { $0.element.lastActiveAt != $1.element.lastActiveAt ? $0.element.lastActiveAt > $1.element.lastActiveAt : $0.offset < $1.offset }
            .map(\.element.id)
        result += rest.map { ($0, $0) }
        result += favorites.map(\.id).filter { !seen.contains($0) }.map { ($0, $0) }
        return result
    }
}

extension BrowserModel {
    /// The most places this launch remembers using.
    static let recentlyUsedLimit = 200

    /// Notes that `id` (a tab or a favorite) was just shown, for ⌃⇥.
    func noteUsed(_ id: UUID?) {
        guard let id else { return }
        recentlyUsed.removeAll { $0 == id }
        recentlyUsed.insert(id, at: 0)
        if recentlyUsed.count > Self.recentlyUsedLimit { recentlyUsed.removeLast(recentlyUsed.count - Self.recentlyUsedLimit) }
    }

    /// The places ⌃⇥ lists, most recently used first: the shown Space's rows and its profile's
    /// favorites.
    public func recentTabItems() -> [RecentTabItem] {
        let rows = tabs.filter { !isSplitFollower($0) }
        let rowIDs = Set(rows.map(\.id))
        let tabsByID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let favoritesByID = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = RecentTabOrder.order(recentlyUsed: recentlyUsed, shown: selectedTabID, rows: rows, favorites: favorites) { id in
            if favoritesByID[id] != nil { return id }
            guard tabsByID[id] != nil else { return nil }
            let rowID = sidebarRowTab(for: id)
            return rowIDs.contains(rowID) ? rowID : nil
        }
        return order.compactMap { entry in
            if let favorite = favoritesByID[entry.row] {
                return RecentTabItem(id: favorite.id, target: favorite.id, title: favorite.title.isEmpty ? (favorite.url.host() ?? favorite.url.absoluteString) : favorite.title,
                                     url: favorite.url, isFavorite: true)
            }
            guard let tab = tabsByID[entry.row] else { return nil }
            let panes = split(of: tab.id).map { split in tabs.filter { $0.splitID == split.id } }
            let title = panes.map { $0.map(TabRow.displayTitle(for:)).joined(separator: " | ") } ?? TabRow.displayTitle(for: tab)
            let shownTab = tabsByID[entry.target] ?? tab
            return RecentTabItem(id: tab.id, target: entry.target, title: title, url: shownTab.url, isFavorite: false)
        }
    }

    /// Whether ⌃⇥ has somewhere to go: two rows or favorites (a split's tabs are one row).
    public var hasRecentTabsToSwitchTo: Bool {
        tabs.lazy.filter { !self.isSplitFollower($0) }.prefix(2).count + favorites.prefix(2).count >= 2
    }

    /// ⌃⇥ (`backward` false) or ⌃⇧⇥: opens the switcher on the place used before the one showing
    /// (or, backward, the one used longest ago), or moves its highlight while it's open. Chosen
    /// from the menu without ⌃ held, it switches at once.
    public func switchToRecentTab(backward: Bool = false) {
        switchToRecentTab(backward: backward, controlHeld: isControlHeld())
    }

    /// ⌃⇥ or ⌃⇧⇥, knowing whether ⌃ is still down.
    func switchToRecentTab(backward: Bool, controlHeld: Bool) {
        if recentSwitcher != nil {
            moveRecentTabHighlight(by: backward ? -1 : 1)
            return
        }
        let items = recentTabItems()
        guard items.count > 1 else { return }
        recentSwitcher = RecentTabSwitcher(items: items, highlighted: backward ? items.count - 1 : 1, pointerLocation: currentPointerLocation())
        guard controlHeld else {
            commitRecentTabSwitch()
            return
        }
        #if os(macOS)
        startRecentTabKeys()
        #endif
        if let item = recentSwitcher?.highlightedItem { announce(item.title) }
        recentSwitcherShowTask?.cancel()
        recentSwitcherShowTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.recentSwitcher != nil else { return }
            self.recentSwitcher?.isShown = true
        }
    }

    /// Moves the switcher's highlight, telling VoiceOver where it is.
    func moveRecentTabHighlight(by offset: Int) {
        guard recentSwitcher != nil else { return }
        recentSwitcher?.move(by: offset)
        if let item = recentSwitcher?.highlightedItem { announce(item.title) }
    }

    /// The pointer moved over `id`'s row, now at `location`: highlights it, unless the pointer
    /// hasn't really moved since the panel opened or last followed it (rows scrolling under it, or
    /// the panel appearing under it).
    func pointerOverRecentTab(_ id: UUID, at location: CGPoint) {
        guard recentSwitcher != nil, location != recentSwitcher?.pointerLocation else { return }
        recentSwitcher?.pointerLocation = location
        highlightRecentTab(id)
    }

    private func currentPointerLocation() -> CGPoint? {
        #if os(macOS)
        NSEvent.mouseLocation
        #else
        nil
        #endif
    }

    /// Highlights `id`'s place: a click or VoiceOver on its row.
    func highlightRecentTab(_ id: UUID) {
        guard let index = recentSwitcher?.items.firstIndex(where: { $0.id == id }) else { return }
        recentSwitcher?.highlighted = index
    }

    /// Shows the highlighted place and closes the switcher: ⌃ released, Return, or a click.
    public func commitRecentTabSwitch() {
        guard let switcher = recentSwitcher else { return }
        closeRecentSwitcher()
        let item = switcher.highlightedItem
        // A place gone since the switcher opened (closed, or its Space left) is skipped.
        guard item.isFavorite ? favorites.contains(where: { $0.id == item.target })
                : tabs.contains(where: { $0.id == item.target }) else { return }
        select(item.target)
        focusPage()
    }

    /// Closes the switcher without switching: Esc.
    public func cancelRecentTabSwitch() {
        closeRecentSwitcher()
    }

    func closeRecentSwitcher() {
        recentSwitcherShowTask?.cancel()
        recentSwitcher = nil
        #if os(macOS)
        stopRecentTabKeys()
        #endif
    }

    #if os(macOS)
    /// While the switcher is open, ⇥ and ⌃⇧⇥ (and the arrow keys) move its highlight, Return or
    /// releasing ⌃ switches, and Esc closes it, whatever has the keyboard: a page never hands
    /// these back while ⌃ is down.
    private func startRecentTabKeys() {
        stopRecentTabKeys()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            // The event stays here; only what the switcher reads from it crosses to the main actor.
            let type = event.type
            let code = type == .keyDown ? event.keyCode : 0
            let flags = event.modifierFlags
            let handled = MainActor.assumeIsolated {
                switch type {
                case .flagsChanged: self.handleRecentTabKey(isFlagsChange: true, code: 0, flags: flags)
                case .keyDown: self.handleRecentTabKey(isFlagsChange: false, code: code, flags: flags)
                default: self.handleRecentTabMouseDown(isRightButton: type == .rightMouseDown, flags: flags)
                }
            }
            return handled ? nil : event
        }
        // Another app taking over while ⌃ is down never says ⌃ came up, so leaving closes it.
        let resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecentTabSwitch() }
        }
        recentTabKeyMonitor = [monitor as Any, resign]
    }

    private func stopRecentTabKeys() {
        guard let tokens = recentTabKeyMonitor as? [Any] else { return }
        if let monitor = tokens.first { NSEvent.removeMonitor(monitor) }
        tokens.dropFirst().forEach(NotificationCenter.default.removeObserver)
        recentTabKeyMonitor = nil
    }

    /// Whether a key event was the switcher's. Releasing ⌃ switches, and goes on to the page.
    func handleRecentTabKey(isFlagsChange: Bool, code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard recentSwitcher != nil else { return false }
        if isFlagsChange {
            if !flags.contains(.control) { commitRecentTabSwitch() }
            return false
        }
        // A key pressed without ⌃ means its release went somewhere the monitor doesn't hear (a
        // menu tracking it): the switcher closes without switching, and the key goes on.
        guard flags.contains(.control) else {
            cancelRecentTabSwitch()
            return false
        }
        return handleRecentTabKey(code: code, shift: flags.contains(.shift))
    }

    /// A mouse press while the switcher is open: a right-click or ⌃-click opens a menu, which
    /// would swallow ⌃'s release, so it closes the switcher first. A plain click goes on (a row of
    /// the panel takes it, and a click elsewhere that selects something closes it in `select`).
    func handleRecentTabMouseDown(isRightButton: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        guard recentSwitcher != nil else { return false }
        if isRightButton || flags.contains(.control) { cancelRecentTabSwitch() }
        return false
    }

    /// The switcher's keys, by key code: ⇥ (⇧ to go back), the arrow keys, Return, and Esc.
    func handleRecentTabKey(code: UInt16, shift: Bool) -> Bool {
        guard recentSwitcher != nil else { return false }
        switch code {
        case 48: moveRecentTabHighlight(by: shift ? -1 : 1)  // Tab
        case 125: moveRecentTabHighlight(by: 1)  // Down arrow
        case 126: moveRecentTabHighlight(by: -1)  // Up arrow
        case 36, 76: commitRecentTabSwitch()  // Return, Enter
        case 53: cancelRecentTabSwitch()  // Esc
        default: return false
        }
        return true
    }
    #endif
}

#if os(macOS)
/// The ⌃⇥ panel (#101), centered over the page: the places it lists, the highlighted one in the
/// Space's color, as the command bar draws its rows.
struct RecentTabSwitcherView: View {
    let model: BrowserModel
    let switcher: RecentTabSwitcher

    static let width: CGFloat = 420
    static let rowHeight: CGFloat = 36
    /// The most rows shown at once; the list scrolls to the highlighted one.
    static let visibleRows = 9

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(switcher.items.enumerated()), id: \.element.id) { index, item in
                        RecentTabRow(model: model, item: item, isHighlighted: index == switcher.highlighted)
                            .id(item.id)
                    }
                }
                .padding(6)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: Self.width, height: CGFloat(min(switcher.items.count, Self.visibleRows)) * (Self.rowHeight + 2) + 10)
            .onChange(of: switcher.highlighted, initial: true) {
                proxy.scrollTo(switcher.highlightedItem.id)
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.1)) }
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent Tabs")
        .accessibilityIdentifier("recentTabSwitcher")
    }
}

/// Draws the ⌃⇥ panel once it shows, in the active window only: windows share one model.
struct RecentTabSwitcherOverlay: View {
    let model: BrowserModel
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        if appearsActive, let switcher = model.recentSwitcher, switcher.isShown {
            RecentTabSwitcherView(model: model, switcher: switcher)
        }
    }
}

/// One place in the ⌃⇥ panel: its icon, title, and site.
private struct RecentTabRow: View {
    let model: BrowserModel
    let item: RecentTabItem
    let isHighlighted: Bool
    @Environment(\.self) private var environment

    var body: some View {
        let fill = isHighlighted ? Color(themeColor: CommandPanelColor.selection(
            model.space.flatMap { model.sidebarColor(of: $0, in: environment) } ?? CommandPanelColor.accent(in: environment),
            isDark: environment.colorScheme == .dark, increaseContrast: environment.colorSchemeContrast == .increased)) : nil
        HStack(spacing: 8) {
            Group {
                if let favicon = model.favicon(for: item.url) {
                    SiteIcon(image: favicon)
                } else {
                    Image(axoSymbol: item.isFavorite ? "star" : "globe")
                }
            }
            .frame(width: 24, height: 24)
            .background { if isHighlighted, model.favicon(for: item.url) != nil { RoundedRectangle(cornerRadius: 5).fill(.white) } }
            .accessibilityHidden(true)
            Text(item.title).lineLimit(1)
            Spacer(minLength: 12)
            Text(item.site)
                .fontWeight(.regular)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .lineLimit(1).truncationMode(.head)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(height: RecentTabSwitcherView.rowHeight)
        .background(fill.map(AnyShapeStyle.init) ?? AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onContinuousHover { phase in
            if case .active = phase { model.pointerOverRecentTab(item.id, at: NSEvent.mouseLocation) }
        }
        .onTapGesture {
            model.highlightRecentTab(item.id)
            model.commitRecentTabSwitch()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.site)")
        .accessibilityAddTraits(isHighlighted ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { model.highlightRecentTab(item.id); model.commitRecentTabSwitch() }
        .accessibilityIdentifier("recentTabItem")
    }
}

/// Takes ⌃⇥ and ⌃⇧⇥ pressed in this window before the view with the keyboard does (#101): a
/// WebKit page with the keyboard keeps them from the menu's key equivalents, so ⌃⇥ did nothing
/// while a page had focus. The menu items stay, for their shortcuts' display and VoiceOver. Once
/// the switcher is open its own monitor reads the keys. Draws nothing and takes no clicks.
struct RecentTabKeyCatcher: NSViewRepresentable {
    let model: BrowserModel

    func makeNSView(context: Context) -> CatcherView { CatcherView(model: model) }
    func updateNSView(_ view: CatcherView, context: Context) { view.model = model }

    final class CatcherView: NSView {
        var model: BrowserModel
        private var monitor: Any?

        init(model: BrowserModel) {
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                // Only what's read from the event crosses to the main actor.
                let isFlagsChange = event.type == .flagsChanged
                let code = isFlagsChange ? 0 : event.keyCode
                let flags = event.modifierFlags
                let fromWindow = event.window.map(ObjectIdentifier.init)
                let handled = MainActor.assumeIsolated {
                    guard let self else { return false }
                    if isFlagsChange {
                        self.model.noteModifierChange(flags)
                        return false
                    }
                    guard let window = self.window, fromWindow == ObjectIdentifier(window) else { return false }
                    return self.model.handleRecentTabShortcut(code: code, flags: flags)
                }
                return handled ? nil : event
            }
        }
    }
}

extension BrowserModel {
    /// Whether a key press in the browser window was ⌃⇥ or ⌃⇧⇥ and opened the switcher (or, with
    /// nothing to switch to, did nothing). Other keys, and every key while the switcher is open
    /// or first run shows, go on as usual.
    func handleRecentTabShortcut(code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = flags.intersection([.control, .shift, .option, .command])
        guard code == 48, modifiers == .control || modifiers == [.control, .shift],
              recentSwitcher == nil, firstRun == nil, hasRecentTabsToSwitchTo else { return false }
        switchToRecentTab(backward: modifiers.contains(.shift), controlHeld: isControlHeld() || isControlDownByModifierEvents)
        return true
    }

    /// A modifier went down or up: remembers whether ⌃ is down (see `isControlDownByModifierEvents`).
    func noteModifierChange(_ flags: NSEvent.ModifierFlags) {
        isControlDownByModifierEvents = flags.contains(.control)
    }
}
#endif
