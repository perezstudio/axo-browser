# Axo: Interface 1.0 plan

This plan brings the app in line with the design canvas made in November 2026 (the "Axo" design canvas artifact, private to the project owner). The canvas has one board per area, each with a note describing how it behaves; this document turns those boards into work, in order, mapped to GitHub issues.

`docs/PLAN.md` stays the project plan. This document is the plan for one slice of it: the interface for 1.0, on the Mac first and then on iPhone and iPad (Milestone 7). Departures from either still need approval first (see `CLAUDE.md`, "Hard rules").

## How to use this plan

- Work goes in the order of the phases below. Inside a phase, items can go in any order unless one says it needs another.
- Each item is one pull request, as with the UI issues so far. An item names its board, its issue, and what done means.
- Each PR follows `CLAUDE.md`: tests in the same change (UI tests for flows, run remotely with `scripts/run-ui-tests-remotely.sh`), docs kept current, new screens added to `AccessibilityAuditTests`, and a red-team review once CI passes.
- When the app and a board disagree, the board's note is the spec, but the app's constraints win: a board that can't be built as drawn gets a change to the board first, agreed with the owner, rather than a silent difference.
- Check an item off here, and in `docs/PLAN.md` where it maps to a milestone item, in the PR that finishes it.

## What the boards agree on

These hold across every board, and new work should follow them even where a board doesn't show the case.

