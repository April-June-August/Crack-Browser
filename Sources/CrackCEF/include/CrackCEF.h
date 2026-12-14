// CrackCEF: the Objective-C surface Swift uses to drive Chromium (CEF).
// Everything here runs on the main thread.
#import <Cocoa/Cocoa.h>
#import "CrackSiteEffects.h"

NS_ASSUME_NONNULL_BEGIN

@class CrackBrowser;
@class CrackNativeDialogRequest;

typedef NS_ENUM(NSInteger, CrackSitePermissionResponse) {
    CrackSitePermissionResponseAllow,
    CrackSitePermissionResponseAllowOnce,
    CrackSitePermissionResponseDeny,
    CrackSitePermissionResponseDismiss,
};

/// One entry in an engine permission prompt. The type uses the pinned CEF
/// permission mask's single-bit representation (0 is an unknown type).
@interface CrackSitePermissionItem : NSObject
@property (nonatomic, readonly) uint32_t type;
@property (nonatomic, readonly, copy) NSString *origin;
@property (nonatomic, readonly, copy, nullable) NSString *protocolScheme;
@end

@interface CrackSitePermissionRequest : NSObject
@property (nonatomic, readonly) uint64_t identifier;
@property (nonatomic, readonly, copy) NSString *origin;
@property (nonatomic, readonly, copy) NSString *embeddingOrigin;
@property (nonatomic, readonly, copy) NSArray<CrackSitePermissionItem *> *items;
@property (nonatomic, readonly, getter=isFinished) BOOL finished;
- (BOOL)respond:(CrackSitePermissionResponse)response;
@end

typedef NS_ENUM(NSInteger, CrackSiteSettingValue) {
    CrackSiteSettingValueDefault, CrackSiteSettingValueAllow,
    CrackSiteSettingValueBlock, CrackSiteSettingValueAsk,
};

@interface CrackSiteSetting : NSObject
@property (nonatomic, readonly) NSInteger type;
@property (nonatomic, readonly) CrackSiteSettingValue value;
@property (nonatomic, readonly, getter=isEditable) BOOL editable;
@end

/// Private engine request, scoped to one originating WebContents. Responses are
/// transport names, never Chromium's internal numeric enum representations.
@interface CrackNativeDialogRequest : NSObject
@property (nonatomic, readonly, copy) NSString *requestIdentifier;
@property (nonatomic, readonly, copy) NSString *sourceIdentifier;
@property (nonatomic, readonly, copy) NSString *kind;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy, nullable) NSString *message;
@property (nonatomic, readonly, copy, nullable) NSString *extensionName;
/// Retain missing versus empty input; Arc's view displays the same
/// no-special-permissions text for both values.
@property (nonatomic, readonly, copy, nullable) NSArray<NSString *> *permissions;
@property (nonatomic, readonly, strong, nullable) NSImage *icon;
@property (nonatomic, readonly, copy) NSString *primaryLabel;
@property (nonatomic, readonly, copy) NSString *cancelLabel;
@property (nonatomic, readonly, copy, nullable) NSString *auxiliaryLabel;
@property (nonatomic, readonly, copy) NSArray<NSString *> *allowedResponses;
@property (nonatomic, readonly, getter=isFinished) BOOL finished;
/// Consumes an allowed response once, before invoking engine transport.
- (BOOL)respond:(NSString *)response;
@end

typedef NS_ENUM(NSInteger, CrackExternalProtocolResponse) {
    CrackExternalProtocolResponseOpen,
    /// Opens and stops asking for this scheme from the initiating origin.
    CrackExternalProtocolResponseAlwaysOpen,
    CrackExternalProtocolResponseCancel,
};

/// A page asks to open a URL in another application and Chromium requires the
/// user's confirmation. Chromium keeps deciding when to ask (gesture rules,
/// blocked schemes, remembered origins); the embedder only presents the
/// question. Answer once.
@interface CrackExternalProtocolRequest : NSObject
@property (nonatomic, readonly) uint64_t identifier;
@property (nonatomic, readonly, copy) NSString *URLString;
/// The initiating origin's serialization, or empty when there is none.
@property (nonatomic, readonly, copy) NSString *origin;
/// Chromium's display name for the application that handles the URL.
@property (nonatomic, readonly, copy) NSString *programName;
/// Whether AlwaysOpen can be stored for this origin.
@property (nonatomic, readonly) BOOL mayRemember;
@property (nonatomic, readonly, getter=isFinished) BOOL finished;
/// False when the request was already answered or withdrawn.
- (BOOL)respond:(CrackExternalProtocolResponse)response;
@end

/// One source-bound public CEF authentication challenge. The transport carries
/// challenge metadata, not a guessed TLS/security verdict or stored credentials.
@interface CrackHTTPAuthenticationRequest : NSObject
@property (nonatomic, readonly, copy) NSString *requestIdentifier;
@property (nonatomic, readonly, copy) NSString *originURL;
@property (nonatomic, readonly, copy) NSString *host;
@property (nonatomic, readonly) NSInteger port;
@property (nonatomic, readonly, copy) NSString *realm;
@property (nonatomic, readonly, copy) NSString *authenticationScheme;
@property (nonatomic, readonly) BOOL proxyChallenge;
/// Set only by the marked, pinned native originTrust query. Nil is unresolved;
/// callers must not infer the Arc engine's trust result from the URL scheme.
@property (nonatomic, readonly, strong, nullable) NSNumber *potentiallyTrustworthy;
@property (nonatomic, readonly, getter=isFinished) BOOL finished;
/// Explicit submission only. Empty strings are allowed; source/lifetime checks
/// remain independent of credentials and no submission is inferred from close.
- (BOOL)submitWithUsername:(NSString *)username password:(NSString *)password
    NS_SWIFT_NAME(submit(username:password:));
