// AxoEngine's stable API, as Objective-C protocols.
//
// Axo never links AxoEngine: it loads the framework at runtime (it's large, and only machines
// that build Chromium have it), finds the classes by name, and talks to them through these
// protocols. Axo keeps an identical copy of this file (Packages/AxoChromium); the two must
// match, and AXO_ENGINE_API_VERSION says which version a framework implements.
//
// Classes: AXOApplication (an NSApplication subclass), AXOEngine, AXOEngineConfiguration,
// AXOProfile, AXOWindow, AXOPage, AXODownload, AXOExtension, AXOExtensionAction, and
// AXOExtensionPopup, each adopting the protocol of the same name. Every class
// is main-thread only, like AppKit, and completion handlers run on the main thread.
//
// Every protocol is NS_SWIFT_UI_ACTOR, so Swift treats the API as main-actor isolated, which it
// is. Raise AXO_ENGINE_API_VERSION whenever anything in this file changes.

#import <AppKit/AppKit.h>

#define AXO_ENGINE_API_VERSION 46

NS_ASSUME_NONNULL_BEGIN

@protocol AXOPage;
@protocol AXOPageDelegate;
@protocol AXOWindow;
@protocol AXOWindowDelegate;
@protocol AXOExtension;

/// What an extension may do on a site (`-[AXOProfile extensionSiteAccessForURL:]`).
typedef NS_ENUM(NSInteger, AXOExtensionSiteAccess) {
  /// It can't read or change the site.
  AXOExtensionSiteAccessNone = 0,
  /// It can read and change the site (its host permissions or content scripts cover it).
  AXOExtensionSiteAccessGranted,
  /// It asks to, and runs there only when allowed (Chrome's withheld host permissions).
  AXOExtensionSiteAccessWithheld,
};

/// Why an extension is off (`AXOExtension.disableReasons`).
typedef NS_OPTIONS(NSUInteger, AXOExtensionDisableReason) {
  AXOExtensionDisableReasonNone = 0,
  /// The person turned it off, or something turning it on undoes (another extension through
  /// chrome.management, a reload, an external install).
  AXOExtensionDisableReasonByPerson = 1 << 0,
  /// An update asks for permissions it wasn't granted.
  AXOExtensionDisableReasonNewPermissions = 1 << 1,
  /// Chrome's own reasons, which turning it on can't clear (corrupted, blocklisted, unsupported,
  /// policy).
  AXOExtensionDisableReasonOther = 1 << 2,
};
@protocol AXOExtensionAction;
@protocol AXOExtensionPopup;
@protocol AXOExtensionCommand;
@protocol AXOExtensionPrompt;
@protocol AXOContextMenu;
@protocol AXOContextMenuItem;
@protocol AXOExtensionSidePanel;
@protocol AXODevToolsWindow;
@protocol AXOBookmarkNode;
@protocol AXOBookmarkChange;
@protocol AXOHistoryChange;

typedef NS_ENUM(NSInteger, AXOExtensionPromptKind) {
  /// More permissions (`chrome.permissions.request`, or turning on an extension that asked for
  /// more in an update). `details` lists them.
  AXOExtensionPromptKindPermissions,
  /// Installing an extension. `details` lists its permissions.
  AXOExtensionPromptKindInstall,
  /// Removing an extension, maybe at another's request (`requestingExtensionName`).
  AXOExtensionPromptKindUninstall,
  /// Recording the screen: answer Screen or Window (`allowsScreen`, `allowsWindow`), or Cancel.
  AXOExtensionPromptKindScreenCapture,
};

typedef NS_ENUM(NSInteger, AXOExtensionPromptAnswer) {
  AXOExtensionPromptAnswerCancel,
  AXOExtensionPromptAnswerAccept,
  AXOExtensionPromptAnswerScreen,
  AXOExtensionPromptAnswerWindow,
};
@protocol AXODownload;

/// The domain of errors the engine reports.
#define AXOEngineErrorDomain @"AXOEngineErrorDomain"

// MARK: - Engine

/// How to start the engine. Make one with `[[AXOEngineConfiguration alloc] init]`.
NS_SWIFT_UI_ACTOR
@protocol AXOEngineConfiguration <NSObject>
/// Where profiles keep their data, one folder per profile.
@property(nonatomic, copy) NSURL* userDataDirectory;
/// For tests: when `YES`, the engine uses a stand-in keychain (never the person's) and makes no
/// background requests of its own (component updates and the like).
@property(nonatomic) BOOL ephemeral;
/// More Chromium switches, such as `--enable-logging=stderr`, for debugging. The engine never
/// reads them from the environment; the app decides (Axo only in debug builds).
@property(nonatomic, copy) NSArray<NSString*>* additionalArguments;
/// More folders to find native messaging hosts in (`<name>.json` manifests), after Chromium's
/// own. Apps like 1Password register their hosts for Google Chrome, not for Axo. Empty by
/// default.
@property(nonatomic, copy) NSArray<NSURL*>* nativeMessagingHostFolders;
/// The app's downloads folder. Chrome keeps a download's partial file there before the app
/// chooses its destination, and a download without a page goes there when there's no
/// `onDownload` handler. `nil` leaves Chrome's default, the person's Downloads folder.
@property(nonatomic, copy, nullable) NSURL* downloadsFolder;
@end

/// The Chromium browser process inside the app. The `AXOEngine` class adopts it.
NS_SWIFT_UI_ACTOR
@protocol AXOEngine <NSObject>
/// The API version the framework implements; compare with AXO_ENGINE_API_VERSION.
@property(class, readonly) NSInteger apiVersion;
/// The Chromium version the framework was built from, such as `156.0.8078.48`.
@property(class, readonly) NSString* chromiumVersion;

/// Runs Chromium's browser process inside the app's running event loop, and calls `ready` once
/// pages can be created, or with an error.
///
/// `NSApp` must be an `AXOApplication`. Chromium's loop runs nested in AppKit's, so this doesn't
/// return until the engine shuts down. Call it once, after the app finished launching, from a
/// run-loop callout (`RunLoop.main.perform`), never a main-queue block, which would stall the
/// main queue (and the main actor) for the rest of the session.
+ (void)runWithConfiguration:(id<AXOEngineConfiguration>)configuration
                       ready:(void (^)(id<AXOEngine> _Nullable engine, NSError* _Nullable error))ready;

/// Shuts Chromium down, after which `runWithConfiguration:ready:` returns. Quitting the app
/// does this for you.
- (void)shutdown;
@end

// MARK: - Profiles

/// What a page can ask to use.
typedef NS_ENUM(NSInteger, AXOPermissionKind) {
  AXOPermissionKindCamera,
  AXOPermissionKindMicrophone,
  AXOPermissionKindCameraAndMicrophone,
  AXOPermissionKindLocation,
  /// Showing notifications (`Notification.requestPermission`). An answer lasts: Chrome keeps it,
  /// so keep it in step with the app's own settings (`-[AXOProfile setPermission:...]`).
  AXOPermissionKindNotifications,
  /// Reading the clipboard (`navigator.clipboard.read`). An answer lasts, as for notifications.
  AXOPermissionKindClipboard,
};

/// A site's lasting answer for a permission, as Chrome keeps it.
typedef NS_ENUM(NSInteger, AXOPermissionSetting) {
  /// No answer: the page's next request asks.
  AXOPermissionSettingAsk,
  AXOPermissionSettingAllow,
  AXOPermissionSettingBlock,
};

/// One Axo profile's website data: a Chromium profile in its own folder.
NS_SWIFT_UI_ACTOR
@protocol AXOProfile <NSObject>
/// Axo's profile ID.
@property(nonatomic, readonly) NSUUID* identifier;

/// Loads the profile for `identifier`, made on first use, reading its files off the main thread.
/// The engine must be running. `completion` gets the profile, or an error when it can't be loaded
/// (its files are unusable, it was removed, or the engine is shutting down). It's called before
/// this returns when the profile is already loaded. Calls for one profile share one load.
+ (void)loadProfileWithIdentifier:(NSUUID*)identifier
                       completion:(void (^)(id<AXOProfile> _Nullable profile, NSError* _Nullable error))completion
    NS_SWIFT_NAME(loadProfile(withIdentifier:completion:));

/// Removes cookies, caches, and other website data.
- (void)clearWebsiteDataWithCompletion:(void (^)(void))completion;

