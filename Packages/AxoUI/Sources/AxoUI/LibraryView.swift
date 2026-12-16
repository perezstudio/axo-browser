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
    @AppStorage("librarySection") private var lastSection = LibrarySection.archive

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
            // As a click outside it does, keeping what the person chose.
            .onChange(of: model.hasLostBoardThemeEditor) {
                if model.hasLostBoardThemeEditor { model.closeThemeEditor(save: true) }
            }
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
                case .archive: LibraryArchive(model: model)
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
                ForEach(LibrarySection.rail) { section in
                    LibraryRailButton(section: section, isSelected: model.library.isInPlace(of: section)) {
                        model.library.choosePlace(of: section)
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
                Text(section.railTitle).font(.system(size: 11, weight: .semibold)).lineLimit(1)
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
        .accessibilityLabel(section.railTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("librarySection.\(section.rawValue)")
    }
}

/// A section's top row, a search field and what filters or clears the list, in line with the
/// window's controls.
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
            .frame(height: 36)
            .background { SurfaceFill(shape: .capsule, level: SidebarFill.level(.tile), over: 0) }
            accessory
        }
        .padding(.trailing, SidebarFill.rowInset)
        .frame(height: SidebarTopRow.height)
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

/// Switches between archived tabs and history, which share a place in the rail.
private struct LibraryPastPicker: View {
    let library: LibraryState