- (BOOL)cancel;
@end

typedef NS_ENUM(NSInteger, CrackJavaScriptDialogKind) {
    CrackJavaScriptDialogKindAlert,
    CrackJavaScriptDialogKindConfirm,
    CrackJavaScriptDialogKindPrompt,
};

/// Crack transport values, separate from Chromium's and Arc's enum encodings.
typedef NS_ENUM(NSInteger, CrackModifiedLinkDisposition) {
    CrackModifiedLinkDispositionDownload = 0,
    CrackModifiedLinkDispositionNewBackgroundTab = 1,
    CrackModifiedLinkDispositionSplitView = 2,
    /// An explicit Little Crack request, such as the link menu's "Open Link
    /// in Little Crack". Unlike Option-Command, it does not depend on the
    /// modifier keys or on the Option-Command preference.
    CrackModifiedLinkDispositionLittleWindow = 3,
};

/// CEF transport categories. These are neither Chromium's numeric values nor
/// Arc's architecture-dependent OpenDisposition representation.
typedef NS_ENUM(NSInteger, CrackCEFLinkDisposition) {
    CrackCEFLinkDispositionCurrentTab,
    CrackCEFLinkDispositionNewForegroundTab,
    CrackCEFLinkDispositionNewBackgroundTab,
    CrackCEFLinkDispositionNewWindow,
    CrackCEFLinkDispositionNewPopup,
    CrackCEFLinkDispositionDownload,
    CrackCEFLinkDispositionSplitView,
    CrackCEFLinkDispositionOther,
    /// Chromium's "Open Link in Incognito Window" (off-the-record disposition).
    CrackCEFLinkDispositionIncognito,
    /// The link menu's "Open Link in Little Crack". Chromium has no
    /// disposition for it; the menu command supplies it directly.
    CrackCEFLinkDispositionLittleWindow,
};

/// Window commands that a page's owner offers in its link context menu,
/// after Chromium's "Open Link in New Window".
typedef NS_OPTIONS(NSUInteger, CrackLinkMenuCommands) {
    CrackLinkMenuCommandSplitView = 1 << 0,
    CrackLinkMenuCommandLittleWindow = 1 << 1,
};

@interface CrackLinkNavigation : NSObject
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly) CrackCEFLinkDisposition disposition;
/// Native modifier state sampled once at CEF's navigation callback.
@property (nonatomic, readonly) NSUInteger modifierFlags;
@property (nonatomic, readonly) BOOL userGesture;
@property (nonatomic, readonly) BOOL mainFrame;
@property (nonatomic, readonly) BOOL redirect;
/// YES for OnBeforePopup/OnOpenURLFromTab; NO for current-page OnBeforeBrowse.
@property (nonatomic, readonly) BOOL newContent;
/// CEF transition provenance, only available for OnBeforeBrowse.
@property (nonatomic, readonly) BOOL linkTransition;
@property (nonatomic, readonly) BOOL historyTraversal;
/// An imperative Crack load/history/reload or an already-admitted initial popup
/// document, distinct from a fresh renderer-originated navigation request.
@property (nonatomic, readonly) BOOL ownerInitiated;
/// Engine provenance for bounded isolated diagnostics; zero when unavailable.
@property (nonatomic, readonly) uint64_t requestIdentifier;
@property (nonatomic, readonly) NSInteger engineBrowserIdentifier;
/// The new content's request carries a body, such as the image that Search
/// Image with Google posts, and is asked for with
/// `browser:popupHostForLinkNavigation:`. The returned host creates its browser
/// without an initial URL and loads that complete request. A current-tab
/// outcome returns the source browser, which then loads the request itself.
@property (nonatomic, readonly) BOOL carriesRequestBody;
@end

typedef NS_ENUM(NSInteger, CrackDownloadState) {
    CrackDownloadStateInProgress = 0,
    CrackDownloadStateComplete = 1,
    CrackDownloadStateCancelled = 2,
    CrackDownloadStateInterrupted = 3,
};

/// Keep this token alive in the owning download center to receive transfer updates.
@interface CrackDownloadObservation : NSObject
- (instancetype)init NS_UNAVAILABLE;
@end

@interface CrackDownloadInfo : NSObject
@property (nonatomic) uint32_t identifier;
/// Process-local CEF browser identity. Zero for application-created diagnostic snapshots.
@property (nonatomic, readonly) int32_t sourceBrowserID;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *fullPath;
@property (nonatomic, copy) NSString *suggestedName;
@property (nonatomic) int64_t receivedBytes;
@property (nonatomic) int64_t totalBytes;
@property (nonatomic) NSInteger percent;
@property (nonatomic) CrackDownloadState state;
/// Original request URL before redirects, and the initiating page captured on the first event.
@property (nonatomic, readonly, copy, nullable) NSString *sourceURL;
@property (nonatomic, readonly, copy, nullable) NSString *pageURL;
@property (nonatomic, readonly, copy, nullable) NSString *mimeType;
@property (nonatomic, readonly, copy, nullable) NSDate *startDate;
@property (nonatomic, readonly) int64_t currentSpeed;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;
/// The engine's CanResume value when the snapshot includes it.
@property (nonatomic, readonly, copy, nullable) NSNumber *nativeCanResume;
@property (nonatomic, readonly) BOOL canResume;
- (void)cancel;
- (void)pause;
- (void)resume;
/// Follow future Chromium item events independently of the source browser.
/// A nil argument to the handler means observation ended without another item snapshot.
/// Returns nil if the installed engine has no matching transport or the item is already tracked.
- (nullable CrackDownloadObservation *)observeTransferUpdates:(void (^)(CrackDownloadInfo * _Nullable snapshot))handler
    NS_SWIFT_NAME(observeTransferUpdates(_:));
