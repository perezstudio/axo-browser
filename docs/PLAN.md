# Axo: Project Plan

## Vision

Axo is a native, lean, open source browser for the Apple ecosystem, inspired by Arc's sidebar and Spaces model. It is built with SwiftUI, starts on macOS, runs on WebKit today, and is moving to a Chromium fork on the Mac (iPhone and iPad stay on WebKit; see `docs/chromium-engine.md`), and promises long-term maintenance, with the full codebase open sourced by the end of 2028.

Three pillars guide every decision:

- **Native and fully integrated** with Apple platforms
- **Performant, lean, and easy to use**
- **Still maintained**, backed by the 2028 open source commitment

The mascot is an axolotl, known for regenerating, which doubles as the story behind the maintenance promise. A personal goal shapes priorities too: Axo should demonstrate WebKit and Apple platform expertise at a level Apple's WebKit and Safari teams notice.

Funding starts free, with sponsorships added later.

## Brand

Full guidelines live in `docs/brand/axo-brand-sheet.html` (open it in a browser).

| Element | Decision |
| --- | --- |
| Symbol | Solid, front-facing axolotl head with the face and gill roots carved out. It is the brand logo, the app icon, and the favicon. File: `docs/brand/axo-logo.svg` |
| App icon | The symbol centered on a Raspberry rounded tile, with the face showing the tile behind it. File: `docs/brand/axo-app-icon.svg` |
| Single color | The same symbol in one ink (`currentColor`) for the menu bar, favicon, and README. File: `docs/brand/axo-logo-mono.svg` |
| Color | Raspberry `#9B2A5C`, Blush `#FFEEF3`, Axolotl Pink `#FF9EC2`, Ink `#1C1B1F`, Stone `#9A9A9E`, Paper `#F4EEF1` |
| Type | Nunito (ExtraBold and Black) for display and the wordmark; SF Pro for interface and body text |
| Character | Happy by default, Sleepy for hibernated tabs, Surprised for failed loads and crash recovery |
| Voice | Warm, not cutesy. Native and lean. Still maintained. |

Pink stays an accent inside the browser UI so it never competes with the pages people read. Axo the character appears in empty and status states, never in settings or permission prompts.

## Technical foundations

Axo targets macOS 27 and later. `WKWebExtension` has been public since macOS 15.4, but targeting the latest release keeps the code simple, with no availability checks, and gives access to the newest APIs.

| Area | Choice |
| --- | --- |
| Language | Swift 6 with strict concurrency |
| UI | SwiftUI for browser chrome, AppKit `WKWebView` for web content |
| Engine | WebKit (`WKWebView`, `WKWebExtensionController`) today. The Mac moves to a Chromium fork behind AxoWeb's `WebEngine` seam; iPhone and iPad stay on WebKit (`docs/chromium-engine.md`) |
| Storage | SQLite through GRDB, one database for everything |
| Sync | CloudKit via `CKSyncEngine` |
| Distribution | Notarized DMG outside the Mac App Store, Sparkle for updates |
| License | TBD (MPL-2.0 is the likely fit); dependencies must stay compatible with it for the 2028 release |

## Architecture

Axo is split into Swift packages with clear boundaries, so each can be tested alone and several can be open sourced early.

```mermaid
flowchart TD
    UI[AxoUI<br/>SwiftUI chrome] --> Core[AxoCore<br/>models + state]
    UI --> Web[AxoWeb<br/>web views + hibernation]
    Web --> Core
    Ext[AxoExtensions<br/>WKWebExtension] --> Core
    Ext --> Web
    Insp[AxoInspector<br/>DevTools] --> Web
    Core --> DB[AxoPersistence<br/>GRDB / SQLite]
    Sync[AxoSync<br/>CKSyncEngine] --> DB
    Integ[AxoIntegration<br/>system features] --> Core
```

Arrows point from a package to what it depends on; AxoCore sits at the center.

| Package | Responsibility |
| --- | --- |
| AxoUI | Windows, sidebar, command bar, settings, mascot. Never creates or destroys web views. |
| AxoCore | Profiles, spaces, folders, tabs, windows, and the TabStore. Tabs reference a web view but don't require one. |
| AxoWeb | Web view pool and the `WebEngine` and `EnginePage` protocols it talks to (`WebKitEngine` implements them today), `NSViewRepresentable` host, navigation and UI delegates, downloads, permissions, hibernation, Screen Time's webpage controller over each page. One `WKWebsiteDataStore(forIdentifier:)` per profile. |
| AxoExtensions | One `WKWebExtensionController` per profile, CRX install (verify, strip CRX3 header, unzip, load), `WKWebExtensionTab` and `WKWebExtensionWindow` adapters, `unsupportedAPIs` surfaced in the extension manager. |
| AxoInspector | All private WebKit API behind runtime checks: the inspector (`developerExtrasEnabled`, `_WKInspector`, with public `isInspectable` as the fallback) and picture in picture (`_allowsPictureInPictureMediaPlayback`). |
| AxoPersistence | The single GRDB database: sidebar model, history, bookmarks, and an FTS5 index for the command bar. `DatabasePool` for concurrent reads, `DatabaseMigrator` for schema changes, `ValueObservation` plus GRDBQuery for reactive SwiftUI. |
| AxoSync | Maps spaces, folders, and pinned tabs to CloudKit records with `CKSyncEngine`. No servers to run. |
| AxoImport | Reads Arc's sidebar file and Chrome's bookmarks, plus Chromium history from both, and imports them through AxoCore. |
| AxoIntegration | Default browser, location services, App Intents, Focus filters, Handoff, Spotlight, passkeys, page summaries. |

One database keeps storage simple to test, migrate, and sync. SwiftData and Core Data were ruled out because they lack full-text search, add overhead on write-heavy history, fit awkwardly with Swift 6 concurrency, and their built-in CloudKit sync gives no control over ordering or conflicts.

## Data model

Models are plain Swift structs conforming to GRDB records, and they never hold live runtime state.

```swift
struct Tab: Codable, FetchableRecord, PersistableRecord, Identifiable {
    var id: UUID
    var spaceID: UUID
    var folderID: UUID?
    var url: URL
    var title: String
    var sortKey: String      // fractional index
    var isPinned: Bool
    var archivedAt: Date?
}
```

- **Fractional sort keys:** each item's `sortKey` sorts between its neighbors, so a move updates one row and concurrent reorders on two devices rarely collide during sync. `SortKey` in AxoCore uses keys with an integer part plus a base-62 fraction, so appending or prepending only grows keys logarithmically. When two rows share a key after a merge, order them by ID.
- **Schema as built:** the first migration (`v1-profiles-spaces-tabs`) creates `profile`, `space`, and `tab`. UUIDs are stored as 16-byte blobs, and deleting a profile or Space cascades to its children. `folderID` arrives with folders in Milestone 2 as a new migration.
- **Runtime separation:** the web view pool in AxoWeb maps tab IDs to live `WKWebView`s. Persisted tabs store only URL, title, order, and archive state, which keeps hibernation and extension adapters clean.
- **Hibernation:** an idle tab keeps its URL, title, favicon, snapshot, and `interactionState`, so it restores instantly with history.

## Platform strategy

