import OpalIcons
import SwiftUI

/// Axo's icons: Opal Icons (Perez Studio's icon set, as custom SF Symbols) in place of the
/// system's SF Symbols. Axo's code still names icons by their SF Symbols names, and saved data
/// (a Space's icon) keeps them, since other devices and older versions of Axo read them; this
/// table turns each into its Opal icon when it's drawn. A name with no entry draws the SF Symbol:
/// icons Opal hasn't drawn (the secure lock, a game controller, the iPhone's bar positions),
/// Apple's own (iCloud, Safari), and matches that would lose their meaning (a struck-through
/// lock reads as "Not Secure", so it stays until Opal draws one; likewise Unpin and the folder
/// badges). Icons whose states one control switches between stay in one set: iCloud's states
/// are all Apple's, so Paused is too. Opal draws only outlines, so a control that showed a state
/// by filling its icon shows it another way (an open folder, a tinted pin or Downloads button).
/// Most of Opal's icons are still drafts (`OpalIcon.status`), which Opal ships as they are;
/// none of the ones here is a mockup.
/// Draw icons with `Image(axoSymbol:)`, `Label(_:axoSymbol:)`, and `Button(_:axoSymbol:action:)`,
/// never `systemName:` or `systemImage:`, so every icon goes through this table.
nonisolated enum AxoSymbols {
    /// Each SF Symbols name Axo uses that Opal has an icon for, and that icon's name.
    static let opalNames: [String: String] = [
        "airplane": "travel",
        "app": "app",
        "arrow.clockwise": "reload",
        "arrow.down.circle": "download",
        "arrow.down.to.line": "scroll-to-bottom",
        "arrow.left": "arrow-left",
        "arrow.triangle.branch": "fork-session",
        "arrow.up.and.down.and.arrow.left.and.right": "move",
        "arrow.up.forward.app": "open-in-conversation",
        "arrow.uturn.backward": "undo",
        "arrow.uturn.backward.circle": "undo",
        "bell": "notify",
        "book": "docs",
        "briefcase": "employer",
        "cart": "store",
        "checkmark": "checkmark",
        "checkmark.circle": "checkmark",
        "checkmark.seal": "verified",
        "chevron.backward": "caret-left",
        "chevron.down": "caret-down",
        "chevron.forward": "caret-right",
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
        "film": "film",
        "folder": "folder",
        "gearshape": "settings",
        "globe": "browser",
        "graduationcap": "school",
        "hammer": "build",
        "heart": "favorite",
        "house": "household",
        "leaf": "environment",
        "line.3.horizontal.decrease": "filter",
        "link": "connector",
        "location": "current-location",
        "lock.trianglebadge.exclamationmark": "lock-warning",
        "macwindow": "window",
        "magnifyingglass": "search",
        "magnifyingglass.circle.fill": "search",
        "mic": "mic",
        "minus": "minus",
        "moon": "dark",
        "music.note": "music",
        "nosign": "do-not-contact",
        "paintbrush": "customize",
        "pencil": "edit",
        "person.2": "sub-agents",
        "person.crop.circle": "avatar",
        "pin": "pin",
        "plus": "add",
        "plus.circle": "add",
        "printer": "print",
        "puzzlepiece.extension": "extension",
        "rectangle.split.1x2": "split-horizontal",
        "rectangle.split.2x1": "split-view",
        "rectangle.stack": "stacked-cards",
        "shippingbox": "package-box",
        "sidebar.left": "sidebar",
        "slider.horizontal.3": "action-settings",
        "sparkles": "sparkles",
        "speaker.slash.fill": "mute",
        "speaker.wave.2.fill": "sound",
        "square.and.arrow.down.on.square": "save",
        "square.and.arrow.up": "upload",
        "square.on.square": "duplicate",
        "square.stack": "stack",
        "star": "star",
        "sun.max": "light",
        "text.line.3.summary": "ai-summary",
        "text.magnifyingglass": "find-text",
        "translate": "language",
        "trash": "discard",
        "tray": "inbox",
        "tray.full": "backlog",
        "video": "video",
        "xmark": "close",
        "xmark.circle.fill": "close-circle",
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
    // Main-actor isolated (as views' bodies are) with a plain action, so a view's method or a
    // stored `() -> Void` passes through to SwiftUI's own initializer as it would directly; a
    // nonisolated initializer made the `@MainActor` action implicitly `@Sendable`, which newer
    // compilers warn about for stored closures.
    init(_ titleKey: LocalizedStringKey, axoSymbol systemName: String, role: ButtonRole? = nil,
         action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(titleKey, axoSymbol: systemName) }
    }

    /// A button with a title and Axo's icon for an SF Symbols name (``AxoSymbols``).
    @_disfavoredOverload
    init(_ title: some StringProtocol, axoSymbol systemName: String, role: ButtonRole? = nil,
         action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, axoSymbol: systemName) }
    }
}