@end

typedef NS_ENUM(NSInteger, CrackNavigationResult) {
    CrackNavigationResultNone = 0,
    CrackNavigationResultLoaded = 1,
    CrackNavigationResultFailed = 2,
};

@protocol CrackBrowserDelegate <NSObject>
- (void)browser:(CrackBrowser *)browser didChangeTitle:(NSString *)title;
- (void)browser:(CrackBrowser *)browser didChangeURL:(NSString *)url;
- (void)browser:(CrackBrowser *)browser didChangeLoading:(BOOL)loading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
- (void)browser:(CrackBrowser *)browser didChangeProgress:(double)progress;
- (void)browser:(CrackBrowser *)browser didFinishLoadingURL:(NSString *)url title:(NSString *)title statusCode:(NSInteger)statusCode;
- (void)browser:(CrackBrowser *)browser didLoadFavicon:(NSImage *)image forURL:(NSString *)iconURL;
- (void)browser:(CrackBrowser *)browser didChangeStatusMessage:(NSString *)message;
/// The page's theme colour (meta theme-color or body background) as "#RRGGBB", or "" when unknown.
- (void)browser:(CrackBrowser *)browser didReportThemeColor:(NSString *)hex;
- (void)browser:(CrackBrowser *)browser didChangeFullscreen:(BOOL)fullscreen;
/// Cmd-click, middle-click and similar: open a plain new tab.
- (void)browser:(CrackBrowser *)browser requestsNewTabWithURL:(NSString *)url inBackground:(BOOL)background;
/// window.open / target=_blank: return a popup host (a CrackBrowser created with
/// a nil URL) so the popup keeps its opener relationship, or nil to block it.
- (nullable CrackBrowser *)browser:(CrackBrowser *)browser popupHostForURL:(NSString *)url inBackground:(BOOL)background;
/// Return a view to host DevTools in (Crack docks it inside the content card);
/// nil makes CEF open its own DevTools window.
- (nullable NSView *)devToolsHostViewForBrowser:(CrackBrowser *)browser;
/// DevTools was created for docking (a host view was returned): `view.window`
/// is CEF's hidden Alloy window, to be attached as a child window.
- (void)browser:(CrackBrowser *)browser didCreateDevToolsView:(NSView *)view;
/// The DevTools browser closed (either mode).
- (void)browserDidCloseDevTools:(CrackBrowser *)browser;
/// Chrome's docked DevTools frontend placed the page: `bounds` are points with a
/// top-left origin inside the DevTools window's content view (setInspectedPageBounds).
- (void)browser:(CrackBrowser *)browser devToolsPageBounds:(NSRect)bounds;
/// Chrome's DevTools frontend docked (YES) or undocked into its own window (NO).
- (void)browser:(CrackBrowser *)browser devToolsDocked:(BOOL)docked;
/// Reserved shortcuts, before the page sees the key. Return YES to consume.
- (BOOL)browser:(CrackBrowser *)browser handleKeyEvent:(NSEvent *)event;
/// Keys the page did not handle (Chrome gives the page first chance at
/// unreserved shortcuts like ⌘F). Return YES to consume.
- (BOOL)browser:(CrackBrowser *)browser handleUnhandledKeyEvent:(NSEvent *)event;
- (void)browser:(CrackBrowser *)browser didUpdateDownload:(CrackDownloadInfo *)download;
- (void)browserDidReceiveFocus:(CrackBrowser *)browser;
- (void)browserDidClose:(CrackBrowser *)browser;
@optional
- (void)browser:(CrackBrowser *)browser requestsSitePermission:(CrackSitePermissionRequest *)request;
- (void)browser:(CrackBrowser *)browser didCloseSitePermission:(CrackSitePermissionRequest *)request;
/// The matched private engine transports request data and receives a typed
/// confirm/cancel/never response; it does not create a Chrome dialog first.
- (void)browser:(CrackBrowser *)browser requestsNativeDialog:(CrackNativeDialogRequest *)request;
- (void)browser:(CrackBrowser *)browser didCancelNativeDialog:(CrackNativeDialogRequest *)request;
/// Native JS dialogs use their own NSAlert route, separate from the
/// extension sheet dialog component.
- (void)browser:(CrackBrowser *)browser requestsJavaScriptDialog:(CrackJavaScriptDialogKind)kind
         origin:(NSString *)origin message:(NSString *)message defaultText:(NSString *)defaultText
     completion:(void (^)(BOOL confirmed, NSString * _Nullable text))completion;
