import AxoCore
import SwiftUI

// The Mac sidebar's footer; iPhone and iPad switch Spaces from a menu.
#if os(macOS)
/// The sidebar's footer: the Library on the left (Settings, with the navigation bar above the
/// page, until #170 moves it there too), a dot for each Space in a glass capsule in the middle,
/// and New Space on the right.
struct SpaceSwitcher: View {
    @Bindable var model: BrowserModel
    @AppStorage(NavigationBarPlacement.storageKey) private var navigationBarPlacement = NavigationBarPlacement.sidebar

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                if navigationBarPlacement == .sidebar {
                    // In Settings' place, which stays in the Axo menu (⌘,), as on the board (#67).
                    LibraryButton(model: model)
                } else {
                    SettingsLink {
                        Label("Settings", axoSymbol: "gearshape")
                    }
                    .modifier(SidebarGlassButtonStyle())
                    .help("Settings")
                    .accessibilityIdentifier("settingsButton")
                }

                Spacer(minLength: 0)
                SpaceDots(model: model)
                Spacer(minLength: 0)

                Button("New Space", axoSymbol: "plus") { model.isCreatingSpace = true }
                    .modifier(SidebarGlassButtonStyle())
                    .help("New Space")
                    .accessibilityIdentifier("newSpaceButton")
            }
        }
        // The toolbar's buttons are centered 26 pt from the window's top on macOS 27 (their
        // 36 pt glass in a 52 pt slot); 8 pt here centers the footer's 26 pt from the bottom
        // and leading edges. `testSidebarFooterMatchesTheToolbar` checks the centers.
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
        .accessibilityIdentifier("spaceSwitcher")
        .modifier(SpaceSheets(model: model))
    }
}

/// The footer's round glass buttons, sized like the window toolbar's (#135): an extra large
/// glass circle around a 15 pt icon is 36 pt, the toolbar's glass on macOS 27 (measured from
/// window screenshots; accessibility reports only the toolbar item's 52 pt slot).
/// `testSidebarFooterMatchesTheToolbar` checks the footer is 36 pt and the slot still 52 pt.
/// It can't see the toolbar's glass itself, so check the screenshots it attaches when macOS
/// changes the toolbar.
struct SidebarGlassButtonStyle: ViewModifier {
    /// The glass circle's side.
    static let side: CGFloat = 36

    func body(content: Content) -> some View {
        content
            .labelStyle(SidebarGlassLabelStyle())
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
    }
}

/// Only the icon, in a square of one size for every symbol: the glass circle sizes itself from
/// its content, and a plus is smaller than a gear, which left New Space a few points smaller
/// than Settings. The title stays, as `.iconOnly` keeps it, so VoiceOver still names the button.
struct SidebarGlassLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .frame(width: Self.iconSide, height: Self.iconSide)
        }
        .labelStyle(.iconOnly)
    }

    /// The square each footer icon sits in.
    static let iconSide: CGFloat = 15
}

