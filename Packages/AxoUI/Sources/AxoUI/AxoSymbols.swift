import OpalIcons
import SwiftUI

/// Axo's icons: Opal Icons (Perez Studio's icon set, as custom SF Symbols) in place of the
/// system's SF Symbols. Axo's code still names icons by their SF Symbols names, and saved data
/// (a Space's icon) keeps them, since other devices and older versions of Axo read them; this
/// table turns each into its Opal icon when it's drawn. A name with no entry draws the SF Symbol:
/// icons Opal hasn't drawn yet (back and forward, extensions, translation, summaries), Apple's
/// own (iCloud, Safari), and matches that would lose their meaning (a struck-through lock reads
/// as "Not Secure", so it stays until Opal draws one; likewise Unpin, and the folder badges).
/// Draw icons with `Image(axoSymbol:)`, `Label(_:axoSymbol:)`, and `Button(_:axoSymbol:action:)`,
/// never `systemName:` or `systemImage:`, so every icon goes through this table.
nonisolated enum AxoSymbols {
    /// Each SF Symbols name Axo uses that Opal has an icon for, and that icon's name.
    static let opalNames: [String: String] = [
        "app": "app",
        "archivebox": "archive",
        "arrow.clockwise": "reload",
        "arrow.down.circle": "arrow-down",
        "arrow.down.to.line": "scroll-to-bottom",
        "arrow.triangle.branch": "fork-session",
        "arrow.up.forward.app": "open-in-conversation",
        "arrow.uturn.backward": "undo",
        "arrow.uturn.backward.circle": "undo",
        "book": "docs",
        "briefcase": "employer",
        "cart": "store",
        "checkmark": "checkmark",
        "checkmark.circle": "checkmark",
        "checkmark.seal": "verified",
        "chevron.down": "caret-down",
        "chevron.left.forwardslash.chevron.right": "open-in-editor",
        "chevron.right": "caret-right",
        "chevron.up": "caret-up",
        "chevron.up.chevron.down": "select",
        "clock": "time",
        "doc.on.clipboard": "paste",
        "ellipsis": "more",
        "exclamationmark.circle": "error",
        "exclamationmark.circle.fill": "error",
        "exclamationmark.shield": "vulnerability",
        "exclamationmark.triangle": "alert",
        "exclamationmark.triangle.fill": "alert",
        "filemenu.and.selection": "menu-selection",
        "folder": "folder",
        "folder.fill": "folder",
        "gearshape": "settings",
        "globe": "browser",
        "graduationcap": "school",
        "house": "home",
        "leaf": "environment",
        "link": "connector",
        "lock.trianglebadge.exclamationmark": "lock-warning",
        "macwindow": "window",
        "magnifyingglass": "search",
        "magnifyingglass.circle.fill": "search",
        "minus": "minus",
        "music.note": "music",
        "nosign": "do-not-contact",
        "pause.circle": "pause",
        "person.2": "sub-agents",
        "person.crop.circle": "avatar",
        "pin": "pin",
        "pin.fill": "pin",
        "plus": "add",
        "plus.circle": "add",
        "rectangle.split.1x2": "split-horizontal",
        "rectangle.split.2x1": "split-view",
        "sidebar.left": "sidebar",
        "slider.horizontal.3": "action-settings",
        "sparkles": "skill",
        "speaker.slash.fill": "mute",
        "speaker.wave.2.fill": "sound",
        "square.and.arrow.down.on.square": "save",
        "square.and.arrow.up": "upload",
        "square.on.square": "duplicate",
        "square.stack": "stack",
        "text.magnifyingglass": "find-text",
        "trash": "discard",
        "tray": "inbox",
        "tray.full": "backlog",
        "xmark": "close",
        "xmark.circle.fill": "close",
        "xmark.square": "close",
    ]

    /// The Opal icon drawn for an SF Symbols name, or nil when the SF Symbol is drawn.
    static func opal(for systemName: String) -> OpalIcon? {
        opalNames[systemName].flatMap(OpalIcon.named)
    }
}

extension Image {
    /// Axo's icon for an SF Symbols name: its Opal icon, or the SF Symbol when it has none
    /// (``AxoSymbols``). Sizes, colors, and lines up with text as a system symbol does.
    nonisolated init(axoSymbol systemName: String) {
        if let icon = AxoSymbols.opal(for: systemName) {
            self.init(opal: icon)
        } else {
            self.init(systemName: systemName)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    /// A label with Axo's icon for an SF Symbols name (``AxoSymbols``).
    nonisolated init(_ titleKey: LocalizedStringKey, axoSymbol systemName: String) {
        self.init { Text(titleKey) } icon: { Image(axoSymbol: systemName) }
    }

    /// A label with Axo's icon for an SF Symbols name (``AxoSymbols``).
    @_disfavoredOverload
    nonisolated init(_ title: some StringProtocol, axoSymbol systemName: String) {
        self.init { Text(title) } icon: { Image(axoSymbol: systemName) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    /// A button with a title and Axo's icon for an SF Symbols name (``AxoSymbols``).
    // As SwiftUI's own: nonisolated and preconcurrency, so a view's method can be the action.
    @preconcurrency nonisolated init(_ titleKey: LocalizedStringKey, axoSymbol systemName: String, role: ButtonRole? = nil,
         action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(titleKey, axoSymbol: systemName) }
    }

    /// A button with a title and Axo's icon for an SF Symbols name (``AxoSymbols``).
    @_disfavoredOverload
    @preconcurrency nonisolated init(_ title: some StringProtocol, axoSymbol systemName: String, role: ButtonRole? = nil,
         action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, axoSymbol: systemName) }
    }
}