- (void)browserWillResetJavaScriptDialogs:(CrackBrowser *)browser;
/// Ordinary HTTP/HTTPS authentication uses Arc's separate native login window.
- (void)browser:(CrackBrowser *)browser requestsHTTPAuthentication:(CrackHTTPAuthenticationRequest *)request;
- (void)browserWillResetHTTPAuthentication:(CrackBrowser *)browser;
/// Without an implementation the request is cancelled.
- (void)browser:(CrackBrowser *)browser requestsExternalProtocolLaunch:(CrackExternalProtocolRequest *)request;
/// The engine withdrew `request` (its page closed or asked again); it is
/// already finished.
- (void)browser:(CrackBrowser *)browser didWithdrawExternalProtocolLaunch:(CrackExternalProtocolRequest *)request;
/// Actual Chromium visible entry (GetVisibleEntry/GetVirtualURL), including
/// pending browser navigation and cancellation. This is not a request URL or a
/// committed-document notification; nil preserves native Optional URL state.
- (void)browser:(CrackBrowser *)browser didChangeVisibleURL:(nullable NSString *)url;
/// Return YES only after taking ownership of this navigation. NO preserves the
/// engine's current-page action. New-content requests must be resolved through
/// the app's product policy rather than guessing from CEF enum numbers.
- (BOOL)browser:(CrackBrowser *)browser handleLinkNavigation:(CrackLinkNavigation *)navigation NS_SWIFT_NAME(browser(_:handleLinkNavigation:));
/// Native popup adoption: return an empty host for the already-created popup,
/// preserving request context/opener. Once this callback is implemented, nil
/// blocks that popup; it must not fall back to a second plain tab.
- (nullable CrackBrowser *)browser:(CrackBrowser *)browser popupHostForLinkNavigation:(CrackLinkNavigation *)navigation NS_SWIFT_NAME(browser(_:popupHostForLinkNavigation:));
/// The window commands this page's owner offers in its link context menu; an
/// owner that does not implement this offers none. A chosen command arrives as
/// a new-content handleLinkNavigation: request with the split view or Little
/// disposition, so the owner's link policy decides it like a page's request.
- (CrackLinkMenuCommands)linkMenuCommandsForBrowser:(CrackBrowser *)browser NS_SWIFT_NAME(linkMenuCommands(for:));
/// Main-frame failure, excluding an interrupted navigation (ERR_ABORTED).
- (void)browser:(CrackBrowser *)browser didFailLoadingURL:(NSString *)url errorCode:(NSInteger)errorCode;
/// Window-local application action history. Native page editing runs first;
/// only a genuine engine result of "not handled" may use this manager.
- (nullable NSUndoManager *)applicationUndoManagerForBrowser:(CrackBrowser *)browser NS_SWIFT_NAME(applicationUndoManager(for:));
/// Native modified navigation after Chromium accepts the page's default action.
/// YES accepts ownership; NO preserves ordinary CEF/Crack handling. Flags are the
/// global native state read once at the callback, as in Arc's engine adapter.
- (BOOL)browser:(CrackBrowser *)browser handleModifiedLinkURL:(NSString *)url disposition:(CrackModifiedLinkDisposition)disposition modifierFlags:(NSUInteger)flags NS_SWIFT_NAME(browser(_:handleModifiedLinkURL:disposition:modifierFlags:));
/// Return an empty popup host to retain the native opener and request context.
/// Once invoked for an eligible web/file URL, nil blocks the popup (including
/// source invalidation or the split limit) instead of creating a fallback tab.
- (nullable CrackBrowser *)browser:(CrackBrowser *)browser popupHostForModifiedLinkURL:(NSString *)url disposition:(CrackModifiedLinkDisposition)disposition modifierFlags:(NSUInteger)flags NS_SWIFT_NAME(browser(_:popupHostForModifiedLinkURL:disposition:modifierFlags:));
/// A key the page consumed, reported by the engine after its input
/// acknowledgement returned. Only consumed keys that no debugger injected are
/// reported, so consumed is YES and fromDebugger NO. eventType follows
/// CefKeyEventType (raw down=0, down=1, up=2, char=3). The callback observes
/// handling; it must not redispatch the native event.
- (void)browser:(CrackBrowser *)browser didAcknowledgeKeyEvent:(NSEvent *)event eventType:(NSInteger)eventType consumed:(BOOL)consumed fromDebugger:(BOOL)fromDebugger focusedEditableField:(BOOL)editable NS_SWIFT_NAME(browser(_:didAcknowledgeKeyEvent:type:consumed:fromDebugger:focusedEditableField:));
/// Diagnostic observation only: 0=pre-renderer, 1=unhandled callback.
- (void)browser:(CrackBrowser *)browser didObserveEscapeStage:(NSInteger)stage focusedEditableField:(BOOL)editable;
/// Escape after Chromium leaves the event unhandled, with its native editable
/// focus flag. This does not claim to report renderer-consumed events.
- (BOOL)browser:(CrackBrowser *)browser handleUnhandledEscapeEvent:(NSEvent *)event focusedEditableField:(BOOL)editable;
/// Active camera/microphone access, distinct from ordinary media playback.
- (void)browser:(CrackBrowser *)browser didChangeCameraAccess:(BOOL)camera microphoneAccess:(BOOL)microphone;
/// A transient host can keep its lifecycle pending while Chromium awaits confirmation.
- (void)browser:(CrackBrowser *)browser requestsBeforeUnloadConfirmation:(BOOL)isReload completion:(void (^)(BOOL leave))completion;
/// Optional per-browser opt-in; NO preserves CEF's ordinary beforeunload UI.
- (BOOL)browserShouldHandleBeforeUnloadConfirmation:(CrackBrowser *)browser NS_SWIFT_NAME(browserShouldHandleBeforeUnloadConfirmation(_:));
/// Shift-click navigation. A popup host preserves Chromium opener semantics.
- (nullable CrackBrowser *)browser:(CrackBrowser *)browser peekHostForURL:(NSString *)url isPopup:(BOOL)popup;
/// A video of this page entered or left Picture in Picture (whether the page,
/// the user or Crack asked for it).
- (void)browser:(CrackBrowser *)browser didChangePictureInPicture:(BOOL)active;
/// The video in the Picture in Picture window started or stopped playing.
- (void)browser:(CrackBrowser *)browser didChangePictureInPicturePlayback:(BOOL)playing;
/// Whether the shell shows this page's Picture in Picture video in a window of
/// its own. Asked when the page first needs a Picture in Picture window. NO, or
/// no delegate, leaves the video in Chromium's own Picture in Picture window.
- (BOOL)browserHostsPictureInPictureVideo:(CrackBrowser *)browser NS_SWIFT_NAME(browserHostsPictureInPictureVideo(_:));
/// A Picture in Picture session of this page started. `videoView` draws the
/// video and is the same view for every session of the page; `videoSize` is the
/// video's own size. Place the view in a window and return YES before the
/// engine goes on: it treats a view outside a window as a session that was
/// never shown and ends it.
- (BOOL)browser:(CrackBrowser *)browser showPictureInPictureVideoView:(NSView *)videoView videoSize:(NSSize)videoSize NS_SWIFT_NAME(browser(_:showPictureInPictureVideoView:videoSize:));
/// The session ended or the page is going away: the view no longer draws.
- (void)browserHidePictureInPictureVideo:(CrackBrowser *)browser NS_SWIFT_NAME(browserHidePictureInPictureVideo(_:));
/// The video being shown changed its own size.
- (void)browser:(CrackBrowser *)browser didChangePictureInPictureVideoSize:(NSSize)videoSize NS_SWIFT_NAME(browser(_:didChangePictureInPictureVideoSize:));
/// The colour the page paints behind its content (root/body background, else the
/// canvas colour of its color scheme), as "#RRGGBB". The shell fills the area under
/// the page window with it, so a page lagging behind a resize shows no white edge.
- (void)browser:(CrackBrowser *)browser didReportBackgroundColor:(NSString *)hex;
/// A document of the page took (`YES`) or released (`NO`) the pointer through the
/// Pointer Lock API.
- (void)browser:(CrackBrowser *)browser didChangePointerLock:(BOOL)locked;
/// Find in page progress: `count` matches, `activeMatch` is the highlighted one
/// (1-based). Either is -1 while Chromium has no new value for it.
- (void)browser:(CrackBrowser *)browser didFindMatches:(NSInteger)count activeMatch:(NSInteger)activeMatch;
@end