/// Removes one site's cookies, caches, and other website data: the registrable domain of `url`
/// (`github.com` for `https://gist.github.com/x`) and its subdomains, or the host itself for an IP
/// address or a host with no registrable domain (`localhost`), including what it stored as a
/// third party on other sites and what other sites stored inside it. History, permission answers,
/// and the apps it may open (the host app keeps those) are left alone. Does nothing for a URL that
/// isn't http or https.
- (void)clearWebsiteDataForSite:(NSURL*)url
                     completion:(void (^)(void))completion
    NS_SWIFT_NAME(clearWebsiteData(forSite:completion:));

/// Loads an unpacked extension (a folder with a manifest.json) into the profile, as Chrome's
/// developer mode does. `completion` gets the extension's ID, or an error.
- (void)loadUnpackedExtensionAtURL:(NSURL*)url
                        completion:(void (^)(NSString* _Nullable extensionID, NSError* _Nullable error))completion
    NS_SWIFT_NAME(loadUnpackedExtension(at:completion:));

/// The profile's installed extensions, enabled or not.
@property(nonatomic, readonly) NSArray<id<AXOExtension>>* extensions;

/// Gives or takes away an extension's permission to run user scripts (`chrome.userScripts`),
/// as Chrome's "Allow User Scripts" switch does.
- (void)setUserScriptsAllowed:(BOOL)allowed forExtension:(NSString*)extensionID
    NS_SWIFT_NAME(setUserScriptsAllowed(_:forExtension:));

/// Turns an extension on or off. Turning it on clears what the person may clear, as Chrome's
/// switch does, but one an update turned off for new permissions stays off until
/// `approveNewPermissionsForExtension:apiPermissions:hostPermissions:`, and Chrome's own
/// reasons (`AXOExtensionDisableReasonOther`) stay too.
- (void)setExtension:(NSString*)extensionID enabled:(BOOL)enabled
    NS_SWIFT_NAME(setExtension(_:enabled:));

/// Grants an extension the permissions an update asked for and turns it on, as accepting
/// Chrome's re-enable prompt does (`GrantPermissionsAndEnableExtension`), only if what it asks
/// for now is exactly what the person was shown (`addedAPIPermissions`, `addedHostPermissions`;
/// a newer update may ask for more) and nothing else keeps it off. Returns whether it did.
- (BOOL)approveNewPermissionsForExtension:(NSString*)extensionID
                           apiPermissions:(NSArray<NSString*>*)apiPermissions
                          hostPermissions:(NSArray<NSString*>*)hostPermissions
    NS_SWIFT_NAME(approveNewPermissions(forExtension:apiPermissions:hostPermissions:));

/// Uninstalls an extension and deletes its data.
- (void)uninstallExtension:(NSString*)extensionID;

/// The IDs of the profile's extensions pinned to the toolbar, in their toolbar order, kept in
/// Chrome's own state (`ToolbarActionsModel`, the `extensions.pinned_extensions` pref), so
/// `chrome.action.getUserSettings` agrees. Extensions that are off keep their place. Newly
/// installed extensions start pinned (Chrome's `ExtensionsPinnedByDefault`); updates don't
/// change it.
@property(nonatomic, readonly) NSArray<NSString*>* pinnedExtensionIDs;

/// The profile's turned-on extensions that can, or ask to, read and change `url`'s page, by ID,
/// each an `AXOExtensionSiteAccess` (never None), as Chrome's puzzle menu and page info decide it
/// (`PermissionsData::GetPageAccess` and `GetContentScriptAccess`, with no tab's own grants such as
/// activeTab). Pages no extension may touch (the Chrome Web Store, policy-blocked sites) list none.
/// Empty for a URL that isn't http or https.
- (NSDictionary<NSString*, NSNumber*>*)extensionSiteAccessForURL:(NSURL*)url
    NS_SWIFT_NAME(extensionSiteAccess(for:));

/// Pins an extension to the toolbar, at the end, or unpins it, as Chrome's puzzle menu does.
- (void)setExtension:(NSString*)extensionID pinned:(BOOL)pinned
    NS_SWIFT_NAME(setExtension(_:pinned:));

/// Moves a pinned extension that's on to `index` among the pinned extensions that are on (the
/// toolbar's order). Does nothing for one that isn't pinned or isn't on.
- (void)movePinnedExtension:(NSString*)extensionID toIndex:(NSUInteger)index
    NS_SWIFT_NAME(movePinnedExtension(_:to:));
/// Opens DevTools for the extension's service worker (started first if it's asleep) or background
/// page, as Chrome's Extensions page does. It arrives through `onDevToolsWindowOpen`. Returns `NO`
/// when the extension has neither, or isn't on.
- (BOOL)inspectExtensionBackground:(NSString*)extensionID;

/// The toolbar buttons of the profile's enabled extensions, for `page`: what Chrome's toolbar
/// would show when that page is the active tab.
- (NSArray<id<AXOExtensionAction>>*)extensionActionsForPage:(id<AXOPage>)page
    NS_SWIFT_NAME(extensionActions(for:));

/// Clicks an extension's toolbar button with `page` as the active tab of `window`. If the
/// extension has a popup, `completion` gets it, open and loading; otherwise `nil`, and the
/// extension handled the click (`chrome.action.onClicked`).
- (void)performExtensionAction:(NSString*)extensionID
                        onPage:(id<AXOPage>)page
                        window:(id<AXOWindow>)window
                    completion:(void (^)(id<AXOExtensionPopup> _Nullable popup))completion
    NS_SWIFT_NAME(performExtensionAction(_:on:window:completion:));

/// Called when extensions are installed, removed, turned on or off, pinned, unpinned, or moved,
/// or change their toolbar buttons (titles, badges, icons).
@property(nonatomic, copy, nullable) void (^onExtensionsChange)(void);

/// Called when an extension opens its own popup (`chrome.action.openPopup`), as some do when
/// their toolbar button is clicked. Show it under the extension's toolbar button, as for a popup
/// from `performExtensionAction`. Without a handler, the extension's call fails.
@property(nonatomic, copy, nullable) void (^onExtensionPopupRequest)(id<AXOExtensionPopup> popup);

/// The keyboard shortcuts of the profile's enabled extensions (`commands` in their manifests)
/// that have keys. Show them as menu items; they change with `onExtensionsChange`.
@property(nonatomic, readonly) NSArray<id<AXOExtensionCommand>>* extensionCommands;

/// Runs an extension's command with `page` as the active tab, as pressing its shortcut does:
/// `_execute_action` clicks the extension's toolbar button (`completion` gets its popup, or nil
/// when the extension handled the click), and other commands reach the extension's
/// `chrome.commands.onCommand` with access to the page (`completion` gets nil).
- (void)performExtensionCommand:(NSString*)name
                      extension:(NSString*)extensionID
                         onPage:(id<AXOPage>)page
                         window:(id<AXOWindow>)window
                     completion:(void (^)(id<AXOExtensionPopup> _Nullable popup))completion
    NS_SWIFT_NAME(performExtensionCommand(_:extension:on:window:completion:));

/// Called when something needs the person's answer that Chrome would ask in its own dialog:
/// an extension asking for more permissions (`chrome.permissions.request`) or being installed,
/// an extension being removed (`chrome.management.uninstall`), or, when a page or extension
/// wants to record the screen and may have a screen or a window, which of the two (macOS's own
/// picker then opens for that kind). Ask in the app's own UI and call `answer` once. Without a
/// handler, every prompt is answered Cancel.
@property(nonatomic, copy, nullable) void (^onExtensionPrompt)
    (id<AXOExtensionPrompt> prompt, void (^answer)(AXOExtensionPromptAnswer answer));

/// Sets the profile's bookmarks, as extensions see them (`chrome.bookmarks`): `bar` becomes the
/// bookmarks bar and `other` the other bookmarks, replacing what was there, matched node by node
/// by `identifier` (a UUID), so a bookmark keeps its extension-visible ID across launches. Call
/// it whenever the app's tree changes. Applied once the bookmark model has loaded.
- (void)setBookmarkBar:(NSArray<id<AXOBookmarkNode>>*)bar
                 other:(NSArray<id<AXOBookmarkNode>>*)other
    NS_SWIFT_NAME(setBookmarks(bar:other:));
/// Sets a site's lasting answer for notifications or the clipboard in Chrome's own settings,
/// which pages read (`Notification.permission`, `navigator.permissions.query`) without asking,
/// and lifts any hold Chrome put on the site for dismissing prompts.
/// The app calls it whenever its own answer for the site changes. Other kinds are answered each
/// time they're asked, so this does nothing for them, nor for an origin that isn't http or https.
- (void)setPermission:(AXOPermissionKind)kind
               origin:(NSURL*)origin
              setting:(AXOPermissionSetting)setting NS_SWIFT_NAME(setPermission(_:origin:setting:));
