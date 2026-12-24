import AxoPersistence
import Foundation
import GRDB
import Testing
@testable import AxoCore

struct HistoryStoreTests {
    let store: TabStore
    let history: HistoryStore
    let profileID: Profile.ID

    init() async throws {
        store = try TabStore.makeInMemory()
        profileID = try await store.bootstrap().profileID
        history = store.history
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    @Test func visitsAreCountedAndTitlesKept() async throws {
        let page = url("https://swift.org/documentation")
        try await history.recordVisit(to: page, title: "Swift Documentation", profileID: profileID)
        try await history.recordVisit(to: page, title: "", profileID: profileID)

        let item = try #require(try await history.recent(profileID: profileID).first)
        #expect(item.visitCount == 2)
        #expect(item.title == "Swift Documentation", "An empty title doesn't replace a known one")

        try await history.updateTitle("The Swift Book", for: page, profileID: profileID)
        #expect(try await history.recent(profileID: profileID).first?.title == "The Swift Book")
    }

    @Test func importedHistoryMergesWithExistingPages() async throws {
        let known = url("https://swift.org")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let recent = Date(timeIntervalSince1970: 1_800_000_000)
        try await history.recordVisit(to: known, title: "", profileID: profileID, at: recent)

        let imported = try await history.importItems([
            HistoryItem(profileID: UUID(), url: known, title: "Swift", visitCount: 5, lastVisitedAt: old),
            HistoryItem(profileID: UUID(), url: url("https://webkit.org"), title: "WebKit", visitCount: 2, lastVisitedAt: old),
            HistoryItem(profileID: UUID(), url: url("chrome://settings"), title: "Settings", visitCount: 9, lastVisitedAt: old),
        ], profileID: profileID)

        #expect(imported == 2, "Only web pages are imported")
        let items = try await history.recent(profileID: profileID)
        #expect(items.map(\.url) == [known, url("https://webkit.org")])
        #expect(items[0].visitCount == 6 && items[0].lastVisitedAt == recent, "Visits add up and the later time wins")
        #expect(items[0].title == "Swift", "An imported title fills in a missing one")
        #expect(items[1].profileID == profileID)
        #expect(try await history.search("webkit", profileID: profileID).count == 1, "Imported pages are searchable")
    }

    @Test(arguments: ["about:blank", "data:text/html,hi", "file:///tmp/page.html"])
    func onlyWebPagesAreRecorded(address: String) async throws {
        try await history.recordVisit(to: url(address), title: "x", profileID: profileID)
        #expect(try await history.recent(profileID: profileID).isEmpty)
    }

    @Test func searchMatchesWordPrefixesInTitlesAndURLs() async throws {
        try await history.recordVisit(to: url("https://developer.apple.com/documentation/webkit"), title: "WebKit", profileID: profileID)
        try await history.recordVisit(to: url("https://github.com/groue/GRDB.swift"), title: "GRDB on GitHub", profileID: profileID)

        #expect(try await history.search("webk", profileID: profileID).map(\.title) == ["WebKit"])
        #expect(try await history.search("groue", profileID: profileID).map(\.title) == ["GRDB on GitHub"], "URLs are searched too")
        #expect(try await history.search("apple docum", profileID: profileID).map(\.title) == ["WebKit"], "Every word must match")
        #expect(try await history.search("nothing", profileID: profileID).isEmpty)
        #expect(try await history.search("   ", profileID: profileID).isEmpty)
        // Quotes and other FTS syntax in what people type must not throw.
        _ = try await history.search("\"unbalanced (paren OR", profileID: profileID)
    }

    @Test func frequentAndRecentPagesRankHigher() async throws {
        let now = Date()
        let old = now.addingTimeInterval(-60 * 86_400)
        try await history.recordVisit(to: url("https://news.example.com/rarely"), title: "News archive", profileID: profileID, at: old)
        for _ in 0..<5 {
            try await history.recordVisit(to: url("https://news.example.com/daily"), title: "News today", profileID: profileID, at: now)
        }

        #expect(try await history.search("news", profileID: profileID, now: now).map(\.title) == ["News today", "News archive"])
    }

    @Test func profilesKeepSeparateHistory() async throws {
        let other = try await store.createProfile(name: "Work")
        try await history.recordVisit(to: url("https://bank.example.com"), title: "Bank", profileID: profileID)

        #expect(try await history.search("bank", profileID: other.id).isEmpty)
        try await history.clear(profileID: profileID)
        #expect(try await history.search("bank", profileID: profileID).isEmpty)
    }

    @Test func pagesAreDeletedPerProfile() async throws {
        let other = try await store.createProfile(name: "Work").id
        for page in ["https://a.example/", "https://b.example/", "https://c.example/"] {
            try await history.recordVisit(to: url(page), title: "", profileID: profileID)
        }
        try await history.recordVisit(to: url("https://a.example/"), title: "", profileID: other)

        try await history.delete([url("https://a.example/"), url("https://c.example/")], profileID: profileID)
        #expect(try await history.recent(profileID: profileID).map(\.url) == [url("https://b.example/")])
        #expect(try await history.recent(profileID: other).count == 1, "Other profiles keep theirs")

        try await history.clear(profileID: profileID)
        #expect(try await history.recent(profileID: profileID).isEmpty)
        #expect(try await history.recent(profileID: other).count == 1)
    }

    @Test func deletingByRangeKeepsPagesVisitedOutsideIt() async throws {
        let now = Date()
        try await history.recordVisit(to: url("https://old.example/"), title: "", profileID: profileID, at: now.addingTimeInterval(-86_400 * 30))
        try await history.recordVisit(to: url("https://new.example/"), title: "", profileID: profileID, at: now)
        try await history.delete(
            [url("https://old.example/"), url("https://new.example/")],
            lastVisitedIn: now.addingTimeInterval(-3_600)...now.addingTimeInterval(1), profileID: profileID
        )
        #expect(try await history.recent(profileID: profileID).map(\.url) == [url("https://old.example/")])
    }

    @Test func deletingManyPagesAtOnceWorks() async throws {
        let pages = (0..<40_000).map { url("https://site\($0).example/") }
        _ = try await history.importItems(
            pages.map { HistoryItem(profileID: profileID, url: $0, title: "", visitCount: 1, lastVisitedAt: Date()) },
            profileID: profileID
        )
        try await history.delete(pages, profileID: profileID)
        #expect(try await history.recent(profileID: profileID).isEmpty)
    }

    // MARK: Ranking (#121)

    @Test func typedPagesRankAbovePagesOnlyReachedByLinks() async throws {
        let now = Date()
        // Both match only at the start of their titles, so typing is all that tells them apart.
        let linked = url("https://docs.example/guide")
        let typed = url("https://notes.example/today")
        for _ in 0..<3 { try await history.recordVisit(to: linked, title: "Swift Guide", profileID: profileID, at: now) }
        try await history.recordVisit(to: typed, title: "Swift Notes", profileID: profileID, at: now)
        #expect(try await history.search("swift", profileID: profileID, now: now).first?.url == linked, "Visited more")
        try await history.recordTypedVisit(to: typed, profileID: profileID)
        try await history.recordTypedVisit(to: typed, profileID: profileID)
        let results = try await history.search("swift", profileID: profileID, now: now)
        #expect(results.first?.url == typed, "Typed twice")
        #expect(results.first?.typedCount == 2)
    }

    @Test func deletingAPageDeletesWhatWasLearnedFromIt() async throws {
        let now = Date()
        let mail = url("https://mail.example/")
        let maps = url("https://maps.example/")
        try await history.recordVisit(to: mail, title: "Mail", profileID: profileID, at: now)
        try await history.recordVisit(to: maps, title: "Maps", profileID: profileID, at: now)
        try await history.recordChoice(query: "ma", url: mail, profileID: profileID)
        try await history.recordChoice(query: "ma", url: maps, profileID: profileID)
        // A range that misses the visit deletes nothing, choices included.
        try await history.delete([mail], lastVisitedIn: now.addingTimeInterval(-7200)...now.addingTimeInterval(-3600), profileID: profileID)
        func choices() async throws -> [String] {
            try await store.database.writer.read { db in
                try String.fetchAll(db, sql: "SELECT url FROM commandChoice WHERE profileID = ? ORDER BY url", arguments: [profileID])
            }
        }
        #expect(try await choices() == [mail.absoluteString, maps.absoluteString])
        try await history.delete([mail], profileID: profileID)
        #expect(try await choices() == [maps.absoluteString], "Only the deleted page's choices go")
    }

    @Test func aPageTypedBeforeItLoadsIsAddedWithNoVisits() async throws {
        let page = url("https://new.example/")
        try await history.recordTypedVisit(to: page, profileID: profileID)
        let item = try #require(try await history.recent(profileID: profileID).first)
        #expect(item.url == page && item.typedCount == 1 && item.visitCount == 0)
        try await history.recordVisit(to: page, title: "New", profileID: profileID)
        let visited = try #require(try await history.recent(profileID: profileID).first)
        #expect(visited.visitCount == 1 && visited.typedCount == 1)
    }

    @Test func theStartOfTheSiteOrTitleRanksAboveTheMiddleOfATitle() {
        let now = Date()
        func item(_ address: String, _ title: String) -> HistoryItem {
            HistoryItem(profileID: profileID, url: url(address), title: title, visitCount: 1, lastVisitedAt: now)
        }
        let site = item("https://github.com/", "Home")
        let titleStart = item("https://learn.example/a", "Git basics")
        let middle = item("https://learn.example/b", "Learning git")
        #expect(HistoryStore.matchQuality(of: item("https://www.github.com/", "x"), for: "github.com") == 4, "The whole site")
        #expect(HistoryStore.matchQuality(of: site, for: "git") == 2)
        #expect(HistoryStore.matchQuality(of: titleStart, for: "git") == 1)
        #expect(HistoryStore.matchQuality(of: middle, for: "git") == 0)
        let scores = [site, titleStart, middle].map { HistoryStore.score($0, relevance: -1, now: now, query: "git") }
        #expect(scores == scores.sorted(by: >), "Same relevance, visits, and age: the better match wins")
    }

    @Test func aQueryLearnsWhichPageItLedTo() async throws {
        let now = Date()
        let mail = url("https://mail.example/")
        let maps = url("https://maps.example/")
        try await history.recordVisit(to: mail, title: "Mail", profileID: profileID, at: now)
        for _ in 0..<5 { try await history.recordVisit(to: maps, title: "Maps", profileID: profileID, at: now) }
        #expect(try await history.search("ma", profileID: profileID, now: now).first?.url == maps, "Visited more")

        try await history.recordChoice(query: "  MAI  ", url: mail, profileID: profileID)
        try await history.recordChoice(query: "mai", url: mail, profileID: profileID)
        #expect(try await history.search("mai", profileID: profileID, now: now).first?.url == mail, "The same query")
        #expect(try await history.search("ma", profileID: profileID, now: now).first?.url == mail, "A shorter query it starts with")

        let otherProfile = try await store.createProfile(name: "Work").id
        try await history.recordVisit(to: maps, title: "Maps", profileID: otherProfile, at: now)
        try await history.recordVisit(to: mail, title: "Mail", profileID: otherProfile, at: now)
        for _ in 0..<5 { try await history.recordVisit(to: maps, title: "Maps", profileID: otherProfile, at: now) }
        #expect(try await history.search("ma", profileID: otherProfile, now: now).first?.url == maps, "Choices stay in their profile")

        try await history.clear(profileID: profileID)
        let left = try await store.database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM commandChoice WHERE profileID = ?", arguments: [profileID])
        }
        #expect(left == 0, "Clearing history clears what was learned from it")
    }

