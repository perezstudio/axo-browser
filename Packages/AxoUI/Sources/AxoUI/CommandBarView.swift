import AxoCore
import SwiftUI

#if os(iOS)
/// The command bar on iPhone and iPad (the Mac's is a panel, ``CommandPanel``): type to open a
/// page, search, switch tabs, find history, or run an action. ↑ and ↓ move the highlight, Return
/// runs it, Esc closes.
struct CommandBarView: View {
    let model: BrowserModel
    /// Whether it rises from the bottom (the iPhone's bar at the bottom, #182): the field nearest
    /// the thumb and the keyboard, results above it, nearest first.
    var risesFromBottom = false
    /// The rows' height, so the list is only as tall as its rows (up to a limit).
    @State private var rowsHeight: CGFloat = 0

    var body: some View {
        ZStack(alignment: risesFromBottom ? .bottom : .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { model.hideCommandBar() }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                if risesFromBottom { results(reversed: true); if !model.commandResults.isEmpty { Divider() } }
                HStack(spacing: 10) {
                    Image(axoSymbol: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    CommandField(model: model, placeholder: model.pendingSplitAnchor == nil
                                 ? "Search, enter an address, or run a command" : "Choose a tab or enter an address to show in split view")
                        .font(.title3)
                    // iOS has no Esc: × closes it.
                    Button("Cancel", axoSymbol: "xmark.circle.fill") { model.hideCommandBar() }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("commandCancelButton")
                }
                .padding(14)

                if !risesFromBottom {
                    if !model.commandResults.isEmpty { Divider() }
                    results(reversed: false)
                }
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 16)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
            .padding(.top, risesFromBottom ? 0 : 90)
            .padding(.bottom, risesFromBottom ? 8 : 0)
            .padding(.horizontal, risesFromBottom ? 12 : 0)
            .transition(risesFromBottom ? .move(edge: .bottom).combined(with: .opacity) : .opacity)
            .accessibilityElement(children: .contain)
            // VoiceOver stays in the bar while it's open, like a sheet.
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Command Bar")
            .accessibilityIdentifier("commandBar")
        }
    }

    /// The results, nearest the field first: top down under it, or bottom up above it.
    @ViewBuilder
    private func results(reversed: Bool) -> some View {
        if !model.commandResults.isEmpty {
            let rows = Array(model.commandResults.enumerated())
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        // By result, not position, so a row keeps its identity as rows arrive.
                        ForEach(reversed ? rows.reversed() : rows, id: \.element.id) { index, result in
                            CommandRow(model: model, result: result, isSelected: index == model.commandSelection)
                                .id(result.id)
                                .onTapGesture { Task { await model.runCommand(at: index) } }
                                .accessibilityAction { Task { await model.runCommand(at: index) } }
                        }
                    }
                    .padding(6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                }
                .defaultScrollAnchor(reversed ? .bottom : .top)
                // Shorter above the keyboard, so a small iPhone never runs them under the top.
                .frame(height: min(rowsHeight, reversed ? 240 : 380))
                .onChange(of: model.commandSelection) {
                    guard model.commandResults.indices.contains(model.commandSelection) else { return }
                    proxy.scrollTo(model.commandResults[model.commandSelection].id)
                }
            }
        }
    }
}

#endif

/// The command bar's field, which takes the keyboard as it appears: ↑ and ↓ move the highlight,
/// Return runs it, Esc closes.
struct CommandField: View {
    let model: BrowserModel
    let placeholder: String
    @FocusState private var isFocused: Bool
    /// The field's selection, so an address being edited starts selected and typing replaces it.
    @State private var selection: TextSelection?

    var body: some View {
        TextField(placeholder, text: Binding(
            get: { model.commandQuery },
            set: { model.setCommandQuery($0) }
        ), selection: $selection)
        .textFieldStyle(.plain)
        .focused($isFocused)
        .autocorrectionDisabled()
        .accessibilityLabel("Command bar")
        .accessibilityHint("Search, enter an address, or run a command. Use the up and down arrow keys to choose a result.")
        .accessibilityIdentifier("commandField")
        .onSubmit { Task { await model.runCommand() } }
        .onExitCommandIfAvailable { model.hideCommandBar() }
        .onKeyPress(.downArrow) { model.moveCommandSelection(by: 1); return .handled }
        .onKeyPress(.upArrow) { model.moveCommandSelection(by: -1); return .handled }
        .defaultFocus($isFocused, true)
        // Something else can hold focus when the bar appears; take it once the field is on screen.
        .task {
            isFocused = true
            selectAllIfEditingAddress()
        }
        .onChange(of: model.commandQuerySelectionRequest) { selectAllIfEditingAddress() }
    }

    /// Selects the whole address being edited, a turn later, once the field holds it and focus.
    private func selectAllIfEditingAddress() {
        guard model.commandBarEditedTabID != nil else { return }
        Task {
            let query = model.commandQuery
            selection = TextSelection(range: query.startIndex..<query.endIndex)
        }
    }
}

/// One command bar row: an icon, a title, a detail line, and what Return will do (left out
/// where there's no room, as in the sidebar's suggestions).
struct CommandRow: View {
    let model: BrowserModel
    let result: CommandResult
    let isSelected: Bool
    var showsHint = true

    var body: some View {
        HStack(spacing: 10) {
            CommandResultIcon(model: model, result: result)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).lineLimit(1)
                if let detail = result.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if showsHint {
                Text(result.hint)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .secondary : .tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // A soft tint keeps text readable with both the Raspberry and the lighter dark-mode accent.
        .background(isSelected ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("commandResult")
    }
}

/// What a result is, as an icon: an open tab's is its site's.
struct CommandResultIcon: View {
    let model: BrowserModel
    let result: CommandResult
    var side: CGFloat = 20

    var body: some View {
        switch result {
        case .open(_, let isSearch, _):
            Image(axoSymbol: isSearch ? "magnifyingglass" : "globe")
        case .tab(let tab):
            if let favicon = model.favicon(for: tab) {
                SiteIcon(image: favicon, side: side)
            } else {
                Image(axoSymbol: tab.isPinned ? "pin" : "macwindow")
            }
        case .action(let action):
            Image(axoSymbol: action.systemImage)
        case .history:
            Image(axoSymbol: "clock")
        case .menuCommand:
            Image(axoSymbol: "filemenu.and.selection")
        case .suggestion:
            Image(axoSymbol: "magnifyingglass")
        }
    }
}

extension CommandResult {
    /// More about the result, beside its title: a tab's site, a page's address, or an item's menu.
    var detail: String? {
        switch self {
        case .open: nil
        case .tab(let tab): tab.url.host() ?? tab.url.absoluteString
        case .action: nil
        case .history(let item): item.url.absoluteString
        case .menuCommand(let command): [command.menuName, command.shortcut].filter { !$0.isEmpty }.joined(separator: ", ")
        case .suggestion: nil
        }
    }
}
