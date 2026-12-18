import AxoCore
import AxoWebTestSupport
import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import AxoUI
@testable import AxoWeb

/// Tabs' own names (#80): shown in place of the page's title until reset, while the page's
/// title keeps changing underneath.
@MainActor
struct TabNameTests {
    let engine = FakeEngine()
    let model: BrowserModel
    var announcements: [String] { recorder.messages }
    private let recorder = Recorder()

    @MainActor final class Recorder { var messages: [String] = [] }

    init() async throws {
        let pool = WebViewPool(engine: engine)
        pool.reportsScreenTimeUsage = false
        model = BrowserModel(store: try TabStore.makeInMemory(), pool: pool)
        let recorder = recorder
        model.announce = { recorder.messages.append($0) }
        model.noticeSleep = { _ in }
        await model.start()
    }

    private func open(_ path: String, title: String) async throws -> AxoCore.Tab.ID {
        let url = URL(string: "https://example.com/\(path)")!
        await model.openTab(url: url)
        let id = try #require(model.selectedTabID)
        (model.pool.livePage(for: id) as? FakePage)?.navigate(to: url, title: title)
        try await waitUntil { model.tabs.first { $0.id == id }?.title == title }
        return id
    }

    private func tab(_ id: AxoCore.Tab.ID) throws -> AxoCore.Tab {
        try #require(model.tabs.first { $0.id == id })
    }

    @Test func aNameReplacesThePagesTitleUntilItsReset() async throws {
        let id = try await open("mail", title: "Inbox (3)")

        await model.renameTab(id, to: "Mail")
        #expect(TabRow.displayTitle(for: try tab(id)) == "Mail")
        #expect(TabRow.pageTitleHint(for: try tab(id)) == "Page title: Inbox (3)", "VoiceOver still hears the page's title")
        #expect(announcements.last == "Renamed Inbox (3) to Mail")

        (model.pool.livePage(for: id) as? FakePage)?.navigate(to: URL(string: "https://example.com/mail")!, title: "Inbox (4)")
        try await waitUntil { (try? tab(id).title) == "Inbox (4)" }
        #expect(TabRow.displayTitle(for: try tab(id)) == "Mail", "The page's title changes under the name")

        await model.renameTab(id, to: nil)
        #expect(TabRow.displayTitle(for: try tab(id)) == "Inbox (4)")
        #expect(TabRow.pageTitleHint(for: try tab(id)) == nil)
        #expect(announcements.last == "Name reset to Inbox (4)")
    }

    @Test func pinnedAndUnpinnedTabsCanBeNamed() async throws {
        let pinned = try await open("docs", title: "Docs")
        await model.setPinned(true, tabID: pinned)
        let unpinned = try await open("wiki", title: "Wiki")

        await model.renameTab(pinned, to: "Notes")
        await model.renameTab(unpinned, to: "Reference")
        #expect(try tab(pinned).customTitle == "Notes")
        #expect(try tab(unpinned).customTitle == "Reference")

        await model.setPinned(false, tabID: pinned)
        #expect(try tab(pinned).customTitle == "Notes", "Unpinning keeps its name")
    }

    @Test func theCommandBarFindsATabByEitherTitle() async throws {
        let id = try await open("mail", title: "Inbox")
        _ = try await open("news", title: "Headlines")
        await model.renameTab(id, to: "Correspondence")
        for query in ["Correspondence", "Inbox"] {
            model.showCommandBar()
            model.setCommandQuery(query)
            try await waitUntil {
                model.commandResults.contains { if case .tab(let tab) = $0 { tab.id == id } else { false } }
            }
            model.hideCommandBar()
        }
    }

    @Test func renamingToTheSameNameSaysNothing() async throws {
        let id = try await open("mail", title: "Inbox")
        await model.renameTab(id, to: "Mail")
        let count = recorder.messages.count
        await model.renameTab(id, to: "Mail")
        #expect(recorder.messages.count == count)
    }

    @Test func aDuplicateKeepsTheName() async throws {
        let id = try await open("mail", title: "Inbox")
        await model.renameTab(id, to: "Mail")
        await model.duplicateTab(id)
        let copy = try #require(model.selectedTabID)
        #expect(copy != id)
        try await waitUntil { model.tabs.first { $0.id == copy }?.customTitle == "Mail" }
    }

    @Test func theHoverCardShowsTheName() async throws {
        let id = try await open("mail", title: "Inbox")
        await model.renameTab(id, to: "Mail")
        model.tabPreviewDelay = .milliseconds(10)
        model.beginTabPreview([id], anchor: .zero, edge: .trailing)
        try await waitUntil { model.tabPreview?.pages.first?.title == "Mail" }
    }

    @Test func renamingIsInTheRowWhenASidebarShowsAndASheetOtherwise() async throws {
        let id = try await open("mail", title: "Inbox")
        model.isDockedSidebarShown = false
        model.beginRenaming(id)
        #expect(model.namingRequest == .renameTab(id), "Tabs at the top or a hidden sidebar: a sheet")
        #expect(model.renamingTabID == nil)
        model.namingRequest = nil

        model.isDockedSidebarShown = true
        model.beginRenaming(id)
        #expect(model.renamingTabID == id && model.namingRequest == nil)
        await model.endRenaming(id, saving: "Mail")
        #expect(model.renamingTabID == nil)
        try await waitUntil { model.tabs.first { $0.id == id }?.customTitle == "Mail" }
    }

    @Test func escapeLeavesTheNameAndAClosedTabSavesNothing() async throws {
        let id = try await open("mail", title: "Inbox")
        model.isDockedSidebarShown = true
        model.beginRenaming(id)
        await model.endRenaming(id, saving: nil)
        #expect(model.renamingTabID == nil)
        #expect(model.tabs.first { $0.id == id }?.customTitle == nil)

        model.beginRenaming(id)
        await model.closeTab(id, byPerson: false)
        await model.endRenaming(id, saving: "Mail")
        #expect(model.renamingTabID == nil)
        await model.endRenaming(id, saving: "Again")
    }

    @Test func foldersRenameInTheirRowLikeTabs() async throws {
        await model.createFolder(named: "Work", parent: nil, moving: nil)
        try await waitUntil { model.folders.count == 1 }
        let folder = try #require(model.folders.first)

        model.isDockedSidebarShown = false
        model.beginRenamingFolder(folder.id)
        #expect(model.namingRequest == .renameFolder(folder), "No sidebar on screen: a sheet")
        model.namingRequest = nil

        model.isDockedSidebarShown = true
        model.beginRenamingFolder(folder.id)
        #expect(model.renamingFolderID == folder.id && model.namingRequest == nil)
        await model.endRenamingFolder(folder.id, saving: "   ")
        #expect(model.renamingFolderID == nil)
        #expect(model.folders.first?.name == "Work", "An empty name keeps the old one")

        model.beginRenamingFolder(folder.id)
        await model.endRenamingFolder(folder.id, saving: nil)
        #expect(model.folders.first?.name == "Work", "Esc keeps it")

        model.beginRenamingFolder(folder.id)
        await model.endRenamingFolder(folder.id, saving: "Projects")
        try await waitUntil { model.folders.first?.name == "Projects" }
    }

    #if os(macOS)
    /// The inline name field types on the row's own fill: neither the field nor AppKit's field
    /// editor draws a box over it.
    @Test func theInlineFieldDrawsNoBox() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(string: "Docs")
        field.drawsBackground = true
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.drawsBackground = true
        InlineFieldFocus.FocusView.blend(field)
        #expect(!field.drawsBackground)
        #expect(!editor.drawsBackground)
        #expect(field.focusRingType == .none)
    }
    #endif
}
