#if os(macOS)
import AppKit
import AxoCore
import AxoWeb
import Observation
import SwiftUI

/// The command bar's measures, as Arc draws its own: a wide field over rows of one height, so the
/// panel's height follows from how many there are.
enum CommandPanelLayout {
    static let width: CGFloat = 748
    static let cornerRadius: CGFloat = 12
    static let fieldHeight: CGFloat = 62
    static let rowHeight: CGFloat = 45
    static let rowSpacing: CGFloat = 4
    /// The room around the rows.
    static let padding: CGFloat = 10
    /// More rows than this scroll.
    static let visibleRows = 8
    /// The rows the panel is centered for. It grows down from there, so the field never moves.
    static let centeredRows = 5
    /// The least room between the panel and its window's edges.
    static let margin: CGFloat = 24

    /// The height of `count` rows with the room around them, without a limit.
    static func rowsHeight(_ count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * (rowHeight + rowSpacing) - rowSpacing + 2 * padding
    }

    /// The panel's frame for `count` rows over a window at `window`, in screen coordinates:
    /// across its middle, kept inside it where there's room.
    static func frame(rows count: Int, over window: CGRect) -> CGRect {
        let width = min(Self.width, max(0, window.width - 2 * margin))
        let centered = fieldHeight + rowsHeight(centeredRows)
        let top = max(margin, (window.height - centered) / 2)
        let room = max(fieldHeight, window.height - top - margin)
        let height = min(fieldHeight + rowsHeight(min(count, visibleRows)), room)
        return CGRect(x: (window.midX - width / 2).rounded(), y: (window.maxY - top - height).rounded(),
                      width: width, height: height)
    }
}

/// The window the command bar shows in (#87): borderless, over its browser window, and key while
/// it's open, so typing, Esc, and the arrow keys reach its field whatever the page had focus on.
/// The browser window stays the main one, so it keeps its look and menus act on it.
final class CommandPanel: NSPanel {
    /// Asked to close; `focusingPage` is true for Esc, and false when the person went elsewhere
    /// (a click outside, another app), where what they chose keeps the keyboard.
    var onDismiss: (_ focusingPage: Bool) -> Void = { _ in }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary]
        title = "Command bar"
        setAccessibilitySubrole(.dialog)
        setAccessibilityLabel("Command bar")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onDismiss(true) }

    override func resignKey() {
        super.resignKey()
        onDismiss(false)
    }

    // MARK: The browser window's own commands

    /// Window commands from the menu bar and their shortcuts, which the panel, being key, gets
    /// first: they're for the browser window. (The command bar lists only enabled menu items, so
    /// it couldn't offer them otherwise either.)
    private static let windowCommands: Set<Selector> = [
        #selector(performMiniaturize(_:)), #selector(performZoom(_:)), #selector(toggleFullScreen(_:)), #selector(performClose(_:)),
    ]

    override func performMiniaturize(_ sender: Any?) { forward { $0.performMiniaturize(sender) } }
    override func performZoom(_ sender: Any?) { forward { $0.performZoom(sender) } }
    override func toggleFullScreen(_ sender: Any?) { forward { $0.toggleFullScreen(sender) } }
    override func performClose(_ sender: Any?) { forward { $0.performClose(sender) } }

    /// Closes the panel, then runs `command` on the window it was over.
    private func forward(_ command: (NSWindow) -> Void) {
        guard let parent else { return }
        onDismiss(false)
        command(parent)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let action = menuItem.action, Self.windowCommands.contains(action), let parent { return parent.validateMenuItem(menuItem) }
        return super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let action = item.action, Self.windowCommands.contains(action), let parent { return parent.validateUserInterfaceItem(item) }
        return super.validateUserInterfaceItem(item)
    }
}

extension NSApplication {
    /// The key window, or the browser window under the command bar while the bar has the
    /// keyboard: where sheets and popovers belong, since the bar closes as they take it.
    var keyWindowUnderCommandBar: NSWindow? {
        (keyWindow as? CommandPanel)?.parent ?? keyWindow
    }
}

/// The browser model whose command bar has the keyboard. While the panel is key, SwiftUI's
/// focused values no longer come from the browser window, and the menus' commands would turn off.
@Observable
final class CommandPanelFocus {
    static let shared = CommandPanelFocus()
    fileprivate(set) weak var model: BrowserModel?
}

/// Shows the command bar's panel over the window it's in while `isShown`.
struct CommandPanelPresenter: NSViewRepresentable {
    let model: BrowserModel
    let isShown: Bool
    let rows: Int
    /// Counts the bar's openings, so one right after closing reaches the view even when nothing
    /// else differs.
    let openCount: Int

    func makeNSView(context: Context) -> PresenterView { PresenterView(model: model) }

    func updateNSView(_ view: PresenterView, context: Context) {
        view.update(isShown: isShown, rows: rows)
    }

    static func dismantleNSView(_ view: PresenterView, coordinator: ()) { view.windowWentAway() }