The long-term goal is a WebKit browser on every platform, starting with the Mac. Each platform has a very different starting point:

| Platform | WebKit state | Extension support |
| --- | --- | --- |
| macOS, iOS, iPadOS | `WKWebView`, maintained by Apple | Public `WKWebExtension` APIs since macOS 15.4 and iOS 18.4 |
| Linux | WebKitGTK and WPE, with a public C API (`webkit2/webkit2.h`) | No public extension layer; Axo would implement the WebExtensions runtime itself |
| Windows | WebKit's Windows port exists (Playwright uses it) but is not production grade | Same as Linux, on a weaker engine |

So the Mac, then iPhone and iPad, get a strong story; Linux is possible but expensive; Windows is weak. If full cross-platform Chrome extension support ever becomes a hard requirement, the alternative is Chromium (CEF or a fork), which trades WebKit's efficiency and native feel for extensions that just work. Axo first stayed on WebKit to validate the product on the Mac. In October 2026 extension gaps and site compatibility made that trade worth it on the Mac: the Mac moves to a Chromium fork, while iPhone and iPad stay on WebKit, where the App Store requires it outside the EU. The design, phases, and the way Chromium updates stay cheap are in `docs/chromium-engine.md`.

Competitive context: The Browser Company stopped active Arc development in 2025 to focus on Dia, leaving Arc users looking for a maintained alternative. Native open source Arc alternatives already exist (Ora, Aura), so Axo differentiates on real Chrome extension support, built-in DevTools, and deep Apple ecosystem integration.

## Web content and tabs

SwiftUI draws the browser chrome; web content is an AppKit `WKWebView` hosted through `NSViewRepresentable`. Axo does not use SwiftUI's newer `WebView` and `WebPage`, because it needs the real `WKWebView` for `WKWebExtensionTab` conformance, the private inspector, fine-grained navigation delegates, and web views that survive SwiftUI view updates.

- **Ownership:** web views are long-lived objects owned by the web view pool, not by SwiftUI. SwiftUI only decides which one is mounted, so view tree changes never reload pages or lose state.
- **Hibernation:** each live `WKWebView` costs a web content process, so idle tabs are discarded after a configurable time. The tab keeps its URL, title, favicon, and a snapshot image, and `interactionState` restores its back and forward history when it wakes.
- **Profiles:** each profile gets an isolated `WKWebsiteDataStore(forIdentifier:)` (public since macOS 14) with its own cookies, storage, and cache. Spaces point at a profile.

## Chrome extensions

A Chrome extension can't load native code or talk to WebKit directly; it runs sandboxed JavaScript. WebKit's own WebExtensions runtime solves this on Apple platforms.

**Two Apple technologies with similar names.** Safari Web Extensions are packaged inside an app as an `.appex`, ship through the App Store, and run only in Safari. `WKWebExtension` is the newer WebKit API for third-party browsers: it loads a plain extension folder (`manifest.json`, scripts, icons) into Axo's own web views, managed by Axo's own controller. Safari never needs to be installed, running, or involved.

**Verified facts** (Apple developer documentation): `WKWebExtension`, `WKWebExtensionContext`, and `WKWebExtensionController` are public from macOS 15.4, iOS 18.4, iPadOS 18.4, and visionOS 2.4. They load unpacked folders through `init(resourceBaseURL:)`, support Manifest V2 and V3, and expose `unsupportedAPIs` on each context.

```swift
let controller = WKWebExtensionController()
let config = WKWebViewConfiguration()
config.webExtensionController = controller

let ext = try await WKWebExtension(resourceBaseURL: extensionFolderURL)
let context = WKWebExtensionContext(for: ext)
try controller.load(context)
```

The real work is the browser model: tab and window objects conform to `WKWebExtensionTab` and `WKWebExtensionWindow`, and the controller's delegate handles opening tabs and windows, action popups, and permission prompts, so calls like `chrome.tabs.query` return coherent results.

**Install flow**, matching Chrome's:

1. The user clicks "Add to Axo" on Axo's own page, or Axo intercepts the Chrome Web Store install button.
2. Axo downloads the `.crx` file.
3. Axo verifies the signature, strips the CRX3 header, and unzips the remaining zip into the profile's extensions folder.
4. Axo creates a `WKWebExtension` from that folder and loads it.

A CRX file starts with the 4-byte magic `Cr24` (both CRX2 and CRX3), then a 4-byte version, a 4-byte header length, the signed header, and finally the zip:

```swift
func zipData(fromCRX data: Data) throws -> Data {
    guard data.prefix(4) == Data("Cr24".utf8) else { throw CRXError.badMagic }
    let headerLen = data.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self) }
    return data.subdata(in: (12 + Int(headerLen))..<data.count)
}
```

Developer mode also sideloads unpacked folders, like `chrome://extensions`. Unzipping first is the safe default even if `init(resourceBaseURL:)` accepts archives.

**Native messaging** isn't automatic. Chrome's model is `chrome.runtime.connectNative()` talking to a native host over stdin and stdout with length-prefixed JSON, registered by a small host manifest. Axo routes these requests through the controller's delegate to the host process, which password managers like 1Password and Bitwarden rely on.

**Compatibility gaps.** Most popular extensions use the portable API subset and work. Chrome-only APIs such as `chrome.debugger`, `chrome.offscreen`, `sidePanel`, `identity`, and parts of `declarativeNetRequest` are missing, and some extensions sniff for Chrome. The extension manager shows each extension's `unsupportedAPIs` so users know what won't work, and Axo files WebKit bugs for real gaps. The Chrome Web Store may resist non-Chrome browsers, so developer-mode sideloading is the fallback. Orion (Kagi) is the precedent: a WebKit browser running Chrome and Firefox extensions, where most work and compatibility is ongoing work.

## Developer tools

There are two ways to expose WebKit's Web Inspector, and Axo uses both for different jobs.

| Route | How | Use in Axo |
| --- | --- | --- |
| Public | `isInspectable = true` on `WKWebView` (macOS 13.3+) and on `WKWebExtensionContext`; inspection happens in Safari's Develop menu | Development fallback and extension background pages; never the user-facing DevTools, since it depends on Safari |
| Private | `developerExtrasEnabled` preference adds "Inspect Element" with a docked inspector; `_WKInspector` gives `show()`, `close()`, and docking control | The built-in DevTools users see, opened with Cmd+Option+I |

```swift
webView.isInspectable = true
extensionContext.isInspectable = true
config.preferences.setValue(true, forKey: "developerExtrasEnabled")
```

The private route can change in any macOS release and would likely be rejected from the Mac App Store, which is one reason Axo distributes directly. Notarization doesn't check private API use. In practice the inspector is stable because Safari depends on the same machinery. Every private call lives in AxoInspector behind runtime checks, so a breaking update degrades gracefully. Orion and DuckDuckGo for Mac both ship in-app inspectors this way; DuckDuckGo's browser is open source (duckduckgo/apple-browsers) and is the reference to study for inspector wiring, tab management, and downloads.

## Arc features, mapped to WebKit

