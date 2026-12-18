import AxoCore
import AxoWeb
import SwiftUI

/// Naming tabs (#80) and folders in place: Rename Tab…, Rename… on a folder, and a double-click
/// on a pinned tab turn the row's title into a field, as Finder does; Return or clicking away
/// saves, Esc cancels.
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
            renamingFolderID = nil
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

    /// Starts renaming folder `id`: in its row while a sidebar is on screen, otherwise in a sheet.
    public func beginRenamingFolder(_ id: Folder.ID) {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        if isDockedSidebarShown || isFloatingSidebarShown {
            renamingTabID = nil
            renamingFolderID = id
        } else {
            namingRequest = .renameFolder(folder)
        }
    }

    /// Ends renaming a folder in place, saving `name` (nil cancels). A name left empty, or a
    /// folder deleted meanwhile, keeps nothing.
    public func endRenamingFolder(_ id: Folder.ID, saving name: String?) async {
        guard renamingFolderID == id else { return }
        renamingFolderID = nil
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let folder = folders.first(where: { $0.id == id }), !trimmed.isEmpty, trimmed != folder.name else { return }
        await renameFolder(id, to: trimmed)
    }
}

/// The field a row shows while it's being renamed in place: its icon, then the name to edit,
/// with focus. Return or clicking away saves (`onEnd` with the text), Esc cancels (`nil`), and
/// the row going (a Space switch, the sidebar hidden) keeps what was typed.
struct InlineNameField<Icon: View>: View {
    let label: String
    let identifier: String
    let onEnd: (String?) -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var text: String
    @FocusState private var isFocused: Bool
    /// Set once it has ended, so losing focus or going away afterwards saves nothing again.
    @State private var hasEnded = false
    /// Set while the field is still taking the keyboard as it opens: the sidebar's list (where
    /// the menu or double-click came from) takes it back once or twice first, which isn't the
    /// person clicking away.
    @State private var isClaiming = true

    init(_ label: String, text: String, identifier: String, onEnd: @escaping (String?) -> Void, @ViewBuilder icon: @escaping () -> Icon) {
        self.label = label
        self.identifier = identifier
        self.onEnd = onEnd
        self.icon = icon
        _text = State(initialValue: text)
    }

    var body: some View {
        Label {
            TextField(label, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { end(text) }
                // Esc reaches a focused text field (it's a web view that keeps it from SwiftUI).
                .onExitCommandIfAvailable { end(nil) }
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        } icon: {
            icon().accessibilityHidden(true)
        }
        #if os(macOS)
        .background { InlineFieldFocus(prompt: label).accessibilityHidden(true) }
        #endif
        .task {
            // Ask for the keyboard until it stays, for under a second.
            for _ in 0..<20 {
                if !isFocused { isFocused = true }
                try? await Task.sleep(for: .milliseconds(40))
                if Task.isCancelled { return }
            }
            isClaiming = false
            // Never got it: end rather than leave a field nothing can type in or click away from.
            if !isFocused { end(text) }
        }
        .onChange(of: isFocused) { _, focused in if !focused, !isClaiming { end(text) } }
        .onDisappear { end(text) }
    }

    private func end(_ name: String?) {
        guard !hasEnded else { return }
        hasEnded = true
        onEnd(name)
    }
}

#if os(macOS)
/// Gives the inline name field the keyboard through AppKit as it opens, since SwiftUI's focus
/// request alone loses to the sidebar's list (the table AppKit had focused). Draws nothing and
/// takes no clicks.
struct InlineFieldFocus: NSViewRepresentable {
    let prompt: String

    func makeNSView(context: Context) -> FocusView { FocusView(prompt: prompt) }
    func updateNSView(_ view: FocusView, context: Context) {}

    final class FocusView: NSView {
        let prompt: String
        private var task: Task<Void, Never>?

        init(prompt: String) {
            self.prompt = prompt
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            task?.cancel()
            guard window != nil else { return }
            task = Task { [weak self] in
                for _ in 0..<20 {
                    await Task.yield()
                    guard !Task.isCancelled, let self, let window = self.window else { return }
                    if let field = self.nearestField() {
                        if field.currentEditor() == nil { window.makeFirstResponder(field) }
                        Self.blend(field)
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
        }

        /// Makes the field and its editor draw no background, so the name is typed on the row's
        /// own fill, as in Arc: AppKit's field editor drew an opaque box over it.
        static func blend(_ field: NSTextField) {
            field.drawsBackground = false
            field.backgroundColor = .clear
            field.focusRingType = .none
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.drawsBackground = false
            editor.backgroundColor = .clear
            editor.enclosingScrollView?.drawsBackground = false
        }

        /// The editable field with the prompt, under the nearest view above this one that has it.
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
#endif

/// The field a tab's row shows while it's being named (#80).
struct InlineTabNameField: View {
    let model: BrowserModel
    let tab: AxoCore.Tab
    let favicon: PlatformImage?

    var body: some View {
        InlineNameField("Tab Name", text: TabRow.displayTitle(for: tab), identifier: "tabNameField") { name in
            Task { await model.endRenaming(tab.id, saving: name) }
        } icon: {
            if let favicon { SiteIcon(image: favicon) } else { Image(axoSymbol: "globe") }
        }
    }
}
