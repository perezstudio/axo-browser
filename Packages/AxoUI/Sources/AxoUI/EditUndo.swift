#if os(macOS)
import AppKit
import SwiftUI

/// Where Edit › Undo and Redo go (#118). Text being edited keeps its own undo: a field or text
/// view, or a field in the page (a Chromium page claims ⌘Z whether or not anything in it can be
/// undone, so the page counts only while it's editing text, which its input context says).
/// Otherwise, in the browser window, they undo and redo organizing the sidebar, and anywhere
/// else they go to the focused view as usual.
@MainActor @Observable
final class EditUndoRouter {
    static let shared = EditUndoRouter()

    /// Where a press goes.
    enum Route: Equatable {
        /// To the focused view: text being edited, or another window's own undo.
        case responder
        /// To the browser's organizing steps.
        case organizing
    }

    /// What the menu shows about the focused view, from AppKit. It changes only when one of its
    /// values does, never on a notification that changed nothing: each change rebuilds the main
    /// menu, and a rebuild can itself post such notifications.
    struct Focus: Equatable {
        var responder: ObjectIdentifier?
        var isText = false
        var hasInputContext = false
        var undoTitle = "Undo"
        var redoTitle = "Redo"
        var canUndo = false
        var canRedo = false

        /// The key window's first responder as it is now.
        @MainActor static var current: Focus {
            guard let responder = NSApp.keyWindow?.firstResponder else { return Focus() }
            let manager = responder.undoManager
            return Focus(
                responder: ObjectIdentifier(responder),
                isText: responder is NSText,
                hasInputContext: (responder as? NSView)?.inputContext != nil,
                undoTitle: manager?.undoMenuItemTitle ?? "Undo",
                redoTitle: manager?.redoMenuItemTitle ?? "Redo",
                canUndo: manager?.canUndo ?? false,
                canRedo: manager?.canRedo ?? false
            )
        }
    }

    private(set) var focus = Focus()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var responderObservation: NSKeyValueObservation?

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        ]
        for name in names {
            let becameKey = name == NSWindow.didBecomeKeyNotification
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if becameKey { self?.follow(NSApp.keyWindow) }
                    self?.refresh()
                }
            })
        }
        follow(NSApp?.keyWindow)
        refresh()
    }

    /// Reads the focus again, keeping the old value when nothing changed.
    private func refresh() {
        let now = Focus.current
        if now != focus { focus = now }
    }

    /// Follows the key window's first responder.
    private func follow(_ window: NSWindow?) {
        responderObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            // KVO notes come on the thread that changed it, which for AppKit's focus is main.
            Task { @MainActor in self?.refresh() }
        }
    }

    private var responder: NSResponder? { NSApp.keyWindow?.firstResponder }

    /// Whether the focused view is editing text: a field or text view, or a field in a page.
    func isEditingText(model: BrowserModel?) -> Bool {
        guard let responder else { return false }
        if responder is NSText { return true }
        guard let view = responder as? NSView, let model, model.isPageView(view) else { return false }
        return view.inputContext != nil
    }

    func route(undoing: Bool, model: BrowserModel?) -> Route {
        guard let model, !isEditingText(model: model) else { return .responder }
        let step = undoing ? model.organizingUndoName : model.organizingRedoName
        // A page not editing anything has nothing of its own to undo.
        return step != nil || isPage(model: model) ? .organizing : .responder
    }

    private func isPage(model: BrowserModel) -> Bool {
        (responder as? NSView).map(model.isPageView) ?? false
    }

    /// The menu item's title: "Undo Delete Folder", or the focused view's own ("Undo Typing").
    func title(undoing: Bool, model: BrowserModel?) -> String {
        _ = focus
        let plain = undoing ? "Undo" : "Redo"
        switch route(undoing: undoing, model: model) {
        case .organizing:
            let step = undoing ? model?.organizingUndoName : model?.organizingRedoName
            return step.map { "\(plain) \($0)" } ?? plain
        case .responder:
            guard !isEditingText(model: model) || responder is NSText, let manager = responder?.undoManager else { return plain }
            return undoing ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
        }
    }

    /// Whether the item can be chosen.
    func isEnabled(undoing: Bool, model: BrowserModel?) -> Bool {
        _ = focus
        switch route(undoing: undoing, model: model) {
        case .organizing:
            return (undoing ? model?.organizingUndoName : model?.organizingRedoName) != nil
        case .responder:
            // A page's field keeps its own undo, which AppKit can't see.
            if isEditingText(model: model), !(responder is NSText) { return true }
            guard let manager = responder?.undoManager else { return false }
            return undoing ? manager.canUndo : manager.canRedo
        }
    }

    /// Undoes or redoes, as ``route(undoing:model:)`` says.
    func perform(undoing: Bool, model: BrowserModel?) {
        switch route(undoing: undoing, model: model) {
        case .organizing:
            guard let model else { return }
            Task { undoing ? await model.undoOrganizing() : await model.redoOrganizing() }
        case .responder:
            NSApp.sendAction(Selector(undoing ? "undo:" : "redo:"), to: nil, from: nil)
        }
    }
}

extension BrowserModel {
    /// Whether `view` is, or is inside, one of the window's live pages.
    func isPageView(_ view: NSView) -> Bool {
        var ids = tabs.map(\.id) + favorites.map(\.id) + miniWindows.map(\.id)
        if let peek { ids.append(peek.id) }
        return ids.contains { id in
            guard let page = pool.livePage(for: id)?.view else { return false }
            return view === page || view.isDescendant(of: page)
        }
    }
}

/// Edit › Undo and Redo, in place of the standard ones, routed by ``EditUndoRouter``.
struct EditUndoCommands: View {
    let model: BrowserModel?
    private var router: EditUndoRouter { .shared }

    var body: some View {
        Button(router.title(undoing: true, model: model)) { router.perform(undoing: true, model: model) }
            .keyboardShortcut("z")
            .disabled(!router.isEnabled(undoing: true, model: model))
        Button(router.title(undoing: false, model: model)) { router.perform(undoing: false, model: model) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!router.isEnabled(undoing: false, model: model))
    }
}
#endif
