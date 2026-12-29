import AxoCore
import AxoWeb
import SwiftUI

// Mac only for now; iPhone and iPad have their own chrome.
#if os(macOS)
/// The root view of a browser window: the sidebar on the left and web content on the right.
public struct BrowserWindow: View {
    @Bindable private var model: BrowserModel
    @AppStorage(NavigationBarPlacement.storageKey) private var chosenNavigationBarPlacement = NavigationBarPlacement.sidebar
    @AppStorage(TabsPlacement.storageKey) private var tabsPlacement = TabsPlacement.sidebar
    /// Whether the tab bar is hidden, with tabs at the top (#136): the page is a card, and the bar
    /// floats in from the window's top edge.
    @State private var isTabBarHidden = false
    /// The window's area, for the theme's background to line up across the sidebar and the
    /// page card's margin (``ThemeCanvas``).
    @State private var themeCanvas = ThemeCanvas()
    /// The sidebar's pages of Spaces, shared by the docked and floating sidebars, which the
    /// theme's backgrounds follow as they move (``SpaceThemeBlend``).
    @State private var sidebarSwipe = SidebarSwipeState()
    /// The sidebar's width in the window, for the Library, which comes in over it.
    @State private var sidebarWidth: CGFloat = 0
    /// The sidebar's width while it's docked, or 0 while it's hidden or tabs are at the top.
    private var dockedSidebarWidth: CGFloat { tabsOnTop || isSidebarCollapsed ? 0 : sidebarWidth }
    /// Whether the hidden tab bar floats over the page.
    @State private var isTabBarFloating = false
    /// Whether the pointer is over the floating tab bar.
    @State private var isPointerOverFloatingTabBar = false
    /// The wait that lets the floating tab bar go.
    @State private var floatingTabBarRelease: Task<Void, Never>?
    @AppStorage(AddressBarSettings.showsSidebarAddressBarKey) private var showsSidebarAddressBar = true
    @AppStorage(AddressEditingPlacement.storageKey) private var addressEditingPlacement = AddressEditingPlacement.commandBar
    /// The split view's columns; the top row's Hide Sidebar sets them.
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// Whether the sidebar is collapsed, however it got there (Hide Sidebar, View › Toggle
    /// Sidebar, the divider, a narrow window, or a collapsed sidebar AppKit restored), read from
    /// the split view itself (`SidebarCollapseObserver`), since the binding starts `.automatic`.
    @State private var isSidebarCollapsed = false
    /// Whether the window is in full screen, where the toolbar comes back: the title bar's area
    /// isn't there to hold the sidebar's top row.
    @State private var isWindowFullScreen = false
    /// The split view's controller, which Hide Sidebar collapses as View › Toggle Sidebar does.
    @State private var splitController: WeakSplitController = WeakSplitController()
    /// Whether the hidden sidebar floats over the page (#67), from the pointer reaching the
    /// window's left edge until it leaves the card.
    @State private var isSidebarFloating = false
    /// Whether the pointer is over the floating sidebar.
    @State private var isPointerOverFloatingSidebar = false
    /// The wait that lets the floating sidebar go, replaced by each newer one.
    @State private var floatingSidebarRelease: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether tabs are at the top (#136), in a tab bar rather than the sidebar.
    private var tabsOnTop: Bool { tabsPlacement == .top }

    /// Where the navigation bar goes: above the page while tabs are at the top.
    private var navigationBarPlacement: NavigationBarPlacement {
        tabsPlacement.navigationBarPlacement(chosen: chosenNavigationBarPlacement)
    }

    /// Whether the window has no toolbar (#67): with the navigation bar in the sidebar and its
    /// address bar shown, outside full screen (where the title bar's area isn't there). The page
    /// card starts 8 pt below the window's top edge and the page's tools are in the sidebar. With the sidebar's
    /// address bar hidden, or in full screen, the toolbar comes back with the page's tools.
    /// Above the page (#170), the page's control bar stands in for the toolbar, always.
    private var hidesToolbar: Bool {
        // Tabs at the top keep their bars in full screen too: the tab bar is where the tabs are.
        if tabsOnTop { return true }
        guard !isWindowFullScreen else { return false }
        switch navigationBarPlacement {
        case .sidebar: return showsSidebarAddressBar
        case .page: return true
        }
    }

    /// Whether the page's control bar sits at the top of the page's area (#170): above the page,
    /// while the window has no toolbar.
    private var showsControlBar: Bool {
        hidesToolbar && navigationBarPlacement == .page
    }

    /// Shows the sidebar again, as View › Show Sidebar does.
    private func showSidebar() {
        dismissFloatingSidebar()
        if let controller = splitController.controller {
            controller.toggleSidebar(nil)
        } else {
            withAnimation { columns = .all }
        }
        // The button clicked (the floating card's, which goes) held keyboard focus: the page
        // takes it, so View › Toggle Sidebar (⌃⌘S) still finds the split view in the responder
        // chain rather than nothing.
        model.focusPage()
    }

    /// Whether the sidebar's top row stands in for the window toolbar: while the sidebar shows.
    private var sidebarReplacesToolbar: Bool {
        !tabsOnTop && hidesToolbar && !isSidebarCollapsed
    }

    /// Whether the hidden sidebar floats in from the window's left edge, as on the board, while
    /// the page fills the window.
    private var floatsSidebar: Bool {
        !tabsOnTop && hidesToolbar && isSidebarCollapsed
    }

    /// Whether the tab bar sits above the control bar (#136).
    private var showsTabBar: Bool {
        tabsOnTop && !isTabBarHidden && hidesToolbar
    }

    /// Creates a window showing `model`.
    public init(model: BrowserModel) {
        self.model = model
    }

    public var body: some View {
        ZStack {
            // The window's area in window coordinates, which the theme's backgrounds line up with.
            Color.clear
                .ignoresSafeArea()
                // From the window's top-left corner: the root stops below the hidden title bar.
                .onGeometryChange(for: CGRect.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return CGRect(x: 0, y: 0, width: frame.maxX, height: frame.maxY)
                } action: { themeCanvas.frame = $0 }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // Puts the window in full screen while a page fills it.
            PageFullscreenWindow(isFullscreen: model.fullscreenTabID != nil) { model.exitPageFullscreen() }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            // The command bar, a panel of its own over the window (#87). An address edited in the
            // sidebar shows its results there instead.
            CommandPanelPresenter(model: model, isShown: model.isCommandBarVisible && !model.isAddressEditedInSidebar,
                                  rows: model.commandResults.count, openCount: model.commandBarOpenCount)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            // A page filling the screen (element.requestFullscreen()) shows alone, in place of the
            // split view, so the sidebar's own state is left alone.
            if model.fullscreenTabID != nil, let tab = model.shownTab, let space = model.space {
                ZStack {
                    WebViewHost(tab: tab, profileID: space.profileID, pool: model.pool).linkStatus(for: model.selectedPage)
                        .pageProblem(for: tab.id, model: model)
                }
                    .ignoresSafeArea()
                    .toolbar(.hidden, for: .windowToolbar)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("fullscreenPage")
            } else if tabsOnTop {
                tabsOnTopLayout
                    .disabled(model.firstRun != nil)
                    .accessibilityHidden(model.firstRun != nil)
            } else {
                splitView
                    // Nothing behind first run's card takes clicks, keys, or focus.
                    .disabled(model.firstRun != nil)
                    .accessibilityHidden(model.firstRun != nil)
            }
            // The Library, past the first Space. Beside the split view, not on it, so its search
            // field can take focus.
            if model.fullscreenTabID == nil {
                LibraryLayer(model: model, canvas: themeCanvas, sidebarWidth: dockedSidebarWidth,
                             reachesTop: hidesToolbar, showsWindowControls: hidesToolbar)
            }
            // A tab row's hover card (#76), over everything but first run, taking no clicks.
            TabPreviewLayer(model: model)
            // First run (#175), over the whole window until it's done.
            if let firstRun = model.firstRun {
                FirstRunView(model: model, firstRun: firstRun)
                    .transition(.opacity)
            }
        }
        // The ⌃⇥ switcher (#101), over the window's middle in every layout, page full screen
        // included. It takes no focus (its keys come through a monitor), so it can sit here.
        .overlay { RecentTabSwitcherOverlay(model: model) }
        // ⌃⇥ itself, taken before a page can keep it from the menu (#101).
        .background { RecentTabKeyCatcher(model: model).accessibilityHidden(true) }
        .animation(.easeInOut(duration: 0.4), value: model.firstRun == nil)
        // While first run shows, the toolbar hides and the menus' commands (which need the
        // window's model) are off, so nothing acts on the window behind the card.
        .toolbar(model.firstRun != nil || hidesToolbar ? .hidden : .automatic, for: .windowToolbar)
        .focusedSceneValue(\.browserModel, model.firstRun == nil ? model : nil)
        // ⌘L: with the navigation bar in the sidebar, the address is edited in the command bar,
        // as in Arc (also when the sidebar's address bar is hidden); above the page, its field
        // takes focus itself.
        .onChange(of: model.addressFocusRequest) {
            if navigationBarPlacement == .sidebar { model.editAddress() }
        }
        // View › Show or Hide Address Bar in Sidebar, kept in the window's settings store.
        .onChange(of: model.sidebarAddressBarRequest.count) { showsSidebarAddressBar = model.sidebarAddressBarRequest.shown }
        // A change of the binding (Hide Sidebar, or SwiftUI's own) counts too, in case the split
        // view's item reports later.
        .onChange(of: columns) { if columns == .detailOnly { isSidebarCollapsed = true } }
        .onChange(of: !tabsOnTop && !isSidebarCollapsed, initial: true) { _, shown in model.isDockedSidebarShown = shown }
        .onChange(of: showsSidebarAddressBar, initial: true) { model.isSidebarAddressBarShown = showsSidebarAddressBar }
        .onChange(of: addressEditingPlacement, initial: true) { model.editsAddressInSidebar = addressEditingPlacement == .sidebar }
        // The Space theme editor from the Spaces menu (#137), outside the sidebar so it has the
        // window's appearance, not the theme's.
        .sheet(isPresented: Binding(
            get: { model.themeEditing.map { $0.isOpen && $0.placement == .window } ?? false },
            set: { if !$0, model.themeEditing?.placement == .window { model.closeThemeEditor(save: false) } }
        )) {
            SpaceThemeEditor(model: model)
        }
        .modifier(LibraryPopovers(model: model))
        .environment(\.themeCanvas, themeCanvas)
        .environment(\.sidebarSwipe, sidebarSwipe)
        .modifier(SpacePagesFollower(model: model, pages: sidebarSwipe))
        .modifier(HandoffActivity(model: model))
        .pagePrompts(model: model)
        .task { await model.start() }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            ),
            presenting: model.alertMessage
        ) { _ in
            Button("OK") { model.alertMessage = nil }
        } message: { message in
            Text(message)
        }
        // Remove… from an extension's toolbar button (#131), once per window (not per sidebar:
        // the floating sidebar is a second one); the Extensions window asks its own.
        .modifier(ExtensionRemovalAlert(model: model))
        .modifier(SiteDataClearAlert(model: model))
    }

    /// With tabs at the top (#136): the page column alone, its tab bar and control bar above the
    /// page, and no split view (collapsing its sidebar would be saved in Axo's defaults, which UI
    /// tests share with the person's Axo). The window's sheets that the sidebar presents in the
    /// other layout are presented here.
    private var tabsOnTopLayout: some View {
        pageColumn
            // The hidden tab bar floats in from the window's top edge.
            .overlay(alignment: .top) {
                if tabsOnTop, isTabBarHidden, hidesToolbar { floatingTabBar }
            }
            .modifier(BrowserSheets(model: model))
            .modifier(SpaceSheets(model: model))
            .onChange(of: isTabBarHidden) { if !isTabBarHidden { dismissFloatingTabBar() } }
            .onChange(of: model.fullscreenTabID) { dismissFloatingTabBar() }
            // The View menu's Hide or Show Tab Bar.
            .onAppear {
                model.tabBarState.isAvailable = true
                model.tabBarState.isHidden = isTabBarHidden
                // Nothing floats over from the sidebar layout.
                dismissFloatingSidebar()
            }
            .onDisappear {
                model.tabBarState.isAvailable = false
                dismissFloatingTabBar()
            }
            .onChange(of: isTabBarHidden) { model.tabBarState.isHidden = isTabBarHidden }
            .onChange(of: model.tabBarState.toggleRequest) { toggleTabBar() }
    }

    /// Hides or shows the tab bar (#136).
    private func toggleTabBar() {
        dismissFloatingTabBar()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.26)) { isTabBarHidden.toggle() }
    }

    /// The top edge's hover strip and, once the pointer reaches it, the tab bar as glass over the
    /// page, inset as the board draws it.
    private var floatingTabBar: some View {
        ZStack(alignment: .top) {
            EdgeHoverDetector { isOver in
                if isOver {
                    floatingTabBarRelease?.cancel()
                    isTabBarFloating = true
                } else {
                    letFloatingTabBarGo()
                }
            }
            // The card's top margin, above the control bar's buttons.
            .frame(height: PageCard.inset)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
            if isTabBarFloating {
                TabBar(model: model, isFloating: true)
                    .modifier(SpaceThemeModifier(model: model, isFloating: true))
                    .clipShape(.rect(cornerRadius: FloatingSidebar.cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: FloatingSidebar.cornerRadius)
                            .strokeBorder(.white.opacity(0.28), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 25, y: 18)
                    .padding(FloatingSidebar.inset)
                    .contentShape(.rect)
                    .onHover { isOver in
                        isPointerOverFloatingTabBar = isOver
                        if isOver { floatingTabBarRelease?.cancel() } else { letFloatingTabBarGo() }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("floatingTabBar")
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: isTabBarFloating)
        // A container across the window, not an element of its own: without this the overlay
        // showed in the accessibility tree with no role (the floating tab bar's audit).
        .accessibilityElement(children: .contain)
    }

    /// Lets the floating tab bar go a moment after the pointer leaves it, once no menu (a
    /// folder's, the Spaces') or sheet it opened is open.
    private func letFloatingTabBarGo() {
        guard isTabBarFloating else { return }
        floatingTabBarRelease?.cancel()
        floatingTabBarRelease = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, !isPointerOverFloatingTabBar else { return }
                if Self.isMenuOpen || FloatingSidebar.isHolding(model) { continue }
                isTabBarFloating = false
                return
            }
        }
    }

    /// Takes the floating tab bar away at once.
    private func dismissFloatingTabBar() {
        floatingTabBarRelease?.cancel()
        isTabBarFloating = false
        isPointerOverFloatingTabBar = false
    }

    private var splitView: some View {
        splitViewColumns
            // The floating sidebar goes once the sidebar is back in the window, and once nothing
            // it opened is showing while the pointer is elsewhere.
            .onChange(of: floatsSidebar) {
                if !floatsSidebar {
                    dismissFloatingSidebar()
                }
            }
            .onChange(of: model.isShowingDownloads) { showDownloadsInLibrary() }
            // Something the sidebar shows, opened from a menu (Site Settings) while the sidebar
            // is hidden, brings the card in to show it.
            .onChange(of: FloatingSidebar.isHolding(model)) {
                showDownloadsInLibrary()
                // Above the page, the control bar shows Downloads, Site Settings, and the summary
                // itself; the card isn't brought in there.
                // The Library closes for what hangs from the sidebar, maybe after this.
                let isLibraryInTheWay = model.library.isOpen && !FloatingSidebar.hangsFromSidebar(model)
                if FloatingSidebar.isHolding(model), floatsSidebar, !isLibraryInTheWay, navigationBarPlacement == .sidebar {
                    isSidebarFloating = true
                } else {
                    letFloatingSidebarGo()
                }
            }
            .onChange(of: model.fullscreenTabID) { dismissFloatingSidebar() }
            // The Library takes its place, and it never hears the pointer leave.
            .onChange(of: model.library.isOpen) { if model.library.isOpen { dismissFloatingSidebar() } }
            .onChange(of: isSidebarFloating) { model.isFloatingSidebarShown = isSidebarFloating }
    }

    private var splitViewColumns: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model)
                // The top row sits in the title bar's area above the sidebar's content, which
                // keeps the safe area (SwiftUI's hover tracking went wrong in a sidebar that
                // ignored it). Its empty space below takes no hits.
                .overlay(alignment: .top) {
                    if sidebarReplacesToolbar {
                        VStack(spacing: 0) {
                            SidebarTopRow(model: model, showsNavigation: navigationBarPlacement == .sidebar) {
                                // As View › Toggle Sidebar does, so the split view's own state
                                // decides; the binding may be stale after AppKit showed it.
                                if let controller = splitController.controller {
                                    controller.toggleSidebar(nil)
                                } else {
                                    withAnimation { columns = .detailOnly }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .ignoresSafeArea(.container, edges: .top)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
                // Shows the sidebar when AppKit says it's shown but left it hidden.
                .background { SidebarRepair().accessibilityHidden(true) }
                // The content alone: the theme behind it stays for the Library.
                .modifier(LibrarySidebarFade(library: model.library))
                // The footer's Downloads and the address bar's extensions and summary are the
                // page's tools only while the toolbar is gone.
                .environment(\.pageToolsInSidebar, sidebarReplacesToolbar && navigationBarPlacement == .sidebar)
                // The page card's shadow, over the theme, where it reaches past the card's margin.
                .background {
                    LibraryCardShadow(library: model.library, canvas: themeCanvas, sidebarWidth: dockedSidebarWidth,
                                      reachesTop: hidesToolbar)
                }
                // The shown Space's theme behind the sidebar, its footer, and the toolbar above it.
                .modifier(SpaceThemeModifier(model: model))
                // Without a theme, the same plain material as the page card's margin, over the
                // split view's glass sidebar, so the sidebar and the margin are one flat surface.
                .background { UnthemedSidebarMaterial(model: model) }
                .navigationSplitViewColumnWidth(
                    min: navigationBarPlacement == .sidebar ? SidebarTopRow.minimumSidebarWidth : 180,
                    ideal: navigationBarPlacement == .sidebar ? SidebarTopRow.minimumSidebarWidth : 240,
                    max: 400
                )
        } detail: {
            pageColumn
        }
    }

    /// The page column: the page, its bars, and what floats over it.
    private var pageColumn: some View {
        HStack(spacing: 0) {
            content
                // A sidebar row dropped on the page's left or right third makes a split (#78).
                // The catcher takes only drags from the sidebar and Favorites; the page keeps its
                // own text, link, and file drops.
                .overlay { if model.catchesSidebarDragsOnPage { PageSplitDrop(model: model) } }
            if let panel = model.extensionSidePanel {
                Divider()
                ExtensionSidePanelView(model: model, panel: panel)
                    // A sidebar row dropped on the panel does nothing, rather than load there (#78).
                    .overlay { PageSplitDrop(model: model, makesSplits: false) }
            }
        }
        // The column's whole height, also for the empty state (No Tab Open), which is only as tall
        // as its text: otherwise the column, its control bar included, sat centered in the window.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let translation = model.selectedTranslation {
                    TranslationBar(model: model, translation: translation)
                }
            }
            // Above the page, its control bar, over the translation bar (#170).
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsControlBar {
                    ControlBar(model: model, isSidebarHidden: !tabsOnTop && isSidebarCollapsed,
                               // With the tab bar hidden the window's controls hide with it, so
                               // the control bar holds them, as with the sidebar hidden.
                               showsWindowControls: (!tabsOnTop && isSidebarCollapsed) || (tabsOnTop && isTabBarHidden),
                               tabBar: tabsOnTop ? TabBarToggle(isHidden: isTabBarHidden, toggle: toggleTabBar) : nil) {
                        showSidebar()
                    }
                }
            }
            // The page, with its control bar and translation bar, is a card on the Space's theme,
            // inset on every side, as in Arc; the margin around it moves the window. After the
            // bars' insets, so they're inside the card, at its top.
            .modifier(PageCard())
            // With tabs at the top, the tab bar above the card, on the Space's theme (#136). The
            // margin behind draws the theme, so the bar only takes its appearance: a second copy
            // of the theme's see-through layers would show darker than the margin around it.
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsTabBar {
                    TabBar(model: model)
                        .modifier(SpaceThemeModifier(model: model, drawsBackground: false))
                }
            }
            // With no toolbar above it, the card (or the tab bar) starts at the window's top
            // edge (#67).
            .ignoresSafeArea(.container, edges: hidesToolbar ? .top : [])
            // The card and the bars over it slide right for the Library; the margin's theme stays.
            .modifier(LibraryPageShift(model: model, canvas: themeCanvas, sidebarWidth: dockedSidebarWidth))
            .modifier(PageCardMargin(model: model))
            // The hidden sidebar floats in from the window's left edge (#67).
            .overlay(alignment: .leading) {
                if floatsSidebar, !model.library.isOpen { floatingSidebar }
            }
            .background {
                SidebarCollapseObserver(
                    onChange: { isSidebarCollapsed = $0 },
                    onFullScreenChange: { isWindowFullScreen = $0 },
                    onController: { splitController.controller = $0 }
                )
                    .accessibilityHidden(true)
            }
            // In the page column: an overlay on the split view itself couldn't take focus.
            .overlay {
                if let peek = model.peek, let space = model.space {
                    PeekOverlay(model: model, peek: peek, profileID: space.profileID)
                        // A sidebar row dropped on Peek does nothing, rather than load there (#78).
                        .overlay { PageSplitDrop(model: model, makesSplits: false) }
                }
            }
            // Notices for actions with no other visible result, at the page's bottom.
            .overlay(alignment: .bottom) {
                // Over the part of the page the Library leaves in view. The Spaces board leaves too
                // little of it and shows its own.
                if !model.library.isOpen || model.library.section != .spaces {
                    NoticeView(model: model)
                        .modifier(LibraryNoticeShift(library: model.library, canvas: themeCanvas, sidebarWidth: dockedSidebarWidth))
                }
            }
            .modifier(PageTranslationTask(model: model))
            // Site Settings hangs from the sidebar's address bar; when that isn't on screen
            // (hidden, or the sidebar collapsed), from the top of the page instead.
            // Only in the sidebar layout, the one place it presents from; elsewhere the 1 pt anchor
            // showed in the accessibility tree as an element with no role (#136's audit).
            .overlay(alignment: .top) {
                if navigationBarPlacement == .sidebar {
                Color.clear
                    .frame(width: 1, height: 1)
                    .popover(isPresented: Binding(
                        get: { navigationBarPlacement == .sidebar && !model.isSidebarAddressBarOnScreen && model.isShowingSiteSettings },
                        set: { model.isShowingSiteSettings = $0 }
                    ), arrowEdge: .top) {
                        SiteSettingsView(model: model)
                    }
                    .accessibilityHidden(true)
                }
            }
            // So does a page's summary, which has no button while the sidebar shows (#67):
            // View › Summarize Page and the command bar ask for it.
            .overlay(alignment: .top) {
                if navigationBarPlacement == .sidebar {
                Color.clear
                    .frame(width: 1, height: 1)
                    .popover(isPresented: Binding(
                        get: { hidesToolbar && navigationBarPlacement == .sidebar && !model.isSidebarAddressBarOnScreen && model.isShowingSummary },
                        set: { model.isShowingSummary = $0 }
                    ), arrowEdge: .top) {
                        PageSummaryView(state: model.pageSummary ?? .loading)
                    }
                    .accessibilityHidden(true)
                }
            }
            .toolbar {
                NavigationToolbar(model: model, placement: navigationBarPlacement,
                                  showsPageTools: !hidesToolbar)
            }
            // The address field already shows where you are.
            .toolbar(removing: .title)
            // Above the page, the toolbar takes the page's color, as in Safari.
            .modifier(PageToolbarTint(page: model.selectedPage, pool: model.pool, placement: navigationBarPlacement))
    }

    /// The left edge's hover strip and, once the pointer reaches it, the floating sidebar.
    private var floatingSidebar: some View {
        ZStack(alignment: .leading) {
            EdgeHoverDetector { isOver in
                if isOver {
                    floatingSidebarRelease?.cancel()
                    isSidebarFloating = true
                } else {
                    // The pointer passing over the edge on its way out of the window.
                    letFloatingSidebarGo()
                }
            }
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)
            if isSidebarFloating {
                FloatingSidebar(model: model, showsNavigation: navigationBarPlacement == .sidebar) {
                    showSidebar()
                } onHover: { isOver in
                    isPointerOverFloatingSidebar = isOver
                    if isOver { floatingSidebarRelease?.cancel() } else { letFloatingSidebarGo() }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: isSidebarFloating)
    }

    /// Lets the floating sidebar go a moment after the pointer leaves it, and only once the
    /// pointer stays away and nothing it shows is open: its popovers and sheets, an extension's
    /// popup, or a menu.
    private func letFloatingSidebarGo() {
        guard isSidebarFloating else { return }
        floatingSidebarRelease?.cancel()
        floatingSidebarRelease = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, !isPointerOverFloatingSidebar else { return }
                let window = splitController.controller?.view.window
                if FloatingSidebar.isHolding(model) || FloatingSidebar.isHolding(window) || Self.isMenuOpen { continue }
                isSidebarFloating = false
                return
            }
        }
    }

    /// Whether a menu (a context menu from the floating sidebar, the menu bar's) is open: the
    /// main run loop runs in its event-tracking mode while one is. Read when needed rather than
    /// followed in state, since a redraw of the window while a menu is open rebuilt the menu
    /// bar's menus and closed it.
    private static var isMenuOpen: Bool {
        RunLoop.main.currentMode == .eventTracking
    }

    /// With no downloads button above the page to hang the list from, downloads show in the
    /// Library (View › Show Downloads, the command bar).
    private func showDownloadsInLibrary() {
        guard model.isShowingDownloads, hidesToolbar, navigationBarPlacement == .sidebar else { return }
        model.isShowingDownloads = false
        model.showLibrary(.downloads)
    }

    /// Takes the floating sidebar away at once, forgetting where the pointer was: a removed
    /// view never hears the pointer leave.
    private func dismissFloatingSidebar() {
        floatingSidebarRelease?.cancel()
        isSidebarFloating = false
        isPointerOverFloatingSidebar = false
    }

    @ViewBuilder
    private var content: some View {
        if let split = model.selectedSplit, let space = model.space {
            SplitPanesView(model: model, split: split, panes: model.panes(of: split.id), profileID: space.profileID)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.isFindBarVisible { FindBar(model: model) }
                }
        } else if let tab = model.shownTab, let space = model.space {
            WebViewHost(tab: tab, profileID: space.profileID, pool: model.pool)
                .accessibilityIdentifier("webContent")
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.isFindBarVisible { FindBar(model: model) }
                }
                .linkStatus(for: model.arePagesCovered ? nil : model.selectedPage)
                .overlay(alignment: .top) { RestoringSnapshot(page: model.selectedPage) }
                .overlay(alignment: .top) { if model.showsPageLoadingBar { LoadingBar(page: model.selectedPage) } }
                .pageProblem(for: tab.id, model: model)
        } else if model.space != nil {
            EmptyPage(model: model)
        } else {
            // Starting: the tabs aren't read yet, so nothing says there are none, and reading a
            // photo now would slow the launch for a picture a tab then covers.
            Color.clear
        }
    }
}