/// One extension action's state for one page (engine layer extension-popup).
@interface CrackExtensionActionDetails : NSObject
/// Chrome's action icon for the page with its badge drawn in. Arc's engine sets
/// the action icon size to 32, so the extension's icon fills the 32 x 32 image.
@property (nonatomic, readonly, nullable) NSImage *icon;
@property (nonatomic, readonly, copy) NSString *accessibleName;
@property (nonatomic, readonly, copy) NSString *tooltipText;
@property (nonatomic, readonly, getter=isEnabled) BOOL enabled;
@end

@interface CrackBrowser : NSObject
@property (nonatomic, weak, nullable) id<CrackBrowserDelegate> delegate;
/// Source-lifetime JS popup state, as in Arc's web contents model.
/// Ordinary dialog reset/navigation cancels callbacks without clearing it.
@property (nonatomic, readonly) NSInteger javascriptPopupsDisplayedCount;
@property (nonatomic) BOOL isBlockingJavascriptPopups;
/// Embedded (Alloy) hosting: a plain NSView that owns the Chromium view. Put
/// it in your hierarchy and size it; Chromium follows.
@property (nonatomic, readonly) NSView *containerView;
/// Legacy diagnostic accessor, always nil. Pages are hosted in `containerView`.
@property (nonatomic, readonly, nullable) NSWindow *hostWindow;
/// True after the Chrome page has attached its native view to `containerView`.
@property (nonatomic, readonly) BOOL paneHosted;
/// Present a normal tab in the persistent visible pane. If native creation is
/// pending, complete only while this container still belongs to that pane.
- (void)presentInPaneView:(NSView *)paneRoot fromBrowser:(nullable CrackBrowser *)source NS_SWIFT_NAME(present(in:from:));
/// Cancel deferred presentation without clearing the pane's retained output.
- (void)cancelPendingPanePresentation;
/// Pane hosting: until this page has produced a frame of its own, show the
/// frame `source` currently shows (Chromium's TakeFallbackContentFrom, which
/// Arc applies when a pane's page is replaced). No-op once this page has content.
- (void)takeFallbackContentFrom:(CrackBrowser *)source;
/// Runs an extension's toolbar action for this page, as a click on its Chrome
/// toolbar button does (activeTab, onClicked or its popup). A popup arrives at
/// the CrackExtensionPopupHost. NO when the engine, page or action is unavailable.
- (BOOL)runExtensionAction:(NSString *)extensionID;
/// The extension action's state for this page (Arc's ArcExtensionToolbarAction):
/// Chrome's icon with its badge drawn in, accessible name, tooltip, enabled.
/// Nil when the engine, page or action is unavailable.
- (nullable CrackExtensionActionDetails *)extensionActionDetails:(NSString *)extensionID;
/// Calls `handler` on the main thread whenever those details may have changed
/// (badge, title, icon, enabled or an icon load). Keep the returned object;
/// releasing it ends the observation. Nil when unavailable.
- (nullable id)observeExtensionAction:(NSString *)extensionID handler:(void (^)(void))handler;
/// Persistent Chromium profile used by this browser (popups inherit their opener's).
@property (nonatomic, readonly, copy) NSString *profileCachePath;
/// Non-nil for a private, in-memory session. All its pages share one ephemeral context.
@property (nonatomic, readonly, copy, nullable) NSString *privateSessionID;
/// Optional per-profile download folder; nil uses the user's Downloads folder.
@property (nonatomic, copy, nullable) NSString *downloadDirectory;
@property (nonatomic, readonly, copy) NSString *currentURL;
/// Nil until Chromium has a visible navigation entry. currentURL may already
/// contain the owner's initial request before that entry exists.
@property (nonatomic, readonly, copy, nullable) NSString *visibleURL;
@property (nonatomic, readonly, copy) NSString *currentTitle;
@property (nonatomic, readonly) BOOL isLoading;
/// Result of the current main-frame navigation, independent of loading state.
@property (nonatomic, readonly) CrackNavigationResult navigationResult;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
@property (nonatomic, readonly) BOOL isCreated;
@property (nonatomic, readonly) BOOL isClosed;
/// True only after a matching engine explicitly acknowledges subscription.
@property (nonatomic, readonly) BOOL hasNativeDialogTransport;
/// YES once the page closed itself (window.close()) rather than through -close.
@property (nonatomic, readonly) BOOL closedByPage;
@property (nonatomic, readonly) BOOL hasDevTools;
/// Anything you want to hang on the browser (Swift stores the tab id).
@property (nonatomic, strong, nullable) id userInfo;

