import SwiftUI

// Mac only; iPhone and iPad have their own chrome.
#if os(macOS)
/// The bar at the top of the Settings window's card, styled as the page's control bar is
/// (``ControlBar``): the pane's title in a glass capsule where the address would be, and the
/// pane's own buttons as glass circles after it. Like the control bar, it stands in for the
/// window's toolbar, so dragging it moves the window and a double click zooms it.
struct SettingsHeader<Buttons: View>: ViewModifier {
    /// The pane the bar is for.
    let pane: SettingsPane
    /// The pane's buttons, at the bar's end.
    @ViewBuilder let buttons: Buttons

    func body(content: Content) -> some View {
        // Stacked rather than an inset, so what scrolls is cut at the bar's bottom.
        VStack(spacing: 0) {
            bar
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var bar: some View {
        GlassEffectContainer {
            HStack(spacing: SidebarTopRow.spacing) {
                Text(pane.title)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: ControlBar.addressMaxWidth)
                    .frame(height: SidebarGlassButtonStyle.side)
                    .glassEffect(.regular, in: .capsule)
                    // Only a title: the window still moves from here.
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settingsTitle")
                    .frame(maxWidth: .infinity)
                buttons
                    .modifier(SidebarGlassButtonStyle())
            }
            .padding(.horizontal, ControlBar.horizontalPadding)
        }
        .frame(height: ControlBar.height)
        .background { WindowDragArea() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settingsHeader")
    }
}

/// The Settings sidebar's top: the window's controls, which hide with its toolbar, where the
/// browser window's sidebar has them. Its empty space moves the window.
struct SettingsWindowControls: View {
    var body: some View {
        WindowControls()
            .frame(width: WindowControls.size.width, height: WindowControls.size.height)
            .padding(.leading, WindowControls.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: SidebarTopRow.height)
            // Short of the search field, which starts a point above the row's end.
            .background { WindowDragArea().padding(.bottom, 4) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settingsWindowControls")
            // Over the list: accessibility finds what's at a point by priority, not by what's on top.
            .accessibilitySortPriority(1)
    }
}

/// Empty space that moves its window, and zooms it on a double click, as a title bar does.
private struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
            .allowsWindowActivationEvents(true)
            .accessibilityHidden(true)
    }
}
#endif
