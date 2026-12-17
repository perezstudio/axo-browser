import AxoCore
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// What the Library shows, in its rail's order.
public enum LibrarySection: String, CaseIterable, Identifiable, Sendable {
    /// Downloads, from this launch and earlier ones.
    case downloads
    /// Every Space side by side (``SpacesBoard``).
    case spaces
    /// The pages visited, in every Space or one.
    case history

    public var id: String { rawValue }

    /// Its name.
    public var title: String {
        switch self {
        case .downloads: "Downloads"
        case .spaces: "Spaces"
        case .history: "History"
        }
    }

    /// The icon of its place in the rail (``AxoSymbols``).
    var symbolName: String {
        switch self {
        case .downloads: "arrow.down.circle"
        case .spaces: "rectangle.stack"
        case .history: "clock"
        }
    }
}

/// The Library: the area before the first Space, as in Arc. A swipe past the first Space slides
/// it in over the sidebar, under the fingers, while the page slides right to make room; its rail
/// switches between its sections. It opens on the section used last.
@MainActor
@Observable
public final class LibraryState {
    /// What it shows.
    public var section = LibrarySection.history
    /// Whether it's open. A swipe counts once it lands.
    public private(set) var isOpen = false
    /// How far it's in, from 0 (away) to 1 (open), under the fingers during a swipe.
    ///
    /// Observation tells a view of a change before the new value is stored. With other updates
    /// waiting, SwiftUI may draw them at that moment, reading the old value and watching for the
    /// next change, so it missed this one: the Library stayed off screen. The count, raised once
    /// the value is stored, has such a view read it again.
    private(set) var progress: Double {
        get {
            _ = progressChanges
            return storedProgress
        }
        set {
            storedProgress = newValue
            progressChanges &+= 1
        }
    }
    private var storedProgress: Double = 0
    private var progressChanges = 0
    /// Whether it's drawn: from the first movement in until it has slid away.
    private(set) var isPresented = false

    /// Called once the Spaces board is no longer what it shows. What hangs from the board goes
    /// with it here, not in a view's `onChange`, which can miss a change (see ``progress``).
    @ObservationIgnored var onLeaveBoard: () -> Void = {}

    /// Whether it moves; off with Reduce Motion.
    @ObservationIgnored var animates: () -> Bool = {
        #if os(macOS)
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        true
        #endif
    }

    /// The slide's spring, the Spaces' pages' own.
    static let spring = Animation.spring(duration: 0.3, bounce: 0)

    /// Shows another section, sliding to its width.
    func choose(_ section: LibrarySection) {
        withAnimation(animates() ? Self.spring : nil) { self.section = section }
        if section != .spaces { onLeaveBoard() }
    }

    /// Moves it under the fingers.
    func drag(to amount: Double) {
        let amount = min(max(amount, 0), 1)
        guard amount != progress else { return }
        if amount > 0 { isPresented = true }
        progress = amount
        // A swipe that went back leaves nothing drawn over the sidebar.
        if amount == 0, !isOpen { isPresented = false }
    }

    /// Opens or closes it, sliding the rest of the way.
    func settle(open: Bool) {
        isOpen = open
        if open { isPresented = true } else { onLeaveBoard() }
        let target: Double = open ? 1 : 0
        guard progress != target else {
            isPresented = open
            return
        }
        guard animates() else {
            progress = target
            isPresented = open
            return
        }
        withAnimation(Self.spring) {
            progress = target
        } completion: {
            // Opened again, or dragged, while it slid away.
            self.isPresented = self.isOpen || self.progress > 0
        }
    }
}

/// The Library's sizes.
nonisolated enum LibraryLayout {
    /// The rail of sections at its left, wide enough for "Downloads".
    static let railWidth: CGFloat = 100
    /// The narrowest its content gets: a page's title and site.
    static let minimumContentWidth: CGFloat = 290
    /// How far a swipe over the rail goes to slide the Library away, about a sidebar's width.
    static let railSwipe: CGFloat = 250
    /// How much of the page stays in view, to click to go back.
    static let visiblePage: CGFloat = 80
    /// How much further right than the sidebar it reaches, at least, so the page moves.
    static let reach: CGFloat = 48

    /// How wide it is in a window `window` wide with a sidebar `sidebar` wide. The Spaces board
    /// takes all but a sliver of the page.
    static func width(window: CGFloat, sidebar: CGFloat, section: LibrarySection = .history) -> CGFloat {
        var wanted = max(railWidth + minimumContentWidth, sidebar + reach)
        if section == .spaces { wanted = max(wanted, window - visiblePage) }
        guard window > 0 else { return wanted }
        return max(railWidth, min(wanted, max(sidebar, window - visiblePage)))
    }

    /// How far the page moves right to make room once it's open: from the sidebar's edge to the
    /// Library's. The page only moves; it keeps its size, so nothing on it lays out again.
    static func pageShift(window: CGFloat, sidebar: CGFloat, section: LibrarySection = .history) -> CGFloat {
        max(0, width(window: window, sidebar: sidebar, section: section) - sidebar)
    }
}