| Feature | How Axo builds it |
| --- | --- |
| Spaces and profiles | One `WKWebsiteDataStore(forIdentifier:)` per profile; each Space points at a profile |
| Favorites | A grid of icon tiles above the pinned tabs, shared by every Space of a profile (one web view per favorite, so it's the same page in each Space). Kept separate from pinned tabs in the UI: no titles, no folders. ⌘1–⌘9 open them |
| Pinned and today tabs | Pinned tabs remember a home URL and can reset to it; unpinned tabs auto-archive after a configurable period; folders are a tree in AxoCore. Pinned tabs and folders are Axo's bookmarks |
| Tab hibernation | Web view pool discards idle web views and restores them from `interactionState` |
| Command bar (Cmd+T) | Axo's own index over tabs, history, bookmarks, and actions, backed by SQLite FTS5 and a fast fuzzy matcher |
| Split view | Two or more mounted web views in one window, easy once the pool owns them |
| Peek | A temporary overlay tab for links opened from pinned tabs, promotable into the sidebar |
| Mini window | A small floating window for links opened from other apps, also a promotable temporary tab |
| Per-site CSS and JS | `WKUserScript` and `WKUserContentController`, optionally generated as a tiny local WebExtension to reuse the extension stack |
| Link routing rules | As the default browser, route incoming URLs to Spaces by source app or domain |

**Hard parts people underestimate.** Passwords and autofill come first, because users won't switch without them; Axo starts with password manager extensions plus Apple's passkey API rather than building its own manager. Importing from Arc matters for switching, and Arc keeps its sidebar structure in a local JSON file, so "import your Arc spaces" can be an onboarding headline. Downloads, permission prompts (camera, mic, location, notifications), picture in picture, find in page, and printing are each small, but together they are a large share of the work.

## Ecosystem integration

These are the features only a native browser can offer, and the core of the "native and fully integrated" pillar.

| Feature | API |
| --- | --- |
| Focus modes switch Spaces automatically | Focus filters through `SetFocusFilterIntent` |
| Shortcuts, Siri, and Spotlight actions (open morning tabs, save tab to a Space, search tabs) | App Intents |
| Continue a page on another device | Handoff with `NSUserActivity` |
| Find pinned tabs and history from Spotlight | Core Spotlight |
| Platform passkeys on the web | `ASAuthorizationWebBrowserPublicKeyCredentialManager` |
| Parental controls and app limits | ScreenTime framework's web usage API for third-party browsers |
| On-device page translation | Translation framework |
| Private tab summaries | Foundation Models framework, fully on device |

The interface also uses real menus, SF Symbols, system settings conventions, and the current macOS design language.

## Storage and sync

Axo has two very different kinds of data: a small, relational sidebar model that drives the UI constantly, and history that can reach hundreds of thousands of rows, is append-heavy, and is queried on every keystroke in the command bar. One GRDB database handles both.

| Need | GRDB feature |
| --- | --- |
| Reactive SwiftUI | `ValueObservation`, plus the GRDBQuery package for a `@Query`-style property wrapper |
| Swift 6 concurrency | `DatabasePool` is `Sendable`, with concurrent reads and a single writer |
| Command bar and history search | SQLite FTS5 in the same database |
| Schema changes with real user data | `DatabaseMigrator` for explicit, versioned migrations |

**Why not SwiftData or Core Data.** Neither has good full-text search, and both add object-graph overhead to write-heavy history. SwiftData's `ModelContext` isn't sendable, which is awkward under Swift 6. Their built-in CloudKit sync brings Core Data's restrictions: no unique constraints, every property optional or defaulted, no ordered relationships, and no control over conflict resolution. A sidebar that is constantly reordered needs explicit sort keys and real conflict handling, such as a tab moved on the Mac while it is archived on the iPad.

**Sync** uses CloudKit through `CKSyncEngine` for spaces, folders, and pinned tabs. It is the native choice, works through users' existing iCloud accounts, costs nothing to run, and needs no servers, which also keeps the open source story simple since contributors don't need to host a backend. `CKSyncEngine` doesn't care what the local store is, and fractional sort keys keep concurrent reorders from colliding.

## Distribution, licensing, and funding

**Distribution.** Axo ships as a notarized DMG with Sparkle for updates, outside the Mac App Store. App Store sandboxing makes the private inspector, becoming the default browser, importing other browsers' data, and native messaging hosts harder, which is why serious third-party Mac browsers distribute directly. Costs stay near zero: the $99 a year Apple Developer Program, update files on GitHub Releases with the appcast on GitHub Pages (#180), and CloudKit sync with no servers.

**Licensing.** Pick the license now so every dependency stays compatible with the 2028 open source release. MPL-2.0 is the likely fit (Firefox uses it); GPL-3.0 would prevent closed forks; Apache-2.0 is the most permissive, and is what DuckDuckGo chose. Keep secrets and signing configuration out of the repo from day one. Private WebKit APIs are fine in open source code, as DuckDuckGo's public codebase shows.

**Funding** starts free with sponsorships later. Sponsorships alone rarely fund full-time browser work: Firefox relies on default search deals, DuckDuckGo on its search business, and Arc ran on venture money. The closest precedent is Orion, free with a paid supporter membership (Orion+).

- **Now:** free, with GitHub Sponsors or Open Collective linked from the About window and website.
- **Public beta:** a founding supporter tier with light perks such as early builds, a supporter badge or app icon, and roadmap votes. Arc users who got burned are likely to pay to keep a browser alive.
- **Later, if needed:** optional paid extras outside core browsing, such as advanced on-device AI or extra sync capacity. A search partnership earns the most but may clash with the lean, user-first brand.

The free core stays genuinely complete; a free version that feels like a trial would cost the trust this audience gives.

## Features

Each milestone should be usable as a daily driver before the next one starts.

**Milestone 0: Project foundation**

- [x] Remove the SwiftData template; macOS-only target at macOS 27 with Swift 6, sandbox off, shared scheme, `.gitignore`
- [ ] Choose a license and add `LICENSE` (TBD for now)
- [x] Create the local Swift packages with test targets and wire them into the app (workspace, shared test plan, GRDB and GRDBQuery)

**Milestone 1: Core browser (MVP)**

- [x] Single window, vertical sidebar, tab list, navigation (back, forward, reload, address bar). The address field sits at the top of the sidebar, like Arc.
- [x] Tab model with web view pool and hibernation, including snapshots shown while a tab wakes and favicons stored per host. Snapshots are in memory only for now.
- [x] Downloads, find in page, basic permission prompts, printing. Camera and microphone prompts, JavaScript dialogs, and file uploads are done. Location is wired up but WebKit doesn't call its delegate, and web notifications have no public API (see `docs/webkit-gaps.md`).
- [ ] Keyboard shortcuts for all core actions (⌘T, ⌘L, ⌘W, ⌘P, ⌘F, ⌘G, ⇧⌘G, ⌘R, ⌘[, ⌘], ⌥⌘L are done; the rest come with their features)

**Milestone 2: Arc-style organization**

- [x] Spaces, each tied to a profile with isolated data. New Spaces share the current profile unless you choose a separate one, and deleting a Space keeps its profile. Managing profiles comes with Settings.
- [x] Pinned tabs with a home URL; unpinned tabs auto-archive after a set period (12 hours, like Arc; adjustable in Settings later). Closing an unpinned tab archives it, ⇧⌘T reopens it, and closing a pinned tab returns it to its home page.
- [x] Sidebar folders, nested, in the Pinned section like Arc. Moving a tab into a folder pins it, and deleting a folder keeps its contents. Dragging tabs onto folders is still to come; the context menu moves them for now.
- [x] Command bar (Cmd+T) over tabs, history, bookmarks, and actions, backed by FTS5. Pinned tabs serve as bookmarks, as in Arc; there's no separate bookmark store. History is per profile and records http(s) pages.
- [x] Set as default browser. Axo registers for http, https, and HTML, offers "Make Axo Your Default Browser" in the Axo menu and command bar, and opens links from other apps (in mini windows since Milestone 5).

**Milestone 3: Extensions and developer tools**

- [x] Install Chrome extensions from CRX files and unpacked folders (developer mode): verified CRX3, safe unzip, an install prompt listing what the extension can do, and one `WKWebExtensionController` per profile. Installing from the Chrome Web Store page comes later.
- [x] Extension toolbar, popups, and permission management: toolbar buttons with badges and popups, `chrome.tabs` and `chrome.windows`, an Extensions window (on/off, site access, remove, errors), and prompts for optional permissions, which are remembered.
- [x] Built-in Web Inspector, docked or separate, including extension background pages: ⌥⌘I and ⌥⌘C, Inspect Element, and Inspect Background Page. All private API is in AxoInspector behind runtime checks, with Safari's Develop menu as the fallback.
- [x] Test targets: Bitwarden and uBlock Origin Lite install and run from their Chrome Web Store packages (an opt-in test suite, see the AxoExtensions README). Bitwarden needed Axo to report a Safari-style user agent. Native messaging, which Bitwarden's desktop app connection needs, and `chrome.notifications` are still missing.

**Milestone 4: Switching and daily-driver polish**

- [x] Import from Arc (Spaces with pinned tabs and folders, favorites, open tabs, history) and Chrome (bookmarks, history), in the new AxoImport package. Each custom Arc profile becomes an Axo profile. Chrome bookmarks become pinned tabs in an "Imported from Chrome" folder, since pinned tabs serve as bookmarks.
- [ ] Passkeys through Apple's web browser passkey API. **Blocked** on Apple granting the managed entitlement `com.apple.developer.web-browser.public-key-credential` (see `docs/webkit-gaps.md`). Without it, Axo's web views report no platform authenticator. Once it's granted, the first slice is sign-in and creation (`navigator.credentials.get` and `create`) for platform passkeys. Autofill-style conditional mediation and security keys come after.
- [x] Picture in picture; camera, mic, location, and notification permissions.
  - Picture in picture works through a private preference in AxoInspector, and element fullscreen is now on.
  - Camera, microphone, and location answers are saved per profile and site (`sitePermission` table), with a Site Settings popover beside the address field.
  - Location works once Axo keeps a `CLLocationManager`. macOS asks the first time the person allows a site.
  - Web notifications are still blocked: there's no public API (see `docs/webkit-gaps.md`).
- [x] Full VoiceOver and keyboard accessibility audit.
  - Every sidebar action has a menu command or shortcut (Tabs and Spaces menus), and folder rows are selectable.
  - VoiceOver gets actions for moving rows and opening folders, and announcements for changes it couldn't otherwise follow.
  - Focus returns to the page when overlays close.
  - `AccessibilityAuditTests` runs Xcode's accessibility audit on every screen and fails on any issue except a short list of containers macOS creates. Contrast isn't part of the audit (see the test).

**Milestone 5: Power features**

- [x] Split view: 2–4 tabs side by side or stacked, saved as one sidebar row (`tabSplit` table), pinnable and movable into folders like a tab. Importing Arc's split views as splits (they're flattened today) is still to do.
- [x] Peek overlay for links opened from pinned tabs: links to other sites and new-window links open in a card over the pinned tab, and can be opened as a tab or in a split view. Peek isn't saved.
- [x] Mini window for links opened from other apps: each link opens in its own small window and can move into the current Space as a tab (Open in Axo, ⌘O). It isn't saved until then.
- [x] Link routing rules that send links to specific Spaces: by domain (with subdomains) or by the app that sent the link, managed in the new Settings window (⌘,). Matching links open as tabs in the rule's Space; others still open in mini windows. The sending app is only known when Axo is already running.
- [x] Per-site custom CSS and JS: for a domain and its subdomains, in every profile. CSS is added before the page renders, in an isolated world. JavaScript runs in the page once it loads. Edit them with Customize This Site… or in Settings.