/// A dot for each Space in a glass capsule, the current one filled. Many Spaces scroll. The
/// capsule is as tall as the footer's buttons: each dot's target is ``SpaceDot/height`` tall,
/// plus the capsule's padding.
private struct SpaceDots: View {
    let model: BrowserModel
    /// The Space a dragged row is over (#78), whose dot grows and names it. Any text dragged
    /// over another of the profile's Spaces counts (a drag's payload can't be read until it
    /// drops), so a folder or a favorite grows the dot too, and its drop is refused.
    @State private var dropTargetID: Space.ID?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            dots
            ScrollView(.horizontal) { dots }
                .scrollIndicators(.never)
                // A dragged row's Space name (#78) shows above the dots, outside the scroll view.
                .scrollClipDisabled()
                // As tall as the dots, so the capsule is the buttons' height either way.
                .frame(height: SpaceDot.height)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, (Self.buttonHeight - SpaceDot.height) / 2)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Space list")
        .accessibilityIdentifier("spaceDots")
        // The theme editor (#137) hangs from the Space dots, beside the sidebar it changes.
        .popover(isPresented: Binding(
            get: { model.themeEditing.map { $0.isOpen && $0.placement == .sidebar } ?? false },
            // Clicking outside keeps what the window shows, as other Mac popovers do; Esc and
            // Cancel restore the old theme first.
            // Only this popover's own closing: another editor replacing it isn't a Done.
            set: { if !$0, model.themeEditing?.placement == .sidebar { model.closeThemeEditor(save: true) } }
        ), arrowEdge: .top) {
            SpaceThemeEditor(model: model)
                // The popover follows the window's appearance; the sidebar has the theme's.
                .windowAppearance()
        }
    }

    /// The footer's buttons' height (``SidebarGlassButtonStyle``), which the capsule matches.
    static let buttonHeight: CGFloat = 36

    /// The sidebar's tone, whose backdrops the dots stand out from.
    @Environment(\.surfaceTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    /// A Space's dot color: its theme's first color (the editor's draft while it's being edited,
    /// so the dot changes with it), adjusted as little as it takes to show on the sidebar behind
    /// it (``ThemeColor/marker(on:minimumContrast:)``), so a theme's dot still shows on its own
    /// theme; a Space without a theme keeps its palette color, if any.
    private func dotColor(for space: Space) -> Color? {
        guard let first = model.sidebarTheme(of: space)?.colors.first else { return space.spaceColor?.color }
        let backdrops = (tone ?? SurfaceTone(theme: nil, systemIsDark: colorScheme == .dark)).backdrops
        return Color(themeColor: first.marker(on: backdrops))
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                SpaceDot(space: space, color: dotColor(for: space), index: index, isSelected: space.id == model.space?.id,
                         isDropTarget: dropTargetID == space.id) {
                    Task { await model.selectSpace(space.id) }
                }
                // A tab row dropped on another of the profile's Spaces moves there (#78).
                .dropDestination(for: String.self) { items, _ in
                    guard let id = model.tabToMove(droppedAs: items, to: space.id) else { return false }
                    // A chosen row brings the other chosen rows along (#79).
                    if model.draggedRows([.tab(id)]).count > 1 {
                        Task { await model.moveSelectedTabs(toSpace: space.id) }
                    } else {
                        Task { await model.moveTab(id, toSpace: space.id) }
                    }
                    return true
                } isTargeted: { isTargeted in
                    withAnimation(.snappy(duration: 0.2)) {
                        if isTargeted, model.spacesToMoveTabsTo.contains(where: { $0.id == space.id }) {
                            dropTargetID = space.id
                        } else if dropTargetID == space.id {
                            dropTargetID = nil
                        }
                    }
                }
                .contextMenu {
                    Button("Rename…") { model.spaceToRename = space }
                    Button("Edit Theme…") { model.beginEditingTheme(for: space.id, in: .sidebar) }
                    Button("Delete Space…", role: .destructive) { model.spaceToDelete = space }
                        .disabled(model.spaces.count < 2)
                }
            }
        }
    }
}

/// One Space in the switcher: a dot, larger and filled when it's the current Space.
private struct SpaceDot: View {
    let space: Space
    /// The Space's color, from its theme or palette color (``SpaceDots``), if it has one.
    let color: Color?
    let index: Int
    let isSelected: Bool
    /// Whether a dragged row is over it (#78): the dot grows and names the Space.
    var isDropTarget = false
    let action: () -> Void
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    /// The height of a dot's click target.
    static let height: CGFloat = 28

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: dotSize, height: dotSize)
                // Not only color: a ring marks the current Space when the person asks for it.
                .overlay {
                    if isSelected && differentiateWithoutColor {
                        Circle().strokeBorder(.primary, lineWidth: 1.5).padding(-3)
                    }
                }
                .frame(width: 18, height: Self.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if isDropTarget {
                Text(space.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassEffect(.regular, in: .capsule)
                    .offset(y: -Self.height)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
                    .accessibilityHidden(true)
            }
        }
        .help(index < 9 ? "\(space.name) (⌃\(index + 1))" : space.name)
        .accessibilityLabel(space.name)
        .accessibilityHint(index < 9 ? "Control-\(index + 1)" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("spaceButton")
    }

    private var dotSize: CGFloat { isDropTarget ? 14 : isSelected ? 8 : 6 }

    /// The Space's color when it has one, at full strength for every Space, since fading it
    /// would undo the 3:1 its color is mixed to reach (the current Space's dot is larger
    /// instead); otherwise the primary color.
    private var fill: AnyShapeStyle {
        if let color {
            return AnyShapeStyle(color)
        }
        return isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
    }
}
#endif

