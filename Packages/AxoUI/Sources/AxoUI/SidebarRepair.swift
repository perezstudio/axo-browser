// Mac only: iPhone and iPad have no split view of AppKit's.
#if os(macOS)
import AppKit
import SwiftUI

/// Sits behind the docked sidebar and shows it again when AppKit leaves it hidden.
///
/// When the sidebar is hidden and shown while a change before it is still settling (SwiftUI
/// follows AppKit's toggle late and can toggle the split view once more), macOS 27.0 can end up
/// with a sidebar item that says it's shown (`isCollapsed` is false) while the view around the
/// sidebar stays `isHidden`: the page fills the window, no sidebar draws, and since everything
/// says it's shown, the floating sidebar doesn't come in either. Hiding and showing it puts that
/// right, so this does both, in one turn and without animation, whenever that state lasts.
struct SidebarRepair: NSViewRepresentable {
    func makeNSView(context: Context) -> RepairView { RepairView() }
    func updateNSView(_ view: RepairView, context: Context) {}

    final class RepairView: NSView {
        /// Longer than AppKit takes to hide or show the sidebar, which pass through this state.
        static let settlingTime = Duration.milliseconds(600)
        /// How many times it tries before the sidebar is on screen again, so a sidebar that can't be shown isn't toggled forever.
        static let attempts = 3

        private var observation: NSKeyValueObservation?
        private weak var item: NSSplitViewItem?
        private var check: Task<Void, Never>?
        /// The tries since the sidebar was last seen on screen, kept across checks: a late change
        /// after a try starts a new check, which must not start the count over.
        private var tries = 0
        /// While it hides and shows the item itself.
        private var isShowingAgain = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            check?.cancel()
            observation = nil
            item = nil
            guard window != nil else { return }
            item = SidebarCollapseObserver.ObserverView.splitController(above: self)?
                .splitViewItems.first { $0.behavior == .sidebar }
            follow()
        }

        /// Follows the item: when it's shown again, its view may never follow.
        private func follow() {
            observation = item?.observe(\.isCollapsed) { [weak self] _, _ in
                Task { @MainActor in self?.checkOnceSettled() }
            }
        }

        /// The sidebar, or a view around it, was hidden: as it collapses, or after it was shown.
        override func viewDidHide() {
            super.viewDidHide()
            if !isShowingAgain { checkOnceSettled() }
        }

        /// Whether the split view says the sidebar is shown while its view is hidden.
        private var isLeftHidden: Bool {
            guard let item, window != nil else { return false }
            return !item.isCollapsed && item.viewController.view.isHiddenOrHasHiddenAncestor
        }

        private func checkOnceSettled() {
            check?.cancel()
            check = Task { [weak self] in
                while true {
                    try? await Task.sleep(for: Self.settlingTime)
                    guard !Task.isCancelled, let self, let item = self.item else { return }
                    guard self.isLeftHidden else {
                        // On screen again; collapsed (hidden on purpose, or by a late change that
                        // followed a try) doesn't start the tries over.
                        if !item.isCollapsed { self.tries = 0 }
                        return
                    }
                    guard self.tries < Self.attempts else { return }
                    self.tries += 1
                    self.show(item)
                }
            }
        }

        /// Hides and shows the sidebar's item in one turn, so nothing draws in between. Its own
        /// changes don't count as someone else's, which would start the attempts over.
        private func show(_ item: NSSplitViewItem) {
            observation = nil
            isShowingAgain = true
            item.isCollapsed = true
            item.isCollapsed = false
            isShowingAgain = false
            follow()
        }
    }
}
#endif