/// Pass a URL to create a browser now. Pass nil to create a popup host that
/// adopts the next popup CEF gives it (see -browser:popupHostForURL:...).
- (instancetype)initWithFrame:(NSRect)frame url:(nullable NSString *)url delegate:(nullable id<CrackBrowserDelegate>)delegate;

/// Use the same cache path for Spaces that share a profile. It must be the
/// runtime's root cache path or a descendant, and is immutable for a live browser.
- (instancetype)initWithFrame:(NSRect)frame url:(nullable NSString *)url
             profileCachePath:(NSString *)profileCachePath delegate:(nullable id<CrackBrowserDelegate>)delegate;

- (instancetype)initWithFrame:(NSRect)frame url:(nullable NSString *)url
             profileCachePath:(NSString *)profileCachePath privateSessionID:(nullable NSString *)privateSessionID
                     delegate:(nullable id<CrackBrowserDelegate>)delegate;

- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
/// Adjacent committed controller entry. UI-thread snapshot; nil means absent.
/// This reads the engine's entries and never reconstructs history from URLs.
- (nullable NSString *)backNavigationURL;
- (nullable NSString *)forwardNavigationURL;
/// Exact WebContents::Clone into a fresh Views host with the same context.
/// Requires the matched CrackHistory engine capability; an older engine fails
/// explicitly instead of fabricating a URL-only copy or moving the source.
- (void)cloneForHistoryWithFrame:(NSRect)frame
                     completion:(void (^)(CrackBrowser * _Nullable browser, NSString * _Nullable error))completion
    NS_SWIFT_NAME(cloneForHistory(frame:completion:));
- (void)reload;
- (void)reloadIgnoringCache;
- (void)stopLoading;
/// Whether the page has an element in fullscreen (Chromium's tab fullscreen).
@property (nonatomic, readonly) BOOL isPageFullscreen;
/// Asks the page to leave element fullscreen; the change is reported through
/// browser:didChangeFullscreen:.
- (void)exitPageFullscreen;
- (void)setFocused:(BOOL)focused;
- (NSArray<CrackSiteSetting *> *)changedSiteSettingsForOrigin:(NSString *)origin NS_SWIFT_NAME(changedSiteSettings(for:));
- (BOOL)setSiteSetting:(CrackSiteSettingValue)value type:(NSInteger)type origin:(NSString *)origin
    NS_SWIFT_NAME(setSiteSetting(_:type:origin:));
/// Arc keeps the automatic picture-in-picture content setting outside the
/// generic rows, read and written with the web content's URL. The value is
/// Chromium's effective setting.
- (CrackSiteSettingValue)autoPictureInPictureSettingForURL:(NSString *)url
    NS_SWIFT_NAME(autoPictureInPictureSetting(for:));
- (BOOL)setAutoPictureInPictureSetting:(CrackSiteSettingValue)value forURL:(NSString *)url
    NS_SWIFT_NAME(setAutoPictureInPictureSetting(_:for:));
- (void)showDevToolsInspectingPoint:(NSPoint)point;
- (void)showDevTools;
- (void)toggleDevToolsPanel:(NSString *)panel;
- (void)toggleInspectElement;
- (void)closeDevTools;
/// Pane hosting only. The docked DevTools frontend is the view delivered by
/// -browser:didCreateDevToolsView:. Passing YES moves it into its own Chrome
/// window and returns that window ("undock into separate window"); NO moves it
/// back into the view and returns nil.
- (nullable NSWindow *)setDevToolsDetached:(BOOL)detached;
/// The window holding an undocked DevTools frontend, if any (pane hosting).
@property (nonatomic, readonly, nullable) NSWindow *devToolsDetachedWindow;
- (double)zoomLevel;
- (void)setZoomLevel:(double)level;
- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext;
- (void)stopFinding:(BOOL)clearSelection;
/// Back/forward list sizes around the committed entry (Arc's
/// ArcBackForwardList backList/forwardList counts); NO without a current entry.
- (BOOL)getBackListCount:(nullable NSInteger *)back forwardListCount:(nullable NSInteger *)forward;
- (void)setAudioMuted:(BOOL)muted;
/// Source-bound browser-process media state. Also updates the native PiP
/// properties; page console messages are not a media-state transport.
- (void)queryNativeMediaSessionWithCompletion:(void (^)(NSString * _Nullable result, NSString * _Nullable error))completion NS_SWIFT_NAME(queryNativeMediaSession(completion:));
/// Pops the page's video out into a floating Picture in Picture window.
/// Manual requests toggle (a second call brings the video back).
/// Automatic eligibility belongs to BrowserManager's Arc policy.
/// The native media session routes the action to its original frame/player.
- (void)requestPictureInPictureAutomatic:(BOOL)automatic NS_SWIFT_NAME(requestPictureInPicture(automatic:));
/// Tells the page the size, in points, at which the shell shows its Picture in
/// Picture video (the page's `pictureInPictureWindow` size and `resize` event).
/// NO when the shell is not showing a video of this page.
- (BOOL)setPictureInPictureViewportSize:(NSSize)size NS_SWIFT_NAME(setPictureInPictureViewportSize(_:));
- (void)exitPictureInPicture;
/// YES while a video of this page is in the Picture in Picture window.
@property (nonatomic, readonly) BOOL isInPictureInPicture;
/// YES while that video is playing.
@property (nonatomic, readonly) BOOL isPictureInPicturePlaying;
/// Play/pause the video in the Picture in Picture window.
- (void)togglePictureInPicturePlayback;
/// Seek the video in the Picture in Picture window by `seconds` (negative = back).
- (void)skipPictureInPictureBy:(double)seconds NS_SWIFT_NAME(skipPictureInPicture(by:));
- (void)print;
- (void)viewSource;
- (void)executeJavaScript:(NSString *)script;
/// Evaluates in the main frame, awaiting Promises. JSON values become Foundation
/// values; undefined becomes nil. Exceptions, closed pages and timeout return error.
- (void)evaluateJavaScript:(NSString *)script
               completion:(void (^)(id _Nullable result, NSString * _Nullable error))completion;