- **The page is only the page.** Controls live in the sidebar, or, with the navigation bar above the page, in a control bar inside the page's area, on the page's layer. Nothing spans the sidebar's top edge: the sidebar keeps the Space's theme from top to bottom, and the toolbar tint (#107) colors only the control bar over the page.
- **Layered page (#67).** The page is a card on the Space's theme, as in Arc: inset 8 pt from the window's edges and the sidebar, rounded, with a soft shadow, in every layout but a page filling the screen. The sidebar and the margin around the card are one flat surface, with no divider or shadow between them. Sidebar rows and favorites follow Arc's look too: soft white tiles in balanced rows, thicker 40 pt rows, as Dia's tabs are, with the tab showing in white on a light sidebar and dark on a dark one and a fainter one on hover, taller favorite tiles, room between the address bar, favorites, pinned tabs, and tabs (with a hairline before the tabs), the Space's name styled like a tab with no "Pinned" heading (on hover a chevron that hides or shows the pinned tabs and a ••• menu), semibold folders that open and close on a click anywhere on their row, and "+ New Tab" above the tabs. (Decided December 2026, replacing the board's edge-to-edge page meeting the sidebar along one straight edge.) Back and forward share a glass capsule; reload is its own glass circle.
- **Accents.** In-app accents use the Space's color. Raspberry, Blush, and Axolotl Pink are for branding only (first run's welcome, the app icon, marketing). Default buttons in system alerts and panels use the person's system accent color.
- **Icons.** The boards draw stand-ins for SF Symbols: a 24-point grid, a light stroke, rounded ends, and a soft fill on the main closed shape. In the app that is SF Symbols with hierarchical rendering at the matching weight; draw custom symbols only where no SF Symbol fits, in the same style.
- **Motion.** Rows, sheets, popovers, and menus move with short, purposeful animations (the Sidebar interactions board shows the timings), respect Reduce Motion, and never move the page itself except to give or take width.
- **Voice.** Warm in empty and status states, plain and direct in errors, privacy, and permissions. The Axo character appears only in empty and status states (a surprised Axo on Can't Connect), never in security warnings, prompts, or Settings.
- **Defaults that protect.** Every question that grants access (files, external apps, certificates, dangerous sites, permissions) has Cancel or Go Back as its default button, so Return never grants.
- **Native first.** Chrome's own Views UI never shows; where Chromium would show a dialog, Axo draws its own (see `docs/chromium-engine.md`). Apple's system UI (Screen Time, passkeys, Spotlight, share sheets) stays Apple's.

## Decisions

Decided on November 14, 2026. The phases below follow them.

1. **Favorites sync through iCloud**, with profiles, Spaces (themes included once #137 lands), folders, and pinned tabs. AxoSync already syncs them (migration `v14-favorites`); what's left is saying so: the iCloud pane's switch still reads "Sync Spaces, folders, and pinned tabs". Search engines sync with #132. The Settings board's iCloud row, which also lists search engines, changes to match.
2. **A Space arriving through sync gets no notice.** It appears in the sidebar (its dot pops in) and VoiceOver announces it, as with other changes the person didn't make in Axo. The Sync board's notice comes out. The Focus filter's notice (Apple integrations board) wasn't part of this decision; until it is, it follows the same rule: announced, no notice.
3. **Extensions on iPhone and iPad install the way Safari's do**: web extensions the person gets from the App Store, which Axo loads through `WKWebExtension`. Axo has no store or file install of its own on iOS, so the iOS Settings board's Install from Files… comes out. First step of that item: confirm that a third-party browser can find and load App Store–installed Safari web extensions with `WKWebExtension` on iOS 27; if it can't, say so here and in `docs/webkit-gaps.md` before building the rest.
4. **Sparkle is approved, for the Mac only** (MIT, listed in `CLAUDE.md`'s dependencies). The iOS app updates through the App Store and never links it. The Updates board's custom user driver (Axo's own error wording and the update-ready notice) is part of the work.
5. **The boards' proposals are accepted**: the update-ready notice and Restart to Update Axo menu item; picture in picture's View menu item, page menu item, and tab-row mark; the iPhone's Address bar setting (bottom or top); Downloads at the end of the top tab bar; and Include beta versions in Settings. Reader, which only appears as an item in the iPhone menu, gets its own design before it's built.
6. **Google is the default search engine**, with Bing and DuckDuckGo as the alternatives. It replaces the DuckDuckGo placeholder in `AddressInput`, and the Search pane (#132) offers the three.

## Order for v1.0 user testing

Set on November 14, 2026. The goal is a Mac build people can test day to day: the 1.0 window, a first run, the flows they'll hit in their first week, and Settings, all with passing tests in CI. Work goes top to bottom, one PR per line; take the first one not merged.

1. #64: build and unit tests (the app's and every package's) in CI on every PR, so "passes in CI" covers more than the UI tests.
2. #172: Google as the default search engine.
3. #67: the layered page.
4. #170: the navigation bar above the page inside the page's area. Check #167 (pages under the toolbar) along the way, since it moves the page's top edge.
5. #171: the Space's name row.
6. #136: the top tab bar.
7. #71, #74, #73: tab rows for audio and mute, devices in use, and a pinned tab away from its page.
8. #178 with #75 and the rest of #96: Axo's own error pages, crashed pages, and certificate warnings.
9. #175: first run.
10. #176: New Space and New Profile.
11. #77, then #78: dragging in the sidebar and to another Space; then what's left of #81.
12. #122, #121, #123: the command bar; then #112, history menus on Back and Forward.
13. #85, then #133, #132, #131, #130, #174, #110, #173: Settings in a sidebar layout and the panes and panels that go in it.
14. #61 and #180: a signed, notarized DMG with the engine, and Sparkle updates. Signing and notarizing need the owner's Developer ID and credentials, which never go in the repo; the work here is the scripts and the updater, and the owner runs the signing. The packaging scripts and the updater are in (`scripts/package-release.sh`, `docs/releasing.md`, #180); passkeys and Chrome's keychain groups wait on Apple granting the passkey entitlement and an engine build with Axo's team and bundle ID.

After user testing starts: Phase 9 (iPhone and iPad), #177, #179, #83 and #46, #87, and the remaining Phase 2 and Chromium items.

## Phase 1: the window

The boards: Axo today, Proposed 1.0 window, Tab row states, Space themes (in Axo today).

- [x] **Space themes (#137).** PR #169: a color or gradient, translucency, and grain behind the sidebar, edited from the Space's Theme… popover and Settings › Spaces.
- [x] **Layered page (#67).** The page as a layer beside the sidebar, the back and forward capsule, and the reload circle (first built as the board drew it, along one straight edge with a shadow; since December 2026 an inset card on a flat sidebar and margin, below). Done: the window matches the board in light and dark, with the sidebar shown and hidden, and the page's own loading bar and hovered-link label still sit on the page. Done so far: the edge and its shadow, the capsule and circle (#209); with the navigation bar in the sidebar, the sidebar's top row in place of the window toolbar, the page up to the window's top (now 8 pt below it, as a card), and the page's tools in the sidebar (extensions' buttons in the address pill, Downloads in the footer, the summary hanging from the pill). And with the sidebar hidden, the page fills the window with no toolbar and the sidebar floats in from the left edge as a card in the Space's theme. The board's "Scrolling and resizing cost no more frame time" check is by hand: the floating card's shadow is drawn only while it shows. Since December 2026 the page is always an inset card (the decision above), whose shadow comes from a plain shape behind the page; check resizing by hand again with a few tabs open.
- [x] **Navigation bar above the page, inside the page's area (#170).** Today the toolbar spans the window and its tint covers the strip above the sidebar (#107). Change it so the control bar sits inside the page's area and the sidebar keeps its theme to the top (the Mac board's "Address bar above the page"). Done: `testNavigationBarPlacement` and `testToolbarTakesThePagesThemeColor` updated, and the tint reaches only the control bar.
- [x] **Top tab bar (#136).** The "Tabs on top" layout: favorites with the Space's name, Pinned, folders, today's tabs, New Tab, with the control bar inside the page under it; hiding the tab bar keeps the control bar. Needs the item above. Done, except the folder menu's New Tab in the folder (a model change), tabs shrinking to a minimum width before they scroll, and dragging on the bar (#77).
- [x] **Space name row (#171).** The Space's name between the favorites and Pinned, styled like a tab row, as on the window board.
- [ ] **Tab rows.** One PR per issue, each matching the Tab row states board. Built: close on hover, the loading spinner, and dimmed tabs (PR #158), a pinned tab away from its page (#73), sound with mute and devices in use (#71, #74; screen sharing and location show on Chromium only), and crashed and unresponsive pages (#75, the error pages board's warning at the row's end rather than the Tab row states board's red "Crashed" label; hangs and error codes on Chromium only), and the hover preview card (#76: no board draws it; built as Arc's, beside the row, with no setting). Still to come: the rest of #82.
- [ ] **Notices.** Check `NoticeView` against the boards (capsule at the page column's bottom, Undo, held while hovered); adjust spacing and motion to match. Small; no issue needed unless it changes behavior.

## Phase 2: sidebar interactions

The board: Sidebar interactions. Each demo is a behavior to build, with the board's timings.

- [x] **Drag to reorder, into folders, and to Pinned (#77).** Rows drag between Pinned, its folders, and the tabs section (pinning or unpinning at the drop point), into a folder by dropping on it (a closed folder highlights and springs open after a moment), into Favorites (onto a tile; the tiles open a gap under the pointer, and a row turns into a tile over them), and out of Favorites into Pinned or the tabs section, keeping the tab's page; splits move as one. Built on the list's own move and insert (SwiftUI 27's reorderable containers broke clicking and highlighting rows in the sidebar list); while Pinned is empty, the Space's name row takes a drop that pins. Not built: the board's outline around a non-empty Pinned while a drop would pin, and dropping into the tabs section while every tab is pinned (Unpin Tab still works).
- [x] **Drag to another Space (#78).** The dot grows and names the Space, and a notice says where it went, with Undo (back in its folder and place, selected again). macOS draws the drop itself, so the tab doesn't shrink into the dot. Since then: a row dropped on the page's left or right third makes a split with the selected tab, showing the half it will take. Not yet: a row dragged into another app as its address (it needs a drag type of Axo's own for the sidebar's drop targets, since a URL beside the row's text stopped them), and a new window from a drag (windows share one model's tabs).
- [ ] **Close and Undo.** The row slides away and the gap closes; the notice's Undo brings it back to the same place. Mostly built; match the motion.
- [ ] **Swiping between Spaces.** Built (`SidebarSwipeState`); check the theme blend and the springs against the board once themes land.
- [ ] **Select several tabs (#79), rename (#80), more context menu actions (#81), Undo and Redo for organization changes (#118).** Not drawn on a board beyond the context menu; build to the existing issues. Selecting several (#79) is built: ⌘- and ⇧-click in the sidebar, with Close, Pin, Move to Folder, Move to Space, and Favorites for all of them, and dragging one carries them all. Renaming (#80) is built too (December 2026): any tab can have a name of its own, from Rename Tab… in its menu or the Tabs menu, or a double-click on a pinned row; a pinned tab's syncs; the command bar finds a tab by its name or its page's title. #81 is done.

## Phase 3: command bar and address

The boards: Floating command bar, Proposed 1.0 window.

- [x] **Narrow results while typing (#122), ranking (#121), menu commands (#123).** In the order set earlier (#122, #121, #123). A typed address is learned for the page it commits, and menu items run once the page has focus back.
- [ ] **Command bar as a native floating panel (#87).** The board's floating bar, in browser and mini windows. First part done (December 2026): in browser windows it's a see-through panel of its own (`CommandPanel`), styled as Arc's, centered over the whole window, closing when anything else takes the keyboard. Left: mini windows, and what the field above the page does with suggestions.
- [x] **History menus on Back and Forward (#112).** Right-click Back or Forward for a menu of the tab's earlier or later pages, nearest first, with their icons; hold the button (or use VoiceOver's Show History) for the same list in a popover. Chromium reads the page's `NavigationController` (API 38).
- [x] **Google as the default search engine (#172).** Replace the DuckDuckGo placeholder in `AddressInput` with Google, keeping Bing and DuckDuckGo for the Search pane (#132) to offer (decision 6). Small; can go any time.

## Phase 4: page tools, menus, and prompts

The boards: Page tools, Page context menu, Prompts and extensions toolbar, Split view and Peek, Extension side panels, DevTools.

- [x] **Site Settings as one panel for the current site (#110).** From the address pill, or the top of the page when the pill isn't on screen. First part: the Prompts board's panel (the site and its connection, "This site can use", the apps it opens without asking, Clear Website Data… with a confirmation whose default is Cancel, All Settings…, and the profile the choices apply to), plus the issue's customization section (a switch and Edit…). Clearing goes through a new per-site engine call (API version 42), keeping the site's permissions and history. Second part: the extensions that can, or ask to, read and change the site, each with what it may do and the toolbar's pin, and Manage… for the Extensions window (engine API version 43). Changing an extension's site access from the panel comes with #54; the board's site data size (WebKit has no public size) and its Pop-up Windows row (Axo has no pop-up permission yet) aren't built.
- [x] **Page context menu (#173).** Built on Chromium (`PageMenu.entries`); check its items and order against the board for page, link, image, selected text, and text field, and add what's missing (Open in Peek and in Split View for links, Summarize Page). Done: every case in the board's order, with Open Link in Split View, Open Image in Peek, Translate and Summarize Page, Copy Link and Share for the page, Share and Speech for a selection, Search with the profile's engine, the menu bar's shortcuts shown, and Inspect Element in every menu (engine API version 44). Not built: Open Link in New Window (one browser window for now), Translate “selection”, and the text field's Writing Tools, AutoFill, Spelling and Grammar, and Substitutions submenus (Chromium pages give Axo no way to run them yet).
- [ ] **Prompts.** Built; check permission prompts, JavaScript dialogs, external-app questions, and extension prompts against the board's layout and wording.
- [ ] **Split view and Peek, side panels, DevTools.** Built; check each against its board (Peek's card, the split's focused pane and resize handle, the side panel's header and divider, DevTools docked in the page's area, which follows from the layered page). Fix differences in one PR per board.
- [x] **Connection security and certificate details (#96).** The pill and the field above the page show a lock for a secure page, a struck-through lock for one that isn't (plain http, or https showing http content), and a red "Not Private" chip for an untrusted certificate, as the error pages board draws them (the Page tools board has none); each opens the connection's details (the board's wording, who issued the certificate, Show Certificate in macOS's own view, and Site Settings). Search terms keep their magnifying glass. Shared with Phase 6's warnings (#178).

## Phase 5: Settings and the Extensions window

The boards: Settings, Extensions window, iCloud sync.

- [x] **Settings in a sidebar layout like System Settings (#85).** The board's panes, order, and sections: General, Profiles, Spaces, Search, Link Routing, Site Customizations, iCloud. Every pane is a grouped form. Search (#132) joins `SettingsPane` when it's built; Website Permissions (#133) went in each profile's details, as the board draws it. Restyled in December 2026 to match the browser window: one background in the Space's theme, the pane in a card under a header with its title at the left, as a Mac window's is, and the sidebar's own row styling; a departure from the board, which draws System Settings' look.
- [x] **Website Permissions (#133).** Each permission's default and the sites that asked, per profile. Done in Settings › Profiles, as the Settings board draws it (a row per permission, each opening a sheet with its default and the profile's sites), not as a pane of its own as #133 first described: change, remove, add by address, search, and Remove All…; Site Settings has Manage Website Permissions…; denying stops the site's camera and microphone now (and location on Chromium); defaults for notifications and the clipboard go to Chrome (engine API version 41). Stopping capture is checked by hand, since capture waits on macOS's own camera permission.
- [x] **Search (#132).** Engines, keywords, and a default per profile: Google by default, with Bing and DuckDuckGo offered (decision 6). Engines, keywords, each profile's engine, the Search pane, and their sync are in (first PR). Each profile picks its engine with no browser-wide default, and the suggestions switch is per profile, as the Settings board draws them (decided in #132). Search suggestions are in (second PR): below the command bar's own results, from the profile's engine, with each profile's switch in Profiles. Decided in #132: requests carry no profile's network context at all (an ephemeral session with no cookies), which keeps profiles apart more strictly than the issue's "that profile's network context", and the field above the page shows none, since it has no results list. Left: setting Chrome's default engine on Chromium, with #58.
- [x] **Extensions window per profile (#131).** The board's list and details: the state in a word, attention dots, Pin to toolbar, shortcuts with clashes struck through, site access (#54), user scripts, Developer mode, About, and Remove…. Done, with pinning (only pinned extensions get buttons; every one is in the Extensions menu; new installs start pinned, decided in #131, and existing ones were pinned once), a button's menu (Unpin, Move Left and Right, Manage Extension…, Remove…), any profile's extensions from the window's picker or Settings › Profiles, and removal asking first. Left for a follow-up: changing a shortcut's keys, size and last update in About, Show in Finder and Reload for unpacked folders, keeping unpacked extensions off without Developer mode, and the Asks for More Access state (#130).
- [x] **Asking before an update adds permissions (#130).** The board's Review… sheet with Keep It Off and Allow. Done: the details say it was turned off with Review…, the list says "Off · Asks for more access" with an orange dot, the Extensions menu lists it with a dot on its button, and the sheet lists only the new access, with Keep It Off the default.
- [x] **iCloud pane states (#174).** Off, Setting Up, Up to Date, Paused (signed out, storage full), and Couldn't Sync, with what syncs (profiles, Spaces, folders, pinned tabs, favorites, and, since #132, search engines) and what stays on the Mac. A Space that arrives shows in the sidebar with no notice, announced to VoiceOver (decision 2). Done: the board's status card with each state's action (Turn On, Sync Now, Open System Settings…, Manage Storage…, Try Again and Show Details), the Sync with iCloud switch, which asks before turning off, and the lists. The real-device check still waits on Milestone 7's signed Release build, so the states are covered by tests of the controller's mapping and AxoSync's error classification, not a real account. Not built: the board's Remove from iCloud…, which needs deleting the zone; a follow-up.

## Phase 6: lists, flows, and states

The boards: Downloads and empty states, History and mini windows, First run, New Space and profile, Import from another browser, Error pages and warnings, Page full screen, File panels, Screen Time limits, Picture in Picture.

- [x] **The Library.** The area before the first Space, as in Arc, with only Downloads, Spaces, and History/Archived Tabs (asked for December 2026). Decided: a swipe right past the first Space or ⌃⌘L opens it; it opens on the section used last; archived tabs come from every Space, with a filter, and go back to their own; a box in the footer opens it, in place of the footer's Downloads button; the Archived Tabs sheet goes; no deleting history until #59. One PR per step:
  - [x] The Library itself, with Downloads and Archived Tabs.
  - [x] Spaces: a board of columns in each Space's colors; click a tab to go to it, drag columns to reorder, + for a new Space.
  - [x] History beside the archive (the current profile's, each page once, by day, with search, ⌘Y), and downloads remembered after quitting (local only, the latest 500).
  - [x] Dragging tabs between Spaces on the board: to any place in any column, its folders and pinned tabs included, with a notice and Undo; a row's menu pins, moves up and down, into folders, and to other Spaces from the keyboard. Splits stay in their Space, and folders don't drag there.
  - [x] History alone (asked for December 2026): the archived tabs' list and the control that switched to it go, with ⇧⌘A; closed tabs' pages are in history, and ⇧⌘T still reopens the last one. History is every Space's, or one's from a round glass button beside the glass search bar; Axo now remembers the Space of each visit, so pages visited before that (with several Spaces in the profile), or imported, are only under All Spaces.
- [ ] **Downloads and empty states, History and mini windows.** Check the built lists and mini windows against their boards; build the empty states with the Axo character in the Space's color. One PR per board.
- [x] **First run (#175).** New: the welcome on Blush, Import (Arc found or nothing to import), Set up a Space, and one persistent glass card whose tint takes the Space's color, with the board's animations. No profile step; people start in Default.
- [x] **New Space and New Profile (#176).** The + by the Space dots, File › New Space…, and Settings › Profiles, with the theme picker and the New Profile slide-in.
- [ ] **Import later (#177).** From Settings › General or File › Import from Browser…, as a sheet over the open window, with add as new Spaces or merge into a folder. Safari import isn't built (only Arc and Chrome); either build it or drop it from the board.
- [x] **Error pages (#178).** Axo's own pages over the engine's, as the error pages board draws them: Can't Connect with the surprised Axo (offline, server not found, timed out, can't connect; Try Again, Go Back, Show Details), warnings for untrusted certificates and dangerous sites (deceptive or harmful) with Go Back as the default button and Visit This Website behind Show Details and a confirmation whose default is Cancel, and Page Stopped (#75). The address bar's Not Secure states are #96's. Still to come: the board's warning while typing a password on a plain-http page, trying again by itself once the Mac is back online, and Safe Browsing's Report a Mistake.
- [ ] **Page full screen.** Built; match the hint and the exit behavior on the board.
- [ ] **File panels.** Built (#48); check the questions' wording and icons against the board.
- [ ] **Screen Time (#179).** Built; add the proposed blocked-tab mark on the row and its VoiceOver text.
- [ ] **Picture in picture started by Axo (#83) and on Chromium (#46).** The menu items, the tab-row mark, and a native window for it, as accepted in decision 5.

## Phase 7: system integration and updates

The boards: Apple integrations, Software updates.

- [ ] **Apple integrations.** Handoff, Spotlight, App Intents, and Focus filters are built (Milestone 6); keep the Focus switch to an announcement with no notice (decision 2), and check Handoff opening in the Space you're in. Passkeys stay blocked on Apple's entitlement (Milestone 4).
- [x] **Software updates (#180).** Sparkle's flow, Settings › General › Software Update, and the update-ready notice. Sparkle is approved for the Mac only (decision 4), with a custom user driver for Axo's wording; waits on packaging (#61). Done: Axo's own windows and wording for every state, Check Now, automatic checks and installs, Include beta versions (the feed's `beta` channel), the notice with Restart Now and Restart to Update Axo, and the release script signing the DMG for Sparkle and writing its appcast item. The feed is on GitHub Pages (decided in #180). Updating a signed build is checked by hand (`docs/releasing.md`).

## Phase 8: consistency pass on the canvas

Before iOS starts, bring the older boards in line with what was decided later, so the canvas tells one story: the shared icon set on every board, one list of what syncs (decision 1, with favorites), no notice for a synced Space on the Sync board and none for the Focus switch on the Apple integrations board (decision 2), extensions on iOS installed the Safari way everywhere and Install from Files… removed (decision 3), Google as the default engine wherever a board shows one (decision 6), and the Mac window board's notes matching what Phases 1 to 7 built. This is canvas work, not app work, and can start now.

## Phase 9: iPhone and iPad (Milestone 7)

The boards: iPhone and iPad, iOS first run, Settings, and sharing. Builds on the first iOS slice (`AxoiOS`, `MobileBrowserView`).

- [x] **iPhone bar and menu (#181).** The bottom bar (••• menu, the address with the Space's dots, the tabs button), and the menu growing from the button with Back, Forward, Reload, and Share nearest the thumb. Done: the bar at the bottom (or the top, from the menu, until iOS Settings has the setting) with the menu, the site and Space dots, and tabs; the menu nearest first, with Back, Forward, Reload, and Share in one row, then Find on Page, Copy Link, Summarize (with a summarizer), Add to Pinned, and Site Settings. Reader (its own design first, decision 5) and extensions (#187) aren't in it yet; Translate needs the translation task on iOS.
- [x] **iPhone motion (#182).** The command bar rising with the keyboard, the page zooming into its card in the tabs view, swiping the bar between Spaces with the themes blending, the bar shrinking on scroll, closing and opening tab cards, and the loading line. First part done: the tabs view as cards on the Space's theme (favorites, pinned, today's tabs, New Tab), the page zooming up out of its card and back into it, and cards closing with the rest moving into place, all respecting Reduce Motion. Second part: the bar shrinking to its pill on scroll (and back on scrolling up, at the top, or a tap), swiping the bar between Spaces (also VoiceOver's adjustable action), and the command bar rising from the bottom with the keyboard, results nearest first. Not drawn yet: the themes blending during the swipe and the page shrinking as it slides.
- [ ] **iPad window (#183).** The Mac window's three layouts, sized for touch: the sidebar, controls above inside the page's area, and tabs on top; the sidebar and tab bar sliding in and out, the floating sidebar from the left edge, and the ≡ More menu with Downloads, History, Archive, Extensions, Import, and Settings.
- [ ] **iOS first run (#184).** Welcome, Spaces from iCloud or Set up your first Space, Open links in Axo (iOS's own Default Browser App setting), and Done.
- [ ] **iOS Settings (#185).** The Mac's panes and look: a pushed list on iPhone, a sheet with the Mac's sidebar on iPad, laid out the iOS way where the Mac's rows don't fit, and the Mac's theme picker (a sheet on iPhone, a popover on iPad).
- [ ] **Sharing (#186).** Axo's items first in iOS's share sheet, and a share extension that adds a link to a Space (a new target).
- [ ] **Extensions on iOS (#187).** Installed the way Safari's are, from the App Store, and loaded through `WKWebExtension` (decision 3): in the iPhone's menu and where the Mac shows them on iPad, managed in Settings per profile. Starts by confirming a third-party browser can load them on iOS 27.

## Issues

Every item above has an issue. The ones filed for this plan on November 14, 2026 are #170 to #187; existing issues were updated the same day to match the boards and the decisions, and #69, #70, and #72 were closed as done in #158.