    final class PresenterView: NSView {
        private let model: BrowserModel
        private(set) var panel: CommandPanel?
        private var isShown = false
        private var rows = 0
        private var observers: [any NSObjectProtocol] = []
        /// Every browser window's presenter. Windows share one model, so one of them shows it.
        private static let all = NSHashTable<PresenterView>.weakObjects()

        init(model: BrowserModel) {
            self.model = model
            super.init(frame: .zero)
            Self.all.add(self)
        }
        required init?(coder: NSCoder) { nil }

        func update(isShown: Bool, rows: Int) {
            self.isShown = isShown
            self.rows = rows
            if !isShown {
                close()
            } else if panel == nil {
                // Also when it closed and was asked for again before this update.
                // Not during SwiftUI's update: a window becoming key changes state as it does.
                DispatchQueue.main.async { [weak self] in self?.open() }
            } else {
                place()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { windowWentAway() } else if isShown { DispatchQueue.main.async { [weak self] in self?.open() } }
        }

        /// Closes the bar with its window, for the model too, or it would stay open unseen.
        func windowWentAway() {
            if panel != nil { model.hideCommandBar(focusingPage: false) }
        }

        /// Whether this window, of those showing the model, is the one the bar opens over: the
        /// main one, or one on screen.
        private var isChosen: Bool {
            let candidates = Self.all.allObjects.filter { $0.model === model && $0.window != nil }
            let chosen = candidates.first { $0.window?.isMainWindow == true }
                ?? candidates.first { $0.window?.isVisible == true } ?? candidates.first
            return chosen === self
        }

        private func open() {
            // It can have closed again meanwhile, or be open over another window.
            guard panel == nil, isShown, model.isCommandBarVisible, model.closeCommandPanel == nil, let window, isChosen else { return }
            let panel = CommandPanel()
            // Its window's, also when that changes while it's open.
            panel.appearanceSource = window
            let content = NSHostingView(rootView: CommandPanelView(model: model))
            // The panel's size is worked out here, not by SwiftUI.
            content.sizingOptions = []
            content.safeAreaRegions = []
            // Its own element to accessibility, around the bar's.
            content.setAccessibilityLabel("Command bar")
            panel.contentView = content
            self.panel = panel
            place()
            panel.onDismiss = { [weak self] focusingPage in self?.model.hideCommandBar(focusingPage: focusingPage) }
            // Closed at once with the model, so what a result runs finds the browser window key.
            model.closeCommandPanel = { [weak self] in self?.close() }
            CommandPanelFocus.shared.model = model
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.windowWentAway() }
                },
            ]
            window.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            // Another window taking the keyboard at once can have closed it already.
            guard self.panel === panel else { return }
            focusField(of: panel)
        }

        /// Gives the field the keyboard, so typing works at once. SwiftUI's own focus request,
        /// made as the view appears, doesn't take in a panel that's only now becoming key.
        private func focusField(of panel: CommandPanel, attempts: Int = 50) {
            panel.contentView?.layoutSubtreeIfNeeded()
            if let field = panel.contentView.flatMap(Self.field(in:)) {
                panel.makeFirstResponder(field)
                return
            }
            // SwiftUI hasn't made it yet: on its next update.
            guard attempts > 0 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panel === panel else { return }
                self.focusField(of: panel, attempts: attempts - 1)
            }
        }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }

        private func place() {
            guard let panel, let window else { return }
            let frame = CommandPanelLayout.frame(rows: rows, over: window.frame)
            guard panel.frame != frame else { return }
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }

        func close() {
            guard let panel else { return }
            self.panel = nil
            panel.onDismiss = { _ in }
            model.closeCommandPanel = nil
            if CommandPanelFocus.shared.model === model { CommandPanelFocus.shared.model = nil }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            let parent = panel.parent
            parent?.removeChildWindow(panel)
            // Back to the browser window, unless the person went somewhere else.
            if panel.isKeyWindow { parent?.makeKey() }
            panel.orderOut(nil)
        }
    }
}

/// The command bar as Arc draws it: see-through, blurring what's behind it, with a large field and
/// one line per result, the highlighted one in the Space's color.
struct CommandPanelView: View {
    let model: BrowserModel
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CommandPanelLayout.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(axoSymbol: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                CommandField(model: model, placeholder: model.pendingSplitAnchor == nil
                             ? "Search or enter address" : "Choose a tab or enter an address to show in split view")
                    .font(.system(size: 17, weight: .medium))
            }
            .padding(.horizontal, 2 * CommandPanelLayout.padding)
            .frame(height: CommandPanelLayout.fieldHeight)
            if !model.commandResults.isEmpty {
                results
                    .overlay(alignment: .top) {
                        Rectangle().fill(.primary.opacity(0.1)).frame(height: 1)
                            .padding(.horizontal, CommandPanelLayout.padding)
                            .accessibilityHidden(true)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { CommandPanelMaterial().accessibilityHidden(true) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.14), lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        // VoiceOver stays in the bar while it's open, like a sheet.
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Command Bar")
        .accessibilityIdentifier("commandBar")
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: CommandPanelLayout.rowSpacing) {
                    // By result, not position, so a row keeps its identity as rows arrive.
                    ForEach(Array(model.commandResults.enumerated()), id: \.element.id) { index, result in
                        CommandPanelRow(model: model, result: result, isSelected: index == model.commandSelection)
                            .id(result.id)
                            .onTapGesture { Task { await model.runCommand(at: index) } }
                            .accessibilityAction { Task { await model.runCommand(at: index) } }
                    }
                }
                .padding(CommandPanelLayout.padding)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.commandSelection) {
                guard model.commandResults.indices.contains(model.commandSelection) else { return }
                proxy.scrollTo(model.commandResults[model.commandSelection].id)
            }
        }
    }
}