**Milestone 6: Ecosystem integration**

- [x] Focus filters that switch Spaces automatically: add Axo's "Show a Space" filter to a Focus. Axo shows that Space while the Focus is on and returns to the earlier Space when it ends.
- [x] App Intents and Shortcuts actions: Open in Axo, Show Space (for "morning tabs" kept in a Space), Find Tabs, Show Tab, Get Current Tab, and Save Tab to Space. Siri and Spotlight phrases come through an `AppShortcutsProvider`.
- [x] Handoff and Spotlight indexing of pinned tabs and history: the window offers its page through Handoff and opens pages handed off to it. Spotlight indexes pinned tabs from every Space and the 500 most recent history pages, and opens the result picked.
- [x] Screen Time web usage support: an `STWebpageController` over each visible page reports its URL per profile and shows Screen Time's block screen when a site is over its limit. It lives in AxoWeb rather than AxoIntegration because it has to sit on top of the web view. Removing history from Screen Time (`STWebHistory`) comes with a Clear History command.
- [x] On-device page translation and tab summaries: View › Translate Page (and the command bar) detects the page's language with NaturalLanguage and translates its text into the person's preferred language with the Translation framework; a bar above the page offers Show Original. Summarize Page, a toolbar button, writes a short summary with the on-device Foundation Models model and says plainly why when Apple Intelligence isn't available. Translation lives in AxoUI, because its session comes from a SwiftUI modifier; the summarizer is in AxoIntegration and the page text helpers in AxoWeb.

**Mac interface pass (October 2026, between Milestones 6 and 7)**

- [x] Sidebar footer: Settings, Space dots in a glass capsule, New Space.
- [x] Settings: General (navigation bar in the sidebar or above the page), Profiles, and Spaces (name, profile, color, icon, order).
- [x] Favorites: a profile-wide grid above the pinned tabs (decided in October 2026: favorites are new and separate; pinned tabs and folders stay per Space as bookmarks).

**Interface 1.0 (planned November 2026; plan in `docs/ui-plan.md`)**