/// Asks the page for its background colour again (-browser:didReportBackgroundColor:);
/// pages can switch themes without a load.
- (void)probeBackgroundColor;
/// Runs script in this browser's DevTools frontend, if open (debug aid behind crack://debug?devtoolsjs=).
- (void)executeJavaScript:(NSString *)script inDevTools:(BOOL)inDevTools;
/// Chrome DevTools Protocol call on this browser's own session (no DevTools window).
/// `params` is a JSON object string; the completion gets the result JSON or an error.
- (void)sendDevToolsMethod:(NSString *)method params:(NSString *)params
                completion:(void (^)(NSString * _Nullable result, NSString * _Nullable error))completion;
/// One-shot host queries/evaluation. Release our debugger client after the last
/// reply (or existing request timeout); do not use for session-scoped settings.
- (void)sendOneShotDevToolsMethod:(NSString *)method params:(NSString *)params
                     completion:(void (^)(NSString * _Nullable result, NSString * _Nullable error))completion;
- (void)notifyMoveOrResizeStarted;
/// Asynchronous. -browserDidClose: fires when Chromium is done.
- (void)close;
/// Respect a page's beforeunload handler; cancellation leaves the page alive.
/// Cancels displayed and still-classifying authentication requests before a
/// live native-parent/delegate handoff; source-bound late replies are ignored.
- (void)cancelHTTPAuthenticationRequests;
- (void)requestClose;
@end

/// Receives extension popups (engine layer extension-popup). All calls on the main
/// thread. `view` is the popup page's own view; the host places it in a window.
NS_SWIFT_UI_ACTOR
@protocol CrackExtensionPopupHost <NSObject>
/// The popup page has loaded. `size` is the page's size (zero when it has not
/// reported one); `browser` is the page the popup acts on, when it is Crack's.
- (void)extensionPopupOpened:(uint64_t)popupID view:(NSView *)view size:(NSSize)size
                     browser:(nullable CrackBrowser *)browser extensionID:(NSString *)extensionID;
- (void)extensionPopup:(uint64_t)popupID didResize:(NSSize)size;
/// window.close(), the extension was unloaded, or closeExtensionPopup: finished.
- (void)extensionPopupClosed:(uint64_t)popupID;
/// A key the popup page did not handle. Return YES when consumed.
- (BOOL)extensionPopup:(uint64_t)popupID handleUnhandledKeyEvent:(NSEvent *)event;
@end

@interface CrackCEFRuntime : NSObject
/// Reserve CEF's fixed browser DevTools pipe descriptors (3/4) before
/// NSApplication, AppDelegate, or the CEF loader opens files. Never overwrites
/// an occupied descriptor; failure is diagnosed and leaves those files intact.
/// Idempotent. The pipe reader is activated later during CEF command-line setup.
+ (BOOL)prepareBrowserDevToolsPipe;
/// Chrome pane hosting is the default. Disabling it is reserved for embedded
/// Alloy auxiliary/test clients; normal Crack startup never changes this value.
/// Set before initializing Chromium.
+ (void)setChromeHosting:(BOOL)enabled;
+ (BOOL)chromeHosting;
/// Chrome page views live in `containerView` inside the caller's window. The
/// matching engine transport is required; focus uses that window's responder.
+ (BOOL)paneHosting;
/// Show the empty/native pane state, retaining its compositor for later tabs.
+ (void)clearPaneHostView:(NSView *)paneRoot NS_SWIFT_NAME(clearPaneHost(_:));
/// Call after offline credential migration, before initializing Chromium.
/// The prepared Keychain identity must match the key used by the importer.
+ (void)configureKeychainService:(NSString *)service account:(NSString *)account;
+ (BOOL)initializeWithCachePath:(NSString *)cachePath
                 userAgentProduct:(NSString *)product
                          logPath:(NSString *)logPath
                   useChromeStyle:(BOOL)useChromeStyle;
/// Runs the Chromium-integrated AppKit run loop. Returns after -quitMessageLoop.
+ (void)runMessageLoop;
+ (void)quitMessageLoop;
+ (void)shutdown;
/// Asks the pages that prompt before they are left whether the application may
/// quit, one page at a time, through each browser's
/// browser:requestsBeforeUnloadConfirmation:completion:. Returns NO when no
/// page has to be asked: the quit can go on at once and `completion` is not
/// called. Returns YES while pages are being asked; `completion` then receives
/// YES once every page agreed, or NO as soon as one refused, and no page was
/// closed either way. After the pages agreed, close them with
/// closeAllBrowsersAndQuit or call cancelTerminationConfirmation.
+ (BOOL)askPagesBeforeTermination:(void (^)(BOOL proceed))completion
    NS_SWIFT_NAME(askPagesBeforeTermination(_:));
