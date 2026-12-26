import AxoCore
import AxoWeb
import SwiftUI

// Mac only; iPhone and iPad have their own chrome.
#if os(macOS)
/// The Library over the browser window (``LibraryState``): drawn straight on the Space's theme,
/// which the sidebar and the page card's margin already draw as one surface, so it has no
/// background of its own. What it covers makes room: the sidebar's content fades
/// (``LibrarySidebarFade``) and the page card slides right (``LibraryPageShift``).
struct LibraryLayer: View {
    let model: BrowserModel
    let canvas: ThemeCanvas
    /// The docked sidebar's width, 0 with none.
    let sidebarWidth: CGFloat
    /// Whether it reaches the window's top, with no toolbar above it.
    let reachesTop: Bool
    /// Whether it draws the window's controls: whenever there's no toolbar, and they'd be in
    /// what it covers or moves aside.
    let showsWindowControls: Bool
    /// The section it opens on, kept across launches.
    @AppStorage("librarySection") private var lastSection = LibrarySection.history

    var body: some View {
        let library = model.library
        let width = LibraryLayout.width(window: canvas.frame.width, sidebar: sidebarWidth, section: library.section)
        ZStack {
            if library.isPresented {
                LibraryView(model: model, showsWindowControls: showsWindowControls)
                    .transition(.identity)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .modifier(LibrarySlide(library: library, width: width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea(.container, edges: reachesTop ? .vertical : .bottom)
        .allowsHitTesting(library.isPresented)
        .onAppear { library.section = lastSection }
        .onChange(of: library.section) { lastSection = library.section }
    }
}

/// Keeps popovers and the Library apart, in every layout: one that hangs from what the Library
/// covers closes it, and the board's theme editor closes with its column.
struct LibraryPopovers: ViewModifier {
    let model: BrowserModel

    func body(content: Content) -> some View {
        content
            .onChange(of: FloatingSidebar.hangsFromSidebar(model)) {
                if FloatingSidebar.hangsFromSidebar(model) { model.hideLibrary(focusingPage: false) }
            }
            // Its Space was deleted; leaving the board closes it on its own (`onLeaveBoard`).
            .onChange(of: model.hasLostBoardThemeEditor) { model.closeLostBoardThemeEditor() }
    }
}

/// Opens the Library from the left of the sidebar's footer, with the navigation bar in the
/// sidebar: a box in a glass circle like the footer's others, tinted while downloads run. The
/// Library's back button takes its place.
struct LibraryButton: View {
    let model: BrowserModel

    var body: some View {
        let active = model.pool.downloads.activeCount
        Button {
            model.showLibrary()
        } label: {
            Label("Library", axoSymbol: "shippingbox")
                .foregroundStyle(active > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .modifier(SidebarGlassButtonStyle())
        .help(active > 0 ? "Library (\(Self.value(activeDownloads: active)))" : "Library")
        .accessibilityLabel("Library")
        .accessibilityValue(Self.value(activeDownloads: active))
        .accessibilityIdentifier("libraryButton")
    }

    /// What VoiceOver reads after "Library": how many downloads run.
    static func value(activeDownloads count: Int) -> String {
        switch count {
        case 0: ""
        case 1: "1 download in progress"
        default: "\(count) downloads in progress"
        }
    }
}

/// Slides the Library in from the window's left edge. A modifier of its own, so a swipe moves
/// it without building its lists again.
private struct LibrarySlide: ViewModifier {
    let library: LibraryState
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: (library.progress - 1) * width)
            .opacity(min(1, library.progress * 2))
    }
}

/// Fades the sidebar's content (or a bar's window controls), not its background, as the Library comes in over it, and takes it
/// out of reach while the Library is open.
struct LibrarySidebarFade: ViewModifier {
    let library: LibraryState

    func body(content: Content) -> some View {
        content
            // Gone by two thirds of the way, before the Library's own content covers it.
            .opacity(1 - min(1, library.progress * 1.5))
            // The Library is modal, which takes what's behind it out of the accessibility tree:
            // `accessibilityHidden(false)` here would show an element the address bar hides.
            .allowsHitTesting(!library.isOpen)
    }
}

/// Slides the page card right to make room for the Library. It keeps its size, running off the
/// window's edge, so the page never lays out again. A click on what's left of it goes back to it.
struct LibraryPageShift: ViewModifier {
    let model: BrowserModel
    let canvas: ThemeCanvas
    let sidebarWidth: CGFloat

    func body(content: Content) -> some View {
        let library = model.library
        content
            .overlay {
                if library.isOpen {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { model.hideLibrary() }
                        // The back button does the same, by name.
                        .accessibilityHidden(true)
                }
            }
            .offset(x: library.progress * LibraryLayout.pageShift(window: canvas.frame.width, sidebar: sidebarWidth, section: library.section))
    }
}

/// The page card's shadow on the sidebar, moving with the card as the Library opens. A view of
/// its own, so a swipe redraws only it.
struct LibraryCardShadow: View {
    let library: LibraryState
    let canvas: ThemeCanvas
    let sidebarWidth: CGFloat
    let reachesTop: Bool

    var body: some View {
        PageCardShadowOverSidebar(
            shift: library.progress * LibraryLayout.pageShift(window: canvas.frame.width, sidebar: sidebarWidth, section: library.section),
            reachesTop: reachesTop
        )
    }
}

/// Keeps a notice centered over the part of the page the Library leaves in view.
struct LibraryNoticeShift: ViewModifier {
    let library: LibraryState
    let canvas: ThemeCanvas
    let sidebarWidth: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: library.progress * LibraryLayout.pageShift(window: canvas.frame.width, sidebar: sidebarWidth, section: library.section) / 2)
    }
}

/// The Library: a rail of sections, and the one chosen beside it.
struct LibraryView: View {
    let model: BrowserModel
    let showsWindowControls: Bool

    var body: some View {
        HStack(spacing: 0) {
            rail
                .frame(width: LibraryLayout.railWidth)
                // Over the board, swiping scrolls its columns; the rail swipes the Library away.
                .background {
                    if model.library.section == .spaces {
                        SidebarSwipeCatcher(model: model, state: nil, swipeWidth: LibraryLayout.railSwipe)
                    }
                }
            Group {
                switch model.library.section {
                case .downloads: LibraryDownloads(model: model)
                case .spaces: SpacesBoard(model: model)
                case .history: LibraryHistory(model: model)
                }
            }
            // The section left goes at once: fading out, its search field was still there to take
            // the keyboard, and took it along when it went.
            .transition(.identity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The theme's appearance, for the text and fills; the theme itself is drawn already.
        .modifier(SpaceThemeModifier(model: model, drawsBackground: false))
        .background {
            if model.library.section != .spaces { SidebarSwipeCatcher(model: model, state: nil) }
        }
        .background { LibraryEscape(model: model).accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library")
        // Everything else in the window is covered or out of reach.
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("library")
    }

    private var rail: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsWindowControls {
                    WindowControls()
                        .frame(width: WindowControls.size.width, height: WindowControls.size.height)
                        .padding(.leading, WindowControls.leading)
                }
                Spacer(minLength: 0)
            }
            .frame(height: SidebarTopRow.height)
            .frame(maxWidth: .infinity)
            // The title bar's place, which moves the window.
            .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()).accessibilityHidden(true) }
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                ForEach(LibrarySection.allCases) { section in
                    LibraryRailButton(section: section, isSelected: model.library.section == section) {
                        model.library.choose(section)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button { model.hideLibrary() } label: { Label("Back", axoSymbol: "arrow.left") }
                    .modifier(SidebarGlassButtonStyle())
                    .help("Back to your tabs")
                    .accessibilityLabel("Close Library")
                    .accessibilityIdentifier("closeLibraryButton")
                Spacer(minLength: 0)
            }
            .padding(SidebarFill.rowInset)
        }
    }
}

/// A section in the Library's rail: its icon over its name.
private struct LibraryRailButton: View {
    let section: LibrarySection
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(axoSymbol: section.symbolName).font(.system(size: 20))
                Text(section.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .opacity(isSelected ? 1 : 0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background {
                SurfaceFill(shape: .rect(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous),
                            level: isSelected ? SidebarFill.level(.tileHover) : isHovering ? SidebarFill.level(.rowHover) : 0, over: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .onHover { isHovering = $0 }
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("librarySection.\(section.rawValue)")
    }
}

/// A section's top row, a search field and what filters or clears the list, in line with the
/// window's controls and in glass as tall as the navigation bar's buttons.
private struct LibraryHeader<Accessory: View>: View {
    let library: LibraryState
    let prompt: String
    @Binding var query: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(axoSymbol: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    // Once it's open (a swipe that goes back never takes the keyboard), what's
                    // typed searches.
                    .background { SearchFieldFocus(prompt: prompt, takesKeyboard: library.isOpen).accessibilityHidden(true) }
                    .accessibilityLabel(prompt)
                    .accessibilityIdentifier("librarySearchField")
            }
            .padding(.horizontal, 12)
            .frame(height: SidebarGlassButtonStyle.side)
            .glassEffect(.regular.interactive(), in: .capsule)
            accessory
        }
        .padding(.trailing, SidebarFill.rowInset)
        .frame(height: SidebarTopRow.height)
        // The list's scroll view reaches up into the title bar's place, and would take the clicks
        // here if it came later in the stack.
        .zIndex(1)
    }
}

/// Gives the text field with `prompt` near it the keyboard when `takesKeyboard` turns on. Through
/// AppKit: `@FocusState` went on saying it had it after the field that did was gone.
struct SearchFieldFocus: NSViewRepresentable {
    let prompt: String
    let takesKeyboard: Bool