/// Forgets every site's lasting answer for notifications and the clipboard in Chrome's settings,
/// and Chrome's holds on sites that dismissed prompts (embargoes), so the app can set its own
/// answers afresh (at launch), leaving none that only Chrome knows.
- (void)clearLastingPermissions;
/// Sets what sites that haven't been answered get for notifications or the clipboard (Chrome's
/// default content setting): Ask (Chrome's own default), Allow, or Block, which Chrome then
/// answers without asking. Sites with their own answer (`setPermission:origin:setting:`) keep it.
/// Does nothing for other kinds, which the app answers each time they're asked.
- (void)setDefaultPermission:(AXOPermissionKind)kind
                     setting:(AXOPermissionSetting)setting NS_SWIFT_NAME(setDefaultPermission(_:setting:));

/// Called with each change an extension makes to the bookmarks. Apply it to the app's data and
/// set the tree again; a change the app can't make is undone by that.
@property(nonatomic, copy, nullable) void (^onBookmarkChange)(id<AXOBookmarkChange> change);

/// Called when history changes other than by a page visit: an extension added a visit
/// (`chrome.history.addUrl`) or deleted history (`chrome.history` or `chrome.browsingData`). The
/// engine keeps its own copy of history, recording page visits itself, because visited links,
/// `chrome.history`, and `chrome.topSites` come from it; apply these to the app's history so the
/// two stay in step. The engine's expiry of old visits isn't reported.
@property(nonatomic, copy, nullable) void (^onHistoryChange)(id<AXOHistoryChange> change);

/// Deletes the visits to these pages before `end`, and to the addresses that redirected to them,
/// from the engine's copy of history, so their links stop showing as visited and extensions no
/// longer find them. Call it whenever the app deletes pages from its own history;
/// `onHistoryChange` doesn't report it back. `completion` gets NO when nothing was deleted
/// because the engine is shutting down; it may never be called if the engine shuts down first.
- (void)deleteHistoryOfURLs:(NSArray<NSURL*>*)urls
                     before:(NSDate*)end
                 completion:(void (^)(BOOL deleted))completion
    NS_SWIFT_NAME(deleteHistory(of:before:completion:));

/// Deletes the visits from `start` (`nil` for the beginning) up to `end` (`nil` for no end) from
/// the engine's copy of history, with what else Chrome keeps about them, as its own Clear
/// Browsing Data does for history. Cookies and website data stay. A page visited outside the
/// range too keeps those visits. `onHistoryChange` doesn't report it back, and `completion` is
/// as above.
- (void)deleteHistoryFrom:(nullable NSDate*)start
                       to:(nullable NSDate*)end
               completion:(void (^)(BOOL deleted))completion
    NS_SWIFT_NAME(deleteHistory(from:to:completion:));

/// Called when a download without a page to report it to starts: an extension's background
/// download (`chrome.downloads.download`), or one whose tab navigated or closed before the
/// server answered. Set `download.observer` before returning, as for
/// `-[AXOPageDelegate page:didStartDownload:]`. Without a handler, such downloads go to the
/// configuration's `downloadsFolder` unreported.
@property(nonatomic, copy, nullable) void (^onDownload)(id<AXODownload> download);

/// Called when an extension's side panel opens (`chrome.sidePanel.open`, or its toolbar button
/// with `openPanelOnActionClick`). Show `panel.view` beside the page; another extension's panel
/// that was open has already closed. Without a handler, side panels don't open.
@property(nonatomic, copy, nullable) void (^onExtensionSidePanelOpen)(id<AXOExtensionSidePanel> panel);

/// Called when an extension opens a popup window (`chrome.windows.create` with `type: "popup"`),
/// such as a password manager's pop-out. Show the window's first page in a small window of
/// `size` (zero when the extension gave none), and set the window's delegate: it hears when
/// Chrome closes the page (`chrome.windows.remove`), which closes the window. Closing the page
/// closes the window for Chrome too. Normal windows (`type: "normal"`) don't come here: their tabs
/// open in the profile's existing window. Without a handler, popup windows fail to open.
@property(nonatomic, copy, nullable) void (^onExtensionWindowOpen)(id<AXOWindow> window, NSSize size);

/// Called when Chromium's DevTools opens in a window of its own: undocked from a page (its
/// dock-side menu's "Undock into separate window", or saved that way), or for something with no
/// page to dock beside, such as a worker. Show `window.view` in a window of the app's, titled
/// `window.title`. Without a handler, undocking keeps DevTools docked, and DevTools for things
/// with no page doesn't open.
@property(nonatomic, copy, nullable) void (^onDevToolsWindowOpen)(id<AXODevToolsWindow> window);

/// Installs an extension package (a CRX3 `.crx` file), as Chrome does when a person drops one on
/// its Extensions page: Axo asks the person first. `completion` gets the extension's ID, or an
/// error saying why it didn't install.
- (void)installPackageAtURL:(NSURL*)url
                 completion:(void (^)(NSString* _Nullable extensionID, NSError* _Nullable error))completion
    NS_SWIFT_NAME(installPackage(at:completion:));

/// Deletes a profile and its data for good, loaded or not: its pages and windows close, its data
/// is wiped, and its folder goes once Chromium lets go of the profile, at the latest when the
/// engine shuts down or, after a crash, when it next starts. `completion` is called once the
/// deletion can no longer be lost, which can be before the folder is gone. The profile can't be
/// loaded again while the engine runs.
+ (void)removeProfileWithIdentifier:(NSUUID*)identifier
                         completion:(void (^)(NSError* _Nullable error))completion
    NS_SWIFT_NAME(removeProfile(withIdentifier:completion:));
@end

// MARK: - Pages

typedef NS_OPTIONS(NSUInteger, AXOLinkModifiers) {
  AXOLinkModifierCommand = 1 << 0,
  AXOLinkModifierShift = 1 << 1,
  AXOLinkModifierOption = 1 << 2,
  AXOLinkModifierControl = 1 << 3,
};

typedef NS_ENUM(NSInteger, AXODialogKind) {
  AXODialogKindAlert,
  AXODialogKindConfirm,
  AXODialogKindPrompt,
};

/// What a page's file panel chooses (`AXOPageDelegate`'s `page:showsFilePanel:...`).
typedef NS_ENUM(NSInteger, AXOFilePanelKind) {
  /// One existing file (`showOpenFilePicker()`).
  AXOFilePanelKindOpenFile,
  /// One or more existing files (`showOpenFilePicker({multiple: true})`).
  AXOFilePanelKindOpenFiles,
  /// A folder (`showDirectoryPicker()`).
  AXOFilePanelKindFolder,
  /// Where to save a new file, or a file to replace (`showSaveFilePicker()`).
  AXOFilePanelKindSave,
};

/// What a page's File System Access question is about (`AXOPageDelegate`'s
/// `page:asksAboutFileAccess:...`).
typedef NS_ENUM(NSInteger, AXOFileAccessKind) {
  /// Viewing a file, or the files in a folder. Answer whether to allow it.
  AXOFileAccessKindView,
  /// Saving changes to a file, or to the files in a folder. Answer whether to allow it.
  AXOFileAccessKindEdit,
  /// Both viewing and editing the files in a folder. Answer whether to allow it.
  AXOFileAccessKindViewAndEdit,
  /// The person chose a file or folder pages can't have, because it holds system files (or is
  /// the home folder itself). There's no file or folder to name. Answer YES to choose another, NO
  /// to cancel.
  AXOFileAccessKindRestricted,
  /// The page is about to save a file of a type that can harm the Mac. Answer YES to save it
  /// anyway, NO to cancel.
  AXOFileAccessKindDangerousFile,
};

/// The answer to a File System Access question.
typedef NS_ENUM(NSInteger, AXOFileAccessAnswer) {
  /// Allow it (or choose another, or save anyway, as the question's kind says).
  AXOFileAccessAnswerYes,
  /// The person refused (or cancelled). Chrome remembers a refused permission for the handle.
  AXOFileAccessAnswerNo,
  /// No answer: the app couldn't ask, or the question went away unanswered. Chrome remembers
  /// nothing, and the page's request is cancelled.
  AXOFileAccessAnswerNone,
};

