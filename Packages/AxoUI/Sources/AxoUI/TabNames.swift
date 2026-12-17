import AxoCore
import AxoWeb
import SwiftUI

/// Naming a tab in place (#80): Rename Tab… and a double-click on a pinned row turn the row's
/// title into a field, as Finder does; Return or clicking away saves, Esc cancels.
extension BrowserModel {
    /// Starts naming `id`: in its sidebar row while a sidebar is on screen (docked, or the floating
    /// one), otherwise in a sheet (tabs at the top, a hidden sidebar).
    /// Rows of a split stand for their first tab, so a split's other panes name through the sheet.
    public func beginRenaming(_ id: AxoCore.Tab.ID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if isDockedSidebarShown || isFloatingSidebarShown, !isSplitFollower(tab) {
            if pinnedCollapsedSpaceIDs.contains(space?.id ?? UUID()), tabs.first(where: { $0.id == id })?.isPinned == true {
                revealPinnedTabs()
            }
            renamingTabID = id
        } else {
            namingRequest = .renameTab(id)
        }
    }

    /// Ends naming in place, saving `name` (nil cancels). Only the tab being named counts, so a
    /// field that loses focus after another one took over saves nothing twice.
    public func endRenaming(_ id: AxoCore.Tab.ID, saving name: String?) async {
        guard renamingTabID == id else { return }
        renamingTabID = nil
        // A tab closed (or moved away) meanwhile keeps nothing.
        if let name, tabs.contains(where: { $0.id == id }) { await renameTab(id, to: name) }
    }
}

#if os(macOS)
/// The field a row shows while its tab is being named: its icon, then the title to edit,
/// selected, with focus.
struct InlineTabNameField: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    let favicon: PlatformImage?
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(model: BrowserModel, tab: AxoCore.Tab, favicon: PlatformImage?) {
        self.model = model
        self.tab = tab
        self.favicon = favicon
        _text = State(initialValue: TabRow.displayTitle(for: tab))
    }

    var body: some View {
        Label {
            TextField("Tab Name", text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { save() }
                // Esc reaches a focused text field (it's a web view that keeps it from SwiftUI).
                .onExitCommand { Task { await model.endRenaming(tab.id, saving: nil) } }
                .accessibilityLabel("Tab Name")
                .accessibilityIdentifier("tabNameField")
        } icon: {
            Group {
                if let favicon { SiteIcon(image: favicon) } else { Image(axoSymbol: "globe") }
            }
            .accessibilityHidden(true)
        }
        .onAppear { isFocused = true }
        // Its row went (a Space switch, the sidebar hidden): what was typed is kept.
        .onDisappear { save() }
        // Clicking away saves, as Finder's names do.
        .onChange(of: isFocused) { _, focused in if !focused { save() } }
    }

    private func save() {
        let name = text
        Task { await model.endRenaming(tab.id, saving: name) }
    }
}
#endif