    func makeNSView(context: Context) -> FocusView { FocusView() }
    func updateNSView(_ view: FocusView, context: Context) {
        view.prompt = prompt
        view.takesKeyboard = takesKeyboard
    }

    final class FocusView: NSView {
        private var task: Task<Void, Never>?
        var prompt = ""

        var takesKeyboard = false {
            didSet {
                guard takesKeyboard != oldValue else { return }
                task?.cancel()
                guard takesKeyboard else { return }
                // On a later turn, once SwiftUI has made the field and finished its update. Then
                // for a moment, while the Library slides in, again if nothing has it any more.
                task = Task { [weak self] in
                    var hadKeyboard = false
                    for _ in 0..<30 {
                        await Task.yield()
                        guard !Task.isCancelled, let self else { return }
                        if !hadKeyboard || self.window.map({ $0.firstResponder === $0 }) == true {
                            hadKeyboard = self.focusField()
                        }
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Whether the field has the keyboard now.
        private func focusField() -> Bool {
            guard let window, let field = nearestField() else { return false }
            return field.currentEditor() != nil || window.makeFirstResponder(field)
        }

        /// The field with the prompt, under the nearest view above this one that has it.
        private func nearestField() -> NSTextField? {
            func field(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable, field.placeholderString == prompt { return field }
                return view.subviews.lazy.compactMap(field(in:)).first
            }
            var next = superview
            while let view = next {
                if let found = field(in: view) { return found }
                next = view.superview
            }
            return nil
        }
    }
}

/// Closes the Library on Esc. Its menu item has the key too, but the menu bar is only offered a
/// bare Esc a web page hands back, and here a search field, or nothing, has the keyboard.
private struct LibraryEscape: NSViewRepresentable {
    let model: BrowserModel

    func makeNSView(context: Context) -> EscapeView { EscapeView(model: model) }
    func updateNSView(_ view: EscapeView, context: Context) { view.model = model }
    static func dismantleNSView(_ view: EscapeView, coordinator: ()) { view.stop() }

    final class EscapeView: NSView {
        var model: BrowserModel
        private var monitor: Any?

        init(model: BrowserModel) {
            self.model = model
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            // Local monitors run on the main thread, for events of this app.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { @MainActor [weak self] event in
                guard let self, self.closesLibrary(event) else { return event }
                self.model.hideLibrary()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Whether a key press is a bare Esc meant for the Library: not for a sheet over it or
        /// the theme editor hanging from it, for text an input method is composing, nor one held
        /// down since something else closed. Other child windows don't count: macOS adds one of
        /// its own to a full-screen window.
        private func closesLibrary(_ event: NSEvent) -> Bool {
            guard event.keyCode == 53, !event.isARepeat, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  model.library.isOpen, let window, event.window === window, window.attachedSheet == nil,
                  model.themeEditing?.isOpen != true else { return false }
            return (window.firstResponder as? NSTextView)?.hasMarkedText() != true
        }
    }
}

/// What a section says with nothing to list.
private struct LibraryEmpty: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(axoSymbol: symbol).font(.system(size: 28)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("libraryEmpty")
    }
}

/// Downloads, newest first, with a search over their names and sites.
private struct LibraryDownloads: View {
    let model: BrowserModel
    @State private var query = ""

    var body: some View {
        let downloads = model.pool.downloads
        let items = downloads.items.filter { Self.matches(query, filename: $0.filename, source: $0.sourceURL) }
        VStack(spacing: 0) {
            LibraryHeader(library: model.library, prompt: "Search Downloads", query: $query) {
                Button("Clear") { downloads.clearInactive() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.extraLarge)
                    .disabled(downloads.items.allSatisfy(\.isActive))
                    .help("Clear finished downloads from the list")
                    .accessibilityIdentifier("clearDownloadsButton")
            }
            if items.isEmpty {
                if downloads.items.isEmpty {
                    LibraryEmpty(symbol: "arrow.down.circle", title: "No Downloads", detail: "Files you download show up here.")
                } else {
                    LibraryEmpty(symbol: "magnifyingglass", title: "No Results", detail: "No downloads match “\(query)”.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { DownloadRow(item: $0, downloads: downloads) }
                    }
                    .padding(.bottom, SidebarFill.rowInset)
                    // A lazy stack gets an element of its own, which needs a name.
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Downloads")
                }
            }
        }
    }

    static func matches(_ query: String, filename: String, source: URL?) -> Bool {
        LibrarySearch.matches(query, in: [filename, source?.host() ?? ""])
    }
}

/// A heading over a group of rows.
private struct LibraryHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A page's row: its icon, and its title over its site and a detail.
private struct LibraryPageRow: View {
    let title: String
    let site: String
    let detail: String?
    let icon: PlatformImage?
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let icon {
                        SiteIcon(image: icon)
                    } else {
                        Image(axoSymbol: "globe").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    HStack(spacing: 4) {
                        // Cut at its start, so its own domain stays in view.
                        Text(site).truncationMode(.head)
                        if let detail { Text("· \(detail)").layoutPriority(1) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SidebarFill.rowPadding)
            .frame(height: 46)
            .background {
                SurfaceFill(shape: .rect(cornerRadius: SidebarFill.rowCornerRadius, style: .continuous),
                            level: isHovering ? SidebarFill.level(.rowHover) : 0, over: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityValue([site, detail].compactMap(\.self).joined(separator: ", "))
    }
}

/// The pages visited, each once at its latest visit, under headings by day, with a search over
/// their titles and addresses. Every Space's at first, or one's, from the button beside the search.
private struct LibraryHistory: View {
    let model: BrowserModel
    @State private var query = ""
    /// The Space shown alone, or nil for all of them.
    @State private var spaceID: Space.ID?
    @State private var visits: [HistoryVisit]?

    /// What the list depends on: watched anew when any of it changes.
    private struct Request: Equatable {
        let query: String
        let spaceID: Space.ID?
    }

    var body: some View {
        VStack(spacing: 0) {
            LibraryHeader(library: model.library, prompt: "Search History", query: $query) {
                if model.spaces.count > 1 { HistorySpaceFilter(model: model, spaceID: $spaceID) }
                Button("Clear…") { model.askToClearHistory(ofSpace: spaceID) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.extraLarge)
                    .help("Clear history")
                    .accessibilityLabel("Clear History…")
                    .accessibilityIdentifier("clearHistoryButton")
            }
            if let visits {
                if visits.isEmpty { empty } else { list(visits) }
            } else {
                Spacer()
            }
        }
        .task(id: Request(query: query, spaceID: spaceID)) {
            // A pause while typing, so each letter doesn't search.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            do {
                for try await found in model.store.history.observeVisits(matching: query, in: spaceID, limit: BrowserModel.historyLimit) {
                    // Only the newest request's answers count.
                    guard !Task.isCancelled else { return }
                    visits = found
                    await model.loadSavedFavicons(forKeys: found.compactMap { Favicon.key(for: $0.page.url) })
                }
            } catch {
                // The list stays as it was read.
            }
        }
        // Never one Space's pages under another's name.
        .onChange(of: spaceID) { visits = nil }
        .onChange(of: model.spaces.map(\.id)) { spaceID = model.historyFilter(keeping: spaceID) }
    }

    @ViewBuilder
    private var empty: some View {
        let space = model.spaces.first { $0.id == spaceID }
        if query.isEmpty {
            LibraryEmpty(symbol: "clock", title: "No History",
                         detail: space.map { "Pages you visit in \($0.name) show up here." } ?? "Pages you visit show up here.")
        } else {
            LibraryEmpty(symbol: "magnifyingglass", title: "No Results",
                         detail: "No pages you visited\(space.map { " in \($0.name)" } ?? "") match “\(query)”.")
        }
    }

    private func list(_ visits: [HistoryVisit]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(HistoryDay.days(of: visits, now: Date())) { day in
                    LibraryHeading(title: day.title)
                    ForEach(day.visits) { HistoryPageRow(model: model, visit: $0, spaceName: spaceName(of: $0)) }
                }
                if visits.count == BrowserModel.historyLimit {
                    Text("Showing the latest \(visits.count). Search to find older pages.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            }
            .padding(.trailing, SidebarFill.rowInset)
            .padding(.bottom, SidebarFill.rowInset)
            // A lazy stack gets an element of its own, which needs a name.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("History")
        }
        .accessibilityIdentifier("historyPages")
    }

    /// The Space a page was last visited in, while several Spaces' pages are listed.
    private func spaceName(of visit: HistoryVisit) -> String? {
        guard spaceID == nil, model.spaces.count > 1 else { return nil }
        return model.spaces.first { $0.id == visit.spaceID }.map(model.historyName(of:))
    }
}

/// Chooses whose history shows, all Spaces' or one's: a round glass button like the navigation
/// bar's, tinted while it's one Space's.
private struct HistorySpaceFilter: View {
    let model: BrowserModel
    @Binding var spaceID: Space.ID?

    var body: some View {
        let spaces = model.spaces
        let name = spaces.first { $0.id == spaceID }.map(model.historyName(of:)) ?? "All Spaces"
        Menu {
            Picker("Space", selection: $spaceID) {
                Text("All Spaces").tag(Space.ID?.none)
                Divider()
                ForEach(spaces) { Text(model.historyName(of: $0)).tag(Space.ID?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Filter by Space", axoSymbol: "line.3.horizontal.decrease")
                .labelStyle(SidebarGlassLabelStyle())
                .foregroundStyle(spaceID == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                .frame(width: SidebarGlassButtonStyle.side, height: SidebarGlassButtonStyle.side)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        // A menu draws the glass button style as a flat fill, so the glass is its own.
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Showing \(name)")
        .accessibilityLabel("Filter by Space")
        .accessibilityValue(name)
        .accessibilityIdentifier("historySpaceFilter")
    }
}

/// A page in history: its title over its site, when it was last visited, and its Space. A click
/// opens it in a new tab.
private struct HistoryPageRow: View {
    let model: BrowserModel
    let visit: HistoryVisit
    let spaceName: String?

    var body: some View {
        let page = visit.page
        let site = page.url.host() ?? page.url.absoluteString
        let title = page.title.isEmpty ? site : page.title
        LibraryPageRow(title: title, site: site, detail: [page.lastVisitedAt.formatted(date: .omitted, time: .shortened), spaceName].compactMap(\.self).joined(separator: " · "),
                       icon: model.favicon(for: page.url)) {
            Task { await model.openFromHistory(visit) }
        }
        .help(page.url.absoluteString)
        .contextMenu {
            Button("Open in New Tab") { Task { await model.openFromHistory(visit) } }
            Button("Copy Link") { model.copyLink(fromLibrary: page.url) }
            Divider()
            Button("Delete from History", role: .destructive) { Task { await model.deleteFromHistory(visit) } }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("historyPageButton")
        .accessibilityAction(named: "Delete from History") { Task { await model.deleteFromHistory(visit) } }
        .onDeleteCommand { Task { await model.deleteFromHistory(visit) } }
    }
}
#endif