/// A page's events. Mirrors Axo's `EnginePageDelegate`.
NS_SWIFT_UI_ACTOR
@protocol AXOPageDelegate <NSObject>
/// URL, title, loading state, progress, or history changed. Read the new values from the page.
- (void)pageStateDidChange:(id<AXOPage>)page;
- (void)pageDidFinishLoad:(id<AXOPage>)page;
- (void)pageDidFailLoad:(id<AXOPage>)page;
- (void)pageDidTakeFocus:(id<AXOPage>)page;
/// A link click in the main frame, asked again at each redirect. Return `YES` to take it, so the
/// page doesn't navigate. Answer right away: it's called in the middle of the navigation, so
/// don't close or navigate this page from inside the call; do that work afterwards.
- (BOOL)page:(id<AXOPage>)page shouldHandleLinkToURL:(NSURL*)url modifiers:(AXOLinkModifiers)modifiers;
/// `target="_blank"`, `window.open`, and the like.
- (void)page:(id<AXOPage>)page wantsToOpenURLInNewTab:(NSURL*)url;
/// The page asks to use a device or capability. Answer Allow, Block, or Ask when there's no
/// answer (the app couldn't ask, or the page went away before the person chose), so nothing
/// lasting is recorded. Notifications and the clipboard keep an Allow or Block in Chrome's
/// settings; the other kinds are answered this time only.
- (void)page:(id<AXOPage>)page
    requestsPermission:(AXOPermissionKind)kind
                origin:(NSURL*)origin
            completion:(void (^)(AXOPermissionSetting answer))completion;
- (void)page:(id<AXOPage>)page
    showsDialog:(AXODialogKind)kind
        message:(NSString*)message
    defaultText:(nullable NSString*)defaultText
         origin:(NSURL*)origin
     completion:(void (^)(BOOL accepted, NSString* _Nullable text))completion;
- (void)page:(id<AXOPage>)page
    selectsFilesAllowingMultiple:(BOOL)allowsMultiple
                     directories:(BOOL)allowsDirectories
                      completion:(void (^)(NSArray<NSURL*>* _Nullable files))completion;
/// A download started, from the page or from `-startDownloadFromURL:` or the context menu. Set
/// `download.observer` before returning: the engine asks it where to save the file right away
/// (a download it can't ask is cancelled), then reports progress to it. A download whose server
/// can't be reached or answers with an error is asked about, then fails. A download the page has
/// left (it navigated or closed before the server answered) goes to `AXOProfile.onDownload`.
- (void)page:(id<AXOPage>)page didStartDownload:(id<AXODownload>)download;
@optional
/// The page's docked DevTools opened, closed, or changed the page's place in it. Lay out
/// `devToolsView` and the page again (`-devToolsPageFrameInBounds:`). Don't open or close DevTools
/// from inside the call.
- (void)pageDevToolsDidChange:(id<AXOPage>)page;
/// A right-click (or Control-click) in the page. Show the app's own menu for `menu` at
/// `menu.location`, and call `-[AXOContextMenu closedFollowingLink:]` when it closes. Return
/// `NO` to show nothing.
- (BOOL)page:(id<AXOPage>)page showContextMenu:(id<AXOContextMenu>)menu
    NS_SWIFT_NAME(page(_:showContextMenu:));
/// A key press the page didn't use, such as a ⌘ shortcut: the page sees key presses first while
/// it has keyboard focus. Return `YES` if the app used it, for example as a menu shortcut
/// (`-[NSMenu performKeyEquivalent:]`). Without this, unused key presses are dropped.
- (BOOL)page:(id<AXOPage>)page didNotHandleKeyEvent:(NSEvent*)event;
/// The page asked to fill the screen (`element.requestFullscreen()`, a video's full-screen
/// button), or to stop. Show only the page, filling the screen, or go back. When the person
/// leaves full screen another way, call `-[AXOPage exitFullscreen]`. Without this, pages can't
/// go full screen.
- (void)page:(id<AXOPage>)page setsFullscreen:(BOOL)fullscreen NS_SWIFT_NAME(page(_:setsFullscreen:));
/// The link the pointer is over changed, or the link with keyboard focus, as Chrome shows in its
/// status bubble: `url` is where it goes, or `nil` once neither is over or on a link. Links in
/// frames count too. Show it without taking the page's clicks.
- (void)page:(id<AXOPage>)page hoversLinkToURL:(nullable NSURL*)url NS_SWIFT_NAME(page(_:hoversLinkTo:));
/// The page was discarded: by `-discard`, or by Chrome on its own (an extension's
/// `chrome.tabs.discard`, or memory pressure). It comes on a later turn, and only while the page
/// is still discarded. The page loads again when shown, or with `-loadIfDiscarded`.
- (void)pageWasDiscarded:(id<AXOPage>)page;
/// The page started or stopped playing sound (`isPlayingAudio`), or was muted or unmuted
/// (`audioMuted`). Chrome reports a page as playing for a few seconds after its sound stops.
- (void)pageAudioStateDidChange:(id<AXOPage>)page NS_SWIFT_NAME(pageAudioStateDidChange(_:));
/// The page started or stopped using the camera, the microphone, the screen, or the person's
/// location (`capture`).
- (void)pageCaptureDidChange:(id<AXOPage>)page NS_SWIFT_NAME(pageCaptureDidChange(_:));
/// The page stopped working or started again: its renderer crashed, was killed, or ran out of
/// memory, or it stopped responding to input or became responsive again (`problem`). Chrome shows
/// its sad tab or "Page unresponsive" dialog here; neither shows in a host app. It comes on a later
/// turn, so read `problem` then; it may be unchanged.
- (void)pageProblemDidChange:(id<AXOPage>)page NS_SWIFT_NAME(pageProblemDidChange(_:));
/// The page's connection security changed (`security`, `certificateChain`): a navigation, mixed
/// content, or a certificate error.
- (void)pageSecurityDidChange:(id<AXOPage>)page NS_SWIFT_NAME(pageSecurityDidChange(_:));
/// The page committed an error page or a warning (Chrome's net error page or security
/// interstitial), or a page again (`loadErrorCode`, `warning`). It comes on a later turn.
- (void)pageErrorDidChange:(id<AXOPage>)page NS_SWIFT_NAME(pageErrorDidChange(_:));
/// The page asked to be shown: `window.focus()` after the person clicks one of its notifications,
/// or a service worker's `clients.focus()`, which pages can only do after something the person did;
/// but Chrome also asks when the page enters full screen, for a media session's "raise", and when
/// reloading a page that posted a form. Show its tab (and its window) when that's what the person
/// meant.
- (void)pageWantsToBeShown:(id<AXOPage>)page NS_SWIFT_NAME(pageWantsToBeShown(_:));
/// Chrome would close the file panel `page:showsFilePanel:...` asked for: the page navigated,
/// was hidden, or closed. Close it if it's still open; its answer now goes nowhere.
- (void)pageDismissesFilePanel:(id<AXOPage>)page NS_SWIFT_NAME(pageDismissesFilePanel(_:));
/// The page asks to open `url` in another app: a link, redirect, or script going to a scheme that
/// isn't the web's (`mailto:`, `zoommtg:`, `slack:`), from any of its frames. Chrome has already
/// refused what it never allows (one-letter and denied schemes, and a second request with nothing
/// the person did in between). Ask the person, and open it yourself if they agree: the engine
/// doesn't. `origin` is the site that asked (nil when unknown), and `userGesture` whether it
/// followed something the person did. Without this method, nothing opens.
- (void)page:(id<AXOPage>)page
    opensExternalURL:(NSURL*)url
              origin:(nullable NSURL*)origin
         userGesture:(BOOL)userGesture
    NS_SWIFT_NAME(page(_:opensExternalURL:origin:userGesture:));
/// A File System Access question for the person: access to a file or folder the page has a
/// handle to, or a choice in a file panel Chrome won't let through as it is. `url` is the file or
/// folder (nil for `AXOFileAccessKindRestricted`), and `origin` the asking site. Answer as each
/// kind says, or `AXOFileAccessAnswerNone` when the app can't ask. Without this method, nothing is
/// asked and the page's request is cancelled. A permission question still open when the page
/// navigates to another site should go away unanswered.
- (void)page:(id<AXOPage>)page
    asksAboutFileAccess:(AXOFileAccessKind)kind
                    url:(nullable NSURL*)url
            isDirectory:(BOOL)isDirectory
                 origin:(NSURL*)origin
             completion:(void (^)(AXOFileAccessAnswer answer))completion;