    @Test func choicesAreCappedLeastRecentFirst() async throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<(HistoryStore.maxChoices + 5) {
            try await history.recordChoice(query: "q\(i)", url: url("https://p\(i).example/"), profileID: profileID,
                                           at: start.addingTimeInterval(Double(i)))
        }
        let (count, oldest) = try await store.database.writer.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM commandChoice") ?? 0,
             try String.fetchOne(db, sql: "SELECT query FROM commandChoice ORDER BY lastChosenAt LIMIT 1"))
        }
        #expect(count == HistoryStore.maxChoices)
        #expect(oldest == "q5", "The five least recently used went")
    }

    @Test func searchingFiftyThousandPagesStaysFast() async throws {
        // Seed 50,000 pages in one transaction, then time searches the way the command bar runs
        // them: one per keystroke.
        let words = ["swift", "webkit", "axolotl", "browser", "sqlite", "design", "notes", "travel", "recipe", "music"]
        let profileID = profileID
        try await store.database.writer.write { db in
            let statement = try db.makeStatement(sql: """
                INSERT INTO historyItem (profileID, url, title, visitCount, lastVisitedAt) VALUES (?, ?, ?, ?, ?)
                """)
            for i in 0..<50_000 {
                let a = words[i % words.count], b = words[(i / 10) % words.count]
                try statement.execute(arguments: [
                    profileID, "https://\(a).example.com/\(b)/\(i)", "\(a.capitalized) \(b) page \(i)",
                    i % 7 + 1, Date(timeIntervalSinceNow: -Double(i) * 60),
                ])
            }
        }

        let queries = ["s", "sw", "swi", "swif", "swift", "swift w", "swift web", "axolotl notes", "rec", "music travel"]
        var durations: [Duration] = []
        for query in queries {
            let start = ContinuousClock.now
            let results = try await history.search(query, profileID: profileID)
            durations.append(ContinuousClock.now - start)
            #expect(results.count <= 8)
        }
        let sorted = durations.sorted()
        let median = sorted[sorted.count / 2], worst = sorted.last!
        print("Command bar history search over 50,000 pages: median \(median), worst \(worst)")
        // Generous ceilings for a debug build on a busy machine; the printed numbers are the baseline.
        // CI's hosted iOS simulator runs far slower than any device or Mac (a limit of that
        // virtual machine, set through TEST_RUNNER_AXO_HOSTED_RUNNER), so there the searches run
        // and their times print, but the ceilings aren't held; on Macs, CI's included, they are.
        #if targetEnvironment(simulator)
        let checksCeilings = ProcessInfo.processInfo.environment["AXO_HOSTED_RUNNER"] != "1"
        #else
        let checksCeilings = true
        #endif
        if checksCeilings {
            #expect(median < .milliseconds(50))
            #expect(worst < .milliseconds(250))
        }
    }

    // MARK: The Library's list

    /// The pages listed now, as "host@Space" ("host" where the Space isn't known).
    private func listed(_ query: String = "", in spaceID: Space.ID? = nil, limit: Int = 10) async throws -> [String] {
        let names = Dictionary(uniqueKeysWithValues: try await store.spaces().map { ($0.id, $0.name) })
        for try await visits in history.observeVisits(matching: query, in: spaceID, limit: limit) {
            return visits.map { visit in
                (visit.page.url.host() ?? "") + (visit.spaceID.map { "@" + (names[$0] ?? "gone") } ?? "")
            }
        }
        return []
    }

    @Test func visitsAreListedLatestFirstInEverySpace() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let other = try await store.createProfile(name: "Work").id
        try await history.recordVisit(to: url("https://a.com/"), title: "Axolotl care", profileID: profileID, at: start)
        try await history.recordVisit(to: url("https://b.com/"), title: "Ponds", profileID: profileID, at: start + 10)
        try await history.recordVisit(to: url("https://a.com/"), title: "Axolotl care", profileID: profileID, at: start + 20)
        try await history.recordVisit(to: url("https://work.com/"), title: "Axolotl at work", profileID: other, at: start + 30)
        try await history.recordTypedVisit(to: url("https://axolotl.typed/"), profileID: profileID, at: start + 40)

        #expect(try await listed() == ["work.com", "a.com", "b.com"], "Only pages that loaded, of every profile")
        #expect(try await listed("  ") == ["work.com", "a.com", "b.com"])
        #expect(try await listed(limit: 1) == ["work.com"])
        #expect(try await listed("axo CARE") == ["a.com"])
        #expect(try await listed("b.com") == ["b.com"], "Addresses too")
        #expect(try await listed("?!").isEmpty)

        // By time, not by how well they match.
        try await history.recordVisit(to: url("https://c.com/"), title: "A long page that mentions an axolotl", profileID: profileID, at: start + 50)
        #expect(try await listed("axolotl") == ["c.com", "work.com", "a.com"])
    }

    /// One Space's history has only the pages visited there, at their latest visit there; every
    /// Space's has each once, with the Space it was last visited in.
    @Test func oneSpacesHistoryHasWhatWasVisitedThere() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let pond = try await store.createSpace(name: "Pond", profileID: profileID)
        let lake = try await store.createSpace(name: "Lake", profileID: profileID)
        func visit(_ host: String, in space: Space.ID?, at seconds: Double) async throws {
            try await history.recordVisit(to: url("https://\(host)/"), title: "Axolotl \(host)", profileID: profileID, spaceID: space, at: start + seconds)
        }
        try await visit("both.com", in: pond.id, at: 0)
        try await visit("pond.com", in: pond.id, at: 10)
        try await visit("nowhere.com", in: nil, at: 20)
        try await visit("both.com", in: lake.id, at: 30)

        #expect(try await listed() == ["both.com@Lake", "nowhere.com", "pond.com@Pond"])
        #expect(try await listed(in: pond.id) == ["pond.com@Pond", "both.com@Pond"], "By when it was visited there")
        #expect(try await listed(in: lake.id) == ["both.com@Lake"])
        #expect(try await listed("axolotl pond", in: pond.id) == ["pond.com@Pond"])
        #expect(try await listed("nowhere", in: pond.id).isEmpty)
        #expect(try await listed(in: pond.id, limit: 1) == ["pond.com@Pond"])
        for try await visits in history.observeVisits(in: pond.id, limit: 10) {
            #expect(visits.map(\.page.lastVisitedAt) == [start + 10, start])
            break
        }

        // A Space's pages stay in every Space's history once it's gone.
        try await store.deleteSpace(id: lake.id)
        #expect(try await listed() == ["both.com", "nowhere.com", "pond.com@Pond"], "Not its earlier visit's Space")
        // A visit saved just after its Space went still counts.
        try await visit("late.com", in: lake.id, at: 40)
        #expect(try await listed().first == "late.com")
        // The latest visit's Space is the one named, not one with an earlier visit.
        try await visit("pond.com", in: nil, at: 50)
        #expect(try await listed().first == "pond.com")
        // Deleted history leaves every Space's.
        try await history.delete([url("https://both.com/")], profileID: profileID)
        #expect(try await listed(in: pond.id) == ["pond.com@Pond"])
        try await history.clear(profileID: profileID)
        #expect(try await listed(in: pond.id).isEmpty)
    }

    /// A Space moved to another profile starts afresh: the old profile's pages stay that profile's.
    @Test func aSpaceMovedToAnotherProfileLeavesItsPagesBehind() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let work = try await store.createProfile(name: "Work").id
        let pond = try await store.createSpace(name: "Pond", profileID: profileID)
        try await history.recordVisit(to: url("https://old.com/"), title: "", profileID: profileID, spaceID: pond.id, at: start)
        _ = try await store.moveSpace(id: pond.id, toProfile: work)
        try await history.recordVisit(to: url("https://new.com/"), title: "", profileID: work, spaceID: pond.id, at: start + 10)
        #expect(try await listed(in: pond.id) == ["new.com@Pond"])
        #expect(try await listed() == ["new.com@Pond", "old.com"])
        _ = try await store.moveSpace(id: pond.id, toProfile: profileID)
        #expect(try await listed(in: pond.id) == ["old.com@Pond"], "And back")
    }

    @Test func theListFollowsNewVisitsAndLateTitles() async throws {
        let space = try await store.createSpace(name: "Pond", profileID: profileID)
        for spaceID in [nil, space.id] {
            try await history.clear(profileID: profileID)
            try await history.recordVisit(to: url("https://a.com/"), title: "", profileID: profileID, spaceID: space.id)
            var seen = history.observeVisits(in: spaceID, limit: 10).makeAsyncIterator()
            #expect(try await seen.next()?.map(\.page.title) == [""])
            try await history.updateTitle("Ponds", for: url("https://a.com/"), profileID: profileID)
            #expect(try await seen.next()?.map(\.page.title) == ["Ponds"])
            try await history.recordVisit(to: url("https://b.com/"), title: "Newts", profileID: profileID, spaceID: space.id)
            #expect(try await seen.next()?.map(\.page.title) == ["Newts", "Ponds"])
        }
    }

    // MARK: Deleting (#59)

    @Test func clearingARangeForgetsThePagesLastVisitedInIt() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = url("https://old.example/"), daily = url("https://daily.example/"), new = url("https://new.example/")
        let later = url("https://later.example/")
        try await history.recordVisit(to: old, title: "Old", profileID: profileID, at: now - 7200)
        try await history.recordVisit(to: daily, title: "Daily", profileID: profileID, at: now - 90_000)
        try await history.recordVisit(to: daily, title: "Daily", profileID: profileID, at: now - 60)
        try await history.recordVisit(to: new, title: "New", profileID: profileID, at: now)
        // Visited again while the engine deletes its copy.
        try await history.recordVisit(to: later, title: "Later", profileID: profileID, at: now + 5)
        try await history.recordChoice(query: "dai", url: daily, profileID: profileID, at: now - 90_000)
        try await history.recordChoice(query: "old", url: old, profileID: profileID, at: now - 7200)
        // Typed to go to a tab already open, which visits nothing.
        try await history.recordChoice(query: "private words", url: old, profileID: profileID, at: now - 60)
        let other = try await store.createProfile(name: "Work").id
        try await history.recordVisit(to: new, title: "New", profileID: other, at: now)

        let cleared = try await history.clear(from: now - 3600, through: now, profileID: profileID)
        #expect(Set(cleared.urls) == [daily, new])
        #expect(try await history.recent(profileID: profileID).map(\.url) == [later, old])
        #expect(try await history.search("daily", profileID: profileID).isEmpty, "Nor in the search index")
        #expect(try await choices() == ["old"], "What the command bar learned from the pages, and in that time")
        #expect(try await history.recent(profileID: other).count == 1, "Other profiles keep theirs")

        try await history.clear(from: nil, through: now, profileID: profileID)
        #expect(try await history.recent(profileID: profileID).map(\.url) == [later])
    }

    @Test func clearingEverythingAlsoForgetsChoicesForPagesAlreadyGone() async throws {
        try await history.recordChoice(query: "gone", url: url("https://gone.example/"), profileID: profileID, at: .distantPast)
        try await history.clear(from: nil, profileID: profileID)
        #expect(try await choices().isEmpty)
    }

    @Test func clearedHistoryTakesTheTabsClosedThenWithIt() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let spaceID = try #require(try await store.spaces().first).id
        let page = url("https://closed.example/")
        let open = try await store.openTab(url: page, in: spaceID)
        let before = try await store.openTab(url: page, in: spaceID)
        let during = try await store.openTab(url: page, in: spaceID)
        try await store.archiveTab(id: before.id, at: now - 7200)
        try await store.archiveTab(id: during.id, at: now - 60)
        let work = try await store.createProfile(name: "Work").id
        let workSpace = try await store.createSpace(name: "Work", profileID: work)
        let elsewhere = try await store.openTab(url: page, in: workSpace.id)
        try await store.archiveTab(id: elsewhere.id, at: now - 60)

        try await history.clear(from: now - 3600, through: now, profileID: profileID)
        #expect(try await store.archivedTabs(in: spaceID).map(\.id) == [before.id])
        try await history.forget(page, through: now, profileID: profileID)
        #expect(try await store.archivedTabs(in: spaceID).isEmpty)
        #expect(try await store.tabs(in: spaceID).map(\.id) == [open.id], "Open tabs stay")
        #expect(try await store.archivedTabs(in: workSpace.id).map(\.id) == [elsewhere.id])
    }

    @Test func forgettingAPageLeavesTheOthersAndALaterVisit() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let one = url("https://one.example/"), two = url("https://two.example/")
        try await history.recordVisit(to: one, title: "One", profileID: profileID, at: now - 90_000)
        try await history.recordVisit(to: two, title: "Two", profileID: profileID, at: now + 1)
        try await history.forget(one, through: now, profileID: profileID)
        try await history.forget(two, through: now, profileID: profileID)
        #expect(try await history.recent(profileID: profileID).map(\.url) == [two])
    }

    /// The saved icons are a list of sites visited too.
    @Test func iconsGoWithTheLastPageOfTheirSite() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let spaceID = try #require(try await store.spaces().first).id
        for name in ["gone", "kept", "open", "favorite"] {
            try await store.saveFavicon(Data(name.utf8), for: url("https://\(name).example/"))
            try await history.recordVisit(to: url("https://\(name).example/"), title: name, profileID: profileID, at: now)
        }
        try await history.recordVisit(to: url("https://kept.example/older"), title: "Older", profileID: profileID, at: now - 90_000)
        _ = try await store.openTab(url: url("https://open.example/elsewhere"), in: spaceID)
        _ = try await store.favorites.add(url: url("https://favorite.example/"), title: "Favorite", profileID: profileID)

        try await history.clear(from: now - 3600, through: now, profileID: profileID)
        let hosts = ["gone", "kept", "open", "favorite"].map { "\($0).example" }
        #expect(try await store.favicons(forHosts: hosts).keys.sorted() == ["favorite.example", "kept.example", "open.example"])
        try await history.forget(url("https://kept.example/older"), through: now, profileID: profileID)
        #expect(try await store.favicons(forHosts: hosts).keys.sorted() == ["favorite.example", "open.example"])
    }

    @Test func aClosedTabsIconGoesWithIt() async throws {
        let spaceID = try #require(try await store.spaces().first).id
        let page = url("https://closed.example/")
        let tab = try await store.openTab(url: page, in: spaceID)
        try await store.saveFavicon(Data([1]), for: page)
        try await store.archiveTab(id: tab.id)
        try await history.clear(from: nil, profileID: profileID)
        #expect(try await store.favicons(forHosts: ["closed.example"]).isEmpty)
    }

    /// Kept until the engine's copy is gone too, so quitting partway leaves nothing there.
    @Test func deletionsAreKeptUntilTheyreFinished() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000), page = url("https://one.example/")
        try await history.recordVisit(to: page, title: "One", profileID: profileID, at: now)
        let ranged = try await history.clear(from: now - 60, through: now, profileID: profileID)
        let forgotten = try await history.forget(page, through: now + 1, profileID: profileID)
        #expect(try await history.unfinishedDeletions() == [ranged, forgotten])
        #expect(ranged.urls == [page] && ranged.isRange && !forgotten.isRange)

        // A visit on its way then, and one made since.
        try await history.recordVisit(to: page, title: "One", profileID: profileID, at: now - 30)
        try await history.recordVisit(to: url("https://since.example/"), title: "Since", profileID: profileID, at: now + 30)
        try await history.repeat(ranged)
        #expect(try await history.recent(profileID: profileID).map(\.title) == ["Since"])
        try await history.finish(ranged)
        #expect(try await history.unfinishedDeletions() == [forgotten])
    }

    /// The file itself, its write-ahead log, and the search index in it.
    @Test func clearingEverythingLeavesNothingReadableInTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "HistoryStoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TabStore(database: try AppDatabase.openOnDisk(at: folder.appending(path: "Axo.sqlite")))
        let profileID = try await store.bootstrap().profileID
        for page in 0..<300 {
            try await store.history.recordVisit(to: url("https://zebrafish.example/\(page)"), title: "Quokka \(page)", profileID: profileID)
        }
        func isReadable(_ word: String) throws -> Bool {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .contains { try Data(contentsOf: $0).range(of: Data(word.utf8)) != nil }
        }
        #expect(try isReadable("zebrafish") && isReadable("quokka"), "Found while it's there")
        try await store.history.clear(from: nil, profileID: profileID)
        #expect(try !isReadable("zebrafish"))
        #expect(try !isReadable("quokka") && !isReadable("Quokka"))
        try await store.history.recordVisit(to: url("https://after.example/"), title: "After", profileID: profileID)
        #expect(try await store.history.search("after", profileID: profileID).count == 1, "Search still works")
    }

    private func choices() async throws -> [String] {
        try await store.database.writer.read { try String.fetchAll($0, sql: "SELECT query FROM commandChoice ORDER BY query") }
    }
}