/// YES from askPagesBeforeTermination: returning YES until its completion.
+ (BOOL)isAskingPagesBeforeTermination;
/// Withdraws the question, or the pages' agreement: they stay open and are
/// asked again by the next quit.
+ (void)cancelTerminationConfirmation;
/// Closes every browser, then quits the message loop once they are gone.
+ (void)closeAllBrowsersAndQuit;
+ (NSInteger)liveBrowserCount;
/// YES when initialize failed because another Crack is running and was told
/// about this launch (exit quietly).
+ (BOOL)anotherInstanceWasNotified;
/// Called in the running instance when another launch is handed over.
+ (void)setRelaunchHandler:(void (^)(NSArray<NSString *> *urls))handler;
/// Pages Chromium opens on its own (an extension's chrome.tabs.create or
/// windows.create, welcome pages after an extension loads). The handler gets
/// the URL to open as a Crack tab; Chrome's own window for it is closed.
/// Popup-type windows (windows.create({type: "popup"})) stay Chrome's windows.
+ (void)setStrayPageHandler:(void (^)(NSString *url))handler;
/// Profile-aware replacement; cachePath identifies the originating request context.
+ (void)setProfileStrayPageHandler:(void (^)(NSString *url, NSString *cachePath, NSString * _Nullable privateSessionID))handler;
/// Stop handing out the private (off-the-record) browsing contexts of a
/// session. Pages that still use them keep them alive; a later page with the
/// same session ID gets a fresh context. Call once the session's last window closed.
+ (void)releasePrivateSession:(NSString *)sessionID;
/// YES for a popup window an extension opened (kept by the stray page handling).
+ (BOOL)isExtensionWindow:(NSWindow *)window;
/// Whether a keyboard event belongs to a Chromium content host. Native shell
/// fallback monitors must leave these events to CEF's pre/unhandled routing.
+ (BOOL)isWebContentKeyboardEvent:(NSEvent *)event;
/// YES once the engine reports keys pages consumed (its key-event-ack layer).
+ (BOOL)hasKeyEventAcknowledgements;
+ (BOOL)hasNativeSitePermissionEngine;
/// Negotiated on the Chromium UI thread before creating any page hosts.
+ (BOOL)hasDetachedDownloadTransport;
+ (void)readNotificationRequestsForProfile:(NSString *)cachePath
    completion:(void (^)(NSNumber * _Nullable enabled))completion
    NS_SWIFT_NAME(readNotificationRequests(for:completion:));
+ (void)setNotificationRequestsEnabled:(BOOL)enabled forProfile:(NSString *)cachePath
    completion:(void (^)(NSNumber * _Nullable enabled))completion
    NS_SWIFT_NAME(setNotificationRequestsEnabled(_:for:completion:));
/// YES for the Chrome-style window hosting one of Crack's own browsers.
+ (BOOL)isPageWindow:(NSWindow *)window;
+ (NSString *)chromiumVersion;
+ (NSString *)cefVersion;
/// YES only after the reserved browser-level DevTools pipe has been enabled.
+ (BOOL)hasBrowserDevTools;
/// Browser-level DevTools protocol call (Target.*, Extensions.*) over the private pipe.
+ (void)sendBrowserDevToolsMethod:(NSString *)method params:(NSString *)params
                       completion:(void (^)(NSString * _Nullable result, NSString * _Nullable error))completion;
/// Same, inside an attached target's session (Target.attachToTarget with flatten).
+ (void)sendBrowserDevToolsMethod:(NSString *)method params:(NSString *)params sessionID:(nullable NSString *)sessionID
                       completion:(void (^)(NSString * _Nullable result, NSString * _Nullable error))completion;
/// Protocol events from the pipe: method, params JSON, and the session they belong to.
+ (void)setBrowserDevToolsEventHandler:(nullable void (^)(NSString *method, NSString *params, NSString * _Nullable sessionID))handler;
/// Engine layer extension-popup: popups are handed to the host instead of
/// Chrome's bubble (Arc's BrowserExtensionWindow transport).
+ (BOOL)hasExtensionPopupHosting;
/// Main thread, after initialization. The host is held weakly; nil restores
/// Chrome's bubble.
+ (void)setExtensionPopupHost:(nullable id<CrackExtensionPopupHost>)host;
/// Asks Chromium to close the popup (it then reports extensionPopupClosed:).
+ (void)closeExtensionPopup:(uint64_t)popupID;
/// Focuses the popup's page inside its window.
+ (BOOL)focusExtensionPopup:(uint64_t)popupID;
@end

/// Native child-window handlers which must run before AppKit menu equivalents.
/// The application invokes this inside CefScopedSendingEvent. Return NO for
/// all events outside the delegate's exact owned native window/context.
@protocol CrackApplicationNativeKeyRouting <NSObject>
- (BOOL)crackApplication:(NSApplication *)application handleNativeKeyEvent:(NSEvent *)event NS_SWIFT_NAME(crackApplication(_:handleNativeKeyEvent:)) NS_SWIFT_UI_ACTOR;
@end

/// A native AppKit view subtree hosted inside a CEF page window. When the
/// window's actual first responder belongs to this subtree, NSApplication must
/// retain its normal event route instead of the web-content command fast path.
@protocol CrackNativePageKeyboardRoot <NSObject>
@end

/// Resolve an internal docked window to its actual browser document window.
/// Native AppKit menu validation and window operations still belong to AppKit.
@protocol CrackApplicationNativeWindowRouting <NSObject>
- (nullable NSWindow *)crackApplication:(NSApplication *)application windowForNativeWindowCommand:(NSWindow *)window NS_SWIFT_NAME(crackApplication(_:windowForNativeWindowCommand:)) NS_SWIFT_UI_ACTOR;
@end

/// NSApplication subclass CEF requires (CefAppProtocol). Set as
/// NSPrincipalClass and created with +sharedApplication before anything else.
@interface CrackApplication : NSApplication
@end

NS_ASSUME_NONNULL_END