/// The page asks for files or a folder through the File System Access API (`showOpenFilePicker`,
/// `showSaveFilePicker`, `showDirectoryPicker`), after something the person did. Show the app's own
/// Open or Save panel and answer the chosen URLs (one, except for `AXOFilePanelKindOpenFiles`), or
/// nil to cancel; for saving, an existing file the person agreed to replace is fine. `title` is
/// the page's own (usually nil), `suggestedName` the name to save as, `directory` the folder to
/// start in, and `extensions` (without dots) the file types the page accepts, empty for any.
/// Chrome then grants the page access to what was chosen. Without this method, Chrome shows its
/// own panel. `<input type="file">` still uses `page:selectsFilesAllowingMultiple:...`.
- (void)page:(id<AXOPage>)page
    showsFilePanel:(AXOFilePanelKind)kind
             title:(nullable NSString*)title
     suggestedName:(nullable NSString*)suggestedName
         directory:(nullable NSURL*)directory
        extensions:(NSArray<NSString*>*)extensions
        completion:(void (^)(NSArray<NSURL*>* _Nullable urls))completion;
/// The page opened another page (`window.open`, a `target="_blank"` link, a link opened in a new
/// tab): `newPage` is already loading `url`, with what the request carried (its opener, form
/// data, referrer). Show it as a tab after this one, in the background when `inBackground`, or as
/// a small window of `size` (zero when unspecified) when `isPopup`. Close it to drop it (and
/// load `url` some other way if you like). Without this, only the URL arrives, through
/// `page:wantsToOpenURLInNewTab:`.
- (void)page:(id<AXOPage>)page
    didOpenPage:(id<AXOPage>)newPage
            url:(NSURL*)url
          popup:(BOOL)isPopup
           size:(NSSize)size
   inBackground:(BOOL)inBackground NS_SWIFT_NAME(page(_:didOpen:url:popup:size:inBackground:));
@end

/// What a page uses that the person should see at a glance, as Chrome's tab strip shows it.
typedef NS_OPTIONS(NSUInteger, AXOPageCapture) {
  AXOPageCaptureNone = 0,
  /// The camera.
  AXOPageCaptureCamera = 1 << 0,
  /// The microphone.
  AXOPageCaptureMicrophone = 1 << 1,
  /// The screen, a window, or a tab, shared through `getDisplayMedia()`.
  AXOPageCaptureScreen = 1 << 2,
  /// The person's location (Geolocation).
  AXOPageCaptureLocation = 1 << 3,
};

/// Why a page stopped working, as Chrome's sad tab and hung page dialog tell.
typedef NS_ENUM(NSInteger, AXOPageProblem) {
  /// The page works.
  AXOPageProblemNone = 0,
  /// Its renderer crashed or was killed (Chrome's sad tab). `crashErrorCode` says how.
  AXOPageProblemCrashed,
  /// Its renderer ran out of memory (Chrome's sad tab for memory).
  AXOPageProblemOutOfMemory,
  /// It stopped responding to input (Chrome's "Page unresponsive" dialog): `-waitForResponse`
  /// gives it more time, and `-reload` ends its renderer and loads it again.
  AXOPageProblemUnresponsive,
};

/// How secure the page's connection is, as Chrome's address bar shows it.
typedef NS_ENUM(NSInteger, AXOPageSecurity) {
  /// Nothing to show: a page that isn't on the web (`about:`, `data:`, a file), or none yet.
  AXOPageSecurityNone = 0,
  /// https with a valid certificate and nothing loaded over plain http.
  AXOPageSecuritySecure,
  /// Not secure: plain http, or https showing content loaded over http.
  AXOPageSecurityNotSecure,
  /// https whose certificate has an error the person chose to visit anyway, or that ran content
  /// loaded over http.
  AXOPageSecurityBroken,
};

/// The warning Chrome shows in place of a page (a security interstitial), for the host app to
/// show its own over it.
typedef NS_ENUM(NSInteger, AXOPageWarning) {
  /// No warning.
  AXOPageWarningNone = 0,
  /// The site's certificate isn't trusted (Chrome's "Your connection is not private").
  AXOPageWarningCertificate,
  /// Google Safe Browsing lists the site as deceptive (phishing).
  AXOPageWarningDeceptiveSite,
  /// Google Safe Browsing lists the site as harmful: malware or unwanted software.
  AXOPageWarningHarmfulSite,
  /// Another warning Chrome shows (a captive portal, a wrong clock, https-only mode).
  AXOPageWarningOther,
};

/// One tab's page: a Chromium `WebContents` and its view.
NS_SWIFT_UI_ACTOR
@protocol AXOPage <NSObject>
/// A new, empty page in `profile`, outside any window until a window's `pages` includes it.
+ (id<AXOPage>)pageWithProfile:(id<AXOProfile>)profile NS_SWIFT_NAME(page(with:));

@property(nonatomic, weak, nullable) id<AXOPageDelegate> delegate;
/// The view that draws the page. Size it with its autoresizing mask.
@property(nonatomic, readonly) NSView* view;

@property(nonatomic, readonly, nullable) NSURL* URL;
@property(nonatomic, readonly) NSString* title;
@property(nonatomic, readonly, getter=isLoading) BOOL loading;
@property(nonatomic, readonly) double estimatedProgress;
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;

/// Frees the page's renderer and memory but keeps the page, its back and forward history, and its
/// place in its window, so extensions still list it (as `discarded`, also when it joins a window
/// later), as Chrome discards tabs to save memory. It loads its current entry again when shown, or
/// with `-loadIfDiscarded`. Returns whether the page is now discarded: NO when there's nothing to
/// discard (already discarded, or closed), Chromium skipped it (a navigation about to commit), or
/// the page has never been in a window, since Chromium discards only tabs.
/// Don't discard a page that's showing.
- (BOOL)discard;
/// Whether the page is discarded, until it loads again.
@property(nonatomic, readonly, getter=isDiscarded) BOOL discarded;
/// Loads a discarded page's current history entry again; does nothing for a page that isn't
/// discarded.
- (void)loadIfDiscarded;

/// Back and forward history, serialized in Chrome's session format, for Duplicate Tab (handed to
/// a new page's `-restoreNavigationState:`). `nil` before the page has committed a navigation.
/// (Hibernation uses `-discard`, which keeps history in the page, and this when that says no.)
@property(nonatomic, readonly, nullable) NSData* navigationState;
/// Restores history saved from `navigationState` and loads its current entry. Only on a page with
/// no history of its own yet (a new page); otherwise, or for data it can't read, it does nothing.
- (void)restoreNavigationState:(NSData*)state;

- (void)loadURL:(NSURL*)url;
- (void)goBack;
- (void)goForward;
/// The pages Back would go to, the nearest first, each `@{@"title": NSString, @"url": NSURL}`
/// (the title may be empty), for the Back button's history menu.
@property(nonatomic, readonly) NSArray<NSDictionary<NSString*, id>*>* backHistory;
/// The pages Forward would go to, the nearest first, as `backHistory`.
@property(nonatomic, readonly) NSArray<NSDictionary<NSString*, id>*>* forwardHistory;
/// Goes `offset` entries back (negative) or forward (positive) in the page's history at once, as
/// choosing a page from the history menu does. Does nothing when it's out of range.
- (void)goToHistoryOffset:(NSInteger)offset;
/// Loads the page again. A page that stopped responding has its renderer ended first.
- (void)reload;
- (void)stopLoading;

/// Finds `text` (ignoring case, wrapping), highlights and scrolls to it. `completion` runs once,
/// on a later turn. A find that a newer find or `stopFinding` replaces is answered NO, so callers
/// ignore answers to finds they have replaced.
- (void)findString:(NSString*)text backwards:(BOOL)backwards completion:(void (^)(BOOL found))completion;
- (void)stopFinding;

/// Runs `functionBody` as an async function's body with `arguments` (JSON values, keyed by
/// parameter name) as its parameters, in the main frame's isolated world named `world`, and
/// waits for the promise it returns. Each name keeps its own world, which the page's and
/// extensions' scripts can't see, for the app's lifetime; the engine has five. The body sees only
/// globals and its arguments. The result arrives as Foundation values (JSON types: nil for
/// `undefined`, a string for a `Date`, NSNull for `NaN`). Errors are AXOEngineErrorDomain 105:
/// the function threw, the body has a syntax error, the arguments or result aren't JSON, or the
/// page navigated or closed first.
- (void)callFunctionBody:(NSString*)functionBody
               arguments:(NSDictionary<NSString*, id>*)arguments
                 inWorld:(NSString*)world
              completion:(void (^)(id _Nullable result, NSError* _Nullable error))completion;

/// A picture of the visible page, `width` points wide at 1x (no wider than the page), from its
/// last frame. Works for a page that was just hidden (taken out of its window), as Chrome
/// snapshots a tab it hides. `completion` runs once, on the main thread; `nil` when there's no
/// frame to copy (nothing has drawn yet, a crashed renderer) or the copy fails.
- (void)snapshotWithWidth:(CGFloat)width completion:(void (^)(NSImage* _Nullable image))completion;

