import SwiftUI

// Mac only for now; iPhone and iPad have their own chrome.
#if os(macOS)
extension FocusedValues {
    /// The model of the focused browser window, for menu commands.
    @Entry var browserModel: BrowserModel?
}

/// Menu bar commands and keyboard shortcuts for browsing.
public struct BrowserCommands: Commands {
    @FocusedValue(\.browserModel) private var focusedModel

    /// The front window's model, or the one whose command bar has the keyboard (#87).
    private var model: BrowserModel? { focusedModel ?? CommandPanelFocus.shared.model }
    /// Whether downloads show in the Library, for Show and Hide Downloads.
    /// Pin Tab's title: for several rows chosen (#79), how many, and Unpin when they all are.
    private var pinTitle: String {
        guard let model else { return "Pin Tab" }
        if model.hasMultipleSelection {
            let rows = model.selectedRowTabs
            return rows.allSatisfy(\.isPinned) ? "Unpin \(BrowserModel.tabCount(rows.count))" : "Pin \(BrowserModel.tabCount(rows.count))"
        }
        return model.selectedTab?.isPinned == true ? "Unpin Tab" : "Pin Tab"
    }
    private var isLibraryOnDownloads: Bool { model?.library.isOpen == true && model?.library.section == .downloads }

    /// Creates the browser commands.
    public init() {}

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            if model?.isDefaultBrowser == true {
                Button("Axo Is Your Default Browser") {}
                    .disabled(true)
            } else {
                Button("Make Axo Your Default Browser…") {
                    guard let model else { return }
                    Task { await model.makeDefaultBrowser() }
                }
                .disabled(model?.isDefaultBrowser == nil)
            }
        }
        // Undo and Redo take back organizing the sidebar (#118), while text keeps its own.
        CommandGroup(replacing: .undoRedo) {
            EditUndoCommands(model: model)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { model?.beginNewTab() }
                .keyboardShortcut("t")
                .disabled(model == nil)
            Button(model?.selectedFolder == nil ? "New Folder" : "New Folder Inside") { model?.beginNewFolder() }
                // Not ⌥⌘N: ⌥N is a dead key on US layouts, so that shortcut never fires.
                .keyboardShortcut("n", modifiers: [.command, .control])
                .disabled(model == nil)
            Button("Install Extension…") { model?.chooseExtensionToInstall() }
                .disabled(model?.extensionManagement == nil)
            Button("Open Location…") { model?.focusAddressField() }
                .keyboardShortcut("l")
                .disabled(model == nil)
            Divider()
            Button("Reopen Closed Tab") {
                guard let model else { return }
                Task { await model.reopenLastClosedTab() }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(model == nil)
            Button(model?.hasMultipleSelection == true ? "Close \(BrowserModel.tabCount(model?.selectedRowTabs.count ?? 0))" : "Close Tab") {
                // With no tab open, ⌘W closes the window instead, since this item owns ⌘W.
                guard let model, model.selectedTabID != nil else {
                    NSApp.keyWindowUnderCommandBar?.performClose(nil)
                    return
                }
                // Several rows chosen (#79) close together.
                if model.hasMultipleSelection {
                    Task { await model.closeSelectedTabs() }
                } else {
                    Task { await model.closeSelectedTab() }
                }
            }
            .keyboardShortcut("w")
        }
        CommandGroup(replacing: .importExport) {
            Button("Import from Another Browser…") { model?.beginImport() }
                .disabled(model?.browserImporter == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { model?.printSelectedTab() }
                .keyboardShortcut("p")
                .disabled(model?.selectedTabID == nil)
        }
        CommandGroup(after: .textEditing) {
            Section {
                Button("Find…") { model?.showFindBar() }
                    .keyboardShortcut("f")
                    .disabled(model?.selectedTabID == nil)
                Button("Find Next") {
                    guard let model else { return }
                    Task { await model.findNext() }
                }
                .keyboardShortcut("g")
                .disabled(model?.findText.isEmpty != false)
                Button("Find Previous") {
                    guard let model else { return }
                    Task { await model.findPrevious() }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model?.findText.isEmpty != false)
            }
        }
        CommandGroup(before: .toolbar) {
            Button("Reload Page") { model?.reloadOrStop() }
                .keyboardShortcut("r")
                .disabled(model?.selectedTabID == nil)
            // A page that stopped responding (#75): the page's Wait, from the keyboard.
            Button("Wait for Page") { model?.waitForShownPage() }
                .disabled(model?.shownPageIsUnresponsive != true)
            Button("Show Extensions") { model?.isShowingExtensions = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model?.extensionManagement == nil)
            Button(model?.library.isOpen == true ? "Hide Library" : "Show Library") {
                guard let model else { return }
                if model.library.isOpen { model.hideLibrary() } else { model.showLibrary() }
            }
            // Not ⇧⌘L: Bitwarden's extension fills in passwords with it, and Axo's menus win.
            .keyboardShortcut("l", modifiers: [.command, .control])
            .disabled(model == nil)
            Button("Show History") { model?.showLibrary(.history) }
                .keyboardShortcut("y")
                .disabled(model == nil)
            // In the Library with the navigation bar in the sidebar, or a list above the page.
            Button(model?.isShowingDownloads == true || isLibraryOnDownloads ? "Hide Downloads" : "Show Downloads") {
                if isLibraryOnDownloads { model?.hideLibrary() } else { model?.isShowingDownloads.toggle() }
            }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("Customize This Site…") { model?.customizeCurrentSite() }
                .disabled(model?.selectedHost == nil)
            Button(model?.isSidebarAddressBarShown == false ? "Show Address Bar in Sidebar" : "Hide Address Bar in Sidebar") {
                guard let model else { return }
                model.setSidebarAddressBarShown(!model.isSidebarAddressBarShown)
            }
            .disabled(model == nil)
            // With tabs at the top (#136), as the control bar's button does.
            Button(model?.tabBarState.isHidden == true ? "Show Tab Bar" : "Hide Tab Bar") {
                model?.tabBarState.toggleRequest += 1
            }
            .disabled(model?.tabBarState.isAvailable != true)
            Button("Copy Link") { model?.copyShownPageLink() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model?.shownPageURL == nil)
            Button("Site Settings…") {
                guard let model else { return }
                Task { await model.showSiteSettings() }
            }
            .disabled(model?.siteSettingsOrigin == nil)
            Divider()
            if model?.selectedTranslation != nil {
                Button("Show Original Page") {
                    guard let model else { return }
                    Task { await model.showOriginalPage() }
                }
            } else {
                Button("Translate Page") {
                    guard let model else { return }
                    Task { await model.translateSelectedPage() }
                }
                .disabled(model?.canTranslatePage != true)
            }
            if model?.pageSummarizer != nil {
                Button("Summarize Page") {
                    guard let model else { return }
                    Task { await model.summarizeSelectedPage() }
                }
                .disabled(model?.canSummarizePage != true)
            }
            Divider()
        }
        CommandMenu("Favorites") {
            Button("Add to Favorites") {
                guard let model, let id = model.selectedTab?.id else { return }
                Task { await model.addToFavorites(id) }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(model?.selectedTab == nil)
            // As a double-click on its tile does.
            Button("Go to Favorite Page") {
                guard let model, let id = model.selectedFavorite?.id else { return }
                model.goToFavoriteHome(id)
            }
            .disabled(model?.selectedFavorite.map { model?.favoriteHasLeftHome($0) == true } != true)
            if let favorites = model?.favorites, !favorites.isEmpty {
                Divider()
                ForEach(Array(favorites.prefix(9).enumerated()), id: \.element.id) { index, favorite in
                    Button(BrowserModel.title(of: favorite)) { model?.showFavorite(at: index) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
        }
        CommandMenu("Tabs") {
            Button("Next Tab") { model?.selectTab(offsetBy: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(model?.tabs.isEmpty != false)
            Button("Previous Tab") { model?.selectTab(offsetBy: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(model?.tabs.isEmpty != false)
            // Recently used tabs (#101): held ⌃ shows the switcher, released it switches.
            Button("Next Recent Tab") { model?.switchToRecentTab() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(model?.hasRecentTabsToSwitchTo != true)
            Button("Previous Recent Tab") { model?.switchToRecentTab(backward: true) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(model?.hasRecentTabsToSwitchTo != true)
            Divider()
            Button(pinTitle) {
                guard let model else { return }
                if model.hasMultipleSelection {
                    Task { await model.togglePinSelectedTabs() }
                } else {
                    Task { await model.togglePinSelectedTab() }
                }
            }
            .keyboardShortcut("p", modifiers: [.command, .control])
            .disabled(model?.selectedTab == nil || model?.selectedFolderID != nil)
            Button("Go to Pinned Page") {
                guard let model, let id = model.selectedTabID else { return }
                Task { await model.goToPinnedHome(id) }
            }
            .disabled(model?.selectedTab?.hasLeftHome != true || model?.selectedFolderID != nil)
            Button("Pin This Page Instead") {
                guard let model, let id = model.selectedTabID else { return }
                Task { await model.makeCurrentPagePinnedHome(id) }
            }
            .disabled(model?.selectedTab?.hasLeftHome != true || model?.selectedFolderID != nil)
            // The page showing, a favorite's too; for a split, the selected pane.
            Button(model?.shownTabMedia.muteTitle ?? "Mute Tab") {
                guard let model, let id = model.shownTab?.id else { return }
                model.toggleMuted(model.muteTargets(for: id))
            }
            .disabled(model?.shownTabMedia.hasSound != true)
            Button("Rename Tab…") {
                guard let model, let tab = model.selectedTab else { return }
                model.beginRenaming(tab.id)
            }
            .disabled(model?.selectedTab == nil || model?.selectedFolderID != nil)
            Button("Duplicate Tab") {
                guard let model, let id = model.tabForTabActions?.id else { return }
                Task { await model.duplicateTab(id) }
            }
            .disabled(model?.tabForTabActions == nil)
            if let model, let tab = model.tabForTabActions, model.canMoveToSpace(tab.id) {
                Menu("Move to Space") {
                    MoveToSpaceItems(model: model, tabID: tab.id)
                }
            }
            Button("Close Other Tabs") {
                guard let model, let id = model.tabForTabActions?.id else { return }
                Task { await model.closeOtherTabs(than: id) }
            }
            .disabled(model?.tabForTabActions.map { model?.otherUnpinnedTabs(than: $0.id).isEmpty ?? true } ?? true)
            Button("Close Tabs Below") {
                guard let model, let id = model.tabForTabActions?.id else { return }
                Task { await model.closeTabs(below: id) }
            }
            .disabled(model?.tabForTabActions.map { model?.unpinnedTabs(below: $0.id).isEmpty ?? true } ?? true)
            if let model, let item = model.selectedSidebarItem {
                MoveToFolderMenu(
                    model: model,
                    item: item,
                    current: model.parentFolder(of: item),
                    excluding: model.selectedFolderID.map { PinnedNode.folderAndDescendants($0, in: model.pinnedTree) } ?? []
                )
            }
            Divider()
            Button("Move Up") {
                guard let model else { return }
                Task { await model.moveSelectedItem(by: -1) }
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option, .shift])
            .disabled(model?.canMoveSelectedItem(by: -1) != true)
            Button("Move Down") {
                guard let model else { return }
                Task { await model.moveSelectedItem(by: 1) }
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option, .shift])
            .disabled(model?.canMoveSelectedItem(by: 1) != true)
            Divider()
            Button("Open Peek as Tab") {
                guard let model else { return }
                Task { await model.promotePeek() }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model?.peek == nil)
            Button("Open Peek in Split View") {
                guard let model else { return }
                Task { await model.promotePeek(inSplit: true) }
            }
            .disabled(model?.peek == nil)
            // A menu shortcut, so Esc works even while the page in Peek has keyboard focus.
            // Off while the command bar is open, so Esc still closes the bar first.
            // The Library's too, in the same item: they're never open together.
            Button(model?.library.isOpen == true ? "Close Library" : "Close Peek") {
                if model?.library.isOpen == true { model?.hideLibrary() } else { model?.closePeek() }
            }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled((model?.peek == nil && model?.library.isOpen != true) || model?.isCommandBarVisible == true)
            Divider()
            Button("Add Split View") { model?.beginSplitWithNewTab() }
                .keyboardShortcut("=", modifiers: [.control, .shift])
                .disabled(model?.canAddToSplit != true)
            Button("Remove Tab from Split View") {
                guard let model else { return }
                Task { await model.removeSelectedTabFromSplit() }
            }
            .disabled(model?.selectedSplit == nil)
            Button("Separate Split View") {
                guard let model else { return }
                Task { await model.separateSelectedSplit() }
            }
            .disabled(model?.selectedSplit == nil)
            Button(model?.selectedSplit?.orientation == .vertical ? "Show Panes Side by Side" : "Stack Panes") {
                guard let model else { return }
                Task { await model.toggleSplitOrientation() }
            }
            .disabled(model?.selectedSplit == nil)
            Divider()
            Button("Rename Folder…") { model?.renameSelectedFolder() }
                .disabled(model?.selectedFolder == nil)
            Button("Delete Folder") {
                guard let model else { return }
                Task { await model.deleteSelectedFolder() }
            }
            .disabled(model?.selectedFolder == nil)
            if let model, let profileID = model.space?.profileID,
               let items = model.extensionToolbar?.toolbarItems(profileID: profileID, tabID: model.selectedTabID), !items.isEmpty {
                Divider()
                Menu("Extension Buttons") {
                    ForEach(items) { item in
                        Button(item.label) {
                            model.extensionToolbar?.performAction(extensionID: item.id, profileID: profileID, tabID: model.selectedTabID)
                        }
                        .disabled(!item.isEnabled)
                    }
                }
            }
            // Extensions' keyboard shortcuts work as menu items, so they also work while a page
            // has keyboard focus, and the menu shows which keys do what.
            if let model, let profileID = model.space?.profileID,
               let shortcuts = model.extensionToolbar?.shortcuts(profileID: profileID), !shortcuts.isEmpty {
                Menu(ExtensionShortcut.menuTitle) {
                    ForEach(shortcuts) { shortcut in
                        let button = Button(shortcut.title) {
                            model.extensionToolbar?.performShortcut(shortcut, profileID: profileID, tabID: model.selectedTabID)
                        }
                        // Axo's own shortcuts win over an extension's.
                        if shortcut.clashes(with: NSApp?.mainMenu) {
                            button
                        } else {
                            button.keyboardShortcut(KeyEquivalent(shortcut.key), modifiers: shortcut.modifiers)
                        }
                    }
                }
            }
        }
        CommandMenu("Spaces") {
            Button("New Space…") { model?.isCreatingSpace = true }
                .disabled(model == nil)
            Button("Rename Space…") { model?.beginRenameSpace() }
                .disabled(model?.space == nil)
            Button("Show All Spaces") { model?.showLibrary(.spaces) }
                .disabled(model == nil)
            Button("Edit Space Theme…") {
                guard let model, let space = model.space else { return }
                // A sheet on the window: the sidebar's popover has nothing to hang from while
                // the sidebar is hidden.
                model.beginEditingTheme(for: space.id, in: .window)
            }
            .disabled(model?.space == nil)
            Button("Delete Space…") { model?.beginDeleteSpace() }
                .disabled((model?.spaces.count ?? 0) < 2)
            Divider()
            Button("Next Space") {
                guard let model else { return }
                Task { await model.selectNextSpace() }
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled((model?.spaces.count ?? 0) < 2)
            Button("Previous Space") {
                guard let model else { return }
                Task { await model.selectPreviousSpace() }
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled((model?.spaces.count ?? 0) < 2)
            Divider()
            ForEach(Array((model?.spaces ?? []).prefix(9).enumerated()), id: \.element.id) { index, space in
                Button(space.name) {
                    guard let model else { return }
                    Task { await model.selectSpace(at: index) }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control)
            }
        }
        CommandMenu("Develop") {
            Button("Show Web Inspector") { model?.toggleWebInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(model?.selectedTabID == nil || model?.developerTools == nil)
            Button("Show JavaScript Console") { model?.showJavaScriptConsole() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model?.selectedTabID == nil || model?.developerTools == nil)
            InspectExtensionPopupMenu(model: model)
            Divider()
            Button("Hibernate Background Tabs") { Task { await model?.hibernateBackgroundTabs() } }
                .disabled(model == nil)
        }
        CommandMenu("History") {
            Button("Back") { model?.goBack() }
                .keyboardShortcut("[")
                .disabled(model?.selectedPage?.canGoBack != true)
            Button("Forward") { model?.goForward() }
                .keyboardShortcut("]")
                .disabled(model?.selectedPage?.canGoForward != true)
            Divider()
            Button("Clear History…") { model?.askToClearHistory() }
                .disabled(model == nil)
        }
    }
}
#endif

#if os(macOS)
/// Develop › Inspect Extension Popup: each extension in the toolbar, whose popup opens with its
/// DevTools. The same as "Inspect Popup" in a button's context menu, from the keyboard.
struct InspectExtensionPopupMenu: View {
    let model: BrowserModel?

    var body: some View {
        let toolbar = model?.extensionToolbar
        let profileID = model?.space?.profileID
        let items = (toolbar?.canInspectPopups == true ? profileID.map {
            toolbar?.toolbarItems(profileID: $0, tabID: model?.selectedTabID) ?? []
        } : nil) ?? []
        Menu("Inspect Extension Popup") {
            ForEach(items.filter(\.isEnabled)) { item in
                Button(item.label) {
                    guard let toolbar, let profileID else { return }
                    toolbar.inspectPopup(extensionID: item.id, profileID: profileID, tabID: model?.selectedTabID)
                }
            }
        }
        .disabled(items.filter(\.isEnabled).isEmpty)
    }
}
#endif