// The New Space and New Profile sheets belong to the Mac's chrome (Settings and the footer).
#if os(macOS)
/// A new Space (#176): its name, icon, and theme, and the profile it uses: the shown Space's by
/// default, another one, or a new one, which has its own cookies, logins, and website data.
struct NewSpaceSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var icon: String?
    @State private var theme: SpaceTheme?
    @State private var profiles: [Profile] = []
    @State private var profileChoice: ProfileChoice = .current
    @State private var profileName = ""
    @FocusState private var isNameFocused: Bool

    /// The profile the Space will use.
    enum ProfileChoice: Hashable {
        /// The shown Space's.
        case current
        case existing(Profile.ID)
        case new
    }

    /// The icons offered for a new Space.
    static let icons = ["house", "briefcase", "book", "sparkles", "leaf", "gamecontroller", "cart", "graduationcap"]
    /// Each icon's name, for VoiceOver and tooltips.
    static let iconNames = ["house": "House", "briefcase": "Briefcase", "book": "Book", "sparkles": "Sparkles", "leaf": "Leaf",
                            "gamecontroller": "Game Controller", "cart": "Cart", "graduationcap": "Graduation Cap"]

    var body: some View {
        Form {
            // Sheets don't show their navigation title, so the sheet names itself.
            Text("New Space")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Name", text: $name, prompt: Text("Work"))
                .focused($isNameFocused)
                .accessibilityIdentifier("spaceNameField")
            LabeledContent("Icon") {
                HStack(spacing: 6) {
                    ForEach(Self.icons, id: \.self) { symbol in
                        Button { icon = icon == symbol ? nil : symbol } label: {
                            Image(axoSymbol: symbol)
                                .frame(width: 26, height: 26)
                                .background(icon == symbol ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                                .contentShape(.rect(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help(Self.iconNames[symbol] ?? symbol)
                        .accessibilityLabel(Self.iconNames[symbol] ?? symbol)
                        .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                        .accessibilityIdentifier("spaceIcon-\(symbol)")
                    }
                }
            }
            LabeledContent("Theme") {
                ThemePresetGrid(selection: theme) { theme = $0 }
            }
            // Radio buttons: a profile list is short, and a menu picker in this sheet reported
            // no accessibility action, which the audit fails on.
            Picker("Profile", selection: $profileChoice) {
                Text(currentProfileName.map { "\($0) (this Space's)" } ?? "This Space's").tag(ProfileChoice.current)
                ForEach(profiles.filter { $0.id != model.space?.profileID }) { profile in
                    Text(profile.name).tag(ProfileChoice.existing(profile.id))
                }
                Text("New Profile").tag(ProfileChoice.new)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("spaceProfilePicker")
            if profileChoice == .new {
                TextField("Profile name", text: $profileName, prompt: Text(trimmedName.isEmpty ? "Work" : trimmedName))
                    .accessibilityIdentifier("newProfileNameField")
            }
            Text(profileChoice == .new
                ? "A new profile has its own cookies, logins, history, extensions, and favorites, so it starts signed out of every site."
                : "Spaces on the same profile share logins, history, extensions, and favorites.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .defaultFocus($isNameFocused, true)
        .task { profiles = await model.profiles() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { create() }
                    .disabled(trimmedName.isEmpty)
                    .accessibilityIdentifier("createSpaceButton")
            }
        }
        .navigationTitle("New Space")
    }

    private var currentProfileName: String? {
        profiles.first { $0.id == model.space?.profileID }?.name
    }

    private var trimmedName: String { name.trimmed }

    private func create() {
        let spaceName = trimmedName
        let newProfile = profileChoice == .new ? (profileName.trimmed.isEmpty ? spaceName : profileName.trimmed) : nil
        let chosen: Profile.ID? = if case .existing(let id) = profileChoice { id } else { nil }
        let icon = icon, theme = theme
        dismiss()
        Task { await model.createSpace(name: spaceName, newProfileName: newProfile, profileID: chosen, icon: icon, theme: theme) }
    }
}

/// A new profile and its first Space (#176), from Settings › Profiles. A profile keeps its own
/// cookies, logins, history, extensions, and favorites.
struct NewProfileSheet: View {
    let model: BrowserModel
    /// Called with the new profile.
    let onCreate: (Profile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var spaceName = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        Form {
            Text("New Profile")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Name", text: $name, prompt: Text("Work"))
                .focused($isNameFocused)
                .accessibilityIdentifier("settingsNewProfileName")
            TextField("First Space", text: $spaceName, prompt: Text(name.trimmed.isEmpty ? "Work" : name.trimmed))
                .accessibilityIdentifier("profileFirstSpaceField")
            Text("A profile keeps its own cookies, logins, history, extensions, and favorites, so it starts signed out of every site.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .defaultFocus($isNameFocused, true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    let profileName = name.trimmed
                    let firstSpace = spaceName.trimmed.isEmpty ? profileName : spaceName.trimmed
                    dismiss()
                    Task {
                        if let profile = await model.addProfile(named: profileName, firstSpaceName: firstSpace) { onCreate(profile) }
                    }
                }
                .disabled(name.trimmed.isEmpty)
                .accessibilityIdentifier("createProfileButton")
            }
        }
        .navigationTitle("New Profile")
    }
}

#endif

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