/// Downloads `url` with the page's profile and cookies. Reported through the delegate
/// (`page:didStartDownload:`).
- (void)startDownloadFromURL:(NSURL*)url;

/// Opens or closes Chromium's DevTools for the page, docked: see `devToolsView`. Only a page in a
/// window (`AXOWindow.pages`) can show DevTools; for others this does nothing.
- (void)toggleDevTools;
/// Opens the page's DevTools on its Console, or switches open DevTools to it. Only for a page in a
/// window, like `-toggleDevTools`.
- (void)showDevToolsConsole;
/// Whether the page has DevTools open, docked or in a window of its own. Keep such a page alive
/// (don't hibernate it) while it does.
@property(nonatomic, readonly) BOOL hasDevTools;
/// Whether the page plays sound now (Chrome's `WebContents::IsCurrentlyAudible`), muted or not.
@property(nonatomic, readonly) BOOL isPlayingAudio;
/// Whether the page's sound is muted. It stays muted across its navigations, until set again.
@property(nonatomic) BOOL audioMuted;
/// What the page uses now: the camera, the microphone, the screen, or the person's location.
@property(nonatomic, readonly) AXOPageCapture capture;
/// Stops the page's site using the camera, the microphone, or location, as revoking the
/// permission in Chrome does (its streams and watches end), for when the app's answer for the
/// site changes to deny. The page's next request asks again. The screen isn't stopped.
- (void)stopCapture:(AXOPageCapture)kinds NS_SWIFT_NAME(stopCapture(_:));
/// Whether the page stopped working, and why. A crash lasts until the page loads again
/// (`-reload`, or another address), not responding until it responds again.
@property(nonatomic, readonly) AXOPageProblem problem;
/// The renderer's exit code while `problem` is `AXOPageProblemCrashed`, as Chrome's sad tab shows
/// it ("Error code: 5"); 0 otherwise.
@property(nonatomic, readonly) NSInteger crashErrorCode;
/// Gives a page that stopped responding more time, as the dialog's Wait does. Does nothing
/// otherwise.
- (void)waitForResponse;
/// How secure the page's connection is (Chrome's `security_state::GetSecurityLevel`).
@property(nonatomic, readonly) AXOPageSecurity security;
/// The certificates the page's server sent, the site's first (`SecCertificateRef`s), or empty for a
/// page without a secure connection.
@property(nonatomic, readonly) NSArray* certificateChain;
/// Whether the page's certificate has an error (one Chrome warned about and the person chose to
/// visit anyway), as opposed to a page that's broken only for running content loaded over http.
@property(nonatomic, readonly) BOOL certificateHasError;
/// The network error of the page's last committed main-frame load (Chrome's error page shows),
/// as Chromium's code (`net::Error`, such as -105 for a name that didn't resolve); 0 for a page
/// that loaded, or a warning (see `warning`).
@property(nonatomic, readonly) NSInteger loadErrorCode;
/// Chromium's name for `loadErrorCode`, such as `ERR_NAME_NOT_RESOLVED`; nil without one.
@property(nonatomic, readonly, nullable) NSString* loadErrorName;
/// The address that failed to load, or the warning is about; nil without one.
@property(nonatomic, readonly, nullable) NSURL* loadErrorURL;
/// The warning showing in place of the page, if any.
@property(nonatomic, readonly) AXOPageWarning warning;
/// Whether the warning lets the person go on to the site: not for a certificate error Chrome
/// never allows skipping (HSTS, pinning).
@property(nonatomic, readonly) BOOL warningAllowsVisiting;
/// Leaves the warning, as its "Back to safety" does: back to the page before, or a new tab's page.
- (void)leaveWarning;
/// Goes on to the site despite the warning, as its "Proceed" does; does nothing when
/// `warningAllowsVisiting` is NO.
- (void)visitDespiteWarning;
/// The page's docked DevTools, or `nil` while it's closed. Show it filling the area the page had,
/// with the page's view on top at `-devToolsPageFrameInBounds:`: DevTools draws its own divider and
/// dock-side menu around the page, and changes the page's place as the person drags or docks it to
/// another side, reporting each change through `-pageDevToolsDidChange:`.
@property(nonatomic, readonly, nullable) NSView* devToolsView;
/// Where the page's view goes when `devToolsView` fills `bounds` (in a container that isn't
/// flipped): the side and size DevTools chose, kept within `bounds` and leaving DevTools room.
/// All of `bounds` while DevTools is closed; empty while DevTools hides the page.
- (NSRect)devToolsPageFrameInBounds:(NSRect)bounds;

/// A print operation for the page.
- (NSPrintOperation*)printOperationWithPrintInfo:(NSPrintInfo*)printInfo;
/// Leaves page full screen, when the person leaves full screen some other way than the page.
- (void)exitFullscreen;

/// Stops the page and releases its `WebContents`. The page is unusable afterwards.
- (void)close;
@end

// MARK: - Windows

/// What Chrome's extension APIs see as one browser window: a hidden Chrome window holding the
/// tabs of the Space an Axo window shows. A page is in at most one window; pages in none (other
/// Spaces) stay alive but extensions don't see them.
NS_SWIFT_UI_ACTOR
@protocol AXOWindow <NSObject>
/// A new, empty window for `profile`'s pages.
+ (id<AXOWindow>)windowWithProfile:(id<AXOProfile>)profile NS_SWIFT_NAME(window(with:));

/// Hears about tabs Chrome adds, closes, moves, or activates in this window (extensions,
/// `window.open`).
@property(nonatomic, weak, nullable) id<AXOWindowDelegate> delegate;

/// Whether the window is the one the person is using; set it as the app becomes active and
/// inactive. Extension calls that need the active window (`chrome.permissions.request`,
/// `chrome.action.openPopup`) only work while it is. `NO` at first.
@property(nonatomic, getter=isActive) BOOL active;

/// The window's pages, in order. Setting it adds, removes, and reorders tabs to match; pages
/// that leave stay alive. Pages from another profile are ignored.
@property(nonatomic, copy) NSArray<id<AXOPage>>* pages;

/// The page the person is looking at, if it's in `pages`.
@property(nonatomic, weak, nullable) id<AXOPage> activePage;

/// Closes the window. Its pages stay alive, outside any window.
- (void)close;
@end

/// Changes Chrome makes to a window's tabs on its own, so Axo's sidebar can follow. Changes Axo
/// makes through `pages` and `activePage` aren't reported back.
NS_SWIFT_UI_ACTOR
@protocol AXOWindowDelegate <NSObject>
/// Chrome added a tab, already loading (`chrome.tabs.create`, for one). Axo should show it.
- (void)window:(id<AXOWindow>)window didOpenPage:(id<AXOPage>)page atIndex:(NSInteger)index;
/// Chrome closed one of the window's pages (`chrome.tabs.remove`, for one). It's unusable now.
- (void)window:(id<AXOWindow>)window didClosePage:(id<AXOPage>)page;
/// Chrome moved a page to `index`.
- (void)window:(id<AXOWindow>)window didMovePage:(id<AXOPage>)page toIndex:(NSInteger)index;
/// Chrome made a page the active one (`chrome.tabs.update({active: true})`, for one).
- (void)window:(id<AXOWindow>)window didActivatePage:(id<AXOPage>)page;
@end

// MARK: - Extensions

/// An installed extension.
NS_SWIFT_UI_ACTOR
@protocol AXOExtension <NSObject>
@property(nonatomic, readonly) NSString* identifier;
@property(nonatomic, readonly) NSString* name;
@property(nonatomic, readonly) NSString* version;
@property(nonatomic, readonly, getter=isEnabled) BOOL enabled;
/// Loaded from a folder in developer mode rather than installed from a package.
@property(nonatomic, readonly, getter=isUnpacked) BOOL unpacked;
/// Whether the extension uses `chrome.userScripts`, which needs the person's permission
/// (Chrome's "Allow User Scripts" switch).
@property(nonatomic, readonly) BOOL usesUserScripts;
/// Whether that permission is given.
@property(nonatomic, readonly) BOOL userScriptsAllowed;
/// Whether it's pinned to the toolbar (`pinnedExtensionIDs`), on or not.
@property(nonatomic, readonly, getter=isPinned) BOOL pinned;
/// Why it's off, if it is: turned off by the person, by an update that asks for permissions it
/// wasn't granted (Chrome's DISABLE_PERMISSIONS_INCREASE, until `approveNewPermissionsForExtension:`),
/// or for another of Chrome's reasons (corrupted, blocklisted, unsupported), which turning it on
/// doesn't clear.
@property(nonatomic, readonly) AXOExtensionDisableReason disableReasons;
/// For an extension an update turned off for new permissions, the API permissions it asks for
/// that it wasn't granted (manifest names such as "bookmarks"); empty otherwise.
@property(nonatomic, readonly) NSArray<NSString*>* addedAPIPermissions;
/// The same for sites (match patterns such as "https://*.example.com/*").
@property(nonatomic, readonly) NSArray<NSString*>* addedHostPermissions;
@end