    var body: some View {
        Picker("Show", selection: Binding(get: { library.section }, set: { library.choose($0) })) {
            ForEach(LibrarySection.past) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.trailing, SidebarFill.rowInset)
        .padding(.bottom, 4)
        .accessibilityLabel("Show")
        .accessibilityIdentifier("libraryPastPicker")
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

/// Archived tabs from every Space, or one, under headings by when they were archived.
private struct LibraryArchive: View {
    let model: BrowserModel
    @State private var query = ""
    /// The Space shown alone, or nil for all of them.
    @State private var spaceID: Space.ID?
    @State private var tabs: [AxoCore.Tab]?
    /// What's in the archive now; a change reads the list again.
    @State private var archive: ArchiveState?

    /// What the list depends on: read again when any of it changes.
    private struct Request: Equatable {
        let query: String
        let spaceID: Space.ID?
        let archive: ArchiveState?
    }

    var body: some View {
        VStack(spacing: 0) {
            LibraryHeader(library: model.library, prompt: "Search Archived Tabs", query: $query) {
                if model.spaces.count > 1 {
                    Picker("Space", selection: $spaceID) {
                        Text("All Spaces").tag(Space.ID?.none)
                        Divider()
                        ForEach(model.spaces) { Text($0.name).tag(Space.ID?.some($0.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Space")
                    .accessibilityIdentifier("archiveSpaceFilter")
                }
            }
            LibraryPastPicker(library: model.library)
            if let tabs {
                if tabs.isEmpty { empty } else { list(tabs) }
            } else {
                Spacer()
            }
        }
        .task(id: Request(query: query, spaceID: spaceID, archive: archive)) {
            let found = await model.archivedTabs(matching: query, in: spaceID)
            // Only the newest request's answer counts.
            guard !Task.isCancelled else { return }
            tabs = found
            await model.loadSavedFavicons(forKeys: found.compactMap { Favicon.key(for: $0.url) })
        }
        // Tabs closed, reopened, or archived for their age, in any Space.
        .task {
            do {
                for try await state in model.store.observeArchive() { archive = state }
            } catch {
                // The list stays as it was read.
            }
        }
        // Its Space was deleted.
        .onChange(of: model.spaces.map(\.id)) { _, ids in
            if let spaceID, !ids.contains(spaceID) { self.spaceID = nil }
        }
    }

    @ViewBuilder
    private var empty: some View {
        if query.isEmpty {
            LibraryEmpty(symbol: "archivebox", title: "No Archived Tabs",
                         detail: "Tabs you close, and tabs you haven't looked at in a while, show up here.")
        } else {
            LibraryEmpty(symbol: "magnifyingglass", title: "No Results", detail: "No archived tabs match “\(query)”.")
        }
    }

    private func list(_ tabs: [AxoCore.Tab]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ArchiveGroup.groups(of: tabs, now: Date())) { group in
                    LibraryHeading(title: group.title)
                    ForEach(group.tabs) { tab in
                        ArchivedTabRow(model: model, tab: tab, spaceName: spaceName(of: tab))
                    }
                }
                if tabs.count == BrowserModel.archiveLimit {
                    Text("Showing the latest \(tabs.count). Search to find older tabs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            }
            .padding(.trailing, SidebarFill.rowInset)
            .padding(.bottom, SidebarFill.rowInset)
            // A lazy stack gets an element of its own, which needs a name.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Archived Tabs")
        }
        .accessibilityIdentifier("archivedTabs")
    }

    /// The tab's Space, while tabs of several are listed.
    private func spaceName(of tab: AxoCore.Tab) -> String? {
        guard spaceID == nil, model.spaces.count > 1 else { return nil }
        return model.spaces.first { $0.id == tab.spaceID }?.name
    }
}

/// An archived tab: its title over its site and Space. A click puts it back in its Space.
private struct ArchivedTabRow: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    let spaceName: String?

    var body: some View {
        let title = TabRow.displayTitle(for: tab)
        let site = tab.url.host() ?? tab.url.absoluteString
        LibraryPageRow(title: title, site: site, detail: spaceName, icon: model.favicon(for: tab)) {
            Task { await model.restoreFromLibrary(tab) }
        }
        .help("Restore this tab")
        .contextMenu {
            Button("Restore Tab") { Task { await model.restoreFromLibrary(tab) } }
            Button("Copy Link") { model.copyLink(fromLibrary: tab.url) }
        }
        .accessibilityLabel("Restore \(title)")
        .accessibilityIdentifier("restoreTabButton")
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

/// The pages visited in the shown Space's profile, each once at its latest visit, under headings
/// by day, with a search over their titles and addresses.
private struct LibraryHistory: View {
    let model: BrowserModel
    @State private var query = ""
    @State private var pages: [HistoryItem]?

    /// What the list depends on: watched anew when any of it changes.
    private struct Request: Equatable {
        let query: String
        let profileID: Profile.ID?
    }

    var body: some View {
        let profileID = model.space?.profileID
        VStack(spacing: 0) {
            LibraryHeader(library: model.library, prompt: "Search History", query: $query) {
                // Whose history it is, with several profiles.
                if model.allProfiles.count > 1, let profile = model.allProfiles.first(where: { $0.id == profileID }) {
                    Text(profile.name)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("History of the \(profile.name) profile")
                        .accessibilityLabel("Profile: \(profile.name)")
                        .accessibilityIdentifier("historyProfile")
                }
            }
            LibraryPastPicker(library: model.library)
            if let pages {
                if pages.isEmpty { empty } else { list(pages) }
            } else {
                Spacer()
            }
        }
        .task(id: Request(query: query, profileID: profileID)) {
            guard let profileID else { return }
            // A pause while typing, so each letter doesn't search.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            do {
                for try await found in model.store.history.observeVisits(matching: query, profileID: profileID, limit: BrowserModel.historyLimit) {
                    // Only the newest request's answers count.
                    guard !Task.isCancelled else { return }
                    pages = found
                    await model.loadSavedFavicons(forKeys: found.compactMap { Favicon.key(for: $0.url) })
                }
            } catch {
                // The list stays as it was read.
            }
        }
        // Never one profile's pages under another's name.
        .onChange(of: profileID) { pages = nil }
    }

    @ViewBuilder
    private var empty: some View {
        if query.isEmpty {
            LibraryEmpty(symbol: "clock", title: "No History", detail: "Pages you visit show up here.")
        } else {
            LibraryEmpty(symbol: "magnifyingglass", title: "No Results", detail: "No pages you visited match “\(query)”.")
        }
    }

    private func list(_ pages: [HistoryItem]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(HistoryDay.days(of: pages, now: Date())) { day in
                    LibraryHeading(title: day.title)
                    ForEach(day.pages) { HistoryPageRow(model: model, page: $0) }
                }
                if pages.count == BrowserModel.historyLimit {
                    Text("Showing the latest \(pages.count). Search to find older pages.")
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
}

/// A page in history: its title over its site and when it was last visited. A click opens it in
/// a new tab.
private struct HistoryPageRow: View {
    let model: BrowserModel
    let page: HistoryItem

    var body: some View {
        let site = page.url.host() ?? page.url.absoluteString
        let title = page.title.isEmpty ? site : page.title
        LibraryPageRow(title: title, site: site, detail: page.lastVisitedAt.formatted(date: .omitted, time: .shortened),
                       icon: model.favicon(for: page.url)) {
            Task { await model.openFromHistory(page) }
        }
        .help(page.url.absoluteString)
        .contextMenu {
            Button("Open in New Tab") { Task { await model.openFromHistory(page) } }
            Button("Copy Link") { model.copyLink(fromLibrary: page.url) }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("historyPageButton")
    }
}
#endif