The design canvas made in November 2026 has a board for every area of the Mac, iPhone, and iPad interface. `docs/ui-plan.md` turns it into phases of one-PR items mapped to GitHub issues, with the decisions made for it on November 14, 2026 (favorites sync, no notice for synced Spaces, iOS extensions installed the Safari way, Sparkle on the Mac only, the boards' proposals accepted, and Google as the default search engine). It continues the UI issue order set in November 2026 (#135, #107, #137, #136, #112, the command bar, #110, #133) and adds the rest of the boards.

- [x] Sidebar footer buttons sized like the toolbar's (#135) and the toolbar tint from the page's color (#107).
- [ ] Phases 1 to 7 on the Mac: the window, sidebar interactions, command bar, page tools and prompts, Settings and the Extensions window, lists and flows, and system integration.
- [ ] Phase 9 on iPhone and iPad, with Milestone 7.

**Chromium engine on the Mac (decided October 2026; design in `docs/chromium-engine.md`)**

The remaining work is tracked as GitHub issues under [#65](https://github.com/perezstudio/axo-browser/issues/65) (label `chromium`), each with its approach and when it's done.

- [x] Phase 0: the `WebEngine` and `EnginePage` seam in AxoWeb, with WebKit behind it as `WebKitEngine`, no raw web views in AxoUI, downloads driven through engine-neutral `DownloadItem` calls, and a fake engine for the pool's tests.
- [x] Phase 1: the `axo-chromium` repository and the engine framework, rendering tabs in Axo behind a debug setting (October 2026). Publishing the framework as a downloadable, versioned artifact moved to Phase 3's packaging.
  - [x] The private `perezstudio/axo-chromium` repository, pinned to Chromium 156.0.8078.48 (Extended Stable), with sync and throttled build scripts.
  - [x] The engine runs inside an AppKit app: `AXOApplication`, `AXOEngine` (Chromium's loop nested in AppKit's), `AXOProfile`, and `AXOPage` load a page in the fork's test shell and quit cleanly. One small Chromium patch.
  - [x] The `AxoChromium` Swift package with `ChromiumEngine`, and the `ChromiumEngine` debug setting: Debug builds embed the engine from a sibling `axo-chromium` checkout, and every tab then runs on Chromium. `ChromiumEngineUITests` (opt-in) loads a tab and checks it ran in Chromium.
- [x] Decided in October 2026: the Mac runs only on Chromium, with no WebKit fallback or debug setting. If the engine can't load, Axo says why and quits. Axo declares the usage descriptions and app entitlements Chrome does (Bluetooth, USB, printing, Photos, audio capture, passkeys), because the engine runs in Axo's process. Test runs stay on WebKit until Phase 4.
- [ ] Phase 2: the hidden tab model and Chrome extensions (Bitwarden, uBlock Origin Lite, native messaging, Chrome Web Store installs).
  - [x] Decided: real, hidden Chrome `Browser` windows holding the current Space's tabs, and hibernation by Chrome's discarding (see `docs/chromium-engine.md`).
  - [x] Pages live in a hidden Chrome window's tab strip (one per profile for now), and an unpacked Manifest V3 extension loaded into the profile finds the page through `chrome.tabs.query` (the fork's `scripts/test_extension_tabs.sh`).
  - [x] Axo's windows and Spaces in the engine API: one hidden window per profile holding the current Space's live tabs, switching with the Space, and two-way sync with the sidebar. A tab an extension opens becomes a sidebar tab that keeps its page; one it closes closes; one it selects is selected. Checked in the fork's `scripts/test_engine.sh` and Axo's package tests.
  - [x] Favorites in the window: the profile's favorites come first, so extensions see a selected favorite as the active tab.
  - [x] Hibernated tabs (#43, API version 29): Chromium tabs hibernate the way Chrome discards them (in place, `WebContentsDiscard`), so the page stays, without its renderer, with its back and forward history and its tab in the engine's window; extensions still list it, as `discarded`. Waking loads it again, showing its snapshot meanwhile. Chrome's own discards (an extension's `chrome.tabs.discard`, memory pressure) hibernate the tab in Axo too. Develop › Hibernate Background Tabs hibernates every hidden tab at once, to check it by hand. Tabs not loaded since launch still aren't in the engine's window, so extensions don't see them, and history isn't kept across launches (`navigationState`).
  - [ ] Still to sync: extensions moving tabs (placing them among pinned tabs, folders, and splits).
  - [x] Toolbar buttons and popups through the engine (API version 7): Axo's toolbar shows Chromium extensions' buttons with badges, and their popups open in Axo's popover sized to fit. The Extensions window lists, turns on and off, and removes them, and installs unpacked folders. `ChromiumEngineUITests` checks a badge and a popup with the real engine.
  - [x] `.crx` installs (API version 8): the Extensions window checks a package and shows what it can do in Axo's install prompt, as with WebKit, then Chrome's installer installs it and turns it on with the approved permissions.
  - [x] Popups extensions open themselves (`chrome.action.openPopup`, API version 9), which 1Password uses from its click handler.
  - [x] Bookmarks are the sidebar (API version 17): `chrome.bookmarks` sees the favorites as the bookmarks bar and each Space as a folder of its pinned tabs and folders, and extensions' changes (create, rename, move, remove) change the sidebar. Axo's database stays the only copy; the engine mirrors it into Chrome's bookmark model with no patch.
  - [x] History (API version 18): the engine keeps Chrome's own history as a hidden copy of Axo's, recording page visits itself, because visited links (partitioned per site, rebuilt from it at launch) and `chrome.history` and `chrome.topSites` come from it. Decided in October 2026 over saving none and feeding visited links from Axo, which needed a migration, a launch-time replay, and a patch. What changes Chrome's copy without a page visit (`chrome.history.addUrl`, deletions from `chrome.history` or `chrome.browsingData`) reaches Axo's history; Chrome's expiry of old visits doesn't. Deleting history in Axo deletes Chrome's copy too (#59, API version 45). Clearing a profile's website data keeps both.
  - [x] Profiles (#57, API version 46): the engine loads a profile off the main thread, with its pages and windows waiting for it, and deleting a profile in Axo deletes its Chromium folder. The database records each deleted profile (`profileDeletion`, migration `v25-profile-deletions`) until its data is certain to go, so a deletion that quitting cut short, or one that came through iCloud, is finished at the next launch.
  - [ ] Still to map: downloads to Axo's Downloads, sessions to Axo's archive, and tab groups to folders.
  - [x] The Allow User Scripts switch (API version 16): the Extensions window shows it for extensions that use `chrome.userScripts`, as Chrome does.
  - [x] Extensions' side panels (API version 15): `chrome.sidePanel` panels show natively beside the page, opened by the API or the extension's toolbar button.
  - [x] Axo's own context menu on Chromium pages (API version 14): links, images, selections, editing and spelling, Back/Forward/Reload, and extensions' `chrome.contextMenus` items, as a native menu.
  - [x] Axo's prompts instead of Chrome's dialogs (API version 13): permission requests, installs, and uninstall confirmations are Axo alerts; screen sharing (extensions' and pages') asks screen or window, then opens macOS's own picker; OAuth sign-in pages open in an Axo window.
  - [x] Extension keyboard shortcuts (API version 12): `chrome.commands` shortcuts are menu items under Tabs › Extension Shortcuts and work while a page has focus; key presses a page doesn't use reach Axo's menu, which also fixed Axo's own shortcuts on Chromium pages.
  - [x] Extensions' windows (API version 11): `chrome.windows.create` popups open as Axo mini windows sized as asked, and normal windows open their tabs in the sidebar, instead of Chrome's own windows.
  - [x] Native messaging (API version 10): the engine also finds hosts registered for Google Chrome, where apps like 1Password register theirs.
  - [x] Chrome Web Store installs: the store's own install button works, with Axo's install prompt, and Chrome's "Extension added" dialog never shows (the fork's `patches/0012`). Extensions update from the store as in Chrome (the engine's `scripts/test_updates.sh`), except that an update asking for new permissions turns the extension off with no prompt yet. A failed install from outside the store (a `.crx` from a website) shows no message yet.
  - [x] Inspecting extensions on Chromium (#45, API version 26): service workers and background pages from the Extensions window, popups from Develop › Inspect Extension Popup, their toolbar button's menu, or the Extensions window, including popups extensions open themselves (kept open until their DevTools closes), and side panels from their header's menu, each in its own DevTools window.
  - [x] Updates that ask for more access wait for the person (#130, API version 40): the Extensions window and menu say so, and a sheet lists only the new access, with Keep It Off and Allow.
  - [x] Pinned extensions (#131, API version 39): only pinned extensions get a toolbar button, kept in Chrome's own pinned state, with the rest in the Extensions menu; new installs start pinned. The Extensions window shows any profile's extensions.
  - [ ] Still to come for extensions: site access settings.
  - [ ] Bitwarden and uBlock Origin Lite passing the real-extension tests on Chromium. So far, both real packages install enabled, show their toolbar buttons, and open their popups in the fork's test shell (`--package-test`); a test of their features in Axo is still to come.
- [ ] Phase 3: permissions, downloads, dialogs, DevTools, Widevine, packaging, and performance against the WebKit build.
  - [x] Chromium pages' camera and microphone, screen sharing, file uploads (folders too), JavaScript dialogs (`alert`, `confirm`, `prompt`, and "Leave this page?"), and page full screen, through Axo's own prompts, Open panel, alerts, and window (API version 20). File System Access pickers (`showSaveFilePicker`, `showOpenFilePicker`, `showDirectoryPicker`) open Axo's Save and Open panels, and their follow-on questions (view or edit access, restricted folders, dangerous files) are Axo's alerts (API version 32, #48). Pages a page opens (`window.open`, `target="_blank"`) keep their opener and request: a tab after the opener, or a mini window for a sized popup. Popups need a click or key press, as in Safari.
  - [x] Notification and clipboard prompts on Chromium pages (#47, API version 30): Axo's prompts, saved per site like the camera's and changeable in Site Settings. Chrome keeps these answers itself (pages read them without asking), so Axo sets Chrome's copy whenever its own changes and at launch. A prompt with no answer saves nothing anywhere, and at launch and after clearing website data each profile's answers in Chrome are replaced with Axo's. Allowed notifications post as macOS notifications from Axo's own process, under Axo's name, persistent ones included (the fork's `patches/0015`, API version 31), never in test runs; a page asking to be shown after a click (`window.focus()`, `clients.focus()`) selects its tab, in its Space, and brings the window forward. Known gaps: a persistent notification goes away on its own unless the person sets Axo to Alerts; `clients.openWindow()` from a click doesn't bring the window forward. Other kinds (MIDI, sensors, storage access) are still refused.
  - [x] Find in page on Chromium pages (#40), with Chromium's own find.
  - [x] Scripts in pages on Chromium (#41, API version 21), so translation, summaries, and favicons work there: isolated worlds of Axo's own, apart from the page's and extensions' scripts.
  - [x] Swipes go back and forward on Chromium pages (#97): with "Scroll left or right with two fingers", through Chrome's own history swiper and its arrow overlay; with "Swipe with three fingers", through Axo's page view (`ChromiumPageView`), since Chrome handles that one in its Views window. Checked by hand on a trackpad. Safari's sliding page is #144.
  - [x] Snapshots of Chromium pages (#42, API version 28), so hibernated Chromium tabs show their picture while they restore: the engine copies the page's last frame (`CopyFromSurface`, as Chrome's tab thumbnails do, keeping a just-hidden page rendering while it copies). On both engines the pool now takes the snapshot when a tab is hidden, once per change, rather than when it hibernates, and encodes it off the main actor. Known gap: scrolling and in-page changes (no navigation or load) don't make a new snapshot, so such a tab wakes showing the older picture.
  - [x] Hovering a link shows where it goes (#95, API version 27): a status label at the bottom corner of the page, on both engines, that moves to the other corner while the pointer is near it. Chromium reports the link through `UpdateTargetURL`; WebKit has no public API for it, so a script in Axo's own isolated world follows real mouse and focus events. As in Chrome, a link with focus that didn't come from a click shows too. Known gaps: the label stays over the page's corner while DevTools is docked there, rather than following the page; after switching back to a tab whose link still has focus, the label shows again only once focus moves; and scrolling shows whatever link ends up under the pointer, rather than hiding the label.
  - [x] Back and Forward restore Chromium pages from Chromium's back/forward cache, with their state, as in Chrome. Each tab keeps at most three pages cached (Chrome keeps six), which Chromium also drops after ten minutes and under memory pressure, and hibernating a tab drops them all. Known gaps: a translated page restored from the cache still shows its translation while Axo treats it as untranslated, so Show Original isn't offered and only a reload brings the original back (WebKit's own page cache already behaves this way); and idle memory with cached pages (up to three extra renderers per tab for ten minutes) isn't measured yet.
  - [x] Downloads on Chromium (#44, API version 22): pages' downloads, the ones Axo starts (Download Linked File, Download Image), and extensions' background downloads go where Axo chooses and show in its downloads list, instead of Chrome's folder or file picker; Chrome keeps partial files in Axo's downloads folder too. Files Chrome flags only for their type (a .dmg from a site first visited today) or for coming over plain http finish, as on Safari, with macOS's quarantine check guarding them; a Safe Browsing verdict stops the download. Known gaps: a page's second download without a click is blocked, because Axo's permission prompt doesn't handle Chrome's "download multiple files" permission; and an interrupted download can't be resumed.
  - [x] DevTools on Chromium pages (#66, API version 24): ⌥⌘I and ⌥⌘C open Chrome's own DevTools docked in the page's area, to the bottom or a side, with its divider and dock-side menu, through Chrome's `DevToolsWindow` (the fork's `patches/0014`). Undocked, it opens in a native window of Axo's (#140, API version 25).
  - [x] Link clicks on Chromium pages ask Axo first (#39), so links leaving a pinned tab's site open in Peek as on WebKit, redirects included. Modifier clicks (⌘-click) are Chromium's new tabs, which arrive as opened pages. Known gap: a page's "Leave this page?" appears before Axo is asked, since Chromium runs `beforeunload` in the renderer first.
  - Still to do, from PR #38's red-team review (October 2026): tabs Chrome moves between windows (`chrome.tabs.move`), and `chrome.windows.create` reusing the Space's window, aren't followed yet.
- [ ] Phase 4: prove one Chromium update, then ship the Mac on Chromium and remove WebKit, AxoExtensions, and AxoInspector from it.

**Milestone 7: Sync and iOS**

- [ ] CloudKit sync of spaces, folders, pinned tabs, and favorites. Built in AxoSync (profiles, Spaces, folders, and pinned tabs; last change wins per record; an untouched Home Space merges into the synced ones on a device's first sync) with an iCloud pane in Settings, on by default. Waiting on the iCloud container `iCloud.com.perezstudio.Axo` and a signed Release build to check with real devices.
- [ ] iPhone and iPad app sharing AxoCore, AxoPersistence, and AxoSync. Decided in October 2026: AxoWeb and AxoUI's model are shared too, with the Mac chrome behind `#if os(macOS)` and separate iPhone and iPad chrome. The iOS app is its own target ("Axo iOS", bundle ID `com.perezstudio.Axo.iOS`) in the same project, shipped through the App Store, so it never uses private WebKit API.
  - [x] Shared packages build and pass their tests on iOS (AxoPersistence, AxoCore, AxoSync, AxoWeb, and AxoUI's model).
  - [x] First iOS slice (the `AxoiOS` target, AxoUI's `MobileBrowserView`): Spaces, folders, and pinned tabs (synced once iCloud works), open tabs, an address and search bar, back and forward, and hibernation. iPad gets a sidebar like the Mac; iPhone a Space and tab list with a bottom address bar. No extensions, downloads, or developer tools yet.

**Polish and integration backlog (added October 2026)**

Features beyond the milestones above, each a GitHub issue with its approach and when it's done. They come after the Chromium work they depend on and aren't ordered among themselves yet. Each issue still has open decisions, defaults, and engine details to settle before work starts (written in the issue).

- Pages (engine work, also tracked under [#65](https://github.com/perezstudio/axo-browser/issues/65)):
  - [x] [#95](https://github.com/perezstudio/axo-browser/issues/95) Show a link's URL when hovering it.
  - [x] [#96](https://github.com/perezstudio/axo-browser/issues/96) Connection security indicator and certificate details: a lock, a not-secure mark, or a "Not Private" chip in the address bar, opening the connection's details and macOS's certificate view.
  - [x] [#178](https://github.com/perezstudio/axo-browser/issues/178) Axo's own error pages and warnings: Can't Connect with the surprised Axo, and certificate and dangerous-site warnings with Go Back as the default.
  - [x] [#97](https://github.com/perezstudio/axo-browser/issues/97) Swipe back and forward with two fingers on Chromium pages.
  - [x] [#98](https://github.com/perezstudio/axo-browser/issues/98) Ask before links open other apps (`mailto:`, `zoommtg:`, and the rest): Axo asks, naming the site and the app, remembers Always Allow per site and scheme (listed in Site Settings), and says when no app opens a link, on both engines (API version 33).
  - [ ] [#99](https://github.com/perezstudio/axo-browser/issues/99) Now Playing and media keys for tabs playing media.
  - [ ] [#117](https://github.com/perezstudio/axo-browser/issues/117) Throttle page resizes during sidebar, split, and window resizing.
- Memory and energy:
  - [ ] [#100](https://github.com/perezstudio/axo-browser/issues/100) A tab lifecycle policy: freeze, hibernate, and protect tabs by rule, including memory pressure.
  - [ ] [#115](https://github.com/perezstudio/axo-browser/issues/115) Time asleep doesn't count toward hibernation, and no burst of hibernations after waking.
  - [x] [#42](https://github.com/perezstudio/axo-browser/issues/42) Snapshot pages when they're hidden rather than when they hibernate (with Chromium's snapshots).
  - [ ] [#116](https://github.com/perezstudio/axo-browser/issues/116) A Tab Lifecycle window in the developer tools (after #100).
- Tabs and navigation:
  - [x] [#101](https://github.com/perezstudio/axo-browser/issues/101) ⌃⇥ switches to recently used tabs.
  - [ ] [#112](https://github.com/perezstudio/axo-browser/issues/112) History menus on Back and Forward.
  - [ ] [#102](https://github.com/perezstudio/axo-browser/issues/102) Unread badges on favorites and pinned tabs, from page titles.
  - [ ] [#108](https://github.com/perezstudio/axo-browser/issues/108) Short tab titles, made on device.
  - [ ] [#104](https://github.com/perezstudio/axo-browser/issues/104) Close meeting launch pages after they open the app (after #98).
- Window and feedback:
  - [x] [#134](https://github.com/perezstudio/axo-browser/issues/134) The sidebar's address bar looks and works like Arc's: a pill showing the site, editing the full address in the command bar (click or ⌘L), with Copy Link (⇧⌘C), Site Settings, a loading line, a Not Secure mark for plain-http sites, "Show full website address", and View › Hide Address Bar in Sidebar. Certificate details wait for #96, and Copy Link's on-screen notice for #103. It is as tall as the favorites' tiles, and Settings › General › "Edit the address in" can edit it right in the sidebar, with suggestions below, as in Dia.
  - [x] [#84](https://github.com/perezstudio/axo-browser/issues/84) Swipe between Spaces on the sidebar with two fingers, as in Arc: every Space is its own page, always drawn (the shown one live, the others from their kept rows: pinned tree, tabs, splits, favorites, remembered selection), so a swipe moves the next page in under the fingers and locks onto it when they lift, with nothing loading. A quarter of the way, or a flick, switches; the ends rubber-band; vertical scrolling of the tabs is kept apart. The address bar stays put; each page shows all of its profile's favorites, held still between two Spaces of one profile. Keyboard and menu switches slide too. Space appearances changing with the slide come with Space themes (#137).
  - [x] [#103](https://github.com/perezstudio/axo-browser/issues/103) Brief on-screen notices for actions, with Undo: "Link copied" in the sidebar's address bar (over the page when it's hidden), closing a tab with Undo, moving to a folder, and Favorites. ⌘Z isn't bound to Undo, since pages and fields own it; ⇧⌘T reopens a closed tab as before.
  - [x] Tab row polish: a close button on hover, unload for pinned tabs ([#69](https://github.com/perezstudio/axo-browser/issues/69)); a spinner while the page loads ([#70](https://github.com/perezstudio/axo-browser/issues/70)); rows without a live page dimmed ([#72](https://github.com/perezstudio/axo-browser/issues/72)); dragging rows between Pinned, folders, the tabs section, and Favorites ([#77](https://github.com/perezstudio/axo-browser/issues/77)); crashed and unresponsive pages, with Reload and Wait, in the row and the page's place ([#75](https://github.com/perezstudio/axo-browser/issues/75)); a hover card with the page's title, address, and picture ([#76](https://github.com/perezstudio/axo-browser/issues/76)).
  - [x] [#81](https://github.com/perezstudio/axo-browser/issues/81) Tab actions: Duplicate (with history, on Chromium through the engine's `navigationState`), Copy Link, Move to Space (not a split's tabs), Close Other Tabs, and Close Tabs Below (with Undo, and reopening in their order), Mute Tab and Unmute Tab (#71), moving to another profile's Space (which reloads the tab there with that profile's data, as in Arc, decided in #81), and Reopen Closed Tab in the sidebar's empty-area menu.
  - [x] [#107](https://github.com/perezstudio/axo-browser/issues/107) Tint the toolbar from the page's color: with the navigation bar above the page, the toolbar takes the page's `theme-color` (or the color at its top), with a setting to turn it off.
  - [x] [#137](https://github.com/perezstudio/axo-browser/issues/137) Space themes for the window's background, like Arc's: one color or a gradient of up to three, a light, dark, or automatic mode, transparency (the desktop through the system's blur), and grain, edited with a live preview from a Space's menu, the Spaces menu, or Settings › Spaces, with Done and Cancel. Colors are adjusted just enough to keep the sidebar's text readable, Reduce Transparency and Increase Contrast are honored, and themes sync. The theme covers the sidebar, its footer, and the toolbar above it; the page card (#67) and the top tab bar (#136) take it too.
  - [x] [#136](https://github.com/perezstudio/axo-browser/issues/136) Tabs at the top, as an alternative to the sidebar (Settings › General › Show tabs): a tab bar on the Space's theme with the window's controls, the favorites in a container named after the Space (its name opens the Spaces menu), the pinned tabs as a group, each pinned folder as a collapsed group that opens a menu, today's tabs (a split as one tab), and New Tab, with the page's control bar under it. Hiding the tab bar leaves the page as a card the bar floats in over from the top edge. Same data as the sidebar, so switching loses nothing. New Tab in a folder, tabs shrinking before they scroll, and dragging tabs on the bar come later (#77).
  - [x] [#110](https://github.com/perezstudio/axo-browser/issues/110) Site Settings becomes one panel for the current site: the panel, the extensions that can run on the site with their pins, the site's customization, and clearing one site's data. Changing an extension's site access from it comes with #54.
  - [ ] [#109](https://github.com/perezstudio/axo-browser/issues/109) Sidebar media player for tabs playing in the background (after #71 and #99).
  - [ ] [#113](https://github.com/perezstudio/axo-browser/issues/113) Capture a page: a region, the visible area, or the whole page.
  - [ ] [#120](https://github.com/perezstudio/axo-browser/issues/120) Esc in Peek goes to the page first when it's using it; a second press closes Peek.
- Command bar:
  - [x] [#121](https://github.com/perezstudio/axo-browser/issues/121) Rank by typed pages, match quality, recent tabs, and past choices.
  - [x] [#122](https://github.com/perezstudio/axo-browser/issues/122) Narrow results while typing instead of starting over.
  - [x] [#123](https://github.com/perezstudio/axo-browser/issues/123) Search and run any menu command.
- Ecosystem integration:
  - [ ] [#105](https://github.com/perezstudio/axo-browser/issues/105) AppleScript support for windows, Spaces, and tabs.
  - [ ] [#106](https://github.com/perezstudio/axo-browser/issues/106) A global shortcut that opens a new mini window from any app.
- Organization:
  - [ ] [#111](https://github.com/perezstudio/axo-browser/issues/111) Folders that follow a feed (RSS, Atom, JSON Feed).
  - [x] [#118](https://github.com/perezstudio/axo-browser/issues/118) Undo and Redo for sidebar and organization changes.
  - [ ] [#119](https://github.com/perezstudio/axo-browser/issues/119) Database backups, and restoring from them when the database is damaged.
- Developer practices:
  - [ ] [#124](https://github.com/perezstudio/axo-browser/issues/124) A debug check that every live page belongs to a tab, favorite, Peek, or mini window.
  - [ ] [#125](https://github.com/perezstudio/axo-browser/issues/125) Shared accessibility identifiers for the app and its UI tests.

## Performance budgets

Track five metrics every release and compare against Safari, Chrome, and Arc; publish them once they're competitive.

| Metric | Target |
| --- | --- |
| Cold launch time | To set after Milestone 1 baseline (empty shell: about 0.46 s, `testLaunchPerformance`, October 2026) |
| Idle window memory | To set after Milestone 1 baseline |
| Memory per hibernated tab | To set after Milestone 1 baseline |
| Energy impact, 20 tabs open | To set after Milestone 1 baseline |
| Command bar query latency | History search over 50,000 pages: 4 ms median, 8 ms worst (debug build, October 2026, `searchingFiftyThousandPagesStaysFast`). Target: under 16 ms per keystroke |

## Portfolio and open source track

This runs alongside development, not after it, because code nobody can see does little for a portfolio.

- **Early packages:** open source the CRX installer, the WebExtension tab and window adapters, and the hibernation manager well before 2028.
- **Upstream WebKit:** file precise bugs on bugs.webkit.org when `WKWebExtension` gaps appear, and aim to land patches. Reviewers are largely Apple engineers.
- **Writing:** short technical posts on hard problems (tab hibernation, extension compatibility, choosing SQLite over SwiftData).
- **Craft:** extra polish on the mascot, animations, and accessibility.
- **Positioning:** present Axo as its own product, not an Arc clone.

## Risks

| Risk | Mitigation |
| --- | --- |
| Private inspector API breaks after a macOS update | Isolated in AxoInspector with runtime checks and a public fallback |
| Chrome-only APIs missing in `WKWebExtension` | Show `unsupportedAPIs` in the extension manager; contribute fixes upstream |
| Chrome Web Store resists non-Chrome browsers | Developer-mode sideloading of CRX files and unpacked folders |
| Competing native Arc alternatives (Ora, Aura) | Differentiate on real extension support, built-in DevTools, and deep ecosystem integration |
| Scope creep | Each milestone must be a usable daily driver before moving on |
| No passwords or autofill means users won't switch | Support 1Password and Bitwarden extensions with native messaging early, plus Apple's passkey API |
| No WebExtension layer on Linux or Windows | Prove the product on Apple platforms first; revisit Linux only if demand justifies building the runtime |
| Chromium updates become a treadmill | Axo's code lives in `axo/` and behind a stable framework API, with patches as a last resort; track Extended Stable; build against Beta in CI |
| The hidden tab model drifts from the sidebar, so extensions see the wrong tabs | One owner (`axo/`) for the mirror, tested through `chrome.tabs` in `RealExtensionTests` |
| Chromium uses more memory and energy than WebKit | Keep hibernation and the performance budgets; compare against the WebKit build before Phase 4 |
| Sponsorships don't cover the work | Near-zero running costs, a founding supporter tier, and optional paid extras later |

## Decisions and open questions

| Decision | Reason |
| --- | --- |
| Name: Axo, axolotl mascot | Playful, short, and the regeneration story fits the maintenance promise |
| GRDB/SQLite as the only database | FTS5 search, write-heavy history, Swift 6 concurrency, and sync control in one store |
| CloudKit via `CKSyncEngine` | Native, no servers, explicit conflict handling |
| Direct distribution, no Mac App Store | Private inspector API, default browser, and native messaging are simpler outside the sandbox |
| macOS 27 minimum | Keeps the code simple with no availability checks; `WKWebExtension` is public since 15.4 |
| Solid head symbol for logo and app icon | One mark everywhere; holds up down to 16 px |
| Nunito with SF Pro | Rounded display type that echoes the symbol, system font keeps the app native |
| Chromium fork on the Mac, WebKit on iPhone and iPad (October 2026) | Extension gaps and site compatibility. iOS keeps WebKit because the App Store requires it outside the EU |

Open questions:

- [ ] Final license and which packages to release first
- [ ] Chromium fork: repository hosting and CI, Widevine licensing, and the other questions in `docs/chromium-engine.md`
- [x] Raise the minimum target to the latest macOS for newer APIs? (Yes: macOS 27, October 2026)
- [ ] Sponsorship setup and a possible supporter tier
- [x] Mascot design and visual identity (settled, see Brand)
- [ ] Trademark, domain, and App Store name checks for Axo
- [x] Default search engine: decided in November 2026, Google by default, with Bing and DuckDuckGo as the alternatives offered in Settings › Search (#132). No search step at onboarding. Searches go to Google (`SearchEngine.default`, #172).