/// One of the panel's rows: an icon, a title with its detail after it, and what Return does.
struct CommandPanelRow: View {
    let model: BrowserModel
    let result: CommandResult
    let isSelected: Bool
    @State private var isHovering = false
    @Environment(\.self) private var environment

    var body: some View {
        let fill = isSelected ? Color(themeColor: CommandPanelColor.selection(
            model.space.flatMap { model.sidebarColor(of: $0, in: environment) } ?? CommandPanelColor.accent(in: environment),
            isDark: environment.colorScheme == .dark, increaseContrast: environment.colorSchemeContrast == .increased)) : nil
        HStack(spacing: 8) {
            CommandResultIcon(model: model, result: result, side: 16)
                .frame(width: 24, height: 24)
                // A site's icon keeps its own colors, so it gets a plate on the Space's.
                .background { if isSelected, hasFavicon { RoundedRectangle(cornerRadius: 5).fill(.white) } }
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(result.title).lineLimit(1)
                // The title gives way first, and a long site is cut at its start: a page picks
                // its title, which mustn't hide where the row leads.
                if let site {
                    Text(site).fontWeight(.regular).foregroundStyle(secondary)
                        .lineLimit(1).truncationMode(.head).layoutPriority(1)
                }
            }
            Spacer(minLength: 12)
            Text(result.hint)
                .foregroundStyle(secondary)
                .fixedSize()
            Image(axoSymbol: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(fill.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(width: 24, height: 24)
                .background(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.06)), in: .rect(cornerRadius: 5))
                .accessibilityHidden(true)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: CommandPanelLayout.rowHeight)
        .background(fill.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary.opacity(isHovering ? 0.06 : 0)), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        // With the whole address or site, also where the row leaves it out.
        .accessibilityLabel([result.title, result.detail, result.hint].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("commandResult")
    }

    private var secondary: AnyShapeStyle { isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary) }

    private var hasFavicon: Bool {
        if case .tab(let tab) = result { model.favicon(for: tab) != nil } else { false }
    }

    private var site: String? { Self.site(of: result, among: model.commandResults) }

    /// What's shown after the title. A tab goes by its title alone, as in Arc, unless another
    /// tab listed has the same one; a page from history shows its site.
    static func site(of result: CommandResult, among results: [CommandResult]) -> String? {
        switch result {
        case .tab(let tab):
            let hasTwin = results.contains { other in
                if case .tab(let another) = other { another.id != tab.id && other.title == result.title } else { false }
            }
            return hasTwin ? result.detail : nil
        case .history(let item):
            return item.url.host() ?? item.url.absoluteString
        case .open, .action, .menuCommand, .suggestion:
            return result.detail
        }
    }
}

/// The highlighted row's color.
enum CommandPanelColor {
    /// `base`, changed as little as it takes for white text to read on it (4.5:1, or 7:1 with
    /// Increase Contrast), and, on a dark panel, for an almost black one to show at all.
    static func selection(_ base: ThemeColor, isDark: Bool, increaseContrast: Bool = false) -> ThemeColor {
        let white = ThemeColor(red: 1, green: 1, blue: 1)
        let color = base.marker(on: [white], minimumContrast: increaseContrast ? 7 : 4.5)
        guard isDark else { return color }
        return (0...20).lazy.map { color.mixed(with: white, amount: Double($0) / 40) }
            .first { $0.contrast(with: darkPanel) >= 1.8 } ?? color
    }

    /// About what a dark panel's material comes to.
    static let darkPanel = ThemeColor(red: 0.16, green: 0.16, blue: 0.17)

    /// The app's accent color, for a Space with no color of its own.
    static func accent(in environment: EnvironmentValues) -> ThemeColor {
        let color = Color.accentColor.resolve(in: environment)
        return ThemeColor(red: Double(color.red), green: Double(color.green), blue: Double(color.blue))
    }
}

/// The panel's see-through background: the system's material, blurring the browser window and
/// whatever else is behind the panel. macOS makes it solid with Reduce Transparency.
private struct CommandPanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        // The blur is the window server's, which SwiftUI's clip shape doesn't reach.
        view.maskImage = Self.mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static let mask: NSImage = {
        let radius = CommandPanelLayout.cornerRadius
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }()
}
#endif