/// Pages in history under headings by the day they were last visited, newest first.
nonisolated struct HistoryDay: Identifiable, Equatable {
    /// The day's start.
    let id: Date
    /// The heading: "Today", "Yesterday", then the date ("Saturday, December 12", with the year
    /// in another one).
    let title: String
    var visits: [HistoryVisit]

    /// Groups `visits`, newest first, by calendar day.
    static func days(of visits: [HistoryVisit], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [HistoryDay] {
        let relative = RelativeDateTimeFormatter()
        relative.dateTimeStyle = .named
        relative.calendar = calendar
        relative.locale = locale
        relative.formattingContext = .beginningOfSentence
        let date = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).month(.wide).day()
        let today = calendar.startOfDay(for: now)
        var days: [HistoryDay] = []
        for visit in visits {
            let day = calendar.startOfDay(for: visit.page.lastVisitedAt)
            if days.last?.id == day {
                days[days.count - 1].visits.append(visit)
                continue
            }
            let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let title = if age <= 1 {
                // A clock set back can leave visits ahead of now.
                relative.localizedString(from: DateComponents(day: -max(age, 0)))
            } else if calendar.isDate(day, equalTo: today, toGranularity: .year) {
                day.formatted(date)
            } else {
                day.formatted(date.year())
            }
            days.append(HistoryDay(id: day, title: title, visits: [visit]))
        }
        return days
    }
}

/// The Library's search over lists held in memory.
nonisolated enum LibrarySearch {
    /// Whether every word of `query` is somewhere in `texts`, whatever its case and accents.
    static func matches(_ query: String, in texts: [String]) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            texts.contains { $0.localizedStandardContains(word) }
        }
    }
}

extension BrowserModel {
    /// Opens the Library, on `section` or the one used last.
    public func showLibrary(_ section: LibrarySection? = nil) {
        // First run covers the window, and a page filling the screen has no room beside it.
        guard firstRun == nil, fullscreenTabID == nil else { return }
        let wasOpen = library.isOpen
        if let section { if wasOpen { library.choose(section) } else { library.section = section } }
        library.settle(open: true)
        guard !wasOpen else { return }
        if peek != nil { closePeek() }
        hideTabPreview()
        // Popovers hang from what it covers.
        isShowingDownloads = false
        isShowingSiteSettings = false
        isShowingConnectionInfo = false
        isShowingSummary = false
        // The pages beside it no longer get what's typed.
        // Nor does one about to get it, such as after closing a tab, take it from the search field.
        pageFocusTask?.cancel()
        shownPageIDs.forEach(resignPageFocus)
        announce("Library, \(library.section.title)")
    }

    /// Closes the Library, giving the page focus unless something else is about to take it.
    public func hideLibrary(focusingPage: Bool = true) {
        guard library.isOpen else {
            // Partway in, from a swipe nothing finished.
            if library.progress > 0 { library.settle(open: false) }
            return
        }
        library.settle(open: false)
        if focusingPage { focusPage() }
    }

    /// The tabs whose pages are on screen: the one showing, and its split's others.
    private var shownPageIDs: [AxoCore.Tab.ID] {
        guard let split = selectedSplit else { return [shownTab?.id].compactMap(\.self) }
        return panes(of: split.id).map(\.id)
    }

    /// How many pages of history the Library lists at most; searching reaches older ones.
    static let historyLimit = 500

    /// The Space history's filter keeps as Spaces come and go: none once its Space is gone, or is
    /// the only one, since the filter then has no button to clear it with.
    func historyFilter(keeping spaceID: Space.ID?) -> Space.ID? {
        spaces.count > 1 && spaces.contains { $0.id == spaceID } ? spaceID : nil
    }

    /// A Space's name in history, with its profile's when another Space has the same one.
    func historyName(of space: Space) -> String {
        guard spaces.contains(where: { $0.id != space.id && $0.name == space.name }),
              let profile = allProfiles.first(where: { $0.id == space.profileID }) else { return space.name }
        return "\(space.name) (\(profile.name))"
    }

    /// Opens a page from history in a new tab, which closes the Library. A page of another
    /// profile opens in a Space of that profile, the one it was visited in if it can, so it has
    /// the sign-ins it was visited with and no other profile sees it (hard rule 6).
    func openFromHistory(_ visit: HistoryVisit) async {
        if visit.page.profileID != space?.profileID {
            let own = spaces.filter { $0.profileID == visit.page.profileID }
            guard let target = own.first(where: { $0.id == visit.spaceID }) ?? own.first else {
                postNotice("No Space uses this page's profile any more")
                return
            }
            await selectSpace(target.id)
            // The Space couldn't be shown, or is gone.
            guard space?.id == target.id, space?.profileID == visit.page.profileID else { return }
        }
        guard await openTab(url: visit.page.url) != nil else { return }
        // Choosing the tab closed the Library already; its page takes what's typed next.
        focusPage()
    }
}