/// An extension's toolbar button for one page.
NS_SWIFT_UI_ACTOR
@protocol AXOExtensionAction <NSObject>
@property(nonatomic, readonly) NSString* extensionIdentifier;
/// The button's title (its tooltip and VoiceOver label).
@property(nonatomic, readonly) NSString* title;
/// Badge text, or an empty string.
@property(nonatomic, readonly) NSString* badgeText;
/// The icon, or `nil` while it loads.
@property(nonatomic, readonly, nullable) NSImage* icon;
/// Whether the button can be clicked on this page.
@property(nonatomic, readonly, getter=isEnabled) BOOL enabled;
/// Whether clicking it opens a popup.
@property(nonatomic, readonly) BOOL hasPopup;
@end

// MARK: - Context menus

/// What a right-click hit, when it's media.
typedef NS_ENUM(NSInteger, AXOContextMenuMedia) {
  AXOContextMenuMediaNone,
  AXOContextMenuMediaImage,
  AXOContextMenuMediaVideo,
  AXOContextMenuMediaAudio,
  AXOContextMenuMediaCanvas,
  AXOContextMenuMediaOther,
};

/// The editing commands that apply where the right-click was.
typedef NS_OPTIONS(NSUInteger, AXOContextMenuEdits) {
  AXOContextMenuEditsUndo = 1 << 0,
  AXOContextMenuEditsRedo = 1 << 1,
  AXOContextMenuEditsCut = 1 << 2,
  AXOContextMenuEditsCopy = 1 << 3,
  AXOContextMenuEditsPaste = 1 << 4,
  AXOContextMenuEditsDelete = 1 << 5,
  AXOContextMenuEditsSelectAll = 1 << 6,
};

/// An editing command for `-[AXOContextMenu performEdit:]`.
typedef NS_ENUM(NSInteger, AXOContextMenuEdit) {
  AXOContextMenuEditUndo,
  AXOContextMenuEditRedo,
  AXOContextMenuEditCut,
  AXOContextMenuEditCopy,
  AXOContextMenuEditPaste,
  AXOContextMenuEditPasteAndMatchStyle,
  AXOContextMenuEditDelete,
  AXOContextMenuEditSelectAll,
};

typedef NS_ENUM(NSInteger, AXOContextMenuItemType) {
  AXOContextMenuItemTypeCommand,
  AXOContextMenuItemTypeCheckbox,
  AXOContextMenuItemTypeRadio,
  AXOContextMenuItemTypeSeparator,
  AXOContextMenuItemTypeSubmenu,
};

/// An extension's context menu item (`chrome.contextMenus`).
NS_SWIFT_UI_ACTOR
@protocol AXOContextMenuItem <NSObject>
@property(nonatomic, readonly) AXOContextMenuItemType type;
@property(nonatomic, readonly) NSString* title;
@property(nonatomic, readonly, getter=isEnabled) BOOL enabled;
@property(nonatomic, readonly, getter=isChecked) BOOL checked;
/// A submenu's items.
@property(nonatomic, readonly) NSArray<id<AXOContextMenuItem>>* children;
@end

/// A right-click in a page: what it hit, extensions' items for it, and the actions a menu for
/// it can run on the page.
NS_SWIFT_UI_ACTOR
@protocol AXOContextMenu <NSObject>
/// The link clicked, if any, and its text.
@property(nonatomic, readonly, nullable) NSURL* linkURL;
@property(nonatomic, readonly) NSString* linkText;
/// The media clicked, and its source (an image's URL, say).
@property(nonatomic, readonly) AXOContextMenuMedia media;
@property(nonatomic, readonly, nullable) NSURL* sourceURL;
/// Whether an image's pixels are loaded, so it can be copied.
@property(nonatomic, readonly) BOOL hasImageContents;
/// The selected text, or empty.
@property(nonatomic, readonly) NSString* selectionText;
/// Whether the click was in a text field or editable content, and which edits apply there.
@property(nonatomic, readonly, getter=isEditable) BOOL editable;
@property(nonatomic, readonly) AXOContextMenuEdits edits;
/// A misspelled word clicked, and the spelling checker's suggestions for it.
@property(nonatomic, readonly) NSString* misspelledWord;
@property(nonatomic, readonly) NSArray<NSString*>* suggestions;
/// The page's URL.
@property(nonatomic, readonly) NSURL* pageURL;
/// Where the click was, in the page view's coordinates with the origin at its top left.
@property(nonatomic, readonly) NSPoint location;
/// Extensions' items for this click, grouped as Chrome groups them: an extension's only item
/// at the top level, several in a submenu named for the extension.
@property(nonatomic, readonly) NSArray<id<AXOContextMenuItem>>* extensionItems;

- (void)performEdit:(AXOContextMenuEdit)edit;
- (void)replaceMisspellingWith:(NSString*)word;
/// Copies the clicked image.
- (void)copyImage;
/// Downloads a link's target (named by its download attribute) or an image, from the clicked
/// frame. Reported through the page's delegate (`page:didStartDownload:`).
- (void)download:(NSURL*)url;
/// Shows the selection's definition (Look Up).
- (void)lookUpSelection;
/// Whether `inspectElement` works: only for a page that's a tab in one of the host app's normal
/// engine windows (a Space's tabs), not a page outside one (Peek) or in an extension's popup window.
@property(nonatomic, readonly) BOOL canInspectElement;
/// Opens DevTools on the element that was right-clicked, as Chrome's Inspect does
/// (`DevToolsWindow::InspectElement`): docked beside the page, or in the host app's DevTools window
/// if DevTools was last undocked.
- (void)inspectElement;
/// Runs an extension's item, one of `extensionItems` or their children.
- (void)performExtensionItem:(id<AXOContextMenuItem>)item;
/// Tells the page the menu closed, and which link it followed, if any. Call it once.
- (void)closedFollowingLink:(nullable NSURL*)url;
@end

/// Something to ask the person, for `AXOProfile.onExtensionPrompt`.
NS_SWIFT_UI_ACTOR
@protocol AXOExtensionPrompt <NSObject>
@property(nonatomic, readonly) AXOExtensionPromptKind kind;
/// The extension it's about, or empty for screen recording a page asked for.
@property(nonatomic, readonly) NSString* extensionIdentifier;
/// The extension's name, or for screen recording, who asked.
@property(nonatomic, readonly) NSString* extensionName;
/// Chrome's title for the prompt, which the app may use or replace, or empty.
@property(nonatomic, readonly) NSString* title;
/// What the extension can do, one line each (Chrome's permission descriptions).
@property(nonatomic, readonly) NSArray<NSString*>* details;
/// For an uninstall another extension asked for, that extension's name.
@property(nonatomic, readonly, copy, nullable) NSString* requestingExtensionName;
/// For screen recording, what may be shared.
@property(nonatomic, readonly) BOOL allowsScreen;
@property(nonatomic, readonly) BOOL allowsWindow;
@end

/// A bookmark or folder in the app's tree, for `setBookmarkBar:other:`.
NS_SWIFT_UI_ACTOR
@protocol AXOBookmarkNode <NSObject>
/// A UUID, unique in the tree: the app's own ID for the thing the bookmark stands for.
@property(nonatomic, readonly) NSString* identifier;
@property(nonatomic, readonly) NSString* title;
/// The bookmark's URL, or `nil` for a folder.
@property(nonatomic, readonly, nullable) NSURL* url;
/// A folder's contents, in order.
@property(nonatomic, readonly) NSArray<id<AXOBookmarkNode>>* children;
@end

typedef NS_ENUM(NSInteger, AXOBookmarkChangeKind) {
  AXOBookmarkChangeKindCreated,
  AXOBookmarkChangeKindUpdated,
  AXOBookmarkChangeKindMoved,
  AXOBookmarkChangeKindRemoved,
};

/// Where a changed bookmark is: at the top of the bookmarks bar or the other bookmarks, or in a
/// folder (`parentIdentifier`).
typedef NS_ENUM(NSInteger, AXOBookmarkRoot) {
  AXOBookmarkRootNone,
  AXOBookmarkRootBar,
  AXOBookmarkRootOther,
};