/// A split view's panes, side by side or stacked, with resizable dividers. The focused pane has
/// an accent outline; clicking a pane focuses it.
private struct SplitPanesView: View {
    let model: BrowserModel
    let split: TabSplit
    let panes: [AxoCore.Tab]
    let profileID: Profile.ID

    var body: some View {
        Group {
            if split.orientation == .horizontal {
                HSplitView { paneViews }
            } else {
                VSplitView { paneViews }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split view")
        .accessibilityIdentifier("splitView")
    }

    private var paneViews: some View {
        ForEach(Array(panes.enumerated()), id: \.element.id) { index, tab in
            let page = model.pool.state(for: tab.id)
            WebViewHost(tab: tab, profileID: profileID, pool: model.pool)
                .frame(minWidth: 200, minHeight: 150)
                .linkStatus(for: model.arePagesCovered ? nil : page)
                .overlay(alignment: .top) { RestoringSnapshot(page: page) }
                // The focused pane's loading shows in the sidebar's address bar instead, when
                // that's where the address is edited.
                .overlay(alignment: .top) {
                    if tab.id != model.selectedTabID || model.showsPageLoadingBar { LoadingBar(page: page) }
                }
                .pageProblem(for: tab.id, model: model)
                .overlay {
                    if tab.id == model.selectedTabID {
                        Rectangle()
                            .strokeBorder(.tint, lineWidth: 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Pane \(index + 1) of \(panes.count), \(TabRow.displayTitle(for: tab))")
                .accessibilityAddTraits(tab.id == model.selectedTabID ? .isSelected : [])
                .accessibilityIdentifier("splitPane")
        }
    }
}

/// The picture of a page taken when its tab hibernated, shown until the page reloads, so waking
/// a tab feels instant.
private struct RestoringSnapshot: View {
    let page: WebTabState?

    var body: some View {
        if let snapshot = page?.restoringSnapshot {
            Image(platformImage: snapshot)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(.background)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }
}

/// A thin progress bar along the top of the page while it loads.
private struct LoadingBar: View {
    let page: WebTabState?

    var body: some View {
        if let page, page.isLoading {
            ProgressView(value: page.estimatedProgress)
                .progressViewStyle(.linear)
                .controlSize(.small)
                .accessibilityLabel("Loading")
        }
    }
}

#Preview {
    BrowserWindow(model: BrowserModel(
        store: try! TabStore.makeInMemory(),
        pool: WebViewPool(makeDataStore: { _ in .nonPersistent() })
    ))
}

/// A weak reference to the window's split view controller, kept in state without redrawing.
final class WeakSplitController {
    weak var controller: NSSplitViewController?
}
/// The plain material behind the sidebar while the shown Space has no theme. A view of its own,
/// so only it reads the theme, which follows the editor's draft on every drag tick: read in the
/// window's body, each tick re-evaluated the whole window.
struct UnthemedSidebarMaterial: View {
    let model: BrowserModel

    var body: some View {
        if model.shownTheme == nil {
            ThemeMaterial(isDark: nil)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
#endif

#if os(macOS)
/// Keeps the sidebar's pages of Spaces on the shown Space's. The theme follows the pages
/// (``SpaceThemeBlend``), so they follow even with no sidebar on screen (tabs at the top); the
/// sidebar does the same, and the second call does nothing.
private struct SpacePagesFollower: ViewModifier {
    let model: BrowserModel
    let pages: SidebarSwipeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onChange(of: model.space?.id, initial: true) {
                pages.follow(shown: model.space?.id, in: model.spaces, animated: !reduceMotion)
            }
            .onChange(of: model.spaces.map(\.id)) {
                pages.follow(shown: model.space?.id, in: model.spaces, animated: false)
            }
    }
}
#endif