/// A change an extension made to the bookmarks.
NS_SWIFT_UI_ACTOR
@protocol AXOBookmarkChange <NSObject>
@property(nonatomic, readonly) AXOBookmarkChangeKind kind;
/// The bookmark's UUID; for a new one, made by the engine, for the app to use as its ID.
@property(nonatomic, readonly) NSString* identifier;
/// Where it is now (where it was, for a removal), and its position there.
@property(nonatomic, readonly) AXOBookmarkRoot parentRoot;
@property(nonatomic, readonly, copy, nullable) NSString* parentIdentifier;
@property(nonatomic, readonly) NSUInteger index;
@property(nonatomic, readonly) NSString* title;
/// The bookmark's URL, or `nil` for a folder.
@property(nonatomic, readonly, nullable) NSURL* url;
@end

typedef NS_ENUM(NSInteger, AXOHistoryChangeKind) {
  /// A visit to the one page in `urls`, titled `title`, at `date`.
  AXOHistoryChangeKindVisited,
  /// The pages in `urls` have no visits left. When `date` and `endDate` are set, the deletion
  /// was of the visits in that range only, so the app's record of an earlier visit to one of
  /// those pages (from before the engine kept history, or imported) is still right.
  AXOHistoryChangeKindDeleted,
  /// All history was deleted.
  AXOHistoryChangeKindDeletedAll,
};

/// A change to history, for `onHistoryChange`.
NS_SWIFT_UI_ACTOR
@protocol AXOHistoryChange <NSObject>
@property(nonatomic, readonly) AXOHistoryChangeKind kind;
@property(nonatomic, readonly) NSArray<NSURL*>* urls;
@property(nonatomic, readonly) NSString* title;
@property(nonatomic, readonly, nullable) NSDate* date;
/// For a deletion of a range of visits, the range's end (`date` is its start).
@property(nonatomic, readonly, nullable) NSDate* endDate;
@end

/// An extension's side panel, open. Show `view` beside the page, titled `title`.
NS_SWIFT_UI_ACTOR
@protocol AXOExtensionSidePanel <NSObject>
@property(nonatomic, readonly) NSString* extensionIdentifier;
/// The extension's name.
@property(nonatomic, readonly) NSString* title;
/// The view that draws the panel's page.
@property(nonatomic, readonly) NSView* view;
/// Called when the panel closes without the app asking: the extension closed it
/// (`chrome.sidePanel.close`, `window.close()`, or turned it off), or another opened.
@property(nonatomic, copy, nullable) void (^onClose)(void);
/// Closes the panel, as its close button does.
- (void)close;
/// Opens DevTools for the panel's page, in a window of its own (`onDevToolsWindowOpen`).
- (void)inspect;
@end

/// Chromium's DevTools in a window of its own (`AXOProfile.onDevToolsWindowOpen`).
NS_SWIFT_UI_ACTOR
@protocol AXODevToolsWindow <NSObject>
/// The view that draws DevTools.
@property(nonatomic, readonly) NSView* view;
/// What DevTools calls itself, such as "DevTools - example.com/".
@property(nonatomic, readonly) NSString* title;
/// The page it inspects, or `nil` when it inspects something with no page (a worker).
@property(nonatomic, readonly, nullable) id<AXOPage> inspectedPage;
/// Called when `title` changes.
@property(nonatomic, copy, nullable) void (^onTitleChange)(void);
/// Called when DevTools leaves the window without the app asking: docked again to its page, or
/// its page closed. Close the window; this object is unusable after.
@property(nonatomic, copy, nullable) void (^onClose)(void);
/// A key press DevTools didn't use. Return `YES` if the app used it, such as ⌘W closing the
/// window; other shortcuts can go to the app's menu. Without a handler, they go to the inspected
/// page's delegate, as a docked DevTools' do.
@property(nonatomic, copy, nullable) BOOL (^onUnusedKeyEvent)(NSEvent* event);
/// DevTools asked to come to the front (opened again from the page, a breakpoint hit, an element
/// to inspect). Bring the window forward.
@property(nonatomic, copy, nullable) void (^onActivate)(void);
/// Gives DevTools keyboard focus, as Chrome does when its window shows. Call it once `view` is in
/// the window.
- (void)focus;
/// Closes DevTools, as closing Chrome's DevTools window does.
- (void)close;
@end

/// A keyboard shortcut an extension declares, as `NSMenuItem` takes it.
NS_SWIFT_UI_ACTOR
@protocol AXOExtensionCommand <NSObject>
/// The extension the shortcut belongs to.
@property(nonatomic, readonly) NSString* extensionIdentifier;
/// `_execute_action` (click the extension's toolbar button), or a name the extension chose.
@property(nonatomic, readonly) NSString* name;
/// What the shortcut does, for its menu item: the manifest's description, or for
/// `_execute_action` without one, the extension's name.
@property(nonatomic, readonly) NSString* title;
/// The key, as an `NSMenuItem` key equivalent.
@property(nonatomic, readonly) NSString* keyEquivalent;
/// The modifier keys.
@property(nonatomic, readonly) NSEventModifierFlags modifierFlags;
@end

/// An extension's popup, open. Show `view` in a popover; it sizes itself to its content.
NS_SWIFT_UI_ACTOR
@protocol AXOExtensionPopup <NSObject>
@property(nonatomic, readonly) NSString* extensionIdentifier;
/// The view that draws the popup.
@property(nonatomic, readonly) NSView* view;
/// The popup page's title, for VoiceOver.
@property(nonatomic, readonly) NSString* title;
/// The size the popup's content wants.
@property(nonatomic, readonly) NSSize preferredSize;
/// Called when `preferredSize` changes.
@property(nonatomic, copy, nullable) void (^onResize)(NSSize size);
/// Called once the popup page has loaded.
@property(nonatomic, copy, nullable) void (^onLoad)(void);
/// Opens DevTools for the popup's page, on its Console as Chrome does, in a window of its own
/// (`onDevToolsWindowOpen`). Keep the popup open until `onInspectorClose`, as Chrome does: a popup
/// that closes ends its DevTools too.
- (void)inspect;
/// Called when the DevTools `-inspect` opened goes away.
@property(nonatomic, copy, nullable) void (^onInspectorClose)(void);
/// Called when the popup closes itself (`window.close()`); it's unusable after.
@property(nonatomic, copy, nullable) void (^onClose)(void);
/// Gives the popup's page keyboard focus, as Chrome does when it shows its popup, so a field the
/// page focuses shows as active (caret, focus ring, `document.hasFocus()`) and gets what's typed.
/// Call it once `view` shows (in a popover or window) and the page has loaded. From then on the
/// popup follows the app becoming active or inactive, so a popup shown while the app wasn't
/// active gets focus once it is.
- (void)focus;
/// Closes the popup.
- (void)close;
@end

// MARK: - Downloads

/// Receives a download's progress. After `downloadDidFinish:` or `download:didFailWithMessage:`,
/// or after the download is cancelled, nothing more arrives.
NS_SWIFT_UI_ACTOR
@protocol AXODownloadObserver <NSObject>
/// Where to save `suggestedFilename` (a file URL; the folder must exist), or `nil` to cancel.
/// `expectedLength` is 0 when the server didn't say.
- (nullable NSURL*)download:(id<AXODownload>)download
    destinationForSuggestedFilename:(NSString*)suggestedFilename
                     expectedLength:(int64_t)expectedLength;
/// Bytes saved so far, and the total (0 when unknown).
- (void)download:(id<AXODownload>)download didReceiveBytes:(int64_t)completed ofTotal:(int64_t)total;
/// The file is complete at its destination.
- (void)downloadDidFinish:(id<AXODownload>)download;
/// The download stopped, with why in words for the person. The partial file is deleted. A file
/// Safe Browsing judges harmful stops this way too. Files Chrome flags only for their type (a
/// .dmg from a site first visited today) or for coming over plain http are kept, as Safari
/// would; macOS's quarantine check guards opening them.
- (void)download:(id<AXODownload>)download didFailWithMessage:(NSString*)message;
@end

/// A download. The engine keeps it until it ends.
NS_SWIFT_UI_ACTOR
@protocol AXODownload <NSObject>
@property(nonatomic, readonly, nullable) NSURL* sourceURL;
/// Held weakly: the app keeps it.
@property(nonatomic, weak, nullable) id<AXODownloadObserver> observer;
/// Stops the download and deletes the partial file. The observer hears nothing more.
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
