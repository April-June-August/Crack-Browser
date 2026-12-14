// Objective-C++ bridge between Swift and CEF. See include/CrackCEF.h.
#import "CrackCEF.h"
#include <algorithm>
#include "CrackDetachedDownloadsABI.h"
#import "CrackNativeDialogsInternal.h"
#import "CrackHTTPAuthenticationInternal.h"
#import "CrackSitePermissionsInternal.h"

#include "include/views/cef_browser_view.h"
#include "include/views/cef_browser_view_delegate.h"
#include "include/views/cef_window.h"
#include "include/views/cef_window_delegate.h"
#include <crt_externs.h>
#include <atomic>
#include <cerrno>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <fcntl.h>
#include <initializer_list>
#include <iterator>
#include <map>
#include <signal.h>
#include <string>
#include <unistd.h>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_color_ids.h"
#include "include/cef_command_ids.h"
#include "include/cef_command_line.h"
#include "include/cef_context_menu_handler.h"
#include "include/cef_display_handler.h"
#include "include/cef_download_handler.h"
#include "include/cef_find_handler.h"
#include "include/cef_focus_handler.h"
#include "include/cef_frame_handler.h"
#include "include/cef_keyboard_handler.h"
#include "include/cef_jsdialog_handler.h"
#include "include/cef_life_span_handler.h"
#include "include/cef_load_handler.h"
#include "include/cef_parser.h"
#include "include/cef_permission_handler.h"
#include "include/cef_process_message.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_request_handler.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_version.h"
#include "include/cef_task.h"
#include "CrackChromiumPrivacy.h"
#include "CrackChromiumBehavior.h"
#include "CrackNativeNavigationState.h"

// Crack.NativeEdit.*, CrackMedia.*, CrackHistory.*, CrackProtocol.*, CrackSiteData.*,
// CrackSnapshot.* and crackCloneSourceBrowserID are the pinned CEF wire ABI.
// Keep these transport strings identical to the attested engine patches;
// application classes and product identity use Crack.

#include "CrackLinkOwnerNavigation.h"
#include "CrackExternalApplicationLink.h"
#include "CrackPageContextMenu.h"
#import "CrackWebUndoRoute.h"
#include "CrackNativeEditStateCache.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

// MARK: - Globals

static CefScopedLibraryLoader* g_libraryLoader = nullptr;
static bool g_runtimeInitialized = false;
static std::atomic<bool> g_contextInitialized{false};
static std::atomic<int> g_liveBrowsers{0};
static bool g_quitting = false;
static bool g_useChromeStyle = false;
static BOOL g_chromeHosting = YES;
static NSView* FindRenderWidgetHostView(NSView* root);
static NSMutableArray<CrackBrowser*>* g_pendingCreation = nil;
static void (^g_relaunchHandler)(NSArray<NSString*>*) = nil;
static BOOL g_alreadyRunning = NO;
static NSHashTable<CrackBrowser*>* g_allBrowsers = nil;
// Edit > Undo/Redo state of pages (CrackWebUndoRoute.h): the sequence number
// of events that may edit a page, and whether a menu is open (tracking).
static uint64_t g_webUndoEventSequence = 0;
static NSInteger g_menuTrackingDepth = 0;
static void CrackWebUndoStateDidChange(void);
static void CrackScheduleWebUndoStateRefresh(void);
static void (^g_strayPageHandler)(NSString*) = nil;
static void (^g_profileStrayPageHandler)(NSString*, NSString*, NSString*) = nil;
static NSString* g_rootCachePath = nil;
static NSString* g_keychainService = nil;
static NSString* g_keychainAccount = nil;
// Retain one context per profile for the session. Chromium owns cookies, storage,
// password databases and extension state inside this context, across all windows.
static std::map<std::string, CefRefPtr<CefRequestContext>> g_profileContexts;
static std::vector<CefRefPtr<CefRequestContext>> g_readyProfileContexts;
static NSMutableArray<CrackBrowser*>* g_pendingProfileCreation = nil;
static void ResumeProfileCreation();
static void MarkProfileExitedCleanly(NSString* cachePath);

// Invalid/unowned requests are lifecycle loss, not an explicit user's No.
// Retain the older Bool-shaped contract unless this exact save kind advertises
// the separate dismissal action through a well-typed string list.
static NSString* CrackUnpresentedNativeDialogResponse(id kind, id allowedResponses) {
    if (![kind isKindOfClass:NSString.class] ||
        ![@[@"password-save", @"credit-card-save", @"address-save"] containsObject:kind] ||
        ![allowedResponses isKindOfClass:NSArray.class]) return @"cancel";
    for (id response in allowedResponses)
        if (![response isKindOfClass:NSString.class]) return @"cancel";
    return [allowedResponses containsObject:@"dismiss"] ? @"dismiss" : @"cancel";
}

static NSString* NSStringFromCef(const CefString& s) {
    std::string utf8 = s.ToString();
    NSString* r = [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
    return r ?: @"";
}

static CefString CefStringFromNS(NSString* s) {
    return CefString(std::string(s.UTF8String ?: ""));
}

struct SitePermissionEngine {
    const char* (*snapshot)(uint64_t) = nullptr;
    bool (*acceptOnce)(int, uint64_t) = nullptr;
    int (*changedSetting)(int, const char*, int) = nullptr;
    bool available() const { return snapshot && acceptOnce && changedSetting; }
};

static void* OpenLoadedCEFFramework() {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:
        @"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    return path.length ? dlopen(path.fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY | RTLD_LOCAL) : nullptr;
}

static SitePermissionEngine LoadSitePermissionEngine() {
    void* handle = OpenLoadedCEFFramework();
    if (!handle) return {};
    SitePermissionEngine result;
    result.snapshot = reinterpret_cast<decltype(result.snapshot)>(dlsym(handle, "cef_crack_site_permission_snapshot"));
    result.acceptOnce = reinterpret_cast<decltype(result.acceptOnce)>(dlsym(handle, "cef_crack_site_permission_accept_once"));
    result.changedSetting = reinterpret_cast<decltype(result.changedSetting)>(dlsym(handle, "cef_crack_site_permission_changed_setting"));
    dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
    return result;
}

// Extension popups (engine-patches/cef/extension-popup): the popup's own page
// view is handed to Crack instead of Chrome's bubble; same layout as the engine.
typedef struct {
    void (*opened)(uint64_t popup_id, void* ns_view, int width, int height,
                   int browser_id, const char* extension_id, void* context);
    void (*resized)(uint64_t popup_id, int width, int height, void* context);
    void (*closed)(uint64_t popup_id, void* context);
    bool (*unhandled_key)(uint64_t popup_id, void* ns_event, void* context);
} CrackExtensionPopupHandlerV1;

struct ExtensionPopupEngine {
    bool (*setHandler)(const CrackExtensionPopupHandlerV1*, void*) = nullptr;
    void (*close)(uint64_t) = nullptr;
    bool (*focus)(uint64_t) = nullptr;
    bool (*runAction)(int, const char*) = nullptr;
    // Action state (Arc's ArcExtensionToolbarAction); absent in older engines.
    bool (*details)(int, const char*,
                    void (*)(void*, const char*, const char*, bool, void*), void*) = nullptr;
    uint64_t (*subscribe)(int, const char*, void (*)(uint64_t, void*), void*) = nullptr;
    void (*unsubscribe)(uint64_t) = nullptr;
    // Extension keyboard shortcuts for a key the page left alone: 0 none,
    // 1 toolbar action, 2 named command; `execute` false only reports.
    int (*commandKey)(int, void*, bool) = nullptr;
    // While set, Chrome's window focus managers leave extension shortcuts to
    // commandKey (Arc's engine never gives them to a focus manager).
    void (*commandSetHandled)(bool) = nullptr;
    bool available() const { return setHandler && close && focus && runAction; }
    bool detailsAvailable() const { return details && subscribe && unsubscribe; }
};

// Keyboard events pages consumed (engine-patches/cef/key-event-ack). The engine
// reports only keys a page consumed that no debugger injected, after the input
// acknowledgement has returned; `ns_event` is valid during the call and
// `event_type` follows cef_key_event_type_t.
typedef void (*CrackKeyEventAckHandlerV1)(int browser_id, void* ns_event, int event_type,
                                          bool focus_on_editable_field, void* context);
typedef bool (*CrackKeyEventAckSetHandlerV1)(CrackKeyEventAckHandlerV1 handler, void* context);
static bool g_keyEventAcknowledgements = false;
static void CrackKeyEventConsumed(int browserID, void* nsEvent, int eventType, bool editable, void*);

static CrackKeyEventAckSetHandlerV1 ResolveKeyEventAckSetter() {
    void* handle = OpenLoadedCEFFramework();
    if (!handle) return nullptr;
    auto setter = reinterpret_cast<CrackKeyEventAckSetHandlerV1>(dlsym(handle, "cef_crack_key_event_ack_set_handler_v1"));
    dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
    return setter;
}

// Asking pages before a quit (engine-patches/cef/shutdown-confirmation). The
// engine asks, one page at a time, every page whose beforeunload handler has
// something to say. A page that agrees stays open until it is closed with
// CrackTerminationClosePage or the confirmation is cancelled; one refusal
// withdraws the question from every page.
typedef void (*CrackShutdownConfirmationCallbackV1)(void* context, int proceed);
typedef int (*CrackShutdownConfirmationStartV1)(CrackShutdownConfirmationCallbackV1 callback, void* context);
typedef int (*CrackShutdownConfirmationCancelV1)(void);
typedef int (*CrackShutdownConfirmationCloseBrowserV1)(int browser_id);
static CrackShutdownConfirmationStartV1 g_shutdownConfirmationStart = nullptr;
static CrackShutdownConfirmationCancelV1 g_shutdownConfirmationCancel = nullptr;
static CrackShutdownConfirmationCloseBrowserV1 g_shutdownConfirmationCloseBrowser = nullptr;
// The answer the application is waiting for and the request it belongs to.
static void (^g_terminationCompletion)(BOOL proceed) = nil;
static uintptr_t g_terminationRequest = 0;
// The pages agreed and are waiting to be closed.
static bool g_terminationConfirmed = false;

static bool CrackTerminationIsAsking() { return g_terminationCompletion != nil; }

// Closes a page that agreed to the quit: its unload handlers run and it is not
// asked a second time. False for a page that was not asked, which the caller
// closes the usual way.
static bool CrackTerminationClosePage(CefRefPtr<CefBrowser> browser) {
    return g_terminationConfirmed && g_shutdownConfirmationCloseBrowser && browser &&
        g_shutdownConfirmationCloseBrowser(browser->GetIdentifier()) == 1;
}

static void CrackTerminationAnswered(void* context, int proceed) {
    if (reinterpret_cast<uintptr_t>(context) != g_terminationRequest || !g_terminationCompletion) return;
    void (^completion)(BOOL) = g_terminationCompletion;
    g_terminationCompletion = nil;
    g_terminationConfirmed = proceed != 0;
    completion(proceed != 0);
}

// External protocol prompts (engine-patches/cef/pane-host). Chromium still
// decides when a launch needs confirmation; the engine hands the question over
// instead of showing its own dialog. Called on the browser UI thread.
typedef struct {
    void (*present)(uint64_t request_id, int browser_id, const char* url, const char* origin,
                    const char* program_name, bool may_remember, void* context);
    void (*withdrawn)(uint64_t request_id, void* context);
} CrackExternalProtocolHandlerV1;
typedef bool (*CrackExternalProtocolSetHandlerV1)(const CrackExternalProtocolHandlerV1* functions, void* context);
typedef bool (*CrackExternalProtocolRespondV1)(uint64_t request_id, int response);
static CrackExternalProtocolSetHandlerV1 g_externalProtocolSetHandler = nullptr;
static CrackExternalProtocolRespondV1 g_externalProtocolRespond = nullptr;
static NSMutableDictionary<NSNumber*, CrackExternalProtocolRequest*>* g_externalProtocolRequests = nil;
// Starts, from the page that asked for new content at a URL another
// application opens, the launch a link in that page would start
// (engine-patches/cef/external-protocol-launch). Called on the browser UI
// thread; false when the engine could not start it.
typedef bool (*CrackExternalProtocolLaunchV1)(int browser_id, const char* frame_identifier, const char* url,
                                              bool user_gesture);
static CrackExternalProtocolLaunchV1 g_externalProtocolLaunch = nullptr;
// A request that opens new content can carry a body, such as the image Search
// Image with Google posts (engine-patches/cef/open-url-request). During
// OnOpenURLFromTab the engine keeps a copy on request (take: 0 without a body);
// the browser that receives the request loads it as its next navigation (load)
// or lets it go (discard). Called on the browser UI thread.
typedef int (*CrackOpenURLRequestTakeV1)(void);
typedef bool (*CrackOpenURLRequestLoadV1)(int request_id, int browser_id);
typedef void (*CrackOpenURLRequestDiscardV1)(int request_id);
static CrackOpenURLRequestTakeV1 g_openURLRequestTake = nullptr;
static CrackOpenURLRequestLoadV1 g_openURLRequestLoad = nullptr;
static CrackOpenURLRequestDiscardV1 g_openURLRequestDiscard = nullptr;

static void DiscardOpenURLRequest(int requestID) {
    if (requestID && g_openURLRequestDiscard) g_openURLRequestDiscard(requestID);
}

// Accessibility for web contents (engine-patches/cef/web-accessibility).
// Chromium builds a page's accessibility tree only while an accessibility mode
// is held; Chrome's NSApplication turns one on for assistive clients, and an
// embedder's NSApplication has to do the same. As in Arc, an assistive client
// that reads the application's role or sets AXManualAccessibility or
// AXEnhancedUserInterface asks for the basic mode, which stays on until quit,
// and VoiceOver asks for the complete mode while it runs. The engine holds the
// modes for the whole process, so open pages get their tree at once. Each call
// is made on the browser UI thread and returns false while the engine is not
// running.
typedef bool (*CrackAccessibilityModeV1)(void);
static CrackAccessibilityModeV1 g_accessibilityEnableBasic = nullptr;
static CrackAccessibilityModeV1 g_accessibilityEnableScreenReader = nullptr;
static CrackAccessibilityModeV1 g_accessibilityDisable = nullptr;
static bool g_accessibilityBasicRequested = false;
static bool g_accessibilityVoiceOverRunning = false;
// 0 none, 1 basic, 2 complete: the mode the engine holds.
static int g_accessibilityAppliedLevel = 0;

static void CrackUpdateWebAccessibility() {
    const int target = g_accessibilityVoiceOverRunning ? 2 : (g_accessibilityBasicRequested ? 1 : 0);
    if (target == g_accessibilityAppliedLevel || !g_accessibilityDisable) return;
    bool applied;
    if (target == 0) {
        applied = g_accessibilityDisable();
    } else if (target == 1) {
        // Leaving the complete mode drops both modes, then takes the basic one again.
        applied = (g_accessibilityAppliedLevel != 2 || g_accessibilityDisable()) && g_accessibilityEnableBasic();
    } else {
        applied = g_accessibilityEnableScreenReader();
    }
    if (applied) g_accessibilityAppliedLevel = target;
}

static void CrackRequestBasicWebAccessibility() {
    if (!g_accessibilityVoiceOverRunning) g_accessibilityBasicRequested = true;
    CrackUpdateWebAccessibility();
}

static NSString* CrackStringFromUTF8(const char* value) {
    return (value ? [NSString stringWithUTF8String:value] : nil) ?: @"";
}

@interface CrackExternalProtocolRequest ()
@property (nonatomic, readwrite) uint64_t identifier;
@property (nonatomic, readwrite, copy) NSString* URLString;
@property (nonatomic, readwrite, copy) NSString* origin;
@property (nonatomic, readwrite, copy) NSString* programName;
@property (nonatomic, readwrite) BOOL mayRemember;
@property (nonatomic, readwrite, getter=isFinished) BOOL finished;
@property (nonatomic, weak) CrackBrowser* browser;
@end

@implementation CrackExternalProtocolRequest
- (BOOL)respond:(CrackExternalProtocolResponse)response {
    if (_finished) return NO;
    _finished = YES;
    [g_externalProtocolRequests removeObjectForKey:@(_identifier)];
    // The engine's answers: 0 open, 1 open and remember, 2 cancel.
    const int value = response == CrackExternalProtocolResponseOpen ? 0
        : response == CrackExternalProtocolResponseAlwaysOpen ? 1 : 2;
    return g_externalProtocolRespond && CefCurrentlyOn(TID_UI) && g_externalProtocolRespond(_identifier, value);
}
@end

static void CrackExternalProtocolPresent(uint64_t requestID, int browserID, const char* url, const char* origin,
                                         const char* programName, bool mayRemember, void*);
static void CrackExternalProtocolWithdrawn(uint64_t requestID, void*);

// Picture in Picture videos in a window of the shell
// (engine-patches/cef/pip-host). For a browser whose delegate hosts the video
// the engine opens no window of its own: it hands over a view that draws the
// video and reports when a session starts and ends. One host stands for one
// page and is reused for every session of that page. Called on the browser UI
// thread.
typedef struct {
    bool (*accepts)(int browser_id, void* context);
    void (*created)(int64_t host_id, int browser_id, void* ns_view, int width, int height, void* context);
    void (*natural_size_changed)(int64_t host_id, int width, int height, void* context);
    bool (*show)(int64_t host_id, void* context);
    void (*hide)(int64_t host_id, void* context);
    void (*close)(int64_t host_id, void* context);
    void (*destroyed)(int64_t host_id, void* context);
} CrackPipHostHandlerV1;
typedef bool (*CrackPipHostSetHandlerV1)(const CrackPipHostHandlerV1* functions, void* context, bool display_vsync);
typedef bool (*CrackPipHostSetViewportV1)(int64_t host_id, int width, int height);
static CrackPipHostSetViewportV1 g_pipHostSetViewport = nullptr;

@interface CrackPipHost : NSObject
@property (nonatomic) int64_t identifier;
@property (nonatomic, weak) CrackBrowser* browser;
@property (nonatomic, strong) NSView* view;
/// The video's own size; zero until the engine reports it.
@property (nonatomic) NSSize videoSize;
@property (nonatomic) BOOL shown;
@end

@implementation CrackPipHost
@end

static NSMutableDictionary<NSNumber*, CrackPipHost*>* g_pipHosts = nil;
static bool CrackPipHostAccepts(int browserID, void*);
static void CrackPipHostCreated(int64_t hostID, int browserID, void* nsView, int width, int height, void*);
static void CrackPipHostNaturalSizeChanged(int64_t hostID, int width, int height, void*);
static bool CrackPipHostShow(int64_t hostID, void*);
static void CrackPipHostEnded(int64_t hostID, void*);
static void CrackPipHostDestroyed(int64_t hostID, void*);

// Whether the video is composited in step with the display its view is on.
// Off, the engine paces it as Arc does: at a fixed 60 Hz, tied to no display.
static bool CrackPipHostDisplayVSync() {
    const char* value = getenv("CRACK_PIP_DISPLAY_VSYNC");
    if (value && [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.crack.test"]) {
        return strcmp(value, "1") == 0;
    }
    return false;
}

// Main thread only; an early query (framework not loaded yet) is not cached.
static const ExtensionPopupEngine& LoadExtensionPopupEngine() {
    static ExtensionPopupEngine engine;
    static bool resolved = false;
    if (!resolved) {
        if (void* handle = OpenLoadedCEFFramework()) {
            engine.setHandler = reinterpret_cast<decltype(engine.setHandler)>(dlsym(handle, "cef_crack_extension_popup_set_handler_v1"));
            engine.close = reinterpret_cast<decltype(engine.close)>(dlsym(handle, "cef_crack_extension_popup_close_v1"));
            engine.focus = reinterpret_cast<decltype(engine.focus)>(dlsym(handle, "cef_crack_extension_popup_focus_v1"));
            engine.runAction = reinterpret_cast<decltype(engine.runAction)>(dlsym(handle, "cef_crack_extension_action_run_v1"));
            engine.details = reinterpret_cast<decltype(engine.details)>(dlsym(handle, "cef_crack_extension_action_details_v1"));
            engine.subscribe = reinterpret_cast<decltype(engine.subscribe)>(dlsym(handle, "cef_crack_extension_action_subscribe_v1"));
            engine.unsubscribe = reinterpret_cast<decltype(engine.unsubscribe)>(dlsym(handle, "cef_crack_extension_action_unsubscribe_v1"));
            engine.commandKey = reinterpret_cast<decltype(engine.commandKey)>(dlsym(handle, "cef_crack_extension_command_key_v1"));
            engine.commandSetHandled = reinterpret_cast<decltype(engine.commandSetHandled)>(dlsym(handle, "cef_crack_extension_command_set_handled_v1"));
            dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
            resolved = true;
        }
    }
    return engine;
}

@interface CrackExtensionActionDetails ()
@property (nonatomic, readwrite, nullable) NSImage* icon;
@property (nonatomic, readwrite, copy) NSString* accessibleName;
@property (nonatomic, readwrite, copy) NSString* tooltipText;
@property (nonatomic, readwrite, getter=isEnabled) BOOL enabled;
@end

@implementation CrackExtensionActionDetails
- (instancetype)init {
    if ((self = [super init])) { _accessibleName = @""; _tooltipText = @""; }
    return self;
}
@end

// Fills the details object passed as `context`; the engine's NSImage is only
// valid during the call, so it is retained here.
static void CrackExtensionActionDetailsSink(void* nsImage, const char* accessibleName, const char* tooltipText,
                                            bool enabled, void* context) {
    CrackExtensionActionDetails* details = (__bridge CrackExtensionActionDetails*)context;
    id image = (__bridge id)nsImage;
    details.icon = [image isKindOfClass:NSImage.class] ? (NSImage*)image : nil;
    details.accessibleName = accessibleName ? @(accessibleName) : @"";
    details.tooltipText = tooltipText ? @(tooltipText) : @"";
    details.enabled = enabled;
}

@interface CrackExtensionActionObservation : NSObject {
@public
    uint64_t _subscription;
    void (^_handler)(void);
}
@end

static NSMapTable<NSNumber*, CrackExtensionActionObservation*>* g_extensionActionObservations = nil;

@implementation CrackExtensionActionObservation
- (void)dealloc {
    uint64_t subscription = _subscription;
    if (!subscription) return;
    void (^end)(void) = ^{
        const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
        if (engine.detailsAvailable()) engine.unsubscribe(subscription);
    };
    if (NSThread.isMainThread) end(); else dispatch_async(dispatch_get_main_queue(), end);
}
@end

static void CrackExtensionActionUpdated(uint64_t subscription, void*) {
    CrackExtensionActionObservation* observation = [g_extensionActionObservations objectForKey:@(subscription)];
    if (observation && observation->_handler) observation->_handler();
}

// Pane hosting (engine-patches/cef/pane-host): the page's WebContents NSView is
// parented in CrackBrowser.containerView instead of a per-tab Chrome window.
struct PaneHostEngine {
    void* (*attach)(int, void*) = nullptr;
    bool (*detach)(int, bool) = nullptr;
    bool (*focus)(int) = nullptr;
    bool (*takeFallback)(int, int) = nullptr;
    void* (*present)(int, void*, void*, int) = nullptr;
    void (*clear)(void*) = nullptr;
    void (*shutdown)() = nullptr;
    bool available() const { return attach && detach && focus && takeFallback && present && clear && shutdown; }
};

// Main thread only. Resolved once the framework is loaded; a query made before
// that is answered "unavailable" without being cached.
static const PaneHostEngine& LoadPaneHostEngine() {
    static PaneHostEngine engine;
    static bool resolved = false;
    if (!resolved) {
        if (void* handle = OpenLoadedCEFFramework()) {
            engine.attach = reinterpret_cast<decltype(engine.attach)>(dlsym(handle, "cef_crack_pane_host_attach_v1"));
            engine.detach = reinterpret_cast<decltype(engine.detach)>(dlsym(handle, "cef_crack_pane_host_detach_v1"));
            engine.focus = reinterpret_cast<decltype(engine.focus)>(dlsym(handle, "cef_crack_pane_host_focus_v1"));
            engine.takeFallback = reinterpret_cast<decltype(engine.takeFallback)>(dlsym(handle, "cef_crack_pane_host_take_fallback_v1"));
            engine.present = reinterpret_cast<decltype(engine.present)>(dlsym(handle, "cef_crack_pane_host_present_v1"));
            engine.clear = reinterpret_cast<decltype(engine.clear)>(dlsym(handle, "cef_crack_pane_host_clear_v1"));
            engine.shutdown = reinterpret_cast<decltype(engine.shutdown)>(dlsym(handle, "cef_crack_pane_host_shutdown_v1"));
            dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
            resolved = true;
        }
    }
    return engine;
}

// Chrome pages always use the pane transport. Missing exports fail initialization;
// there is no fallback to per-tab Chrome child windows.
static bool PaneHostingActive() { return g_chromeHosting && LoadPaneHostEngine().available(); }

// Arc's site-settings catalog, translated by name into CEF's enum.
// Keep the ordinals stable across the UI, and never pass a Chromium enum to CEF.
static constexpr cef_content_setting_types_t kSiteSettingTypes[] = {
    CEF_CONTENT_SETTING_TYPE_GEOLOCATION, CEF_CONTENT_SETTING_TYPE_GEOLOCATION_WITH_OPTIONS,
    CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA, CEF_CONTENT_SETTING_TYPE_CAMERA_PAN_TILT_ZOOM,
    CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC, CEF_CONTENT_SETTING_TYPE_SENSORS,
    CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS, CEF_CONTENT_SETTING_TYPE_JAVASCRIPT,
    CEF_CONTENT_SETTING_TYPE_IMAGES, CEF_CONTENT_SETTING_TYPE_POPUPS,
    CEF_CONTENT_SETTING_TYPE_WINDOW_MANAGEMENT, CEF_CONTENT_SETTING_TYPE_ADS,
    CEF_CONTENT_SETTING_TYPE_BACKGROUND_SYNC, CEF_CONTENT_SETTING_TYPE_SOUND,
    CEF_CONTENT_SETTING_TYPE_AUTOMATIC_DOWNLOADS, CEF_CONTENT_SETTING_TYPE_MIDI_SYSEX,
    CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE, CEF_CONTENT_SETTING_TYPE_USB_GUARD,
    CEF_CONTENT_SETTING_TYPE_HID_GUARD, CEF_CONTENT_SETTING_TYPE_SERIAL_GUARD,
    CEF_CONTENT_SETTING_TYPE_FILE_SYSTEM_WRITE_GUARD, CEF_CONTENT_SETTING_TYPE_LOCAL_FONTS,
    CEF_CONTENT_SETTING_TYPE_BLUETOOTH_GUARD, CEF_CONTENT_SETTING_TYPE_BLUETOOTH_SCANNING,
    CEF_CONTENT_SETTING_TYPE_HAND_TRACKING, CEF_CONTENT_SETTING_TYPE_VR,
    CEF_CONTENT_SETTING_TYPE_AR, CEF_CONTENT_SETTING_TYPE_IDLE_DETECTION,
    CEF_CONTENT_SETTING_TYPE_FEDERATED_IDENTITY_API, CEF_CONTENT_SETTING_TYPE_AUTO_PICTURE_IN_PICTURE,
    CEF_CONTENT_SETTING_TYPE_CAPTURED_SURFACE_CONTROL, CEF_CONTENT_SETTING_TYPE_AUTOMATIC_FULLSCREEN,
    CEF_CONTENT_SETTING_TYPE_KEYBOARD_LOCK, CEF_CONTENT_SETTING_TYPE_POINTER_LOCK,
    CEF_CONTENT_SETTING_TYPE_WEB_APP_INSTALLATION, CEF_CONTENT_SETTING_TYPE_LOCAL_NETWORK,
    CEF_CONTENT_SETTING_TYPE_LOOPBACK_NETWORK,
};

static NSArray<CrackSitePermissionItem*>* PermissionItemsFromMask(uint32_t mask, NSString* origin) {
    NSMutableArray* items = [NSMutableArray array];
    for (uint32_t bit = 1; bit; bit <<= 1) {
        if (mask & bit) [items addObject:[CrackSitePermissionItem itemWithType:bit origin:origin protocolScheme:nil]];
    }
    if (!items.count) [items addObject:[CrackSitePermissionItem itemWithType:0 origin:origin protocolScheme:nil]];
    return items;
}

static NSDictionary* ReadSitePermissionSnapshot(SitePermissionEngine engine, uint64_t promptID) {
    const char* json = engine.available() ? engine.snapshot(promptID) : nullptr;
    if (!json) return nil;
    NSData* data = [NSData dataWithBytes:json length:strlen(json)];
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSArray<CrackSitePermissionItem*>* PermissionItemsFromSnapshot(NSDictionary* snapshot) {
    id rawItems = snapshot[@"items"];
    if (![rawItems isKindOfClass:NSArray.class]) return nil;
    NSMutableArray* items = [NSMutableArray array];
    for (id item in rawItems) {
        if (![item isKindOfClass:NSDictionary.class]) return nil;
        NSNumber* type = item[@"type"];
        NSString* origin = item[@"origin"];
        NSString* scheme = item[@"protocol"];
        if (![type isKindOfClass:NSNumber.class] || ![origin isKindOfClass:NSString.class] ||
            (scheme && ![scheme isKindOfClass:NSString.class])) return nil;
        [items addObject:[CrackSitePermissionItem itemWithType:type.unsignedIntValue origin:origin protocolScheme:scheme]];
    }
    return items.count ? items : nil;
}

static void ConfigureProfile(CefRefPtr<CefRequestContext> context) {
    CefRefPtr<CefValue> policy = CefValue::Create();
    policy->SetString("default_public_interface_only");
    CefString error;
    if (!context->SetPreference("webrtc.ip_handling_policy", policy, error))
        NSLog(@"CrackCEF: webrtc.ip_handling_policy: %s", error.ToString().c_str());
    // Arc's native window supplies no Chromium download-bubble controller.
    // CEF retains its hidden Chrome toolbar for extensions, so suppress that
    // toolbar's automatic partial download bubble through its registered pref.
    CefRefPtr<CefValue> automaticDownloadBubble = CefValue::Create();
    automaticDownloadBubble->SetBool(false);
    error.clear();
    if (!context->SetPreference("download_bubble.partial_view_enabled", automaticDownloadBubble, error))
        NSLog(@"CrackCEF: download_bubble.partial_view_enabled: %s", error.ToString().c_str());
}

class CrackProfileHandler : public CefRequestContextHandler {
public:
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
        ConfigureProfile(context);
        g_readyProfileContexts.push_back(context);
        // Disk-based secondary profiles initialize asynchronously. Creation can
        // also finish synchronously inside CreateContext, before its map insert.
        dispatch_async(dispatch_get_main_queue(), ^{ ResumeProfileCreation(); });
    }
    IMPLEMENT_REFCOUNTING(CrackProfileHandler);
};

static CefRefPtr<CefRequestContext> ContextForProfile(NSString* requestedPath, NSString* privateSessionID) {
    if (privateSessionID.length) {
        std::string key = std::string("private:") + privateSessionID.UTF8String + ":" + (requestedPath.UTF8String ?: "");
        auto it = g_profileContexts.find(key);
        if (it != g_profileContexts.end()) return it->second;
        auto context = CefRequestContext::CreateContext(CefRequestContextSettings(), new CrackProfileHandler());
        g_profileContexts.emplace(key, context);
        return context;
    }
    NSString* path = requestedPath.stringByStandardizingPath;
    // The root is Crack's logical Default profile, but CEF binds its global
    // context to Chrome's initial profile (which otherwise follows last_used).
    // Resolve the physical directory explicitly: never let startup order turn
    // Default into whichever secondary profile was active when Crack last quit.
    if (!path.length || [path isEqualToString:g_rootCachePath])
        path = [g_rootCachePath stringByAppendingPathComponent:@"Default"];
    auto global = CefRequestContext::GetGlobalContext();
    if (global && [path isEqualToString:NSStringFromCef(global->GetCachePath()).stringByStandardizingPath])
        return global;
    // Invalid caller input must never silently fall back to another profile.
    if (![path.stringByDeletingLastPathComponent isEqualToString:g_rootCachePath]) {
        NSLog(@"CrackCEF: profile cache path must be a direct child of the runtime root");
        std::string key = std::string("invalid:") + (path.UTF8String ?: "");
        auto it = g_profileContexts.find(key);
        if (it != g_profileContexts.end()) return it->second;
        auto context = CefRequestContext::CreateContext(CefRequestContextSettings(), new CrackProfileHandler());
        g_profileContexts.emplace(key, context);
        return context;
    }
    std::string key(path.UTF8String);
    auto it = g_profileContexts.find(key);
    if (it != g_profileContexts.end()) return it->second;
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    MarkProfileExitedCleanly(path);
    CefRequestContextSettings settings;
    CefString(&settings.cache_path) = CefStringFromNS(path);
    settings.persist_session_cookies = true;
    auto context = CefRequestContext::CreateContext(settings, new CrackProfileHandler());
    g_profileContexts.emplace(key, context);
    return context;
}

enum CrackMenuCommand {
    kMenuOpenLinkInSplitView = MENU_ID_USER_FIRST + 1,
    kMenuOpenLinkInLittleWindow,
};

// Chromium's page context menu as crack_page_context_menu::Arrange() reads
// and edits it.
class CrackPageMenu {
public:
    explicit CrackPageMenu(CefRefPtr<CefMenuModel> model) : model_(model) {}
    size_t Count() const { return model_->GetCount(); }
    int CommandAt(size_t index) const {
        return model_->GetTypeAt(index) == MENUITEMTYPE_SEPARATOR ? crack_page_context_menu::kSeparator
                                                                  : model_->GetCommandIdAt(index);
    }
    std::string LabelAt(size_t index) const { return model_->GetLabelAt(index).ToString(); }
    void RemoveAt(size_t index) { model_->RemoveAt(index); }
    void InsertItemAt(size_t index, int command, const std::string& label) {
        model_->InsertItemAt(index, command, label);
    }

private:
    CefRefPtr<CefMenuModel> model_;
};

// MARK: - Downloads

@interface CrackDownloadObservation ()
@property (nonatomic, copy, readonly) void (^delivery)(CrackDownloadInfo* _Nullable);
@property (nonatomic, strong) CrackDownloadInfo* latestSnapshot;
- (instancetype)initWithSnapshot:(CrackDownloadInfo*)snapshot
                        delivery:(void (^)(CrackDownloadInfo* _Nullable))delivery;
@end

@implementation CrackDownloadObservation
- (instancetype)initWithSnapshot:(CrackDownloadInfo*)snapshot
                        delivery:(void (^)(CrackDownloadInfo* _Nullable))delivery {
    if ((self = [super init])) {
        _latestSnapshot = snapshot;
        _delivery = [delivery copy];
    }
    return self;
}
@end

// Weak values let the regular profile or private window own the observation.
// No browser or page reference survives solely to report download progress.
static NSMapTable<NSString*, CrackDownloadObservation*>* g_downloadObservations;
static CrackSetDetachedDownloadObserverV1 g_setDetachedDownloadObserver;

static NSString* DownloadObservationKey(int32_t browserID, uint32_t downloadID) {
    return [NSString stringWithFormat:@"%d:%u", browserID, downloadID];
}

@interface CrackDownloadInfo ()
@property (nonatomic, copy, nullable) NSString *sourceURL;
@property (nonatomic, copy, nullable) NSString *pageURL;
@property (nonatomic, copy, nullable) NSString *mimeType;
@property (nonatomic, copy, nullable) NSDate *startDate;
@property (nonatomic) int64_t currentSpeed;
@property (nonatomic, getter=isPaused) BOOL paused;
@property (nonatomic, copy, nullable) NSNumber *nativeCanResume;
@property (nonatomic) int32_t sourceBrowserID;
- (void)setItemCallback:(CefRefPtr<CefDownloadItemCallback>)callback;
- (CrackDownloadInfo*)snapshotWithDetachedUpdate:(const CrackDetachedDownloadSnapshotV1&)update;
@end

@implementation CrackDownloadInfo {
    CefRefPtr<CefDownloadItemCallback> _itemCallback;
}

- (void)setItemCallback:(CefRefPtr<CefDownloadItemCallback>)callback {
    _itemCallback = std::move(callback);
}

- (BOOL)canResume {
    return _itemCallback && self.isPaused && self.state == CrackDownloadStateInProgress &&
           (!self.nativeCanResume || self.nativeCanResume.boolValue);
}

- (void)cancel {
    if (_itemCallback && self.state == CrackDownloadStateInProgress) _itemCallback->Cancel();
}

- (void)pause {
    if (_itemCallback && self.state == CrackDownloadStateInProgress && !self.isPaused && self.fullPath.length)
        _itemCallback->Pause();
}

- (void)resume {
    if (self.canResume) _itemCallback->Resume();
}

- (CrackDownloadObservation*)observeTransferUpdates:(void (^)(CrackDownloadInfo* _Nullable))handler {
    if (!g_setDetachedDownloadObserver || !CefCurrentlyOn(TID_UI) || g_quitting ||
        self.sourceBrowserID <= 0 || self.state != CrackDownloadStateInProgress || !handler)
        return nil;
    NSString* key = DownloadObservationKey(self.sourceBrowserID, self.identifier);
    if ([g_downloadObservations objectForKey:key]) return nil;
    CrackDownloadObservation* observation = [[CrackDownloadObservation alloc] initWithSnapshot:self delivery:handler];
    [g_downloadObservations setObject:observation forKey:key];
    return observation;
}

- (CrackDownloadInfo*)snapshotWithDetachedUpdate:(const CrackDetachedDownloadSnapshotV1&)update {
    CrackDownloadInfo* snapshot = [CrackDownloadInfo new];
    snapshot.identifier = self.identifier;
    snapshot.sourceBrowserID = self.sourceBrowserID;
    snapshot.url = self.url;
    snapshot.sourceURL = self.sourceURL;
    snapshot.pageURL = self.pageURL;
    snapshot.mimeType = self.mimeType;
    snapshot.startDate = self.startDate;
    snapshot.suggestedName = self.suggestedName;
    NSString* path = update.full_path ? [NSString stringWithUTF8String:update.full_path] : nil;
    snapshot.fullPath = path.length ? path : self.fullPath;
    snapshot.receivedBytes = update.received_bytes;
    snapshot.totalBytes = update.total_bytes;
    snapshot.currentSpeed = update.bytes_per_second;
    snapshot.percent = update.percent;
    if ((update.flags & kCrackDetachedResumeKnown) != 0)
        snapshot.nativeCanResume = @((update.flags & kCrackDetachedCanResume) != 0);
    switch (update.state) {
        case kCrackDetachedComplete: snapshot.state = CrackDownloadStateComplete; break;
        case kCrackDetachedCancelled: snapshot.state = CrackDownloadStateCancelled; break;
        case kCrackDetachedInterrupted: snapshot.state = CrackDownloadStateInterrupted; break;
        default:
            snapshot.state = CrackDownloadStateInProgress;
            snapshot.paused = (update.flags & kCrackDetachedPaused) != 0;
            break;
    }
    // CEF resolves actions through the manager and item ID. An interrupted
    // Chromium item can return to progress without acquiring a new callback.
    if (snapshot.state == CrackDownloadStateInProgress || snapshot.state == CrackDownloadStateInterrupted)
        [snapshot setItemCallback:_itemCallback];
    return snapshot;
}
@end

static bool IsFinishedDownload(CrackDownloadInfo* snapshot) {
    return snapshot.state == CrackDownloadStateComplete || snapshot.state == CrackDownloadStateCancelled;
}

static bool DeliverTrackedDownload(CrackDownloadInfo* snapshot) {
    if (!g_downloadObservations || g_quitting) return false;
    NSString* key = DownloadObservationKey(snapshot.sourceBrowserID, snapshot.identifier);
    CrackDownloadObservation* observation = [g_downloadObservations objectForKey:key];
    if (!observation) return false;
    observation.latestSnapshot = snapshot;
    if (IsFinishedDownload(snapshot)) [g_downloadObservations removeObjectForKey:key];
    observation.delivery(snapshot);
    return true;
}

static void DetachedDownloadUpdated(const CrackDetachedDownloadSnapshotV1* update) {
    if (!update || update->size != sizeof(*update) || g_quitting || !CefCurrentlyOn(TID_UI)) return;
    NSString* key = DownloadObservationKey(update->source_browser_id, update->download_id);
    CrackDownloadObservation* observation = [g_downloadObservations objectForKey:key];
    if (!observation) return;
    if (update->state == kCrackDetachedObservationEnded) {
        [g_downloadObservations removeObjectForKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{ if (!g_quitting) observation.delivery(nil); });
        return;
    }
    if (update->state < kCrackDetachedInProgress || update->state > kCrackDetachedInterrupted) return;
    CrackDownloadInfo* snapshot = [observation.latestSnapshot snapshotWithDetachedUpdate:*update];
    observation.latestSnapshot = snapshot;
    if (IsFinishedDownload(snapshot)) [g_downloadObservations removeObjectForKey:key];
    // Do not run application actions from inside Chromium's observer iteration.
    dispatch_async(dispatch_get_main_queue(), ^{ if (!g_quitting) observation.delivery(snapshot); });
}

static void StartDetachedDownloadTransport() {
    void* handle = OpenLoadedCEFFramework();
    if (handle) {
        auto install = reinterpret_cast<CrackSetDetachedDownloadObserverV1>(
            dlsym(handle, "cef_crack_set_detached_download_observer_v1"));
        if (install && install(DetachedDownloadUpdated)) {
            g_setDetachedDownloadObserver = install;
            g_downloadObservations = [NSMapTable strongToWeakObjectsMapTable];
        }
        dlclose(handle);
    }
    if (!g_setDetachedDownloadObserver)
        NSLog(@"CrackCEF: detached download updates unavailable in the loaded Chromium framework");
}

static NSDate* DateFromDownloadTime(CefBaseTime time) {
    if (time.val <= 0) return nil;
    constexpr double secondsBetweenWindowsAndUnixEpochs = 11644473600.0;
    return [NSDate dateWithTimeIntervalSince1970:time.val / 1000000.0 - secondsBetweenWindowsAndUnixEpochs];
}

@interface CrackLinkNavigation ()
@property (nonatomic, copy) NSString *url;
@property (nonatomic) CrackCEFLinkDisposition disposition;
@property (nonatomic) NSUInteger modifierFlags;
@property (nonatomic) BOOL userGesture;
@property (nonatomic) BOOL mainFrame;
@property (nonatomic) BOOL redirect;
@property (nonatomic) BOOL newContent;
@property (nonatomic) BOOL linkTransition;
@property (nonatomic) BOOL historyTraversal;
@property (nonatomic) BOOL ownerInitiated;
@property (nonatomic) uint64_t requestIdentifier;
@property (nonatomic) NSInteger engineBrowserIdentifier;
@property (nonatomic) BOOL carriesRequestBody;
@end
@implementation CrackLinkNavigation
@end

static CrackCEFLinkDisposition LinkDisposition(cef_window_open_disposition_t disposition) {
    switch (disposition) {
        case CEF_WOD_CURRENT_TAB: return CrackCEFLinkDispositionCurrentTab;
        case CEF_WOD_NEW_FOREGROUND_TAB: return CrackCEFLinkDispositionNewForegroundTab;
        case CEF_WOD_NEW_BACKGROUND_TAB: return CrackCEFLinkDispositionNewBackgroundTab;
        case CEF_WOD_NEW_WINDOW: return CrackCEFLinkDispositionNewWindow;
        case CEF_WOD_NEW_POPUP: return CrackCEFLinkDispositionNewPopup;
        case CEF_WOD_SAVE_TO_DISK: return CrackCEFLinkDispositionDownload;
        case CEF_WOD_OFF_THE_RECORD: return CrackCEFLinkDispositionIncognito;
#if CEF_API_ADDED(14800)
        case CEF_WOD_NEW_SPLIT_VIEW: return CrackCEFLinkDispositionSplitView;
#endif
        default: return CrackCEFLinkDispositionOther;
    }
}

static CrackLinkNavigation* LinkNavigation(const CefString& url, cef_window_open_disposition_t disposition,
                                         NSEventModifierFlags flags, bool userGesture,
                                         bool mainFrame, bool newContent, bool redirect = false,
                                         int transition = TT_EXPLICIT) {
    CrackLinkNavigation* value = [CrackLinkNavigation new];
    value.url = NSStringFromCef(url);
    value.disposition = LinkDisposition(disposition);
    value.modifierFlags = (NSUInteger)flags;
    value.userGesture = userGesture;
    value.mainFrame = mainFrame;
    value.newContent = newContent;
    value.redirect = redirect;
    value.linkTransition = (transition & TT_SOURCE_MASK) == TT_LINK;
    value.historyTraversal = (transition & TT_FORWARD_BACK_FLAG) != 0;
    return value;
}

// MARK: - CrackBrowser private interface

class CrackClient;
static void PostVisibleURLSample(CefRefPtr<CrackClient> client, CefRefPtr<CefBrowser> browser);

// Live CrackClient instances. The bridge is built without RTTI, so a popup's client
// (which can also be a DevToolsClient) is checked against this set before casting.
#include <set>
static std::set<const void*>& CrackClientRegistry() { static std::set<const void*> s; return s; }
static CrackClient* AsCrackClient(CefClient* c) {
    return c && CrackClientRegistry().count(static_cast<const void*>(c)) ? reinterpret_cast<CrackClient*>(c) : nullptr;
}

@interface CrackBrowser ()
- (BOOL)runExtensionShortcutForUnhandledKeyEvent:(NSEvent*)event menuTried:(BOOL)menuTried;
- (void)startNativeDialogTransport;
- (void)subscribeNativeDialogTransport;
- (void)receiveNativeDialogEvent:(NSString *)method payload:(NSDictionary *)payload;
- (void)cancelNativeDialogRequests;
- (void)releaseTransientDevToolsSessionIfIdle;
- (void)queryHTTPAuthenticationTrustForOrigin:(NSString*)origin
                                  completion:(void (^)(NSNumber* _Nullable trust))completion;
- (void)sendDevToolsMethod:(NSString*)method params:(NSString*)params transient:(BOOL)transient
                completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion;
/// Places the engine's request |requestID| for |url| in this browser: loads it
/// now when the browser exists, or lets a popup host that has not been used
/// create its browser without an initial URL and load it once created.
/// Otherwise lets the request go and loads |url|.
- (void)openEngineRequest:(int)requestID url:(NSString*)url;
@property (nonatomic, strong) NSView* containerView;
@property (nonatomic, copy) NSString* currentURL;
@property (nonatomic, copy, nullable) NSString* visibleURL;
@property (nonatomic, copy) NSString* profileCachePath;
@property (nonatomic, copy, nullable) NSString* privateSessionID;
@property (nonatomic, copy) NSString* currentTitle;
@property (nonatomic) BOOL isLoading;
@property (nonatomic) CrackNavigationResult navigationResult;
@property (nonatomic) NSUInteger faviconDocumentGeneration;
@property (nonatomic) NSUInteger faviconRequestGeneration;
@property (nonatomic) BOOL canGoBack;
@property (nonatomic) BOOL canGoForward;
@property (nonatomic) BOOL isCreated;
@property (nonatomic) BOOL isClosed;
@property (nonatomic) BOOL hasNativeDialogTransport;
@property (nonatomic) BOOL closeRequested;
@property (nonatomic) BOOL closedByPage;
@property (nonatomic) BOOL isInPictureInPicture;
@property (nonatomic) BOOL isPictureInPicturePlaying;
- (void)adoptBrowser:(CefRefPtr<CefBrowser>)browser;
- (void)devToolsBrowserCreated:(CefRefPtr<CefBrowser>)browser;
- (void)devToolsBrowserClosed;
- (void)devToolsFrontendLoaded;
- (void)devToolsPanelChanged:(NSString*)panel browser:(CefRefPtr<CefBrowser>)browser;
- (void)devToolsRequestApplied:(NSDictionary*)state browser:(CefRefPtr<CefBrowser>)browser;
- (void)browserClosed;
- (void)historyCloneCreationFailed;
- (CefRefPtr<CefBrowser>)cefBrowser;
- (CefRefPtr<CefClient>)cefClient;
- (void)createNow;
- (BOOL)wantsPaneHosting;
- (void)paneHostWindowCreated:(NSWindow*)window browserID:(int)browserID;
- (NSView*)presentPendingPaneForBrowserID:(int)browserID;
- (void)devToolsPaneWindowCreated:(CefRefPtr<CefWindow>)window browser:(CefRefPtr<CefBrowser>)browser;
- (void)hostPopupBrowserView:(CefRefPtr<CefBrowserView>)view;
- (void)containerWillRemoveSubview:(NSView*)subview;
- (BOOL)performNativeEditCommand:(NSString*)command completion:(void (^)(BOOL handled))completion;
- (CrackWebUndoState)webUndoState;
- (void)requestWebUndoState;
- (BOOL)webUndoStateInFlight;
/// Pane hosting: the unshown Chrome Views window that still owns the Browser.
@property (nonatomic, strong, nullable) NSWindow* chromeWindow;
@property (nonatomic, readwrite) BOOL paneHosted;
@end

// Native notifications during Views widget setup are hosting work, not a new
// pane-selection request. The page is attached without showing the model window.
static unsigned g_nativeWindowFocusSetupDepth = 0;

static bool CrackInputTraceEnabled() {
    const char* value = getenv("CRACK_INPUT_TRACE");
    return value && strcmp(value, "1") == 0;
}

static NSString* CrackInputTraceIdentity(id object) {
    return object ? [NSString stringWithFormat:@"%@@%p", NSStringFromClass([object class]), object] : @"nil";
}

// Opt-in focus diagnostics. Only identities, numeric state and code stacks;
// never record a page URL, title, key contents or profile path.
static void CrackInputTraceEvent(NSString* phase, NSWindow* window, NSDictionary* details = nil) {
    if (!CrackInputTraceEnabled()) return;
    NSMutableDictionary* entry = [@{
        @"source": @"cef",
        @"phase": phase,
        @"uptimeMicroseconds": @((long long)(NSProcessInfo.processInfo.systemUptime * 1000000)),
        @"keyWindow": CrackInputTraceIdentity(NSApp.keyWindow),
        @"keyWindowNumber": @(NSApp.keyWindow ? NSApp.keyWindow.windowNumber : -1),
        @"keyResponder": CrackInputTraceIdentity(NSApp.keyWindow.firstResponder),
        @"mainWindow": CrackInputTraceIdentity(NSApp.mainWindow),
        @"window": CrackInputTraceIdentity(window),
        @"windowNumber": @(window ? window.windowNumber : -1),
        @"windowResponder": CrackInputTraceIdentity(window.firstResponder),
        @"windowIsKey": @(window.isKeyWindow),
        @"appIsActive": @(NSApp.isActive),
        @"focusSetupDepth": @(g_nativeWindowFocusSetupDepth)
    } mutableCopy];
    if (details) [entry addEntriesFromDictionary:details];
    NSData* data = [NSJSONSerialization dataWithJSONObject:entry options:NSJSONWritingSortedKeys error:nil];
    if (data) NSLog(@"CRACK_INPUT_TRACE %@", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
}

// A CEF page window can also host native controls. Its identity alone does not
// make the actual first responder web content. Keep this exception confined to
// an attached, explicitly marked native view ancestry in the supplied window.
static BOOL CrackHasNativePageKeyboardResponder(NSWindow* window) {
    NSResponder* responder = window.firstResponder;
    if (![responder isKindOfClass:NSView.class]) return NO;
    NSView* view = (NSView*)responder;
    if (!window || view.window != window) return NO;
    for (NSView* ancestor = view; ancestor; ancestor = ancestor.superview) {
        if (ancestor.window == window &&
            [ancestor conformsToProtocol:@protocol(CrackNativePageKeyboardRoot)]) return YES;
    }
    return NO;
}

// True when Chromium's unhandled-key fallback cannot redispatch this event:
// its window is not a Views window (no CommandDispatcher). Only key
// equivalents qualify; AppKit sends performKeyEquivalent: for ⌘ and ⌃ keys.
static BOOL CrackNeedsMenuKeyEquivalentFallback(NSEvent* event) {
    if (event.type != NSEventTypeKeyDown || !event.window) return NO;
    if (!(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) return NO;
    return ![event.window respondsToSelector:NSSelectorFromString(@"commandDispatcher")];
}

// Isolated-build diagnostics only. Record Escape transport, not key contents.
// The record cap bounds diagnostic cost; it is not a gesture/product constant.
static void CrackCaptureKeyRoutingTrace(NSApplication* application, NSEvent* event, NSString* phase,
                                     NSDictionary* details = nil) {
    if ((event.type != NSEventTypeKeyDown && event.type != NSEventTypeKeyUp) || event.keyCode != 53) return;
    static BOOL enabled = [] {
        id isolated = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CRACKIsolatedDataSubdirectory"];
        id flag = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CRACKCaptureKeyRoutingDiagnostics"];
        return [isolated isKindOfClass:NSString.class] && [(NSString*)isolated length] > 0 &&
            [flag isKindOfClass:NSNumber.class] && [(NSNumber*)flag boolValue];
    }();
    static NSUInteger count = 0;
    if (!enabled || count >= 512) return;
    NSWindow* key = application.keyWindow;
    NSResponder* responder = key.firstResponder;
    NSMutableArray<NSString*>* path = [NSMutableArray array];
    NSView* ancestor = [responder isKindOfClass:NSView.class] ? (NSView*)responder : nil;
    for (; ancestor && path.count < 24; ancestor = ancestor.superview) {
        [path addObject:NSStringFromClass(ancestor.class)];
    }
    NSMutableDictionary* entry = [@{
        @"sequence": @(++count), @"phase": phase,
        @"eventType": @(event.type), @"keyCode": @(event.keyCode),
        @"eventTimestamp": @(event.timestamp),
        @"uptimeMicroseconds": @((long long)(NSProcessInfo.processInfo.systemUptime * 1000000)),
        @"modifierFlags": @(event.modifierFlags),
        @"eventWindowNumber": @(event.window ? event.window.windowNumber : -1),
        @"keyWindowNumber": @(key ? key.windowNumber : -1),
        @"firstResponderClass": responder ? NSStringFromClass(responder.class) : @"nil",
        @"firstResponderViewPath": path, @"viewPathTruncated": @(ancestor != nil),
        @"nativePageResponder": @(CrackHasNativePageKeyboardResponder(key))
    } mutableCopy];
    if (details) [entry addEntriesFromDictionary:details];
    if ([phase isEqualToString:@"nextEvent.return"] &&
        [details[@"requestedMode"] isEqualToString:NSEventTrackingRunLoopMode]) {
        NSArray<NSString*>* stack = NSThread.callStackSymbols;
        const NSUInteger limit = 32;
        entry[@"trackingCallStackSymbols"] = stack.count > limit
            ? [stack subarrayWithRange:NSMakeRange(0, limit)] : stack;
        entry[@"trackingCallStackTruncated"] = @(stack.count > limit);
    }
    NSData* data = [NSJSONSerialization dataWithJSONObject:entry options:NSJSONWritingSortedKeys error:nil];
    if (data) NSLog(@"CRACK_CAPTURE_KEY_ROUTING %@", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
}

class CrackScopedNativeWindowFocusSetup {
public:
    CrackScopedNativeWindowFocusSetup() { CEF_REQUIRE_UI_THREAD(); ++g_nativeWindowFocusSetupDepth; }
    ~CrackScopedNativeWindowFocusSetup() { --g_nativeWindowFocusSetupDepth; }
    CrackScopedNativeWindowFocusSetup(const CrackScopedNativeWindowFocusSetup&) = delete;
    CrackScopedNativeWindowFocusSetup& operator=(const CrackScopedNativeWindowFocusSetup&) = delete;
};

static void ResumeProfileCreation() {
    NSArray<CrackBrowser*>* pending = [g_pendingProfileCreation copy];
    [g_pendingProfileCreation removeAllObjects];
    for (CrackBrowser* browser in pending) [browser createNow];
}

static bool ProfileIsReady(CefRefPtr<CefRequestContext> context) {
    if (!context) return false;
    if (context->IsGlobal()) return g_contextInitialized;
    for (const auto& ready : g_readyProfileContexts) if (ready->IsSame(context)) return true;
    return false;
}

// MARK: - CEF app

// Browsers Chromium creates through its own UI rather than through Crack: an
// extension's chrome.tabs.create / chrome.windows.create, or the welcome page an
// extension opens once it is installed. CEF gives them GetDefaultClient(); without
// one they appear in a stock Chrome window with a tab strip. Crack takes the URL as
// one of its own tabs and closes Chrome's browser before it is shown.
//
// Popup-type windows (windows.create({type: "popup"}): 1Password's detached window,
// sign-in and approval windows) stay what the extension asked for, like Arc's
// BrowserType.popup: the extension keeps its window id, can resize or close it and
// checks windows.getCurrent().type. Chrome gives tabbed windows a full-size content
// view under a transparent title bar (BrowserNativeWidgetMac::PopulateCreateWindowParams)
// and popups a plain titled window, which is how they are told apart here.
static NSHashTable<NSWindow*>* g_extensionWindows = nil;

class StrayBrowserClient : public CefClient, public CefLifeSpanHandler, public CefRequestHandler {
public:
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override { windows_.erase(browser->GetIdentifier()); }

    void CloseWindows() {
        for (auto& entry : windows_) {
            if (!CrackTerminationClosePage(entry.second)) entry.second->GetHost()->CloseBrowser(true);
        }
    }

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool user_gesture, bool is_redirect) override {
        if ((!g_strayPageHandler && !g_profileStrayPageHandler) || !frame->IsMain() || windows_.count(browser->GetIdentifier())) return false;
        // Chrome's window exists by the first navigation (not yet in OnAfterCreated).
        NSWindow* window = ((__bridge NSView*)browser->GetHost()->GetWindowHandle()).window;
        if (window && !(window.styleMask & NSWindowStyleMaskFullSizeContentView)) {
            windows_[browser->GetIdentifier()] = browser;
            if (!g_extensionWindows) g_extensionWindows = [NSHashTable weakObjectsHashTable];
            [g_extensionWindows addObject:window];
            return false;
        }
        [window orderOut:nil];
        NSString* url = NSStringFromCef(request->GetURL());
        if (url.length == 0 || [url isEqualToString:@"about:blank"]) return false;
        // Chrome's own empty tab (the window it opens to show "extension added" after a
        // Web Store install): nobody asked for it, so it is closed, not turned into a tab.
        if ([url hasPrefix:@"chrome://newtab"] || [url hasPrefix:@"chrome://new-tab-page"]) {
            browser->GetHost()->CloseBrowser(true);
            return true;
        }
        void (^handler)(NSString*) = g_strayPageHandler;
        void (^profileHandler)(NSString*, NSString*, NSString*) = g_profileStrayPageHandler;
        auto context = browser->GetHost()->GetRequestContext();
        NSString* path = NSStringFromCef(context->GetCachePath());
        if ([path isEqualToString:[g_rootCachePath stringByAppendingPathComponent:@"Default"]]) path = g_rootCachePath;
        NSString* privateSessionID = nil;
        if (!path.length) {
            for (CrackBrowser* candidate in g_allBrowsers) {
                auto source = [candidate cefBrowser];
                if (source && context->IsSharingWith(source->GetHost()->GetRequestContext())) {
                    path = candidate.profileCachePath;
                    privateSessionID = candidate.privateSessionID;
                    break;
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (profileHandler) profileHandler(url, path, privateSessionID); else if (handler && !privateSessionID.length) handler(url);
        });
        browser->GetHost()->CloseBrowser(true);
        return true;
    }

private:
    std::map<int, CefRefPtr<CefBrowser>> windows_;
    IMPLEMENT_REFCOUNTING(StrayBrowserClient);
};
static CefRefPtr<StrayBrowserClient> g_strayClient;

// MARK: - Browser-level DevTools pipe

// CEF's browser is in this process. Reserve its fixed pipe descriptors before
// AppKit, AppDelegate, or the CEF loader opens files; activate the reader later.
// BEGIN CRACK_CDP_POSIX (also compiled directly by the offline descriptor tests)
struct CrackCDPPipeDescriptors { int writer = -1; int reader = -1; };

static bool CrackReserveCDPDescriptor(int expected, char* error, size_t errorSize) {
    int temporary = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (temporary < 0) {
        snprintf(error, errorSize, "reserve fd %d: open failed (%d: %s)", expected, errno, strerror(errno));
        return false;
    }
    if (temporary == expected) return true;
    // F_DUPFD never overwrites a live descriptor. A different returned number
    // proves the requested slot was taken; close only descriptors we created.
    int reserved = fcntl(temporary, F_DUPFD_CLOEXEC, expected);
    int saved = errno;
    close(temporary);
    if (reserved == expected) return true;
    if (reserved >= 0) close(reserved);
    snprintf(error, errorSize, "reserve fd %d: slot unavailable (%d: %s)", expected,
             reserved < 0 ? saved : EBUSY, strerror(reserved < 0 ? saved : EBUSY));
    return false;
}

static bool CrackCreateCDPPipe(CrackCDPPipeDescriptors* result, char* error, size_t errorSize) {
    int toChrome[2] = {-1, -1}, fromChrome[2] = {-1, -1};
    int writer = -1, reader = -1;
    bool owns3 = false, owns4 = false;
    auto fail = [&](const char* operation) {
        int saved = errno;
        snprintf(error, errorSize, "%s (%d: %s)", operation, saved, strerror(saved));
    };
    auto rollback = [&] {
        for (int fd : {toChrome[0], toChrome[1], fromChrome[0], fromChrome[1], writer, reader})
            if (fd >= 0) close(fd);
        if (owns3) close(3);
        if (owns4) close(4);
    };
    for (int fd : {3, 4}) {
        errno = 0;
        if (fcntl(fd, F_GETFD) >= 0 || errno != EBADF) {
            char path[PATH_MAX] = {};
            if (fcntl(fd, F_GETPATH, path) < 0) snprintf(path, sizeof(path), "(not a file path)");
            snprintf(error, errorSize, "fd %d already occupied: %s; not overwritten", fd, path);
            return false;
        }
    }
    if (!CrackReserveCDPDescriptor(3, error, errorSize)) return false;
    owns3 = true;
    if (!CrackReserveCDPDescriptor(4, error, errorSize)) { rollback(); return false; }
    owns4 = true;
    if (pipe(toChrome) != 0) { fail("pipe to Chromium"); rollback(); return false; }
    if (pipe(fromChrome) != 0) { fail("pipe from Chromium"); rollback(); return false; }
    writer = fcntl(toChrome[1], F_DUPFD_CLOEXEC, 10);
    if (writer < 0) { fail("duplicate client writer"); rollback(); return false; }
    reader = fcntl(fromChrome[0], F_DUPFD_CLOEXEC, 10);
    if (reader < 0) { fail("duplicate client reader"); rollback(); return false; }
    // Both destinations are still our reservations, never unrelated open files.
    if (dup2(toChrome[0], 3) < 0 || fcntl(3, F_SETFD, FD_CLOEXEC) < 0) {
        fail("install Chromium reader"); rollback(); return false;
    }
    if (dup2(fromChrome[1], 4) < 0 || fcntl(4, F_SETFD, FD_CLOEXEC) < 0) {
        fail("install Chromium writer"); rollback(); return false;
    }
    if (fcntl(writer, F_SETNOSIGPIPE, 1) < 0) { fail("disable client SIGPIPE"); rollback(); return false; }
    for (int fd : {toChrome[0], toChrome[1], fromChrome[0], fromChrome[1]}) close(fd);
    result->writer = writer;
    result->reader = reader;
    return true;
}
// END CRACK_CDP_POSIX

static int g_cdpWriteFD = -1;
static int g_cdpReadFD = -1;
static bool g_cdpPreparationAttempted = false;
static bool g_cdpOwnsReservedBrowserEnds = false;
static bool g_cdpEnabled = false;
static char g_cdpFailure[512] = "not prepared before startup";
static dispatch_source_t g_cdpReadSource;
static NSMutableData* g_cdpBuffer;
static NSMutableDictionary<NSNumber*, void (^)(NSString*, NSString*)>* g_cdpPending;
static int g_cdpNextID;
static void (^g_cdpEventHandler)(NSString*, NSString*, NSString*);

static bool CrackCDPVerbose() {
    const char* value = getenv("CRACK_CDP_LOG");
    return value && strcmp(value, "1") == 0;
}

static bool CrackPrepareCDPPipe(const char* stage) {
    if (g_cdpPreparationAttempted) return g_cdpWriteFD >= 0;
    g_cdpPreparationAttempted = true;
    CrackCDPPipeDescriptors descriptors;
    if (!CrackCreateCDPPipe(&descriptors, g_cdpFailure, sizeof(g_cdpFailure))) {
        fprintf(stderr, "CrackCDP: prepare failed stage=%s pid=%d: %s\n", stage, getpid(), g_cdpFailure);
        fflush(stderr);
        return false;
    }
    g_cdpWriteFD = descriptors.writer;
    g_cdpReadFD = descriptors.reader;
    g_cdpOwnsReservedBrowserEnds = true;
    g_cdpFailure[0] = 0;
    fprintf(stderr, "CrackCDP: prepared stage=%s pid=%d chromium-read=3 chromium-write=4 client-write=%d client-read=%d cloexec=all\n",
            stage, getpid(), g_cdpWriteFD, g_cdpReadFD);
    fflush(stderr);
    return true;
}

static NSString* CrackJSONString(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object ?: @{} options:0 error:nil]
                                 encoding:NSUTF8StringEncoding];
}

static void CrackCDPPipeFailPending(NSString* error) {
    NSDictionary* pending = [g_cdpPending copy];
    [g_cdpPending removeAllObjects];
    for (NSNumber* key in pending) {
        void (^done)(NSString*, NSString*) = pending[key];
        if (done) done(nil, error);
    }
}

static void CrackCDPPipeDeliver(NSData* chunk) {
    NSDictionary* msg = [NSJSONSerialization JSONObjectWithData:chunk options:0 error:nil];
    NSNumber* key = [msg[@"id"] isKindOfClass:NSNumber.class] ? msg[@"id"] : nil;
    if (!key) {
        if (g_cdpEventHandler && [msg[@"method"] isKindOfClass:NSString.class])
            g_cdpEventHandler(msg[@"method"], CrackJSONString(msg[@"params"]), msg[@"sessionId"]);
        return;
    }
    void (^done)(NSString*, NSString*) = g_cdpPending[key];
    [g_cdpPending removeObjectForKey:key];
    if (CrackCDPVerbose()) fprintf(stderr, "CrackCDP: reply id=%d status=%s\n", key.intValue, msg[@"error"] ? "error" : "ok");
    if (!done) return;
    NSString* json = CrackJSONString(msg[@"error"] ?: msg[@"result"]);
    msg[@"error"] ? done(nil, json) : done(json, nil);
}

static void CrackCDPCloseClient(NSString* reason) {
    g_cdpEnabled = false;
    // Before publishing the switch, these are solely our reserved ends. Once
    // handed to CEF, only Chromium owns their close/reuse lifecycle.
    if (g_cdpOwnsReservedBrowserEnds) {
        close(3); close(4);
        g_cdpOwnsReservedBrowserEnds = false;
    }
    if (g_cdpWriteFD >= 0) { close(g_cdpWriteFD); g_cdpWriteFD = -1; }
    if (g_cdpReadSource) {
        dispatch_source_cancel(g_cdpReadSource);
        g_cdpReadSource = nil; // The cancel handler closes its captured descriptor.
        g_cdpReadFD = -1;
    } else if (g_cdpReadFD >= 0) {
        close(g_cdpReadFD); g_cdpReadFD = -1;
    }
    CrackCDPPipeFailPending(reason);
}

static bool CrackCDPPipeSetUp() {
    if (g_cdpEnabled) return true;
    if (!g_cdpPreparationAttempted) CrackPrepareCDPPipe("command-line-late-fallback");
    if (g_cdpWriteFD < 0 || g_cdpReadFD < 0) return false;
    g_cdpBuffer = [NSMutableData data];
    g_cdpPending = [NSMutableDictionary dictionary];
    const int readFD = g_cdpReadFD;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, readFD, 0, dispatch_get_main_queue());
    if (!source) {
        snprintf(g_cdpFailure, sizeof(g_cdpFailure), "could not create dispatch read source");
        CrackCDPCloseClient(@"could not create DevTools reader");
        return false;
    }
    g_cdpReadSource = source;
    dispatch_source_set_cancel_handler(source, ^{ close(readFD); });
    dispatch_source_set_event_handler(source, ^{
        char buf[65536];
        ssize_t n = read(readFD, buf, sizeof buf);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) return;
        if (n <= 0) {
            snprintf(g_cdpFailure, sizeof(g_cdpFailure), "DevTools peer %s", n == 0 ? "closed" : "read failed");
            fprintf(stderr, "CrackCDP: %s\n", g_cdpFailure);
            CrackCDPCloseClient([NSString stringWithUTF8String:g_cdpFailure]);
            return;
        }
        [g_cdpBuffer appendBytes:buf length:(NSUInteger)n];
        for (;;) {
            NSRange nul = [g_cdpBuffer rangeOfData:[NSData dataWithBytes:"" length:1] options:0
                                         range:NSMakeRange(0, g_cdpBuffer.length)];
            if (nul.location == NSNotFound) break;
            CrackCDPPipeDeliver([g_cdpBuffer subdataWithRange:NSMakeRange(0, nul.location)]);
            [g_cdpBuffer replaceBytesInRange:NSMakeRange(0, nul.location + 1) withBytes:NULL length:0];
        }
    });
    dispatch_resume(source);
    g_cdpEnabled = true;
    fprintf(stderr, "CrackCDP: enabled stage=command-line pid=%d remote-debugging-pipe=1\n", getpid());
    fflush(stderr);
    return true;
}

// Chrome keeps running while a --remote-debugging-pipe client is attached, so
// CefQuitMessageLoop alone never returns from the run loop (Cmd-Q hung). Hanging
// up the pipe lets Chrome shut down; it exits cleanly ("exit_type": "Normal").
static void CrackQuitMessageLoop() {
    CrackCDPCloseClient(@"browser is shutting down");
    CefQuitMessageLoop();
}

// AuthServerAllowlist as an MDM sets it for Chrome or Edge (e.g. "*.example.com").
// CRACK_AUTH_SERVER_ALLOWLIST overrides it for machines without such a profile.
static NSString* ManagedAuthServerAllowlist() {
    NSString* env = NSProcessInfo.processInfo.environment[@"CRACK_AUTH_SERVER_ALLOWLIST"];
    if (env.length) return env;
    for (NSString* domain in @[@"com.google.Chrome", @"com.microsoft.Edge"]) {
        for (NSString* key in @[@"AuthServerAllowlist", @"AuthServerWhitelist"]) {
            id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                                   (__bridge CFStringRef)domain));
            if ([value isKindOfClass:NSString.class] && [value length]) return value;
        }
    }
    return nil;
}

class CrackApp : public CefApp, public CefBrowserProcessHandler {
public:
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    CefRefPtr<CefClient> GetDefaultClient() override {
        if (!g_strayClient) g_strayClient = new StrayBrowserClient();
        return g_strayClient;
    }

    void OnBeforeCommandLineProcessing(const CefString& process_type,
                                       CefRefPtr<CefCommandLine> command_line) override {
        if (!process_type.empty()) return;
        // Startup migrates existing ciphertext before configuring real Safe
        // Storage. A mock override would make that migrated data unreadable.
        command_line->RemoveSwitch("use-mock-keychain");
        // Chrome-style windows are ours; Chrome must not restore or reopen them.
        command_line->AppendSwitch("no-startup-window");
        command_line->AppendSwitch("disable-session-crashed-bubble");
        command_line->AppendSwitch("hide-crash-restore-bubble");
        command_line->AppendSwitch("no-first-run");
        // Private capability-gated native UI routing. A matching engine owns
        // the actual hooks; an older engine must never be called supported.
        command_line->AppendSwitch("crack-native-dialogs");
        command_line->AppendSwitch("crack-native-site-permissions");
        // CEF's global context adopts Chrome's initial profile. Pin it to
        // Default instead of Local State's last-used secondary profile.
        command_line->AppendSwitchWithValue("profile-directory", "Default");
        command_line->AppendSwitchWithValue("autoplay-policy", "document-user-activation-required");
        // WebRTC hides the Mac's local IP behind a random .local name announced over
        // mDNS, and macOS asks for Local Network access the first time any page (an
        // ad script will do) opens a peer connection. Crack offers no local address at
        // all instead (webrtc.ip_handling_policy, set in OnContextInitialized), so
        // there is nothing to announce and the mDNS responder can stay off.
        const std::string enabled = command_line->GetSwitchValue("enable-features").ToString();
        std::string disabled = crack_behavior::WithArcBrowserDefaults(enabled,
            crack_privacy::WithArcFieldTrialDefaults(enabled,
                command_line->GetSwitchValue("disable-features").ToString()));
        command_line->AppendSwitchWithValue("disable-features",
            (disabled.empty() ? "" : disabled + ",") + "WebRtcHideLocalIpsWithMdns");
        // Kerberos/NTLM single sign-on (ADFS /adfs/ls/wia and the like). Chromium only sends
        // the OS ticket to allowlisted hosts, and IT sets that list as a Chrome or Edge policy,
        // which CEF never reads. Without it those logins fail with ERR_INVALID_AUTH_CREDENTIALS.
        if (NSString* allowlist = ManagedAuthServerAllowlist()) {
            command_line->AppendSwitchWithValue("auth-server-allowlist", CefStringFromNS(allowlist));
        }
        // Browser-level DevTools protocol over a private pipe (fd 3/4, no port): the trusted
        // client Chrome requires for Extensions.triggerAction (toolbar extension buttons).
        if (CrackCDPPipeSetUp()) {
            command_line->AppendSwitch("remote-debugging-pipe");
            command_line->AppendSwitch("enable-unsafe-extension-debugging");
            g_cdpOwnsReservedBrowserEnds = false;
        }
    }

    // Chromium copies --remote-debugging-pipe to renderers, where it turns on
    // navigator.webdriver ("automation controlled"). Google sign-in then refuses
    // with "This browser or app may not be secure". The copy happens after this
    // hook, so removing the switch here does nothing; switch the feature off.
    void OnBeforeChildProcessLaunch(CefRefPtr<CefCommandLine> command_line) override {
        if (command_line->GetSwitchValue("type") == "renderer") {
            command_line->AppendSwitchWithValue("disable-blink-features", "AutomationControlled");
        }
    }

    // Another Crack process started (LaunchServices, `open -n`). Chromium's
    // process singleton hands its command line to us. Without this CEF opens
    // a stock Chrome-style window.
    bool OnAlreadyRunningAppRelaunch(CefRefPtr<CefCommandLine> command_line,
                                     const CefString& current_directory) override {
        CEF_REQUIRE_UI_THREAD();
        std::vector<CefString> args;
        command_line->GetArguments(args);
        NSMutableArray<NSString*>* urls = [NSMutableArray array];
        for (const auto& a : args) {
            NSString* str = NSStringFromCef(a);
            if ([str hasPrefix:@"http://"] || [str hasPrefix:@"https://"] || [str hasPrefix:@"crack://"] || [str hasPrefix:@"file://"]) {
                [urls addObject:str];
            }
        }
        if (g_relaunchHandler) g_relaunchHandler(urls);
        return true;
    }

    void OnContextInitialized() override {
        CEF_REQUIRE_UI_THREAD();
        StartDetachedDownloadTransport();
        // Before any page loads: with mDNS off, the default policy would hand pages
        // the real local IP. Pages get the public address STUN reports and nothing else.
        ConfigureProfile(CefRequestContext::GetGlobalContext());
        g_contextInitialized = true;
        NSArray<CrackBrowser*>* pending = [g_pendingCreation copy];
        [g_pendingCreation removeAllObjects];
        for (CrackBrowser* b in pending) {
            [b createNow];
        }
    }

private:
    IMPLEMENT_REFCOUNTING(CrackApp);
};

// MARK: - Favicon download

class FaviconCallback : public CefDownloadImageCallback {
public:
    FaviconCallback(CrackBrowser* owner, NSUInteger document_generation, NSUInteger request_generation)
        : owner_(owner), document_generation_(document_generation), request_generation_(request_generation) {}

    void OnDownloadImageFinished(const CefString& image_url, int http_status_code,
                                 CefRefPtr<CefImage> image) override {
        CrackBrowser* owner = owner_;
        if (!owner || owner.faviconDocumentGeneration != document_generation_ ||
            owner.faviconRequestGeneration != request_generation_ || !image || image->IsEmpty()) return;
        int w = 0, h = 0;
        CefRefPtr<CefBinaryValue> png = image->GetAsPNG(2.0f, true, w, h);
        if (!png || png->GetSize() == 0) png = image->GetAsPNG(1.0f, true, w, h);
        if (!png || png->GetSize() == 0) return;
        size_t n = png->GetSize();
        std::vector<uint8_t> bytes(n);
        png->GetData(bytes.data(), n, 0);
        NSData* data = [NSData dataWithBytes:bytes.data() length:n];
        NSImage* img = [[NSImage alloc] initWithData:data];
        if (!img) return;
        [owner.delegate browser:owner didLoadFavicon:img forURL:NSStringFromCef(image_url)];
    }

private:
    __weak CrackBrowser* owner_;
    const NSUInteger document_generation_;
    const NSUInteger request_generation_;
    IMPLEMENT_REFCOUNTING(FaviconCallback);
};

// MARK: - DevTools client

// Diagnostic log for the DevTools life cycle: `defaults write com.mayjunejuly.crack devToolsLog -bool YES`,
// then read $TMPDIR/crack-devtools.log.
static void CrackDevToolsLog(NSString* fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void CrackDevToolsLog(NSString* fmt, ...) {
    static BOOL echo = getenv("CRACK_DEVTOOLS_LOG") != nullptr;
    static BOOL enabled = echo || [[NSUserDefaults standardUserDefaults] boolForKey:@"devToolsLog"];
    if (!enabled) return;
    va_list ap;
    va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (echo) NSLog(@"CrackDevTools: %@", s);
    NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"crack-devtools.log"];
    NSString* line = [NSString stringWithFormat:@"%.3f %@\n", [NSDate date].timeIntervalSince1970, s];
    FILE* f = fopen(path.fileSystemRepresentation, "a");
    if (f) { fputs(line.UTF8String, f); fclose(f); }
}

// Chrome's DevTools the way Arc (plain Chromium) shows it: the frontend runs with
// can_dock=true, draws the dock/page split and the device toolbar itself, and tells
// the embedder where the page goes (InspectorFrontendHost.setInspectedPageBounds).
// CEF opens Chrome-style DevTools as an undockable popup, so the popup is reloaded
// once with can_dock=true and the frontend's embedder calls are mirrored to the
// shell as console messages; the shell then lays the page window over the
// placeholder exactly like Chrome's BrowserView does.
static const char kCrackDevToolsHooks[] =
    "(function(){var h=window.InspectorFrontendHost;if(!h||h.__crack)return;h.__crack=1;"
    "function find(root,sel){var r=root.querySelector(sel);if(r)return r;var all=root.querySelectorAll('*');"
    "for(var i=0;i<all.length;i++){if(all[i].shadowRoot){var f=find(all[i].shadowRoot,sel);if(f)return f;}}return null;}"
    "function make(){var b=document.createElement('button');b.id='crack-close';b.title='Close DevTools';b.setAttribute('aria-label','Close DevTools');"
    "b.style.cssText='all:unset;box-sizing:border-box;cursor:pointer;width:26px;height:26px;margin:0 2px;display:inline-flex;align-items:center;justify-content:center;border-radius:4px;color:var(--icon-default,#9aa0a6)';"
    "b.innerHTML='<svg width=\"14\" height=\"14\" viewBox=\"0 0 14 14\"><path d=\"M2 2l10 10M12 2L2 12\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" fill=\"none\"/></svg>';"
    "b.onmouseenter=function(){b.style.background='var(--sys-color-state-hover-on-subtle,rgba(128,128,128,.25))';};"
    "b.onmouseleave=function(){b.style.background='';};b.onclick=function(){console.log('__crack_devtools_close');};return b;}"
    "var timer=null;"
    "function installClose(){if(timer)return;var n=0;timer=setInterval(function(){"
    "if(find(document,'#crack-close')){clearInterval(timer);timer=null;return;}"
    "var bar=find(document,'.tabbed-pane-right-toolbar');"
    "if(bar&&bar.parentNode){var b=make();b.style.alignSelf='center';b.style.margin='0 4px 0 2px';b.style.order='9999';bar.parentNode.appendChild(b);clearInterval(timer);timer=null;return;}"
    "if(++n>60){clearInterval(timer);timer=null;var f=make();f.style.position='fixed';f.style.top='1px';f.style.right='4px';f.style.zIndex='2147483647';document.body.appendChild(f);}},150);}"
    "function removeClose(){if(timer){clearInterval(timer);timer=null;}var b=find(document,'#crack-close');if(b)b.remove();}"
    "h.closeWindow=function(){console.log('__crack_devtools_close');};"
    "if(!/[?&]can_dock=/.test(location.search)){installClose();return;}"
    "var sent=false;"
    "h.setInspectedPageBounds=function(b){sent=true;try{console.log('__crack_devtools_bounds:'+JSON.stringify({x:b.x,y:b.y,width:b.width,height:b.height}));}catch(e){}};"
    // Chrome never hears about docking: the shell owns the layout. The frontend only
    // needs its acknowledgement (DockController waits for it before relayout). Docked, the
    // frontend shows its own close button; undocked, the window's title bar has one.
    "h.setIsDocked=function(d,cb){console.log('__crack_devtools_docked:'+(d?1:0));removeClose();"
    "if(cb)setTimeout(function(){cb();},0);};"
    // Docked frontends re-send the placeholder on resize; an undocked one stays silent.
    "window.dispatchEvent(new Event('resize'));"
    "requestAnimationFrame(function(){requestAnimationFrame(function(){setTimeout(function(){if(!sent)console.log('__crack_devtools_docked:0');},80);});});"
    "})();";

// CEF 156's bundled legacy.js exports InspectorView and its actual TabSelected
// event. Serialize requests: a slow earlier showPanel must not win over the
// newest click. A native request stays pending until this frontend confirms it.
static const char kCrackDevToolsPanelRoute[] = R"CRACKPANEL(
(async function(request) {
    const routing = window.__crackDevToolsPanelRoute ||= {id: -1, scheduled: -1, task: Promise.resolve()};
    if (request.id < routing.id || (request.id === routing.id && routing.scheduled === request.id)) return;
    routing.id = request.id;
    routing.scheduled = request.id;
    const apply = async () => {
        if (routing.id !== request.id) return;
        const UI = await import(new URL('./ui/legacy/legacy.js', location.href));
        if (routing.id !== request.id) return;
        let view = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance();
        if (!view) {
            // MainImpl calls the embedder's loadCompleted after presenting UI.
            // Do not create InspectorView prematurely while its settings load.
            const host = window.InspectorFrontendHost;
            if (!host || typeof host.loadCompleted !== 'function') throw new Error('frontend host unavailable');
            console.log('__crack_devtools_waiting:' + request.id);
            await new Promise(resolve => {
                const complete = host.loadCompleted;
                host.loadCompleted = function(...args) {
                    try { return complete.apply(this, args); } finally { resolve(); }
                };
            });
            if (routing.id !== request.id) return;
            view = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance();
            if (!view) throw new Error('InspectorView absent after loadCompleted');
        }
        const report = () => console.log('__crack_devtools_panel:' + (view.tabbedPane.selectedTabId || ''));
        if (window.__crackDevToolsObservedView !== view) {
            window.__crackDevToolsObservedView = view;
            view.tabbedPane.addEventListener('TabSelected', report);
        }
        if (request.panel) await view.showPanel(request.panel);
        if (routing.id !== request.id) return;
        const selected = view.tabbedPane.selectedTabId || '';
        if (request.panel && selected !== request.panel) throw new Error('requested ' + request.panel + ', selected ' + selected);
        if (request.inspect) window.InspectorFrontendAPI.enterInspectElementMode();
        report();
        console.log('__crack_devtools_applied:' + JSON.stringify({id: request.id, panel: selected, inspect: request.inspect}));
    };
    routing.task = routing.task.catch(() => {}).then(apply).catch(error => {
        if (routing.id === request.id) routing.scheduled = -1;
        console.error('__crack_devtools_frontend:' + JSON.stringify({id: request.id, error: String(error)}));
    });
    await routing.task;
})
)CRACKPANEL";

class DevToolsClient : public CefClient, public CefLifeSpanHandler, public CefLoadHandler, public CefDisplayHandler,
                       public CefRequestHandler {
public:
    DevToolsClient(NSRect frame, CrackBrowser* owner, NSView* host) : frame_(frame), owner_(owner), host_(host) {}
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool user_gesture, bool is_redirect) override {
        if (frame->IsMain()) CrackDevToolsLog(@"OnBeforeBrowse %s", request->GetURL().ToString().c_str());
        return false;
    }
    // The frontend's own helper pages (device_mode_emulation_frame.html when undocked)
    // would become stray CEF windows; Chrome never shows them either.
    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                       const CefString& target_url, const CefString& target_frame_name,
                       WindowOpenDisposition target_disposition, bool user_gesture,
                       const CefPopupFeatures& popupFeatures, CefWindowInfo& windowInfo,
                       CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
                       CefRefPtr<CefDictionaryValue>& extra_info, bool* no_javascript_access) override {
        std::string url = target_url.ToString();
        CrackDevToolsLog(@"DevTools popup %s", url.c_str());
        if (url.rfind("devtools://", 0) == 0 || url.empty() || url == "about:blank") return true;
        if (CrackBrowser* o = owner_) [o.delegate browser:o requestsNewTabWithURL:[NSString stringWithUTF8String:url.c_str()] inBackground:NO];
        return true;
    }
    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType transition_type) override {
        if (frame->IsMain()) CrackDevToolsLog(@"OnLoadStart %s", frame->GetURL().ToString().c_str());
    }
    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int httpStatusCode) override {
        if (!frame->IsMain()) return;
        CrackDevToolsLog(@"OnLoadEnd browser=%d loading=%d %s", browser->GetIdentifier(), browser->IsLoading(), frame->GetURL().ToString().c_str());
        if (host_) Prepare(browser, frame);
    }
    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack, bool canGoForward) override {
        CrackDevToolsLog(@"OnLoadingStateChange browser=%d loading=%d", browser->GetIdentifier(), isLoading);
        // OnLoadEnd is per-frame and precedes this browser-wide completion.
        // IsLoading may still be true in OnLoadEnd (cef_load_handler.h).
        if (isLoading) return;
        CefRefPtr<CefFrame> frame = browser->GetMainFrame();
        if (!frame || (host_ && !Prepare(browser, frame))) return;
        if (CrackBrowser* o = owner_) [o devToolsFrontendLoaded];
    }

    // Docked mode: make a Chrome-style frontend dockable (one reload), then hook it.
    // Alloy frontends (can_dock=false, no close button) only get the close button.
    bool Prepare(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
        std::string url = frame->GetURL().ToString();
        if (url.rfind("devtools://", 0) != 0) return false;
        // Only the main frontend; helper pages it opens (device_mode_emulation_frame.html
        // when undocked) must not report dock state or page bounds.
        if (url.find("/devtools_app.html") == std::string::npos && url.find("/inspector.html") == std::string::npos) return false;
        if (browser->GetHost()->HasView() && url.find("can_dock=") == std::string::npos) {
            if (!reloaded_) {
                reloaded_ = true;
                std::string docked = url + (url.find('?') == std::string::npos ? "?" : "&") + "can_dock=true";
                CrackDevToolsLog(@"reloading as dockable: %s", docked.c_str());
                frame->LoadURL(docked);
            }
            // A late completion for the original document must not acknowledge
            // the pending panel before the dockable document has loaded.
            return false;
        }
        frame->ExecuteJavaScript(kCrackDevToolsHooks, frame->GetURL(), 0);
        return true;
    }

    bool OnConsoleMessage(CefRefPtr<CefBrowser> browser, cef_log_severity_t level, const CefString& message,
                          const CefString& source, int line) override {
        static const std::string kClose = "__crack_devtools_close";
        static const std::string kBounds = "__crack_devtools_bounds:";
        static const std::string kDocked = "__crack_devtools_docked:";
        std::string m = message.ToString();
        static const std::string kPanel = "__crack_devtools_panel:";
        if (m.rfind(kPanel, 0) == 0) {
            if (CrackBrowser* o = owner_) [o devToolsPanelChanged:NSStringFromCef(m.substr(kPanel.size())) browser:browser];
            return true;
        }
        static const std::string kApplied = "__crack_devtools_applied:";
        if (m.rfind(kApplied, 0) == 0) {
            NSData* data = [NSStringFromCef(m.substr(kApplied.size())) dataUsingEncoding:NSUTF8StringEncoding];
            id state = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([state isKindOfClass:[NSDictionary class]]) {
                if (CrackBrowser* o = owner_) [o devToolsRequestApplied:state browser:browser];
            }
            return true;
        }
        if (m.rfind("__crack_devtools_frontend:", 0) == 0 || m.rfind("__crack_devtools_waiting:", 0) == 0) {
            CrackDevToolsLog(@"browser=%d %s", browser->GetIdentifier(), m.c_str());
            return true;
        }
        if (m == kClose) {
            if (CrackBrowser* o = owner_) [o closeDevTools];
            return true;
        }
        if (m.rfind(kBounds, 0) == 0) {
            NSData* data = [[NSString stringWithUTF8String:m.c_str() + kBounds.size()] dataUsingEncoding:NSUTF8StringEncoding];
            id d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([d isKindOfClass:[NSDictionary class]]) {
                NSRect r = NSMakeRect([d[@"x"] doubleValue], [d[@"y"] doubleValue], [d[@"width"] doubleValue], [d[@"height"] doubleValue]);
                CrackDevToolsLog(@"bounds %@", NSStringFromRect(r));
                if (CrackBrowser* o = owner_) [o.delegate browser:o devToolsPageBounds:r];
            }
            return true;
        }
        if (m.rfind("__crack_dbg:", 0) == 0) { CrackDevToolsLog(@"%s", m.c_str()); return true; }
        if (m.rfind(kDocked, 0) == 0) {
            BOOL docked = m.size() > kDocked.size() && m[kDocked.size()] == '1';
            CrackDevToolsLog(@"docked=%d", docked);
            if (CrackBrowser* o = owner_) [o.delegate browser:o devToolsDocked:docked];
            return true;
        }
        return false;
    }
    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        g_liveBrowsers++;
        if (CrackBrowser* o = owner_) [o devToolsBrowserCreated:browser];
        NSView* view = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
        if (host_) {
            if (browser->GetHost()->HasView()) {
                // Chrome-style (Views) DevTools: CrackDevToolsWindowDelegate reports the
                // window once it exists. The frontend may already be loaded by now.
                CefRefPtr<CefFrame> main = browser->GetMainFrame();
                CrackDevToolsLog(@"OnAfterCreated (Views) url=%s loading=%d", main ? main->GetURL().ToString().c_str() : "",
                               browser->IsLoading());
                if (main && !browser->IsLoading() && Prepare(browser, main)) {
                    if (CrackBrowser* o = owner_) [o devToolsFrontendLoaded];
                }
                return;
            }
            // Alloy: CEF owns a hidden window; the shell attaches it as a child window
            // over the dock area. (A child *browser* for DevTools trips a CHECK in CEF
            // 154, and re-parenting the view is unsafe because CEF closes `view.window`
            // when DevTools closes.)
            if (CrackBrowser* o = owner_) [o.delegate browser:o didCreateDevToolsView:view];
            return;
        }
        // CEF sizes its own DevTools window with a default; put it where we want it.
        NSWindow* w = view.window;
        if (w && frame_.size.width > 0) {
            [w setFrame:frame_ display:YES];
            [w makeKeyAndOrderFront:nil];
        }
    }
    bool DoClose(CefRefPtr<CefBrowser> browser) override { return false; }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        g_liveBrowsers--;
        CrackDevToolsLog(@"OnBeforeClose");
        if (CrackBrowser* o = owner_) { [o devToolsBrowserClosed]; [o.delegate browserDidCloseDevTools:o]; }
        if (g_quitting && g_liveBrowsers <= 0) CrackQuitMessageLoop();
    }
private:
    NSRect frame_;
    __weak CrackBrowser* owner_;
    NSView* host_;
    bool reloaded_ = false;
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

// "rgb(r, g, b)" / "rgba(r, g, b, a)" from getComputedStyle as "#RRGGBB"; "" when
// unparsable or mostly transparent.
static NSString* HexFromCSSColor(const std::string& css) {
    int r = 0, g = 0, b = 0; float a = 1;
    if (sscanf(css.c_str(), "rgba(%d, %d, %d, %f)", &r, &g, &b, &a) == 4 || sscanf(css.c_str(), "rgb(%d, %d, %d)", &r, &g, &b) == 3) {
        if (a > 0.5f) return [NSString stringWithFormat:@"#%02X%02X%02X", r, g, b];
    }
    return @"";
}

// What the page paints behind its content: the root's background, else the body's
// (CSS propagates it to the canvas), else the canvas colour of the page's color
// scheme. Answers through OnConsoleMessage ("__crack_bg:"); installed once per
// document, re-run on load, after late stylesheets and when the OS appearance flips.
static const char kBackgroundProbe[] =
    "(function(){if(!window.__crackBg){window.__crackBg=function(){try{"
    "var bg=function(e){var c=e?getComputedStyle(e).backgroundColor:'';return c&&c!=='transparent'&&c!=='rgba(0, 0, 0, 0)'?c:'';};"
    "var c=bg(document.documentElement)||bg(document.body);"
    "if(!c){var d=document.createElement('div');d.style.color='Canvas';document.documentElement.appendChild(d);c=getComputedStyle(d).color;d.remove();}"
    "console.log('__crack_bg:'+c);}catch(e){}};"
    "matchMedia('(prefers-color-scheme: dark)').addEventListener('change',function(){setTimeout(window.__crackBg,50);});"
    "setTimeout(window.__crackBg,1500);}"
    "window.__crackBg();})();";

// Reports the Pointer Lock API taking or releasing the pointer in a document, through
// OnConsoleMessage ("__crack_pointer_lock:"). Installed once per document, in every frame.
static const char kPointerLockProbe[] =
    "(function(){if(window.__crackPointerLock)return;window.__crackPointerLock=true;"
    "document.addEventListener('pointerlockchange',function(){"
    "console.log('__crack_pointer_lock:'+(document.pointerLockElement?'1':'0'));});})();";

// MARK: - External app links

// Lets links with a scheme Chromium can't load (macappstore:, mailto:, zoommtg:,
// slack:, …) reach the app registered for it. CEF only asks a resource request handler,
// so without this every such link failed with ERR_UNKNOWN_URL_SCHEME. Allowing it hands
// the link to Chrome's ExternalProtocolHandler, which blocks dangerous schemes and asks
// "Open <app>?" with "Always allow" like Chrome and Arc.
class CrackExternalProtocolHandler : public CefResourceRequestHandler {
public:
    void OnProtocolExecution(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                             bool& allow_os_execution) override {
        // crack:// is Crack's own scripting scheme; a page must not drive it.
        std::string url = request->GetURL().ToString();
        allow_os_execution = url.compare(0, 6, "crack:") != 0;
    }

private:
    IMPLEMENT_REFCOUNTING(CrackExternalProtocolHandler);
};

// Public CEF auth callbacks arrive on IO. Keep continuation/cancellation on
// that same sequence; the request object never stores or logs credentials.
class CrackHTTPAuthResponseTask final : public CefTask {
public:
    CrackHTTPAuthResponseTask(CefRefPtr<CefAuthCallback> callback, bool submitted,
                              CefString username, CefString password)
        : callback_(callback), submitted_(submitted), username_(username), password_(password) {}
    void Execute() override {
        CEF_REQUIRE_IO_THREAD();
        CefRefPtr<CefAuthCallback> callback = callback_;
        callback_ = nullptr;
        if (!callback) return;
        if (submitted_) callback->Continue(username_, password_);
        else callback->Cancel();
    }
private:
    CefRefPtr<CefAuthCallback> callback_;
    bool submitted_;
    CefString username_, password_;
    IMPLEMENT_REFCOUNTING(CrackHTTPAuthResponseTask);
};

static void PostHTTPAuthResponse(CefRefPtr<CefAuthCallback> callback, bool submitted,
                                 NSString* username, NSString* password) {
    auto task = new CrackHTTPAuthResponseTask(callback, submitted,
        submitted ? CefStringFromNS(username ?: @"") : CefString(),
        submitted ? CefStringFromNS(password ?: @"") : CefString());
    if (!CefPostTask(TID_IO, task)) {
        // Shutdown cannot become consent. The pinned public callback also
        // marshals Cancel to its owning sequence if this post is rejected.
        callback->Cancel();
    }
}

// MARK: - Browser client

class CrackClient : public CefClient,
                  public CefLifeSpanHandler,
                  public CefLoadHandler,
                  public CefDisplayHandler,
                  public CefRequestHandler,
                  public CefContextMenuHandler,
                  public CefKeyboardHandler,
                  public CefDownloadHandler,
                  public CefFocusHandler,
                  public CefFrameHandler,
                  public CefPermissionHandler,
                  public CefJSDialogHandler,
                  public CefFindHandler {
public:
    CrackBrowser* owner() { return owner_; }
    explicit CrackClient(CrackBrowser* owner) : owner_(owner) { CrackClientRegistry().insert(static_cast<const void*>(static_cast<CefClient*>(this))); }
    ~CrackClient() override { CrackClientRegistry().erase(static_cast<const void*>(static_cast<CefClient*>(this))); }
    void BeginOwnerNavigation(const std::string& url) {
        // FrameHost LoadURLWithExtras constructs GURL before OnBeforeBrowse.
        // CefParseURL exposes that same canonical spec, including a host's
        // implicit slash and escaped path characters, without app heuristics.
        CefURLParts parts;
        const std::string canonical = CefParseURL(CefString(url), parts)
            ? CefString(&parts.spec).ToString() : url;
        owner_navigation_.BeginURL(canonical);
    }
    void BeginOwnerHistoryNavigation() { owner_navigation_.BeginHistory(); }
    // Arc publishes NavigationStateChanged(INVALIDATE_TYPE_URL)'s visible URL,
    // independently of commit. Query Chromium's actual visible entry so a
    // renderer's hidden pending request or a redirect cannot invent a value.
    void SynchronizeVisibleURL(CefRefPtr<CefBrowser> browser) {
        if (!CefCurrentlyOn(TID_UI)) {
            PostVisibleURLSample(this, browser);
            return;
        }
        CrackBrowser* o = owner_;
        if (!o || o.isClosed || !browser) return;
        auto owned = [o cefBrowser];
        if (!owned || !browser->IsSame(owned)) return;
        auto entry = browser->GetHost()->GetVisibleNavigationEntry();
        NSString* value = entry ? NSStringFromCef(entry->GetDisplayURL()) : nil;
        if (!value.length) value = nil;
        if (has_visible_url_sample_ &&
            ((!o.visibleURL && !value) || [o.visibleURL isEqualToString:value])) return;
        has_visible_url_sample_ = true;
        o.visibleURL = value;
        if ([o.delegate respondsToSelector:@selector(browser:didChangeVisibleURL:)])
            [o.delegate browser:o didChangeVisibleURL:value];
    }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
    CefRefPtr<CefFrameHandler> GetFrameHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

    // Crack transport for Arc's ExecuteEditCommand(command, handledCallback).
    // The stock engine ignores the probe, so it retains normal Cocoa editing.
    // There is no timeout, focus heuristic, or DOM-based fallback.
    void ProbeNativeEdit(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
        if (!browser || !frame || !frame->IsValid()) return;
        const std::string frame_id = frame->GetIdentifier().ToString();
        if (native_edit_epochs_.count(frame_id)) return;
        for (const auto& probe : native_edit_probes_) if (probe.second == frame_id) return;
        native_edit_generations_[frame_id] = ++native_edit_next_generation_;
        const std::string nonce = NSUUID.UUID.UUIDString.UTF8String;
        native_edit_probes_[nonce] = frame_id;
        auto message = CefProcessMessage::Create("Crack.NativeEdit.Probe.v1");
        auto args = message->GetArgumentList();
        args->SetInt(0, 1); args->SetString(1, nonce);
        args->SetInt(2, browser->GetIdentifier()); args->SetString(3, frame_id);
        frame->SendProcessMessage(PID_RENDERER, message);
    }

    bool PerformNativeEdit(CefRefPtr<CefBrowser> browser, NSString* command, void (^completion)(BOOL)) {
        if (!browser || (![@"Undo" isEqualToString:command] && ![@"Redo" isEqualToString:command])) return false;
        auto frame = browser->GetFocusedFrame();
        if (!frame || !frame->IsValid()) return false;
        const std::string frame_id = frame->GetIdentifier().ToString();
        auto epoch = native_edit_epochs_.find(frame_id);
        if (epoch == native_edit_epochs_.end()) { ProbeNativeEdit(browser, frame); return false; }
        const std::string nonce = NSUUID.UUID.UUIDString.UTF8String;
        const std::string native_command = command.UTF8String;
        native_edit_requests_[nonce] = {frame_id, epoch->second, native_command,
                                       native_edit_generations_.at(frame_id), [completion copy]};
        auto message = CefProcessMessage::Create("Crack.NativeEdit.Execute.v1");
        auto args = message->GetArgumentList();
        args->SetInt(0, 1); args->SetString(1, nonce);
        args->SetInt(2, browser->GetIdentifier()); args->SetString(3, frame_id);
        args->SetString(4, epoch->second); args->SetString(5, native_command);
        frame->SendProcessMessage(PID_RENDERER, message);
        return true;
    }

    // Asks the focused frame whether native Undo/Redo would be handled now
    // (Crack.NativeEdit.State.v1). Only the reply to the latest query counts;
    // an engine without the query never replies, so the state stays unknown.
    void QueryNativeEditState(CefRefPtr<CefBrowser> browser) {
        if (!browser) return;
        auto frame = browser->GetFocusedFrame();
        if (!frame || !frame->IsValid()) return;
        const std::string frame_id = frame->GetIdentifier().ToString();
        auto epoch = native_edit_epochs_.find(frame_id);
        if (epoch == native_edit_epochs_.end()) { ProbeNativeEdit(browser, frame); return; }
        const std::string nonce = NSUUID.UUID.UUIDString.UTF8String;
        native_edit_state_.Begin(nonce, frame_id, epoch->second, native_edit_generations_.at(frame_id),
                                 g_webUndoEventSequence);
        auto message = CefProcessMessage::Create("Crack.NativeEdit.State.v1");
        auto args = message->GetArgumentList();
        args->SetInt(0, 1); args->SetString(1, nonce);
        args->SetInt(2, browser->GetIdentifier()); args->SetString(3, frame_id);
        args->SetString(4, epoch->second);
        frame->SendProcessMessage(PID_RENDERER, message);
    }

    bool NativeEditStateInFlight() const { return native_edit_state_.InFlight(g_webUndoEventSequence); }

    // The answer for the frame that native Undo/Redo would go to now, if it
    // is still current.
    CrackWebUndoState NativeEditState(CefRefPtr<CefBrowser> browser) const {
        auto frame = browser ? browser->GetFocusedFrame() : nullptr;
        if (!frame || !frame->IsValid()) return CrackWebUndoStateUnknown;
        const std::string frame_id = frame->GetIdentifier().ToString();
        auto epoch = native_edit_epochs_.find(frame_id);
        auto generation = native_edit_generations_.find(frame_id);
        if (epoch == native_edit_epochs_.end() || generation == native_edit_generations_.end())
            return CrackWebUndoStateUnknown;
        const auto state = native_edit_state_.Lookup(frame_id, epoch->second, generation->second,
                                                     g_webUndoEventSequence);
        return {state.known, state.can_undo, state.can_redo};
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                  CefProcessId source, CefRefPtr<CefProcessMessage> message) override {
        const std::string name = message->GetName().ToString();
        if (name != "Crack.NativeEdit.Capabilities.v1" && name != "Crack.NativeEdit.Result.v1" &&
            name != "Crack.NativeEdit.Unavailable.v1" && name != "Crack.NativeEdit.StateResult.v1") return false;
        if (source != PID_RENDERER || !browser || !frame || !frame->IsValid()) return true;
        auto args = message->GetArgumentList();
        if (args->GetSize() < 5 || args->GetType(0) != VTYPE_INT || args->GetInt(0) != 1 ||
            args->GetType(1) != VTYPE_STRING || args->GetType(2) != VTYPE_INT ||
            args->GetType(3) != VTYPE_STRING || args->GetType(4) != VTYPE_STRING ||
            args->GetInt(2) != browser->GetIdentifier() ||
            args->GetString(3) != frame->GetIdentifier()) return true;
        const std::string nonce = args->GetString(1).ToString();
        const std::string frame_id = args->GetString(3).ToString();
        const std::string epoch = args->GetString(4).ToString();
        if (name == "Crack.NativeEdit.StateResult.v1") {
            auto current = native_edit_epochs_.find(frame_id);
            auto generation = native_edit_generations_.find(frame_id);
            if (args->GetSize() != 7 || args->GetType(5) != VTYPE_BOOL || args->GetType(6) != VTYPE_BOOL ||
                current == native_edit_epochs_.end() || generation == native_edit_generations_.end() ||
                !native_edit_state_.Accept(nonce, frame_id, epoch, current->second, generation->second,
                                           args->GetBool(5), args->GetBool(6))) return true;
            // An open menu is revalidated outside CEF's callback stack.
            dispatch_async(dispatch_get_main_queue(), ^{ CrackWebUndoStateDidChange(); });
            return true;
        }
        if (name == "Crack.NativeEdit.Unavailable.v1" && args->GetSize() == 6 &&
            args->GetType(5) == VTYPE_STRING && args->GetString(5) == "State") {
            if (auto asked = native_edit_state_.Unavailable(nonce); asked && *asked == frame_id) {
                InvalidateNativeEdit(frame_id);
                ProbeNativeEdit(browser, frame);
            }
            return true;
        }
        auto probe = native_edit_probes_.find(nonce);
        if (probe != native_edit_probes_.end() && probe->second == frame_id && args->GetSize() == 5) {
            if (name == "Crack.NativeEdit.Capabilities.v1" && !epoch.empty()) native_edit_epochs_[frame_id] = epoch;
            native_edit_probes_.erase(probe);
            // A new document in the focused frame: ask about its Undo/Redo.
            auto focused = browser->GetFocusedFrame();
            if (native_edit_epochs_.count(frame_id) && focused && focused->GetIdentifier() == frame->GetIdentifier())
                QueryNativeEditState(browser);
            return true;
        }
        auto pending = native_edit_requests_.find(nonce);
        if (pending == native_edit_requests_.end() || pending->second.frame != frame_id ||
            pending->second.epoch != epoch || args->GetSize() < 6 || args->GetType(5) != VTYPE_STRING ||
            pending->second.command != args->GetString(5).ToString()) return true;
        if (name == "Crack.NativeEdit.Unavailable.v1" && args->GetSize() == 6) {
            InvalidateNativeEdit(frame_id);
            ProbeNativeEdit(browser, frame);
            return true;
        }
        if (name != "Crack.NativeEdit.Result.v1" || args->GetSize() != 7 || args->GetType(6) != VTYPE_BOOL) return true;
        void (^completion)(BOOL) = pending->second.completion;
        const uint64_t generation = pending->second.generation;
        const BOOL handled = args->GetBool(6);
        native_edit_requests_.erase(pending); // exactly once, before app code can re-enter
        // The page's undo history changed if it handled the command.
        QueryNativeEditState(browser);
        // Leaving CEF's callback stack is necessary when application Undo
        // destroys a pane/browser. Validate the original frame again on delivery.
        __weak CrackBrowser* weak_owner = owner_;
        dispatch_async(dispatch_get_main_queue(), ^{
            CrackBrowser* owner = weak_owner;
            if (!owner || owner.isClosed || !frame->IsValid()) return;
            CrackClient* client = AsCrackClient([owner cefClient].get());
            if (!client) return;
            auto current = client->native_edit_epochs_.find(frame_id);
            auto current_generation = client->native_edit_generations_.find(frame_id);
            if (current != client->native_edit_epochs_.end() && current->second == epoch &&
                current_generation != client->native_edit_generations_.end() && current_generation->second == generation)
                completion(handled);
        });
        return true;
    }

    void InvalidateNativeEdit(const std::string& frame_id) {
        native_edit_state_.Invalidate(frame_id);
        native_edit_epochs_.erase(frame_id);
        native_edit_generations_.erase(frame_id);
        for (auto i = native_edit_probes_.begin(); i != native_edit_probes_.end();)
            i = i->second == frame_id ? native_edit_probes_.erase(i) : std::next(i);
        for (auto i = native_edit_requests_.begin(); i != native_edit_requests_.end();)
            i = i->second.frame == frame_id ? native_edit_requests_.erase(i) : std::next(i);
    }

    // Native HTTP authentication (public CEF, separate from JS/beforeunload).
    bool GetAuthCredentials(CefRefPtr<CefBrowser> browser, const CefString& origin_url,
                            bool isProxy, const CefString& host, int port,
                            const CefString& realm, const CefString& scheme,
                            CefRefPtr<CefAuthCallback> callback) override {
        CEF_REQUIRE_IO_THREAD();
        const uint64_t generation = http_auth_generation_.load();
        NSString* origin = NSStringFromCef(origin_url);
        NSString* challengeHost = NSStringFromCef(host);
        NSString* challengeRealm = NSStringFromCef(realm);
        NSString* challengeScheme = NSStringFromCef(scheme);
        CefRefPtr<CrackClient> client = this;
        dispatch_async(dispatch_get_main_queue(), ^{
            client->BeginHTTPAuthentication(browser, origin, challengeHost, port,
                challengeRealm, challengeScheme, isProxy, callback, generation);
        });
        return true;
    }

    void BeginHTTPAuthentication(CefRefPtr<CefBrowser> browser, NSString* origin,
                                  NSString* host, int port, NSString* realm,
                                  NSString* scheme, bool isProxy,
                                  CefRefPtr<CefAuthCallback> callback, uint64_t generation) {
        CEF_REQUIRE_UI_THREAD();
        CrackBrowser* owner = owner_;
        auto owned = owner ? [owner cefBrowser] : nullptr;
        if (!owner || owner.isClosed || owner.closeRequested || !browser || !owned || !browser->IsSame(owned) ||
            generation != http_auth_generation_.load()) {
            PostHTTPAuthResponse(callback, false, nil, nil);
            return;
        }
        // A source has one active login model, matching Arc's pending login slot.
        // Old ownership is removed before any native cancellation.
        // Replacing a login slot does not change the navigation/source epoch.
        // Two IO challenges queued in the same epoch must let the newer one
        // replace the older request, rather than treating it as stale.
        ResetHTTPAuthentication(false);
        if (owner.isClosed || owner.closeRequested || owner_ != owner || generation != http_auth_generation_.load()) {
            PostHTTPAuthResponse(callback, false, nil, nil);
            return;
        }
        const uint64_t request_id = ++next_http_auth_id_;
        CefRefPtr<CrackClient> client = this;
        CrackHTTPAuthenticationRequest* request = [CrackHTTPAuthenticationRequest
            requestWithOriginURL:origin host:host port:port realm:realm
            authenticationScheme:scheme isProxy:isProxy
            completion:^(BOOL submitted, NSString* username, NSString* password) {
                client->FinishHTTPAuthentication(request_id, submitted, username, password);
            }];
        if (!request) { PostHTTPAuthResponse(callback, false, nil, nil); return; }
        http_auth_requests_.emplace(request_id,
            HTTPAuthenticationPending{callback, request, generation});
        [owner queryHTTPAuthenticationTrustForOrigin:origin completion:^(NSNumber* trust) {
            client->DeliverHTTPAuthentication(request_id, trust);
        }];
    }

    void DeliverHTTPAuthentication(uint64_t request_id, NSNumber* trust) {
        CEF_REQUIRE_UI_THREAD();
        auto found = http_auth_requests_.find(request_id);
        if (found == http_auth_requests_.end()) return;
        CrackHTTPAuthenticationRequest* request = found->second.request;
        CrackBrowser* owner = owner_;
        if (!owner || owner.isClosed || owner.closeRequested || found->second.generation != http_auth_generation_.load() ||
            !trust || ![request resolvePotentialTrust:trust.boolValue]) {
            [request cancel];
            return;
        }
        if ([owner.delegate respondsToSelector:@selector(browser:requestsHTTPAuthentication:)])
            [owner.delegate browser:owner requestsHTTPAuthentication:request];
        else [request cancel];
    }

    void FinishHTTPAuthentication(uint64_t request_id, bool submitted,
                                   NSString* username, NSString* password) {
        CEF_REQUIRE_UI_THREAD();
        auto found = http_auth_requests_.find(request_id);
        if (found == http_auth_requests_.end()) return;
        HTTPAuthenticationPending pending = std::move(found->second);
        http_auth_requests_.erase(found);
        CrackBrowser* owner = owner_;
        const bool accepted = submitted && owner && !owner.isClosed && !owner.closeRequested &&
            pending.generation == http_auth_generation_.load();
        PostHTTPAuthResponse(pending.callback, accepted,
                              accepted ? username : nil, accepted ? password : nil);
    }

    void ResetHTTPAuthentication(bool advance_source_epoch = true) {
        CEF_REQUIRE_UI_THREAD();
        if (advance_source_epoch) http_auth_generation_.fetch_add(1);
        auto pending = std::move(http_auth_requests_);
        http_auth_requests_.clear();
        for (auto& entry : pending) [entry.second.request invalidate];
        CrackBrowser* owner = owner_;
        if (owner && [owner.delegate respondsToSelector:@selector(browserWillResetHTTPAuthentication:)])
            [owner.delegate browserWillResetHTTPAuthentication:owner];
        for (auto& entry : pending)
            PostHTTPAuthResponse(entry.second.callback, false, nil, nil);
    }

    int32_t JavaScriptPopupsDisplayedCount() const { return js_popups_displayed_count_; }
    bool IsBlockingJavaScriptPopups() const { return js_popups_blocked_; }
    void SetBlockingJavaScriptPopups(bool blocked) { js_popups_blocked_ = blocked; }

    bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString& origin_url,
                    JSDialogType dialog_type, const CefString& message_text,
                    const CefString& default_prompt_text, CefRefPtr<CefJSDialogCallback> callback,
                    bool& suppress_message) override {
        CEF_REQUIRE_UI_THREAD();
        suppress_message = false;
        CrackBrowser* owner = owner_;
        if (!owner || owner.isClosed || owner.closeRequested || !browser ||
            !browser->IsSame([owner cefBrowser])) {
            callback->Continue(false, CefString());
            return true;
        }
        CrackJavaScriptDialogKind kind;
        switch (dialog_type) {
            case JSDIALOGTYPE_ALERT: kind = CrackJavaScriptDialogKindAlert; break;
            case JSDIALOGTYPE_CONFIRM: kind = CrackJavaScriptDialogKindConfirm; break;
            case JSDIALOGTYPE_PROMPT: kind = CrackJavaScriptDialogKindPrompt; break;
            default: callback->Continue(false, CefString()); return true;
        }
        const uint64_t request_id = ++next_js_dialog_id_;
        js_dialog_requests_[request_id] = {callback, browser};
        CefRefPtr<CrackClient> client = this;
        if (js_popups_blocked_) {
            // Arc posts each suppressed request's original completion: alert
            // void, confirm false, prompt nullopt. CEF's asynchronous callback
            // represents the latter two with false and empty input. Do not set
            // suppress_message: public CEF forbids it when handled is true.
            dispatch_async(dispatch_get_main_queue(), ^{
                client->FinishJavaScriptDialog(request_id, false, nil);
            });
            return true;
        }
        // Arc increments before the UI delegate samples count > 5, so the
        // sixth request is the first eligible checkbox. Preserve its int32
        // representation without introducing signed C++ overflow.
        js_popups_displayed_count_ = static_cast<int32_t>(
            static_cast<uint32_t>(js_popups_displayed_count_) + 1u);
        if (![owner.delegate respondsToSelector:
                @selector(browser:requestsJavaScriptDialog:origin:message:defaultText:completion:)]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                client->FinishJavaScriptDialog(request_id, false, nil);
            });
            return true;
        }
        [owner.delegate browser:owner requestsJavaScriptDialog:kind origin:NSStringFromCef(origin_url)
                       message:NSStringFromCef(message_text) defaultText:NSStringFromCef(default_prompt_text)
                    completion:^(BOOL confirmed, NSString* text) {
            client->FinishJavaScriptDialog(request_id, confirmed, text);
        }];
        return true;
    }

    void FinishJavaScriptDialog(uint64_t request_id, bool confirmed, NSString* text) {
        CEF_REQUIRE_UI_THREAD();
        auto found = js_dialog_requests_.find(request_id);
        if (found == js_dialog_requests_.end()) return;
        auto pending = found->second;
        js_dialog_requests_.erase(found); // consume before reentrant application/engine code
        CrackBrowser* owner = owner_;
        const bool accepted = confirmed && owner && !owner.isClosed && !owner.closeRequested &&
            pending.browser && pending.browser->IsSame([owner cefBrowser]);
        pending.callback->Continue(accepted, accepted ? CefStringFromNS(text ?: @"") : CefString());
    }

    // `leaving` is a forced close: it does not ask, so a beforeunload request
    // it overtakes is answered with leave. Staying would cancel the close.
    void ResetJavaScriptDialogs(bool leaving = false) {
        CEF_REQUIRE_UI_THREAD();
        auto pending = std::move(js_dialog_requests_);
        js_dialog_requests_.clear();
        CrackBrowser* owner = owner_;
        if (owner && [owner.delegate respondsToSelector:@selector(browserWillResetJavaScriptDialogs:)])
            [owner.delegate browserWillResetJavaScriptDialogs:owner];
        for (auto& request : pending)
            request.second.callback->Continue(leaving && request.second.before_unload, CefString());
    }

    void OnResetDialogState(CefRefPtr<CefBrowser> browser) override { ResetJavaScriptDialogs(); }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message_text,
                              bool is_reload, CefRefPtr<CefJSDialogCallback> callback) override {
        CEF_REQUIRE_UI_THREAD();
        CrackBrowser* o = owner_;
        // A forced close does not ask: the page leaves. Chromium runs
        // beforeunload for it all the same, and staying would cancel the
        // close and keep a browser nothing shows or closes any more.
        if (g_quitting || (o && (o.isClosed || o.closeRequested))) {
            callback->Continue(true, CefString());
            return true;
        }
        SynchronizeVisibleURL(browser);
        // Before a quit every page is asked through its owner, whatever the
        // owner handles otherwise. A page nobody can ask for agrees: the
        // engine's own dialog would open in a window that is not shown.
        const bool quitting = CrackTerminationIsAsking();
        if (!o || ![o.delegate respondsToSelector:@selector(browser:requestsBeforeUnloadConfirmation:completion:)]) {
            if (!quitting) return false;
            callback->Continue(true, CefString());
            return true;
        }
        if (!quitting && [o.delegate respondsToSelector:@selector(browserShouldHandleBeforeUnloadConfirmation:)] &&
            ![o.delegate browserShouldHandleBeforeUnloadConfirmation:o]) return false;
        const uint64_t request_id = ++next_js_dialog_id_;
        js_dialog_requests_[request_id] = {callback, browser, true};
        CefRefPtr<CrackClient> client = this;
        [o.delegate browser:o requestsBeforeUnloadConfirmation:is_reload completion:^(BOOL leave) {
            client->FinishJavaScriptDialog(request_id, leave, nil);
            client->SynchronizeVisibleURL(browser);
        }];
        return true;
    }

    // Life span -----------------------------------------------------------

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        g_liveBrowsers++;
        CrackBrowser* o = owner_;
        CrackInputTraceEvent(@"cef.OnAfterCreated", o.hostWindow,
                          @{@"browserID": @(browser->GetIdentifier()), @"owner": CrackInputTraceIdentity(o)});
        // Creation is asynchronous. A transient Peek can have been dismissed
        // (and released) before this callback; never resurrect an orphan page.
        if (!o || o.isClosed || g_quitting) { browser->GetHost()->CloseBrowser(true); return; }
        [o adoptBrowser:browser];
        SynchronizeVisibleURL(browser);
    }

    bool DoClose(CefRefPtr<CefBrowser> browser) override { return false; }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        ResetJavaScriptDialogs();
        ResetHTTPAuthentication();
        ResetSitePermissions();
        native_navigations_.LoadingStopped();
        native_edit_epochs_.clear(); native_edit_probes_.clear(); native_edit_requests_.clear(); native_edit_generations_.clear();
        g_liveBrowsers--;
        if (CrackBrowser* o = owner_) [o browserClosed];
        if (g_quitting && g_liveBrowsers <= 0) CrackQuitMessageLoop();
    }

    void OnBeforeDevToolsPopup(CefRefPtr<CefBrowser> browser, CefWindowInfo& windowInfo, CefRefPtr<CefClient>& client,
                               CefBrowserSettings& settings, CefRefPtr<CefDictionaryValue>& extra_info,
                               bool* use_default_window) override {
        CrackBrowser* o = owner_;
        if (!o) return;
        client = new DevToolsClient(NSZeroRect, o, o.containerView);
        *use_default_window = false;
    }

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                       const CefString& target_url, const CefString& target_frame_name,
                       WindowOpenDisposition target_disposition, bool user_gesture,
                       const CefPopupFeatures& popupFeatures, CefWindowInfo& windowInfo,
                       CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
                       CefRefPtr<CefDictionaryValue>& extra_info, bool* no_javascript_access) override {
        CEF_REQUIRE_UI_THREAD();
        SynchronizeVisibleURL(browser);
        CrackBrowser* o = owner_;
        if (!o || !o.delegate) return true;
        if (HandOffToExternalApplication(browser, frame, target_url, user_gesture)) return true;
        BOOL background = (target_disposition == CEF_WOD_NEW_BACKGROUND_TAB);
        CrackBrowser* host = nil;
        const NSEventModifierFlags modifiers = [NSEvent modifierFlags];
        const bool productPolicy = CanRouteModifiedURL(target_url) &&
            LinkDisposition(target_disposition) != CrackCEFLinkDispositionOther &&
            [o.delegate respondsToSelector:@selector(browser:popupHostForLinkNavigation:)];
        if (productPolicy) {
            CrackLinkNavigation* navigation = LinkNavigation(target_url, target_disposition, modifiers,
                user_gesture, frame && frame->IsMain(), true);
            navigation.engineBrowserIdentifier = browser->GetIdentifier();
            host = [o.delegate browser:o popupHostForLinkNavigation:navigation];
            if (!host) return true;
        }
        if (!productPolicy && user_gesture && CanRouteModifiedURL(target_url) && IsModifiedNavigation(target_disposition, modifiers) &&
            [o.delegate respondsToSelector:@selector(browser:popupHostForModifiedLinkURL:disposition:modifierFlags:)]) {
            host = [o.delegate browser:o popupHostForModifiedLinkURL:NSStringFromCef(target_url)
                         disposition:ModifiedDisposition(target_disposition) modifierFlags:(NSUInteger)modifiers];
            if (!host) return true;
        }
        if (!productPolicy && !host && user_gesture && target_disposition == CEF_WOD_NEW_WINDOW &&
            [o.delegate respondsToSelector:@selector(browser:peekHostForURL:isPopup:)]) {
            host = [o.delegate browser:o peekHostForURL:NSStringFromCef(target_url) isPopup:YES];
        }
        if (!host) {
            host = [o.delegate browser:o popupHostForURL:NSStringFromCef(target_url) inBackground:background];
        }
        if (!host) return true;  // blocked
        // Crack owns the hovered-link presentation. Keep Chromium's status
        // callbacks, but do not draw a second Chrome status bubble beneath it.
        settings.chrome_status_bubble = STATE_DISABLED;
        // Chromium supplies the opener's request context. Preserve the matching
        // logical metadata too, including for a Little Crack's empty popup host.
        host.profileCachePath = o.profileCachePath;
        host.privateSessionID = o.privateSessionID;
        host.downloadDirectory = o.downloadDirectory;
        // This initial popup request was already admitted by the product
        // decision above. Do not classify the adopted document a second time.
        if (CrackClient* popupClient = AsCrackClient([host cefClient].get()))
            popupClient->BeginOwnerNavigation(target_url.empty() ? "about:blank" : target_url.ToString());
        client = [host cefClient];
        if (g_chromeHosting) return false;  // Views path: CrackChromeViewDelegate hosts the popup view
        NSView* view = host.containerView;
        NSRect b = view.bounds;
        windowInfo.SetAsChild((__bridge void*)view, CefRect(0, 0, (int)b.size.width, (int)b.size.height));
        if (g_useChromeStyle) windowInfo.runtime_style = CEF_RUNTIME_STYLE_CHROME;
        return false;  // allow, CEF creates it into our view with the opener kept
    }

    // Load ----------------------------------------------------------------

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack,
                              bool canGoForward) override {
        SynchronizeVisibleURL(browser);
        if (!isLoading) {
            native_navigations_.LoadingStopped();
            ResetHTTPAuthentication();
        }
        CrackBrowser* o = owner_;
        if (!o) return;
        o.isLoading = isLoading;
        o.canGoBack = canGoBack;
        o.canGoForward = canGoForward;
        [o.delegate browser:o didChangeLoading:isLoading canGoBack:canGoBack canGoForward:canGoForward];
    }

    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                     TransitionType transition_type) override {
        if (frame->IsMain()) {
            SynchronizeVisibleURL(browser);
            owner_navigation_.Clear();
            if (CrackBrowser* o = owner_) {
                // DownloadImage is asynchronous. The old document's icon
                // must not become the new document's live or saved image.
                o.faviconDocumentGeneration += 1;
                o.faviconRequestGeneration += 1;
            }
            last_icon_url_.clear();
        }
        InvalidateNativeEdit(frame->GetIdentifier().ToString());
        native_navigations_.Complete(frame->GetIdentifier().ToString(), frame->GetURL().ToString());
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int httpStatusCode) override {
        ProbeNativeEdit(browser, frame);
        native_navigations_.Complete(frame->GetIdentifier().ToString(), frame->GetURL().ToString());
        frame->ExecuteJavaScript(kPointerLockProbe, frame->GetURL(), 0);
        if (!frame->IsMain()) return;
        SynchronizeVisibleURL(browser);
        CrackBrowser* o = owner_;
        if (!o) return;
        if (o.navigationResult != CrackNavigationResultFailed)
            o.navigationResult = CrackNavigationResultLoaded;
        [o.delegate browser:o didFinishLoadingURL:NSStringFromCef(frame->GetURL()) title:o.currentTitle
                 statusCode:httpStatusCode];
        // Ask the page for its theme colour; the answer comes back through OnConsoleMessage.
        frame->ExecuteJavaScript(
            "(function(){function probe(){try{var c='';var ms=document.querySelectorAll('meta[name=\"theme-color\"]');"
            "for(var i=0;i<ms.length;i++){if(!ms[i].getAttribute('media')){c=ms[i].getAttribute('content')||'';if(c)break;}}"
            "if(!c&&document.body){var b=getComputedStyle(document.body).backgroundColor;if(b&&b!=='rgba(0, 0, 0, 0)'&&b!=='transparent'){c=b;}}"
            "if(!c){var h=getComputedStyle(document.documentElement).backgroundColor;if(h&&h!=='rgba(0, 0, 0, 0)'&&h!=='transparent'){c=h;}}"
            "if(!c){c='rgb(255, 255, 255)';}"
            "var d=document.createElement('div');d.style.color=c;document.body.appendChild(d);"
            "var rgb=getComputedStyle(d).color;d.remove();console.log('__crack_theme:'+rgb);}catch(e){}}"
            "probe();setTimeout(probe,1500);})();",
            frame->GetURL(), 0);
        frame->ExecuteJavaScript(kBackgroundProbe, frame->GetURL(), 0);
    }

    bool OnConsoleMessage(CefRefPtr<CefBrowser> browser, cef_log_severity_t level, const CefString& message,
                          const CefString& source, int line) override {
        std::string m = message.ToString();
        const std::string bgPrefix = "__crack_bg:";
        if (m.compare(0, bgPrefix.size(), bgPrefix) == 0) {
            CrackBrowser* o = owner_;
            NSString* hex = HexFromCSSColor(m.substr(bgPrefix.size()));
            if (o && hex.length && [o.delegate respondsToSelector:@selector(browser:didReportBackgroundColor:)])
                [o.delegate browser:o didReportBackgroundColor:hex];
            return true;
        }
        const std::string lockPrefix = "__crack_pointer_lock:";
        if (m.compare(0, lockPrefix.size(), lockPrefix) == 0) {
            CrackBrowser* o = owner_;
            if (o && [o.delegate respondsToSelector:@selector(browser:didChangePointerLock:)])
                [o.delegate browser:o didChangePointerLock:m.substr(lockPrefix.size()) == "1"];
            return true;
        }
        const std::string prefix = "__crack_theme:";
        if (m.compare(0, prefix.size(), prefix) != 0) return false;
        CrackBrowser* o = owner_;
        if (!o) return true;
        std::string rgb = m.substr(prefix.size());  // "rgb(r, g, b)", "rgba(…)" or "none"
        NSString* hex = rgb == "none" ? @"none" : HexFromCSSColor(rgb);
        [o.delegate browser:o didReportThemeColor:hex];
        return true;  // keep it out of the console
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode errorCode,
                     const CefString& errorText, const CefString& failedUrl) override {
        if (frame->IsMain()) SynchronizeVisibleURL(browser);
        native_navigations_.Complete(frame->GetIdentifier().ToString(), failedUrl.ToString());
        if ((int)errorCode == -3 /* ERR_ABORTED */ || !frame->IsMain()) return;
        CrackBrowser* o = owner_;
        if (o) {
            o.navigationResult = CrackNavigationResultFailed;
            if ([o.delegate respondsToSelector:@selector(browser:didFailLoadingURL:errorCode:)])
                [o.delegate browser:o didFailLoadingURL:NSStringFromCef(failedUrl) errorCode:(NSInteger)errorCode];
        }
        // Chrome-style pages get Chrome's own error page: Reload retries the site and it
        // reloads by itself when the network returns. Ours, a data: URL loaded on top,
        // made Reload reload the error and added a history entry.
        if (browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_CHROME) return;
        // Chrome fails a navigation that hits an auth challenge with this error, commits a
        // blank page and asks for the password over it. Our page would replace both.
        if ((int)errorCode == -338 /* ERR_INVALID_AUTH_CREDENTIALS */) return;
        std::string url = failedUrl.ToString();
        std::string err = errorText.ToString();
        std::string html =
            "<!doctype html><html><head><meta charset=utf-8><title>Can’t reach this page</title>"
            "<style>html{background:#f5f5f7;color:#1d1d1f;font:15px -apple-system,system-ui}"
            "@media(prefers-color-scheme:dark){html{background:#1c1c1e;color:#f5f5f7}}"
            "body{display:flex;min-height:90vh;align-items:center;justify-content:center;margin:0}"
            "main{max-width:420px;padding:32px}h1{font-size:22px;margin:0 0 8px}p{opacity:.7;margin:0 0 6px}"
            "code{font:13px ui-monospace,Menlo;opacity:.6;word-break:break-all}</style></head><body><main>"
            "<h1>Crack can’t reach this page</h1><p>" + err + " (" + std::to_string((int)errorCode) + ")</p>"
            "<code>" + url + "</code></main></body></html>";
        CefString encoded = CefBase64Encode(html.data(), html.size());
        generated_error_page_url_ = "data:text/html;base64," + encoded.ToString();
        frame->LoadURL(generated_error_page_url_);
    }

    // Display -------------------------------------------------------------

    void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url) override {
        if (frame->IsMain()) SynchronizeVisibleURL(browser);
        if (!frame->IsMain()) return;
        CrackBrowser* o = owner_;
        if (!o) return;
        o.currentURL = NSStringFromCef(url);
        // Same-document history changes also update the address. Sample the
        // current engine history before URL/title/favicon consumers run.
        o.canGoBack = browser->CanGoBack();
        o.canGoForward = browser->CanGoForward();
        [o.delegate browser:o didChangeURL:o.currentURL];
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override {
        CrackBrowser* o = owner_;
        if (!o) return;
        o.currentTitle = NSStringFromCef(title);
        [o.delegate browser:o didChangeTitle:o.currentTitle];
    }

    void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& icon_urls) override {
        CrackBrowser* o = owner_;
        if (!o || icon_urls.empty()) return;
        // Prefer PNG/ICO-looking URLs over SVG, which CEF can't decode.
        CefString chosen = icon_urls.front();
        for (const auto& u : icon_urls) {
            std::string s = u.ToString();
            if (s.find(".svg") == std::string::npos) { chosen = u; break; }
        }
        std::string chosenStr = chosen.ToString();
        if (chosenStr == last_icon_url_) return;
        last_icon_url_ = chosenStr;
        const NSUInteger request_generation = o.faviconRequestGeneration + 1;
        o.faviconRequestGeneration = request_generation;
        browser->GetHost()->DownloadImage(chosen, true, 64, false,
            new FaviconCallback(o, o.faviconDocumentGeneration, request_generation));
    }

    void OnFullscreenModeChange(CefRefPtr<CefBrowser> browser, bool fullscreen) override {
        if (CrackBrowser* o = owner_) [o.delegate browser:o didChangeFullscreen:fullscreen];
    }

    void OnStatusMessage(CefRefPtr<CefBrowser> browser, const CefString& value) override {
        if (CrackBrowser* o = owner_) [o.delegate browser:o didChangeStatusMessage:NSStringFromCef(value)];
    }

    // Find ------------------------------------------------------------------

    void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count, const CefRect& selectionRect,
                      int activeMatchOrdinal, bool finalUpdate) override {
        CrackBrowser* o = owner_;
        if (o && [o.delegate respondsToSelector:@selector(browser:didFindMatches:activeMatch:)])
            [o.delegate browser:o didFindMatches:count activeMatch:activeMatchOrdinal];
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
        if (CrackBrowser* o = owner_) [o.delegate browser:o didChangeProgress:progress];
    }

    // Request -------------------------------------------------------------

    // App links need a resource handler for external protocol execution (IO thread).
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
        CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request, bool is_navigation,
        bool is_download, const CefString& request_initiator, bool& disable_default_handling) override {
        if (is_download || !is_navigation) return nullptr;
        return external_protocol_handler_;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& target_url,
                          WindowOpenDisposition target_disposition, bool user_gesture) override {
        SynchronizeVisibleURL(browser);
        CrackBrowser* o = owner_;
        if (!o) return false;
        if (HandOffToExternalApplication(browser, frame, target_url, user_gesture)) return true;
        const NSEventModifierFlags modifiers = [NSEvent modifierFlags];
        // A request with a body, such as Search Image with Google's upload or a
        // form submitted into a new tab, has to reach its destination as that
        // same request, not as its URL, as it does in Arc.
        if (const int requestID = (OpensNewContent(target_disposition) && g_openURLRequestTake)
                ? g_openURLRequestTake() : 0) {
            OpenRequestWithBody(browser, frame, target_url, target_disposition, user_gesture, modifiers, requestID);
            return true;
        }
        if (CanRouteModifiedURL(target_url) && LinkDisposition(target_disposition) != CrackCEFLinkDispositionOther &&
            [o.delegate respondsToSelector:@selector(browser:handleLinkNavigation:)]) {
            CrackLinkNavigation* navigation = LinkNavigation(target_url, target_disposition, modifiers,
                user_gesture, frame && frame->IsMain(), true);
            navigation.engineBrowserIdentifier = browser->GetIdentifier();
            return [o.delegate browser:o handleLinkNavigation:navigation];
        }
        if (user_gesture && IsModifiedNavigation(target_disposition, modifiers) &&
            [o.delegate respondsToSelector:@selector(browser:handleModifiedLinkURL:disposition:modifierFlags:)] &&
            [o.delegate browser:o handleModifiedLinkURL:NSStringFromCef(target_url)
                     disposition:ModifiedDisposition(target_disposition) modifierFlags:(NSUInteger)modifiers]) {
            return true;
        }
        if (user_gesture && target_disposition == CEF_WOD_NEW_WINDOW &&
            [o.delegate respondsToSelector:@selector(browser:peekHostForURL:isPopup:)]) {
            if ([o.delegate browser:o peekHostForURL:NSStringFromCef(target_url) isPopup:NO]) return true;
        }
        BOOL background = (target_disposition == CEF_WOD_NEW_BACKGROUND_TAB);
        [o.delegate browser:o requestsNewTabWithURL:NSStringFromCef(target_url) inBackground:background];
        return true;
    }

    static bool OpensNewContent(WindowOpenDisposition disposition) {
        switch (disposition) {
            case CEF_WOD_NEW_FOREGROUND_TAB:
            case CEF_WOD_NEW_BACKGROUND_TAB:
            case CEF_WOD_NEW_POPUP:
            case CEF_WOD_NEW_WINDOW:
#if CEF_API_ADDED(14800)
            case CEF_WOD_NEW_SPLIT_VIEW:
#endif
                return true;
            default:
                return false;
        }
    }

    // Places a request whose body the engine keeps (requestID) where
    // OnBeforePopup would place new content for it, and lets that browser load
    // the complete request. The policy hands back the source browser for a
    // current-tab outcome, and no browser when it ignored the request or the
    // owner opened the URL itself.
    void OpenRequestWithBody(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& target_url,
                             WindowOpenDisposition target_disposition, bool user_gesture,
                             NSEventModifierFlags modifiers, int requestID) {
        CrackBrowser* o = owner_;
        NSString* url = NSStringFromCef(target_url);
        CrackBrowser* host = nil;
        if (CanRouteModifiedURL(target_url) && LinkDisposition(target_disposition) != CrackCEFLinkDispositionOther &&
            [o.delegate respondsToSelector:@selector(browser:popupHostForLinkNavigation:)]) {
            CrackLinkNavigation* navigation = LinkNavigation(target_url, target_disposition, modifiers,
                user_gesture, frame && frame->IsMain(), true);
            navigation.engineBrowserIdentifier = browser->GetIdentifier();
            navigation.carriesRequestBody = YES;
            host = [o.delegate browser:o popupHostForLinkNavigation:navigation];
        } else if (user_gesture && CanRouteModifiedURL(target_url) && IsModifiedNavigation(target_disposition, modifiers) &&
                   [o.delegate respondsToSelector:@selector(browser:popupHostForModifiedLinkURL:disposition:modifierFlags:)]) {
            host = [o.delegate browser:o popupHostForModifiedLinkURL:url
                           disposition:ModifiedDisposition(target_disposition) modifierFlags:(NSUInteger)modifiers];
        } else {
            if (user_gesture && target_disposition == CEF_WOD_NEW_WINDOW &&
                [o.delegate respondsToSelector:@selector(browser:peekHostForURL:isPopup:)]) {
                host = [o.delegate browser:o peekHostForURL:url isPopup:YES];
            }
            if (!host) {
                host = [o.delegate browser:o popupHostForURL:url
                              inBackground:target_disposition == CEF_WOD_NEW_BACKGROUND_TAB];
            }
        }
        if (!host) {
            DiscardOpenURLRequest(requestID);
            return;
        }
        if (host != o) {
            // As for a popup: the request belongs to the opener's profile.
            host.profileCachePath = o.profileCachePath;
            host.privateSessionID = o.privateSessionID;
            host.downloadDirectory = o.downloadDirectory;
        }
        [host openEngineRequest:requestID url:url];
    }

    // Context menu --------------------------------------------------------

    // The menu is Chromium's own, as in Arc, arranged the way Arc builds it
    // (see CrackPageContextMenu.h). Crack adds no items of its own: Chromium
    // already opens, copies and searches links, images and media, and offers
    // Picture in Picture. A link's items are Arc's: Chromium's own, without
    // the "Open Link as" entries for other profiles and without Chromium's
    // split view entry, plus the owner's window commands after "Open Link in
    // New Window".
    void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model) override {
        model->Remove(IDC_CONTENT_CONTEXT_OPENLINKINPROFILE);
        model->Remove(IDC_OPEN_LINK_IN_PROFILE_FIRST);
        model->Remove(IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW);
        if (!params->GetLinkUrl().empty()) InsertLinkWindowCommands(params->GetLinkUrl(), model);
        CrackPageMenu menu(model);
        crack_page_context_menu::Target target;
        target.has_selection = !params->GetSelectionText().empty();
        target.link_is_valid = !params->GetLinkUrl().empty();
        crack_page_context_menu::Arrange(menu, target);
    }

    // Arc puts its Split View and Little entries after "Open Link in New
    // Window", or after "Open Link in New Tab" when there is no new window
    // entry. An entry that could not open this link is shown disabled.
    void InsertLinkWindowCommands(const CefString& url, CefRefPtr<CefMenuModel> model) {
        CrackBrowser* o = owner_;
        if (!o || ![o.delegate respondsToSelector:@selector(linkMenuCommandsForBrowser:)]) return;
        const CrackLinkMenuCommands commands = [o.delegate linkMenuCommandsForBrowser:o];
        if (!(commands & (CrackLinkMenuCommandSplitView | CrackLinkMenuCommandLittleWindow))) return;
        int anchor = model->GetIndexOf(IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW);
        if (anchor < 0) anchor = model->GetIndexOf(IDC_CONTENT_CONTEXT_OPENLINKNEWTAB);
        const int incognito = model->GetIndexOf(IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD);
        size_t index = 0;
        if (anchor >= 0) index = static_cast<size_t>(anchor) + 1;
        else if (incognito >= 0) index = static_cast<size_t>(incognito);
        const bool available = LinkWindowRouteFor(url) != LinkWindowRoute::kNone;
        if (commands & CrackLinkMenuCommandSplitView) {
            model->InsertItemAt(index++, kMenuOpenLinkInSplitView, "Open Link in Split View");
            model->SetEnabled(kMenuOpenLinkInSplitView, available);
        }
        if (commands & CrackLinkMenuCommandLittleWindow) {
            model->InsertItemAt(index++, kMenuOpenLinkInLittleWindow, "Open Link in Little Crack");
            model->SetEnabled(kMenuOpenLinkInLittleWindow, available);
        }
    }

    // How a link window command opens its link: through the owner's link
    // policy for a web page or a file, as another application's request for
    // a URL that application opens, or not at all. The menu and the command
    // share this, so an enabled entry always does something.
    enum class LinkWindowRoute { kNone, kExternalApplication, kPolicy };
    LinkWindowRoute LinkWindowRouteFor(const CefString& url) {
        CrackBrowser* o = owner_;
        if (!o) return LinkWindowRoute::kNone;
        if (g_externalProtocolLaunch && OpensInExternalApplication(url.ToString()))
            return LinkWindowRoute::kExternalApplication;
        if (CanRouteModifiedURL(url) && [o.delegate respondsToSelector:@selector(browser:handleLinkNavigation:)])
            return LinkWindowRoute::kPolicy;
        return LinkWindowRoute::kNone;
    }

    // Arc opens these entries as new content that takes the same navigation
    // decision as a page's request, with the split view or Little
    // disposition; the modifier keys are read as they are at that moment.
    void OpenLinkInWindow(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url,
                          CrackCEFLinkDisposition disposition) {
        CrackBrowser* o = owner_;
        switch (LinkWindowRouteFor(url)) {
            case LinkWindowRoute::kExternalApplication:
                HandOffToExternalApplication(browser, frame, url, true);
                return;
            case LinkWindowRoute::kPolicy: {
                CrackLinkNavigation* navigation = LinkNavigation(url, CEF_WOD_UNKNOWN, [NSEvent modifierFlags],
                    true, frame && frame->IsMain(), true, false, TT_LINK);
                navigation.disposition = disposition;
                navigation.engineBrowserIdentifier = browser->GetIdentifier();
                [o.delegate browser:o handleLinkNavigation:navigation];
                return;
            }
            case LinkWindowRoute::kNone:
                return;
        }
    }

    bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                              CefRefPtr<CefContextMenuParams> params, int command_id,
                              EventFlags event_flags) override {
        CrackBrowser* o = owner_;
        if (!o) return false;
        switch (command_id) {
            case kMenuOpenLinkInSplitView:
            case kMenuOpenLinkInLittleWindow:
                OpenLinkInWindow(browser, frame, params->GetLinkUrl(),
                                 command_id == kMenuOpenLinkInSplitView ? CrackCEFLinkDispositionSplitView
                                                                        : CrackCEFLinkDispositionLittleWindow);
                return true;
            default:
                return false;
        }
    }

    // Keyboard ------------------------------------------------------------

    bool OnPreKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event, CefEventHandle os_event,
                       bool* is_keyboard_shortcut) override {
        if (event.type != KEYEVENT_RAWKEYDOWN || !os_event) return false;
        CrackBrowser* o = owner_;
        if (!o) return false;
        NSEvent* e = (__bridge NSEvent*)os_event;
        if (e.type != NSEventTypeKeyDown) return false;  // modifier-only presses arrive as flagsChanged
        if (e.keyCode == 53 && [o.delegate respondsToSelector:@selector(browser:didObserveEscapeStage:focusedEditableField:)]) {
            [o.delegate browser:o didObserveEscapeStage:0 focusedEditableField:event.focus_on_editable_field];
        }
        return [o.delegate browser:o handleKeyEvent:e] ? true : false;
    }

    bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event, CefEventHandle os_event) override {
        if (event.type != KEYEVENT_RAWKEYDOWN || !os_event) return false;
        CrackBrowser* o = owner_;
        if (!o) return false;
        NSEvent* e = (__bridge NSEvent*)os_event;
        if (e.type != NSEventTypeKeyDown) return false;
        if (e.keyCode == 53 && [o.delegate respondsToSelector:@selector(browser:didObserveEscapeStage:focusedEditableField:)]) {
            [o.delegate browser:o didObserveEscapeStage:1 focusedEditableField:event.focus_on_editable_field];
        }
        if (e.keyCode == 53 && [o.delegate respondsToSelector:@selector(browser:handleUnhandledEscapeEvent:focusedEditableField:)]) {
            return [o.delegate browser:o handleUnhandledEscapeEvent:e focusedEditableField:event.focus_on_editable_field];
        }
        if ([o.delegate browser:o handleUnhandledKeyEvent:e]) return true;
        // Chromium's default fallback for a key the page left alone
        // (UnhandledKeyboardEventHandler::HandleNativeKeyboardEvent) looks up a
        // Views window host from the event's own window and redispatches through
        // its CommandDispatcher, which is how ⌘Z/⌘X/⌘C/⌘V/⌘A reach the Edit
        // menu. A pane-hosted page receives keys in a Crack window that is not a
        // Views window, so that lookup fails and the key is silently dropped.
        // Hand it to the main menu here instead. Child-window hosts still use
        // Chromium's own redispatch. Window views are not re-entered: the page
        // view would forward the same key to the renderer again.
        if (CrackNeedsMenuKeyEquivalentFallback(e)) {
            const BOOL handled = [NSApp.mainMenu performKeyEquivalent:e];
            CrackInputTraceEvent(@"cef.onKeyEvent.menuFallback", e.window, @{@"handled": @(handled)});
            if (handled) return true;
            return [o runExtensionShortcutForUnhandledKeyEvent:e menuTried:YES] ? true : false;
        }
        // Extension shortcuts come last, as in Arc's engine (see
        // runExtensionShortcutForUnhandledKeyEvent:). Other keys of a
        // child-window host keep Chromium's own redispatch after this returns.
        return [o runExtensionShortcutForUnhandledKeyEvent:e menuTried:NO] ? true : false;
    }

    // Downloads -----------------------------------------------------------

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request, bool user_gesture, bool is_redirect) override {
        if (frame->IsMain()) ResetHTTPAuthentication();
        if (frame->IsMain()) SynchronizeVisibleURL(browser);
        CrackBrowser* navigationOwner = owner_;
        if (navigationOwner && [navigationOwner.delegate respondsToSelector:@selector(browser:handleLinkNavigation:)]) {
            CrackLinkNavigation* navigation = LinkNavigation(request->GetURL(), CEF_WOD_CURRENT_TAB,
                [NSEvent modifierFlags], user_gesture, frame->IsMain(), false, is_redirect,
                (int)request->GetTransitionType());
            navigation.requestIdentifier = request->GetIdentifier();
            navigation.engineBrowserIdentifier = browser->GetIdentifier();
            if (frame->IsMain()) {
                navigation.ownerInitiated = owner_navigation_.Admit(request->GetURL().ToString(),
                    request->GetIdentifier(), is_redirect,
                    (request->GetTransitionType() & TT_FORWARD_BACK_FLAG) != 0);
            }
            if ([navigationOwner.delegate browser:navigationOwner handleLinkNavigation:navigation]) return true;
        }
        if (frame->IsMain() && request->GetURL().ToString() != generated_error_page_url_) {
            generated_error_page_url_.clear();
            if (CrackBrowser* o = owner_) o.navigationResult = CrackNavigationResultNone;
        }
        InvalidateNativeEdit(frame->GetIdentifier().ToString());
        native_navigations_.Begin(frame->GetIdentifier().ToString(), request->GetURL().ToString(),
                                  request->GetIdentifier());
        return false;
    }

    void OnFrameDetached(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) override {
        InvalidateNativeEdit(frame->GetIdentifier().ToString());
        native_navigations_.RemoveFrame(frame->GetIdentifier().ToString());
    }

    void OnFrameDestroyed(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) override {
        InvalidateNativeEdit(frame->GetIdentifier().ToString());
        native_navigations_.RemoveFrame(frame->GetIdentifier().ToString());
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status,
                                   int error_code, const CefString& error_string) override {
        ResetHTTPAuthentication();
        native_navigations_.LoadingStopped();
        owner_navigation_.Clear();
        native_edit_epochs_.clear(); native_edit_probes_.clear(); native_edit_requests_.clear(); native_edit_generations_.clear();
    }

    bool CanDownload(CefRefPtr<CefBrowser> browser, const CefString& url,
                     const CefString& request_method) override {
        CEF_REQUIRE_UI_THREAD();
        // A response attachment has an active OnBeforeBrowse record. Its
        // CanDownload runs before ERR_ABORTED, even when Option is pressed
        // while waiting. There is no timer, DOM event or click queue here.
        if (request_method.ToString() != "GET" ||
            native_navigations_.CouldBeNavigationResponse(url.ToString())) return true;
        const NSEventModifierFlags modifiers = [NSEvent modifierFlags];
        if (!(modifiers & NSEventModifierFlagOption) ||
            (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagShift))) return true;
        CrackBrowser* o = owner_;
        if (!o || ![o.delegate respondsToSelector:@selector(browser:handleModifiedLinkURL:disposition:modifierFlags:)]) return true;
        const BOOL handled = [o.delegate browser:o handleModifiedLinkURL:NSStringFromCef(url)
                                     disposition:CrackModifiedLinkDispositionDownload
                                   modifierFlags:(NSUInteger)modifiers];
        return !handled;
    }

    bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                          const CefString& suggested_name, CefRefPtr<CefBeforeDownloadCallback> callback) override {
        NSString* name = NSStringFromCef(suggested_name);
        if (name.length == 0) name = @"download";
        CrackBrowser* owner = owner_;
        NSString* dir = owner.downloadDirectory;
        if (!dir.length) dir = [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject];
        if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) {
            dir = [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject];
        }
        name = name.lastPathComponent;
        NSString* path = [dir stringByAppendingPathComponent:name];
        NSFileManager* fm = [NSFileManager defaultManager];
        NSString* base = [name stringByDeletingPathExtension];
        NSString* ext = [name pathExtension];
        int n = 1;
        while ([fm fileExistsAtPath:path]) {
            NSString* candidate = ext.length ? [NSString stringWithFormat:@"%@ (%d).%@", base, n, ext]
                                             : [NSString stringWithFormat:@"%@ (%d)", base, n];
            path = [dir stringByAppendingPathComponent:candidate];
            n++;
        }
        if (download_item && download_item->IsValid()) {
            DownloadSource& source = RememberDownloadSource(browser, download_item->GetId());
            source.chosenName = CefStringFromNS(path.lastPathComponent).ToString();
        }
        callback->Continue(CefStringFromNS(path), false);
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        CrackBrowser* o = owner_;
        if (!item || !item->IsValid()) return;
        CrackDownloadInfo* info = [CrackDownloadInfo new];
        info.identifier = item->GetId();
        info.sourceBrowserID = browser ? browser->GetIdentifier() : 0;
        const DownloadSource& source = RememberDownloadSource(browser, info.identifier);
        info.pageURL = source.pageURL.empty() ? nil : NSStringFromCef(CefString(source.pageURL));
        info.url = NSStringFromCef(item->GetURL());
        NSString* sourceURL = NSStringFromCef(item->GetOriginalUrl());
        info.sourceURL = sourceURL.length ? sourceURL : nil;
        NSString* mimeType = NSStringFromCef(item->GetMimeType());
        info.mimeType = mimeType.length ? mimeType : nil;
        info.startDate = DateFromDownloadTime(item->GetStartTime());
        info.fullPath = NSStringFromCef(item->GetFullPath());
        info.suggestedName = source.chosenName.empty() ? NSStringFromCef(item->GetSuggestedFileName())
                                                       : NSStringFromCef(CefString(source.chosenName));
        info.receivedBytes = item->GetReceivedBytes();
        info.totalBytes = item->GetTotalBytes();
        info.currentSpeed = item->GetCurrentSpeed();
        info.percent = item->GetPercentComplete();
        if (item->IsComplete()) info.state = CrackDownloadStateComplete;
        else if (item->IsCanceled()) info.state = CrackDownloadStateCancelled;
        else if (item->IsInterrupted()) info.state = CrackDownloadStateInterrupted;
        else {
            info.state = CrackDownloadStateInProgress;
#if CEF_API_ADDED(14400)
            info.paused = item->IsPaused();
#endif
        }
        if (info.state == CrackDownloadStateInProgress || info.state == CrackDownloadStateInterrupted)
            [info setItemCallback:callback];
        if (IsFinishedDownload(info)) downloadSources_.erase(info.identifier);
        if (!DeliverTrackedDownload(info)) [o.delegate browser:o didUpdateDownload:info];
    }

    struct DownloadSource {
        std::string pageURL;
        std::string chosenName;
    };

    DownloadSource& RememberDownloadSource(CefRefPtr<CefBrowser> browser, uint32_t id) {
        auto [entry, inserted] = downloadSources_.try_emplace(id);
        if (!inserted) return entry->second;
        auto frame = browser ? browser->GetMainFrame() : nullptr;
        if (frame) entry->second.pageURL = frame->GetURL().ToString();
        return entry->second;
    }

    // Focus ---------------------------------------------------------------

    void OnGotFocus(CefRefPtr<CefBrowser> browser) override {
        CrackInputTraceEvent(@"cef.OnGotFocus", owner_.hostWindow,
                          @{@"browserID": @(browser->GetIdentifier()), @"owner": CrackInputTraceIdentity(owner_)});
        ProbeNativeEdit(browser, browser->GetFocusedFrame());
        CrackScheduleWebUndoStateRefresh();
        if (g_nativeWindowFocusSetupDepth != 0) return;
        if (CrackBrowser* o = owner_) [o.delegate browserDidReceiveFocus:o];
    }

    // Permissions ---------------------------------------------------------

    void OnMediaAccessChange(CefRefPtr<CefBrowser> browser, bool has_video_access, bool has_audio_access) override {
        CrackBrowser* o = owner_;
        if (o && [o.delegate respondsToSelector:@selector(browser:didChangeCameraAccess:microphoneAccess:)]) {
            [o.delegate browser:o didChangeCameraAccess:has_video_access microphoneAccess:has_audio_access];
        }
    }

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                        const CefString& requesting_origin, uint32_t requested_permissions,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        // Chrome-style pages use Chrome's permission flow: camera and microphone come back
        // through OnShowPermissionPrompt and Chrome remembers the answer per site (answered
        // here, every getUserMedia asked again). Screen sharing goes to Chrome's own picker:
        // tabs, windows or a screen, with "Also share tab audio".
        // Let CEF choose its standard media path in either hosting mode. A
        // screen chooser must never be replaced by an unconditional media grant.
        return false;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                const CefString& requesting_origin, uint32_t requested_permissions,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        CEF_REQUIRE_UI_THREAD();
        CrackBrowser* o = owner_;
        if (!o || o.isClosed || o.closeRequested ||
            ![o.delegate respondsToSelector:@selector(browser:requestsSitePermission:)]) {
            callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
            return true;
        }
        const auto engine = LoadSitePermissionEngine();
        NSString* origin = NSStringFromCef(requesting_origin);
        NSDictionary* snapshot = ReadSitePermissionSnapshot(engine, prompt_id);
        NSArray<CrackSitePermissionItem*>* items = PermissionItemsFromSnapshot(snapshot);
        if (engine.available() && !items) {
            callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
            return true;
        }
        if (!items) items = PermissionItemsFromMask(requested_permissions, origin);
        id embedded = snapshot[@"embeddingOrigin"];
        NSString* embeddingOrigin = [embedded isKindOfClass:NSString.class] ? embedded : o.currentURL;
        const int browserID = browser->GetIdentifier();
        __weak CrackBrowser* weakOwner = o;
        CefRefPtr<CefPermissionPromptCallback> cb = callback;
        CrackSitePermissionRequest* request = [CrackSitePermissionRequest requestWithIdentifier:prompt_id origin:origin
            embeddingOrigin:embeddingOrigin items:items completion:^BOOL(CrackSitePermissionResponse response) {
                CrackBrowser* current = weakOwner;
                if (!current || current.isClosed || current.closeRequested) response = CrackSitePermissionResponseDismiss;
                switch (response) {
                    case CrackSitePermissionResponseAllow: cb->Continue(CEF_PERMISSION_RESULT_ACCEPT); break;
                    case CrackSitePermissionResponseDeny: cb->Continue(CEF_PERMISSION_RESULT_DENY); break;
                    case CrackSitePermissionResponseDismiss: cb->Continue(CEF_PERMISSION_RESULT_DISMISS); break;
                    case CrackSitePermissionResponseAllowOnce:
                        if (engine.available() && engine.acceptOnce(browserID, prompt_id)) return YES;
                        cb->Continue(CEF_PERMISSION_RESULT_DISMISS);
                        return NO;
                }
                return YES;
            }];
        site_permissions_[prompt_id] = request;
        [o.delegate browser:o requestsSitePermission:request];
        return true;
    }

    void OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                   cef_permission_request_result_t result) override {
        CEF_REQUIRE_UI_THREAD();
        auto it = site_permissions_.find(prompt_id);
        if (it == site_permissions_.end()) return;
        CrackSitePermissionRequest* request = it->second;
        site_permissions_.erase(it);
        CloseSitePermission(request);
    }

    void ResetSitePermissions() {
        auto closing = std::move(site_permissions_);
        site_permissions_.clear();
        for (const auto& [_, request] : closing) CloseSitePermission(request);
    }

private:
    std::map<uint64_t, CrackSitePermissionRequest*> site_permissions_;
    void CloseSitePermission(CrackSitePermissionRequest* request) {
        [request invalidate];
        if (CrackBrowser* owner = owner_) {
            if ([owner.delegate respondsToSelector:@selector(browser:didCloseSitePermission:)])
                [owner.delegate browser:owner didCloseSitePermission:request];
        }
    }
    static bool CanRouteModifiedURL(const CefString& url) {
        NSString* scheme = [NSURL URLWithString:NSStringFromCef(url)].scheme.lowercaseString;
        return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] ||
               [scheme isEqualToString:@"file"];
    }
    // A page's request for new content (a popup, or a link opened in a new tab
    // or window) at a URL another application opens makes no tab: the page
    // that asked starts the launch instead (CrackExternalApplicationLink.h).
    // Without the engine export, or when the engine cannot find the page, the
    // request keeps its usual route.
    static bool HandOffToExternalApplication(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                             const CefString& target_url, bool user_gesture) {
        if (!g_externalProtocolLaunch || !browser || !frame) return false;
        const std::string url = target_url.ToString();
        return OpensInExternalApplication(url) &&
               g_externalProtocolLaunch(browser->GetIdentifier(), frame->GetIdentifier().ToString().c_str(),
                                        url.c_str(), user_gesture);
    }
    static bool OpensInExternalApplication(const std::string& url) {
        return crack_external_application_link::HandsOff(url, [](std::string_view value) {
            NSString* string = [[NSString alloc] initWithBytes:value.data() length:value.size()
                                                      encoding:NSUTF8StringEncoding];
            NSURL* address = string ? [NSURL URLWithString:string] : nil;
            return address && [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:address] != nil;
        });
    }
    static bool IsModifiedNavigation(WindowOpenDisposition disposition, NSEventModifierFlags modifiers) {
#if CEF_API_ADDED(14800)
        if (disposition == CEF_WOD_NEW_SPLIT_VIEW) return true;
#endif
        return disposition == CEF_WOD_NEW_BACKGROUND_TAB &&
            (modifiers & NSEventModifierFlagOption) && !(modifiers & NSEventModifierFlagShift);
    }
    static CrackModifiedLinkDisposition ModifiedDisposition(WindowOpenDisposition disposition) {
#if CEF_API_ADDED(14800)
        if (disposition == CEF_WOD_NEW_SPLIT_VIEW) return CrackModifiedLinkDispositionSplitView;
#endif
        return CrackModifiedLinkDispositionNewBackgroundTab;
    }
    __weak CrackBrowser* owner_;
    struct NativeEditRequest {
        std::string frame, epoch, command;
        uint64_t generation;
        void (^completion)(BOOL) = nil;
    };
    std::map<std::string, std::string> native_edit_epochs_;
    std::map<std::string, std::string> native_edit_probes_;
    std::map<std::string, NativeEditRequest> native_edit_requests_;
    CrackNativeEditStateCache native_edit_state_;
    uint64_t native_edit_next_generation_ = 0;
    std::map<std::string, uint64_t> native_edit_generations_;
    struct HTTPAuthenticationPending {
        CefRefPtr<CefAuthCallback> callback;
        __strong CrackHTTPAuthenticationRequest* request;
        uint64_t generation;
    };
    std::atomic<uint64_t> http_auth_generation_{0};
    uint64_t next_http_auth_id_ = 0;
    std::map<uint64_t, HTTPAuthenticationPending> http_auth_requests_;
    uint64_t next_js_dialog_id_ = 0;
    struct JavaScriptDialogPending {
        CefRefPtr<CefJSDialogCallback> callback;
        CefRefPtr<CefBrowser> browser;
        bool before_unload = false;
    };
    std::map<uint64_t, JavaScriptDialogPending> js_dialog_requests_;
    int32_t js_popups_displayed_count_ = 0;
    bool js_popups_blocked_ = false;
    CrackNativeNavigationState native_navigations_;
    std::map<uint32_t, DownloadSource> downloadSources_;
    CrackLinkOwnerNavigation owner_navigation_;
    bool has_visible_url_sample_ = false;
    // Loading our Alloy fallback HTML is still the failed navigation. Its
    // load-end must not turn an error title into the pin's saved page title.
    std::string generated_error_page_url_;
    std::string last_icon_url_;
    CefRefPtr<CefResourceRequestHandler> external_protocol_handler_ = new CrackExternalProtocolHandler();
    IMPLEMENT_REFCOUNTING(CrackClient);
};

// Use CEF's public CefTask interface. Its distributable wrapper does not export
// Chromium base::Bind's RefCountedThreadSafeBase ABI for application instances.
class CrackVisibleURLTask final : public CefTask {
public:
    CrackVisibleURLTask(CefRefPtr<CrackClient> client, CefRefPtr<CefBrowser> browser)
        : client_(client), browser_(browser) {}
    void Execute() override { client_->SynchronizeVisibleURL(browser_); }
private:
    CefRefPtr<CrackClient> client_;
    CefRefPtr<CefBrowser> browser_;
    IMPLEMENT_REFCOUNTING(CrackVisibleURLTask);
};

static void PostVisibleURLSample(CefRefPtr<CrackClient> client, CefRefPtr<CefBrowser> browser) {
    CefPostTask(TID_UI, new CrackVisibleURLTask(client, browser));
}

// MARK: - CrackBrowser

// MARK: - Chrome-style pane hosting. Views retains an unshown Browser model
// window; the page view is embedded in the caller's window.

class CrackDevToolsWindowDelegate : public CefWindowDelegate {
public:
    CrackDevToolsWindowDelegate(CrackBrowser* owner, CefRefPtr<CefBrowserView> view) : owner_(owner), view_(view) {}
    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(view_);
        if (CrackBrowser* o = owner_; o && o.paneHosted) {
            // Pane hosting: the frontend is a view in the owner's window; this
            // Views window stays unshown until the frontend is undocked into it.
            [o devToolsPaneWindowCreated:window browser:view_->GetBrowser()];
            return;
        }
        window->Show();
        NSView* v = (__bridge NSView*)window->GetWindowHandle();
        if (CrackBrowser* o = owner_) [o.delegate browser:o didCreateDevToolsView:v];
    }
    bool IsFrameless(CefRefPtr<CefWindow> window) override { return true; }
    bool WithStandardWindowButtons(CefRefPtr<CefWindow> window) override { return false; }
    // Docked, the shell sizes it; a resizable window's edge zone (a few points outside
    // its frame) would swallow drags meant for the frontend's splitter. Undocking makes
    // it resizable again (MainWindowController.styleDetachedDevToolsWindow).
    bool CanResize(CefRefPtr<CefWindow> window) override { return false; }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
    CefRect GetInitialBounds(CefRefPtr<CefWindow> window) override { return CefRect(0, 0, 10, 10); }
private:
    __weak CrackBrowser* owner_;
    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(CrackDevToolsWindowDelegate);
};

class CrackChromeViewDelegate : public CefBrowserViewDelegate {
public:
    explicit CrackChromeViewDelegate(CrackBrowser* owner, bool devtools = false) : owner_(owner), devtools_(devtools) {}
    // Pages carry Chrome's toolbar, hidden (CrackChromeWindowDelegate): extension popups need
    // its extensions container as their anchor, and Extensions.triggerAction crashes without
    // one. CRACK_NO_CHROME_TOOLBAR=1 turns it off (toolbar extension buttons then do nothing).
    ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView> browser_view) override {
        return devtools_ || getenv("CRACK_NO_CHROME_TOOLBAR") ? CEF_CTT_NONE : CEF_CTT_NORMAL;
    }
    cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
    CefRefPtr<CefBrowserViewDelegate> GetDelegateForPopupBrowserView(CefRefPtr<CefBrowserView> browser_view,
                                                                     const CefBrowserSettings& settings,
                                                                     CefRefPtr<CefClient> client, bool is_devtools) override {
        if (is_devtools) return new CrackChromeViewDelegate(owner_, true);
        CrackClient* cc = AsCrackClient(client.get());
        return new CrackChromeViewDelegate(cc ? cc->owner() : nil);
    }
    bool OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView> browser_view, CefRefPtr<CefBrowserView> popup_browser_view,
                                   bool is_devtools) override {
        if (is_devtools) {
            // Chrome's DevTools for a Chrome-style page: host it in a frameless
            // window of ours; the shell docks it beside the page like before.
            CrackBrowser* o = owner_;
            if (!o) return false;
            CefWindow::CreateTopLevelWindow(new CrackDevToolsWindowDelegate(o, popup_browser_view));
            return true;
        }
        CefRefPtr<CefBrowser> b = popup_browser_view->GetBrowser();
        CrackClient* cc = b ? AsCrackClient(b->GetHost()->GetClient().get()) : nullptr;
        if (!cc) CrackDevToolsLog(@"popup with a non-page client (url %s): CEF default window", b ? b->GetMainFrame()->GetURL().ToString().c_str() : "");
        CrackBrowser* host = cc ? cc->owner() : nil;
        if (!host) return false;
        [host hostPopupBrowserView:popup_browser_view];
        return true;
    }
private:
    __weak CrackBrowser* owner_;
    bool devtools_;
    IMPLEMENT_REFCOUNTING(CrackChromeViewDelegate);
};

class CrackChromeWindowDelegate : public CefWindowDelegate {
public:
    CrackChromeWindowDelegate(CrackBrowser* owner, CefRefPtr<CefBrowserView> view) : owner_(owner), view_(view) {}

    void OnThemeColorsChanged(CefRefPtr<CefWindow> window, bool chrome_theme) override {
        SuppressDownloadStartArtwork(window);
    }

    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        CrackScopedNativeWindowFocusSetup focusSetup;
        window->AddChildView(view_);
        // The matched history-clone engine can reject a stale or mismatched
        // source. Its Views guard leaves no browser behind.
        if (!view_->GetBrowser()) {
            if (CrackBrowser* o = owner_) [o historyCloneCreationFailed];
            window->Close();
            return;
        }
        if (CefRefPtr<CefView> toolbar = view_->GetChromeToolbar()) toolbar->SetVisible(false);
        SuppressDownloadStartArtwork(window);
        window->ThemeChanged();
        // The Views widget only carries the Browser model and is never shown.
        // Focus remains a first-responder handoff in the embedder's window.
        if (CrackBrowser* o = owner_) {
            NSView* root = (__bridge NSView*)window->GetWindowHandle();
            [o paneHostWindowCreated:root.window browserID:view_->GetBrowser()->GetIdentifier()];
        }
    }
    bool IsFrameless(CefRefPtr<CefWindow> window) override { return true; }
    bool WithStandardWindowButtons(CefRefPtr<CefWindow> window) override { return false; }
    // This unshown model window must not supply resize hit regions.
    bool CanResize(CefRefPtr<CefWindow> window) override { return false; }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
    CefRect GetInitialBounds(CefRefPtr<CefWindow> window) override { return CefRect(0, 0, 10, 10); }
private:
    static void SuppressDownloadStartArtwork(CefRefPtr<CefWindow> window) {
        // Chromium reads these two colors for its decorative projectile even
        // when the toolbar is hidden. Crack draws the sidebar projectile.
        constexpr cef_color_t transparent = CefColorSetARGB(0, 0, 0, 0);
        window->SetThemeColor(CEF_ColorDownloadToolbarButtonAnimationForeground, transparent);
        window->SetThemeColor(CEF_ColorDownloadToolbarButtonAnimationBackground, transparent);
    }

    __weak CrackBrowser* owner_;
    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(CrackChromeWindowDelegate);
};

/// Routes DevTools protocol results back to the completion blocks of
/// -sendDevToolsMethod: (one observer per browser, registered on first use).
class CrackDevToolsObserver : public CefDevToolsMessageObserver {
   public:
    NSMutableDictionary<NSNumber*, void (^)(NSString*, NSString*)>* pending = [NSMutableDictionary dictionary];
    NSMutableSet<NSNumber*>* transient_requests = [NSMutableSet set];
    void (^did_complete_request)(void) = nil;
    void (^native_dialog_event)(NSString*, NSDictionary*) = nil;
    void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method,
                         const void* params, size_t params_size) override {
        if (!native_dialog_event) return;
        const std::string name = method.ToString();
        if (name != "CrackDialogs.requested" && name != "CrackDialogs.cancelled") return;
        NSData* data = [NSData dataWithBytes:params length:params_size];
        id payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![payload isKindOfClass:NSDictionary.class]) return;
        NSString* eventName = NSStringFromCef(method);
        void (^deliver)(NSString*, NSDictionary*) = native_dialog_event;
        dispatch_async(dispatch_get_main_queue(), ^{ deliver(eventName, payload); });
    }
    void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int message_id, bool success, const void* result,
                                size_t result_size) override {
        NSString* json = [[NSString alloc] initWithBytes:result length:result_size encoding:NSUTF8StringEncoding] ?: @"";
        NSNumber* key = @(message_id);
        // Keep the dictionary alive if the browser closes before delivery.
        NSMutableDictionary* callbacks = pending;
        NSMutableSet* transient = transient_requests;
        void (^completed)(void) = did_complete_request;
        void (^deliver)(void) = ^{
            void (^done)(NSString*, NSString*) = callbacks[key];
            [callbacks removeObjectForKey:key];
            [transient removeObject:key];
            if (done) success ? done(json, nil) : done(nil, json);
            if (completed) completed();
        };
        dispatch_async(dispatch_get_main_queue(), deliver);
    }
    IMPLEMENT_REFCOUNTING(CrackDevToolsObserver);
};

// CefBrowserHostBase invokes every visitor synchronously when called on its UI
// thread. Retain only copied values, never a CefNavigationEntry past Visit.
class CrackHistoryEntrySnapshot : public CefNavigationEntryVisitor {
public:
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
        if (current) current_index = index;
        entry_count = total;
        // Arc's cached BackForwardList item uses virtual_url_, falling back
        // to the root frame URL. CEF GetDisplayURL is GetVirtualURL exactly.
        entries[index] = entry->GetDisplayURL().ToString();
        return true;
    }
    int current_index = -1;
    int entry_count = 0;
    std::map<int, std::string> entries;
private:
    IMPLEMENT_REFCOUNTING(CrackHistoryEntrySnapshot);
};

// The view that holds a page's native view in the embedder's window. It reports
// when a subview leaves it, which is how a standalone-hosted page notices that
// Chrome Views took its native view back (see -containerWillRemoveSubview:).
@interface CrackBrowserContainerView : NSView
@property (nonatomic, weak) CrackBrowser* owner;
@end

@implementation CrackBrowserContainerView
- (void)willRemoveSubview:(NSView*)subview {
    [self.owner containerWillRemoveSubview:subview];
    [super willRemoveSubview:subview];
}
@end

@implementation CrackBrowser {
    CefRefPtr<CrackDevToolsObserver> _cdpObserver;
    CefRefPtr<CefRegistration> _cdpRegistration;
    int _cdpNextID;
    BOOL _cdpPersistentSession;
    BOOL _cdpNeedsTransientDetach;
    BOOL _nativeDialogGatewayAvailable;
    BOOL _authenticationTrustGatewayAvailable;
    NSMutableDictionary<NSString*, CrackNativeDialogRequest*>* _nativeDialogRequests;
    CefRefPtr<CefBrowser> _devToolsBrowser;
    // Pane hosting: the DevTools frontend's own (normally unshown) Views window,
    // the view that hosts the frontend in the owner's window, and whether the
    // frontend currently lives in that window instead (undocked).
    CefRefPtr<CefWindow> _devToolsCefWindow;
    NSView* _devToolsContainerView;
    NSView* _devToolsWebContentsView;
    BOOL _devToolsPaneDetached;
    NSString* _devToolsPanel;
    NSString* _pendingDevToolsPanel;
    BOOL _pendingInspectElement;
    NSUInteger _devToolsRequestID;
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<CrackClient> _client;
    NSString* _pendingURL;
    BOOL _pendingFocus;
    BOOL _pendingMuted;
    BOOL _isPopupHost;
    BOOL _creationStarted;
    __weak NSView* _pendingPaneRoot;
    __weak CrackBrowser* _pendingPaneSource;
    // Standalone hosting: the page's native view attached to _containerView by
    // cef_crack_pane_host_attach_v1 (nil once a pane presents the page), and the
    // state of re-hosting it after Chrome Views took it back.
    __weak NSView* _standalonePageView;
    BOOL _standalonePageRehostScheduled;
    BOOL _standalonePageHadFocus;
    NSUInteger _standalonePageRehosts;
    int _historyCloneSourceBrowserID;
    void (^_historyCloneCompletion)(CrackBrowser*, NSString*);
    // The engine's request this browser loads as its first navigation once
    // created (openEngineRequest:url:), and that request's URL.
    int _engineRequestID;
    NSString* _engineRequestURL;
}

- (instancetype)initWithFrame:(NSRect)frame url:(NSString*)url delegate:(id<CrackBrowserDelegate>)delegate {
    return [self initWithFrame:frame url:url profileCachePath:g_rootCachePath ?: @"" delegate:delegate];
}

- (instancetype)initWithFrame:(NSRect)frame url:(NSString*)url profileCachePath:(NSString*)profileCachePath
                    delegate:(id<CrackBrowserDelegate>)delegate {
    return [self initWithFrame:frame url:url profileCachePath:profileCachePath privateSessionID:nil delegate:delegate];
}

- (instancetype)initWithFrame:(NSRect)frame url:(NSString*)url profileCachePath:(NSString*)profileCachePath
            privateSessionID:(NSString*)privateSessionID delegate:(id<CrackBrowserDelegate>)delegate {
    self = [super init];
    if (!self) return nil;
    _delegate = delegate;
    _profileCachePath = [profileCachePath.stringByStandardizingPath copy];
    _privateSessionID = [privateSessionID copy];
    _currentURL = url ?: @"";
    _currentTitle = @"";
    _pendingURL = url;
    _isPopupHost = (url == nil);
    CrackBrowserContainerView* container = [[CrackBrowserContainerView alloc] initWithFrame:frame];
    container.owner = self;
    _containerView = container;
    _containerView.wantsLayer = YES;
    _containerView.autoresizesSubviews = YES;
    _client = new CrackClient(self);
    if (!g_allBrowsers) g_allBrowsers = [NSHashTable weakObjectsHashTable];
    [g_allBrowsers addObject:self];
    if (!_isPopupHost) {
        if (g_contextInitialized) {
            [self createNow];
        } else {
            if (!g_pendingCreation) g_pendingCreation = [NSMutableArray array];
            [g_pendingCreation addObject:self];
        }
    }
    return self;
}

- (void)createNow {
    // Close notifications can refresh visible tab runtimes while quitting.
    // Do not let those model refreshes start new Chromium browsers.
    if (g_quitting || _isClosed || _browser || _creationStarted) return;
    auto context = ContextForProfile(_profileCachePath, _privateSessionID);
    if (!ProfileIsReady(context)) {
        if (!g_pendingProfileCreation) g_pendingProfileCreation = [NSMutableArray array];
        if (![g_pendingProfileCreation containsObject:self]) [g_pendingProfileCreation addObject:self];
        return;
    }
    _creationStarted = YES;
    _client->BeginOwnerNavigation(std::string((_pendingURL ?: @"about:blank").UTF8String));
    if (g_chromeHosting) {
        CefBrowserSettings settings;
        settings.chrome_status_bubble = STATE_DISABLED;
        CefRefPtr<CefDictionaryValue> extraInfo;
        if (_historyCloneSourceBrowserID) {
            extraInfo = CefDictionaryValue::Create();
            extraInfo->SetInt("crackCloneSourceBrowserID", _historyCloneSourceBrowserID);
        }
        CefRefPtr<CefBrowserView> view = CefBrowserView::CreateBrowserView(
            _client, CefStringFromNS(_pendingURL ?: @"about:blank"), settings, extraInfo, context, new CrackChromeViewDelegate(self));
        if (!view) {
            NSLog(@"CrackCEF: browser view creation failed for initialized profile");
            [self historyCloneCreationFailed];
            [self close];
            return;
        }
        CefWindow::CreateTopLevelWindow(new CrackChromeWindowDelegate(self, view));
        return;
    }
    CefWindowInfo windowInfo;
    NSRect b = _containerView.bounds;
    windowInfo.SetAsChild((__bridge void*)_containerView,
                          CefRect(0, 0, (int)MAX(b.size.width, 1), (int)MAX(b.size.height, 1)));
    if (g_useChromeStyle) windowInfo.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    CefBrowserSettings settings;
    settings.chrome_status_bubble = STATE_DISABLED;
    CefBrowserHost::CreateBrowser(windowInfo, _client, CefStringFromNS(_pendingURL ?: @"about:blank"), settings,
                                  nullptr, context);
}

- (CefRefPtr<CefBrowser>)cefBrowser { return _browser; }
- (CefRefPtr<CefClient>)cefClient { return _client; }

// Kept for existing diagnostics that distinguish a page child window from a
// pane. Ordinary pages no longer create a visible host window.
- (NSWindow*)hostWindow { return nil; }

// Every Chrome-style browser of this app: tabs, adopted popups, Peek, Little
// Crack and extension popups all already place containerView in their own view
// hierarchy.
- (BOOL)wantsPaneHosting { return PaneHostingActive(); }

- (void)paneHostWindowCreated:(NSWindow*)window browserID:(int)browserID {
    CrackInputTraceEvent(@"cef.paneHostWindowCreated.begin", window, @{@"owner": CrackInputTraceIdentity(self)});
    self.chromeWindow = window;
    // A popup host's browser can reach this before -adoptBrowser:, so the
    // identifier comes from the browser view that was just hosted.
    NSView* hosted = [self presentPendingPaneForBrowserID:browserID];
    if (!hosted && !_pendingPaneRoot) {
        // Auxiliary/hidden browsers retain the standalone transport until an
        // ordinary visible pane is assigned by BrowserManager.
        hosted = (__bridge NSView*)LoadPaneHostEngine().attach(browserID, (__bridge void*)_containerView);
        _standalonePageView = hosted;
    }
    self.paneHosted = hosted != nil;
    if (!hosted) NSLog(@"CrackCEF: pane host attach failed; the page has no visible host");
    [self observeUnshownChromeWindow:window];
    if (_historyCloneCompletion) {
        void (^completion)(CrackBrowser*, NSString*) = _historyCloneCompletion;
        _historyCloneCompletion = nil;
        _historyCloneSourceBrowserID = 0;
        completion(self, nil);
    }
    if (_pendingFocus && self.paneHosted && _browser) {
        _pendingFocus = NO;
        [self setFocused:YES];
    }
    CrackInputTraceEvent(@"cef.paneHostWindowCreated.end", window,
                      @{@"owner": CrackInputTraceIdentity(self), @"attached": @(self.paneHosted)});
}

- (void)hostPopupBrowserView:(CefRefPtr<CefBrowserView>)view {
    CefWindow::CreateTopLevelWindow(new CrackChromeWindowDelegate(self, view));
}

// Crack adaptation (no Arc counterpart: Arc has no Chrome model window). CEF
// creates a popup's Views window, and so calls -paneHostWindowCreated:, before
// the popup's WebContents joins its Chrome Browser. The standalone attach then
// cannot mark the Browser's WebView as externally hosted. When the Browser later
// makes the popup its active tab, that WebView attaches the page's native view to
// the unshown model window and gives it a Views compositor layer, so the
// embedder's container stays empty (a blank Peek card or Little Crack page).
// This happens after the creation callbacks have returned, both for a
// target=_blank link and for window.open(). Pane presentation later detaches and
// attaches such a page again, which repairs pages shown in a pane, but Peek and
// Little Crack keep the standalone attach. So when the attached page view leaves
// this container, check once the current call has returned: if Views moved it
// into this browser's model window, detach and attach it again. The second attach
// finds the WebView and marks it externally hosted, which keeps the page here.
- (void)containerWillRemoveSubview:(NSView*)subview {
    if (!subview || subview != _standalonePageView || _standalonePageRehostScheduled) return;
    NSResponder* responder = _containerView.window.firstResponder;
    _standalonePageHadFocus = [responder isKindOfClass:NSView.class] && [(NSView*)responder isDescendantOf:subview];
    _standalonePageRehostScheduled = YES;
    __weak CrackBrowser* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf rehostStandalonePageTakenByViews]; });
}

- (void)rehostStandalonePageTakenByViews {
    _standalonePageRehostScheduled = NO;
    NSView* page = _standalonePageView;
    NSWindow* chrome = self.chromeWindow;
    if (!page || !chrome || page.window != chrome || [page isDescendantOf:_containerView]) return;
    if (g_quitting || _isClosed || !_browser || !_browser->IsValid() || !self.paneHosted || _pendingPaneRoot) return;
    // The second attach marks the WebView, so Views cannot take the page again.
    // Stop after two attempts rather than loop if Views takes it back anyway.
    if (_standalonePageRehosts >= 2) {
        NSLog(@"CrackCEF: Chrome Views took a standalone page again; leaving it");
        return;
    }
    _standalonePageRehosts++;
    const int browserID = _browser->GetIdentifier();
    const PaneHostEngine& engine = LoadPaneHostEngine();
    engine.detach(browserID, false);
    NSView* hosted = (__bridge NSView*)engine.attach(browserID, (__bridge void*)_containerView);
    _standalonePageView = hosted;
    self.paneHosted = hosted != nil;
    CrackInputTraceEvent(@"cef.standalonePageRehosted", _containerView.window,
                      @{@"owner": CrackInputTraceIdentity(self), @"browserID": @(browserID),
                        @"attached": @(hosted != nil), @"hadFocus": @(_standalonePageHadFocus)});
    if (!hosted) {
        NSLog(@"CrackCEF: pane host attach failed; the page has no visible host");
        return;
    }
    if (_standalonePageHadFocus && _containerView.window && !_containerView.isHiddenOrHasHiddenAncestor)
        engine.focus(browserID);
    _standalonePageHadFocus = NO;
}

- (void)adoptBrowser:(CefRefPtr<CefBrowser>)browser {
    CrackInputTraceEvent(@"cef.adoptBrowser.begin", self.hostWindow,
                      @{@"owner": CrackInputTraceIdentity(self), @"pendingFocus": @(_pendingFocus),
                        @"browserID": @(browser->GetIdentifier())});
    _browser = browser;
    NSString* actualCachePath = NSStringFromCef(browser->GetHost()->GetRequestContext()->GetCachePath());
    if (actualCachePath.length) {
        self.profileCachePath = [actualCachePath isEqualToString:[g_rootCachePath stringByAppendingPathComponent:@"Default"]]
            ? g_rootCachePath : actualCachePath;
    }
    self.isCreated = YES;
    [self startNativeDialogTransport];
    browser->GetHost()->SetAudioMuted(_pendingMuted);
    if (_engineRequestID) {
        // CEF holds the new browser's navigations until OnAfterCreated returns,
        // so the request still becomes its first navigation.
        const int requestID = _engineRequestID;
        NSString* url = _engineRequestURL;
        _engineRequestID = 0;
        _engineRequestURL = nil;
        [self openEngineRequest:requestID url:url];
    }
    if (_pendingFocus && [self wantsPaneHosting]) {
        // Pane hosting applies focus once the page view is attached; a popup
        // host may have been attached before it was adopted.
        if (self.paneHosted) {
            _pendingFocus = NO;
            [self setFocused:YES];
        }
    } else if (_pendingFocus) {
        _pendingFocus = NO;
        CrackInputTraceEvent(@"cef.adoptBrowser.applyPendingFocus", self.hostWindow,
                          @{@"owner": CrackInputTraceIdentity(self)});
        browser->GetHost()->SetFocus(true);
    }
    CrackInputTraceEvent(@"cef.adoptBrowser.end", self.hostWindow, @{@"owner": CrackInputTraceIdentity(self)});
}

- (void)browserClosed {
    DiscardOpenURLRequest(_engineRequestID);
    _engineRequestID = 0;
    _engineRequestURL = nil;
    // Invalidate source-bound UI before delegates can destroy their window.
    self.hasNativeDialogTransport = NO;
    NSArray<CrackNativeDialogRequest*>* dialogs = [_nativeDialogRequests.allValues copy];
    [_nativeDialogRequests removeAllObjects];
    for (CrackNativeDialogRequest* request in dialogs) {
        [request invalidate];
        if ([self.delegate respondsToSelector:@selector(browser:didCancelNativeDialog:)])
            [self.delegate browser:self didCancelNativeDialog:request];
    }
    if (_historyCloneCompletion) {
        void (^completion)(CrackBrowser*, NSString*) = _historyCloneCompletion;
        _historyCloneCompletion = nil;
        _historyCloneSourceBrowserID = 0;
        completion(nil, @"History clone browser closed before creation completed");
    }
    if (_cdpObserver) {
        NSArray* completions = [_cdpObserver->pending.allValues copy];
        [_cdpObserver->pending removeAllObjects];
        for (void (^done)(NSString*, NSString*) in completions) done(nil, @"Browser closed");
    }
    _cdpRegistration = nullptr;
    _cdpObserver = nullptr;
    _browser = nullptr;
    self.isClosed = YES;
    self.closedByPage = !self.closeRequested && !g_quitting;
    [g_allBrowsers removeObject:self];
    id<CrackBrowserDelegate> d = self.delegate;
    [d browserDidClose:self];
}

// HTTP auth metadata uses the existing recognized history capability probe.
// Older frameworks never receive an unknown domain merely to discover support.
- (void)queryHTTPAuthenticationTrustForOrigin:(NSString*)origin
                                  completion:(void (^)(NSNumber* _Nullable trust))completion {
    if (self.isClosed || self.closeRequested || !_browser) { completion(nil); return; }
    NSURLComponents* components = [NSURLComponents componentsWithString:origin];
    // Credentials embedded in a source URL are never sent through metadata.
    // The engine independently rejects user-info as well.
    if (components.user != nil || components.password != nil) { completion(nil); return; }
    __weak CrackBrowser* weakOwner = self;
    [self sendDevToolsMethod:@"CrackHistory.capabilities" params:@"{}" transient:YES
        completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weakOwner;
        if (!owner || owner.isClosed || owner.closeRequested || error || !json) { completion(nil); return; }
        id caps = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        id marker = [caps isKindOfClass:NSDictionary.class] ? caps[@"authTrust"] : nil;
        if (![marker isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)marker) == CFBooleanGetTypeID() ||
            ![marker isEqual:@1]) { completion(nil); return; }
        owner->_authenticationTrustGatewayAvailable = YES;
        NSData* data = [NSJSONSerialization dataWithJSONObject:@{@"version": @1, @"originURL": origin}
                                                       options:0 error:nil];
        NSString* params = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (!params) { completion(nil); return; }
        [owner sendDevToolsMethod:@"CrackDialogs.originTrust" params:params transient:YES
            completion:^(NSString* resultJSON, NSString* queryError) {
            CrackBrowser* current = weakOwner;
            if (!current || current.isClosed || current.closeRequested || queryError || !resultJSON) { completion(nil); return; }
            id result = [NSJSONSerialization JSONObjectWithData:[resultJSON dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if (![result isKindOfClass:NSDictionary.class]) { completion(nil); return; }
            id version = result[@"version"], echoed = result[@"originURL"], value = result[@"isPotentiallyTrustworthy"];
            if (![version isKindOfClass:NSNumber.class] ||
                CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID() || ![version isEqual:@1] ||
                ![echoed isKindOfClass:NSString.class] || ![echoed isEqualToString:origin] ||
                ![value isKindOfClass:NSNumber.class] ||
                CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID()) { completion(nil); return; }
            completion(value);
        }];
    }];
}

- (void)startNativeDialogTransport {
    if (!_browser || self.isClosed || self.closeRequested) return;
    __weak CrackBrowser* weak_owner = self;
    // Probe an already supported native domain first. Sending an unknown
    // CrackDialogs command to the retained engine would attach a debugger before
    // reporting the unsupported method, changing ordinary page input policy.
    [self sendOneShotDevToolsMethod:@"CrackHistory.capabilities" params:@"{}"
                        completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weak_owner;
        if (!owner || owner.isClosed || owner.closeRequested || error || !json) return;
        id result = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                    options:0 error:nil];
        id marker = [result isKindOfClass:NSDictionary.class] ? result[@"nativeDialogs"] : nil;
        if (![marker isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)marker) == CFBooleanGetTypeID() || ![marker isEqual:@1]) return;
        owner->_nativeDialogGatewayAvailable = YES;
        [owner subscribeNativeDialogTransport];
    }];
}

- (void)subscribeNativeDialogTransport {
    if (!_browser || self.isClosed || self.closeRequested || !_nativeDialogGatewayAvailable) return;
    __weak CrackBrowser* weak_owner = self;
    [self sendOneShotDevToolsMethod:@"CrackDialogs.capabilities" params:@"{}"
                        completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weak_owner;
        if (!owner || owner.isClosed || owner.closeRequested || error || !json) return;
        id result = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                    options:0 error:nil];
        if (![result isKindOfClass:NSDictionary.class] || ![result[@"version"] isEqual:@1] ||
            ![result[@"available"] isEqual:@YES] || ![result[@"enabled"] isEqual:@YES]) return;
        NSArray* understood = @[@"extension-install", @"extension-uninstall", @"extension-permissions",
                                @"password-save", @"credit-card-save", @"address-save", @"devtools-confirmation"];
        if (![result[@"kinds"] isKindOfClass:NSArray.class]) return;
        NSMutableArray* supported = [NSMutableArray array];
        for (NSString* kind in understood) if ([result[@"kinds"] containsObject:kind]) [supported addObject:kind];
        if (!supported.count) return;
        owner->_nativeDialogRequests = [NSMutableDictionary dictionary];
        [owner sendOneShotDevToolsMethod:@"CrackDialogs.subscribe"
                                  params:CrackJSONString(@{@"version": @1, @"kinds": supported})
                              completion:^(NSString* reply, NSString* subscribeError) {
            CrackBrowser* current = weak_owner;
            if (!current || current.isClosed || current.closeRequested || subscribeError || !reply) return;
            id acknowledgement = [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding]
                                                                 options:0 error:nil];
            if ([acknowledgement isKindOfClass:NSDictionary.class] &&
                [acknowledgement[@"version"] isEqual:@1] && [acknowledgement[@"subscribed"] isEqual:@YES])
                current.hasNativeDialogTransport = YES;
        }];
    }];
}

- (void)receiveNativeDialogEvent:(NSString*)method payload:(NSDictionary*)payload {
    if (!self.hasNativeDialogTransport || self.isClosed || self.closeRequested) return;
    NSString* requestID = [payload[@"requestID"] isKindOfClass:NSString.class] ? payload[@"requestID"] : nil;
    NSString* sourceID = [payload[@"sourceID"] isKindOfClass:NSString.class] ? payload[@"sourceID"] : nil;
    if (!requestID.length || !sourceID.length || ![payload[@"version"] isEqual:@1]) return;
    CrackNativeDialogRequest* existing = _nativeDialogRequests[requestID];
    if ([method isEqualToString:@"CrackDialogs.cancelled"]) {
        if (!existing || ![existing.sourceIdentifier isEqualToString:sourceID]) return;
        [_nativeDialogRequests removeObjectForKey:requestID];
        [existing invalidate];
        if ([self.delegate respondsToSelector:@selector(browser:didCancelNativeDialog:)])
            [self.delegate browser:self didCancelNativeDialog:existing];
        return;
    }
    if (![method isEqualToString:@"CrackDialogs.requested"] || existing) return;
    __weak CrackBrowser* weak_owner = self;
    void (^reply)(NSString*) = ^(NSString* response) {
        CrackBrowser* owner = weak_owner;
        if (!owner || owner.isClosed) return;
        CrackNativeDialogRequest* retained = owner->_nativeDialogRequests[requestID];
        if (retained && ![retained.sourceIdentifier isEqualToString:sourceID]) return;
        [owner->_nativeDialogRequests removeObjectForKey:requestID];
        NSString* decision = owner.closeRequested
            ? CrackUnpresentedNativeDialogResponse(payload[@"kind"], payload[@"allowedResponses"]) : response;
        [owner sendOneShotDevToolsMethod:@"CrackDialogs.respond"
                                  params:CrackJSONString(@{@"version": @1, @"requestID": requestID,
                                                           @"sourceID": sourceID, @"response": decision})
                              completion:^(NSString*, NSString*) {}];
    };
    CrackNativeDialogRequest* request = [CrackNativeDialogRequest requestWithPayload:payload completion:reply];
    if (!request) {
        reply(CrackUnpresentedNativeDialogResponse(payload[@"kind"], payload[@"allowedResponses"]));
        return;
    }
    _nativeDialogRequests[requestID] = request;
    if ([self.delegate respondsToSelector:@selector(browser:requestsNativeDialog:)])
        [self.delegate browser:self requestsNativeDialog:request];
    else
        [request respond:CrackUnpresentedNativeDialogResponse(request.kind, request.allowedResponses)];
}

- (void)cancelNativeDialogRequests {
    // Stop the handshake/event path before consuming callbacks: dismissal can
    // synchronously re-enter the delegate or attempt to present a new request.
    self.hasNativeDialogTransport = NO;
    NSArray<CrackNativeDialogRequest*>* pending = [_nativeDialogRequests.allValues copy];
    [_nativeDialogRequests removeAllObjects];
    for (CrackNativeDialogRequest* request in pending) {
        [request respond:CrackUnpresentedNativeDialogResponse(request.kind, request.allowedResponses)];
        if ([self.delegate respondsToSelector:@selector(browser:didCancelNativeDialog:)])
            [self.delegate browser:self didCancelNativeDialog:request];
    }
}

- (BOOL)hasDevTools { return _browser ? _browser->GetHost()->HasDevTools() : NO; }

- (void)loadURL:(NSString*)url {
    if (_browser) {
        _client->BeginOwnerNavigation(std::string(url.UTF8String ?: ""));
        _browser->GetMainFrame()->LoadURL(CefStringFromNS(url));
        _client->SynchronizeVisibleURL(_browser);
    } else {
        _pendingURL = url;
    }
}

- (void)openEngineRequest:(int)requestID url:(NSString*)url {
    if (_browser) {
        // Already admitted by the link policy, like an owner load of |url|.
        _client->BeginOwnerNavigation(std::string(url.UTF8String ?: ""));
        if (g_openURLRequestLoad && g_openURLRequestLoad(requestID, _browser->GetIdentifier())) {
            _client->SynchronizeVisibleURL(_browser);
            return;
        }
        DiscardOpenURLRequest(requestID);
        [self loadURL:url];
        return;
    }
    if (_isPopupHost && !_creationStarted && !_isClosed && !self.closeRequested && !g_quitting) {
        // CEF has not been given this popup host yet. It creates its own
        // browser with no initial URL, and adoptBrowser: loads the request.
        _isPopupHost = NO;
        _pendingURL = @"";
        _engineRequestID = requestID;
        _engineRequestURL = [url copy];
        if (g_contextInitialized) {
            [self createNow];
        } else {
            if (!g_pendingCreation) g_pendingCreation = [NSMutableArray array];
            [g_pendingCreation addObject:self];
        }
        return;
    }
    DiscardOpenURLRequest(requestID);
    [self loadURL:url];
}

- (void)goBack { if (_browser) { _client->BeginOwnerHistoryNavigation(); _browser->GoBack(); _client->SynchronizeVisibleURL(_browser); } }
- (void)goForward { if (_browser) { _client->BeginOwnerHistoryNavigation(); _browser->GoForward(); _client->SynchronizeVisibleURL(_browser); } }
- (NSString*)historyNavigationURLAtOffset:(int)offset {
    CEF_REQUIRE_UI_THREAD();
    if (!_browser || !_browser->IsValid()) return nil;
    CefRefPtr<CrackHistoryEntrySnapshot> snapshot = new CrackHistoryEntrySnapshot();
    _browser->GetHost()->GetNavigationEntries(snapshot, false);
    auto entry = snapshot->entries.find(snapshot->current_index + offset);
    if (snapshot->current_index < 0 || entry == snapshot->entries.end() || entry->second.empty()) return nil;
    return [NSString stringWithUTF8String:entry->second.c_str()];
}
- (BOOL)getBackListCount:(NSInteger*)back forwardListCount:(NSInteger*)forward {
    CEF_REQUIRE_UI_THREAD();
    if (!_browser || !_browser->IsValid()) return NO;
    CefRefPtr<CrackHistoryEntrySnapshot> snapshot = new CrackHistoryEntrySnapshot();
    _browser->GetHost()->GetNavigationEntries(snapshot, false);
    // Arc's back/forward list without a current item is not classified.
    if (snapshot->current_index < 0 || snapshot->current_index >= snapshot->entry_count) return NO;
    if (back) *back = snapshot->current_index;
    if (forward) *forward = snapshot->entry_count - snapshot->current_index - 1;
    return YES;
}
- (NSString*)backNavigationURL { return [self historyNavigationURLAtOffset:-1]; }
- (NSString*)forwardNavigationURL { return [self historyNavigationURLAtOffset:1]; }
- (void)historyCloneCreationFailed {
    if (!_historyCloneCompletion) return;
    void (^completion)(CrackBrowser*, NSString*) = _historyCloneCompletion;
    _historyCloneCompletion = nil;
    _historyCloneSourceBrowserID = 0;
    completion(nil, @"Chromium rejected the history clone source or destination context");
    [self close];
}
- (void)cloneForHistoryWithFrame:(NSRect)frame completion:(void (^)(CrackBrowser*, NSString*))completion {
    CEF_REQUIRE_UI_THREAD();
    if (!g_chromeHosting || !_browser || !_browser->IsValid() || self.isClosed || self.closeRequested) {
        completion(nil, @"History cloning requires a live Chrome Views browser");
        return;
    }
    // The exact engine capability prevents a stock/older CEF from ignoring
    // extra_info and substituting a blank browser for a full content clone.
    [self sendOneShotDevToolsMethod:@"CrackHistory.capabilities" params:@"{}" completion:^(NSString* json, NSString* error) {
        NSDictionary* capability = json ? [NSJSONSerialization JSONObjectWithData:
            [json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        if (error || ![capability isKindOfClass:NSDictionary.class] ||
            ![capability[@"webContentsClone"] isKindOfClass:NSNumber.class] ||
            [capability[@"webContentsClone"] integerValue] != 1) {
            completion(nil, error ?: @"This Chromium build does not provide native history cloning");
            return;
        }
        if (!self->_browser || !self->_browser->IsValid() || self.isClosed || self.closeRequested) {
            completion(nil, @"History clone source is no longer live");
            return;
        }
        CrackBrowser* clone = [[CrackBrowser alloc] initWithFrame:frame url:nil
            profileCachePath:self.profileCachePath privateSessionID:self.privateSessionID delegate:nil];
        clone->_historyCloneSourceBrowserID = self->_browser->GetIdentifier();
        clone->_historyCloneCompletion = [completion copy];
        clone->_isPopupHost = NO;
        clone->_pendingURL = @""; // Clone supplies the native controller; never load an initial URL.
        clone.currentURL = self.currentURL;
        clone.currentTitle = self.currentTitle;
        [clone createNow];
    }];
}
- (BOOL)performNativeEditCommand:(NSString*)command completion:(void (^)(BOOL))completion {
    CrackClient* client = AsCrackClient([self cefClient].get());
    return !self.isClosed && client && client->PerformNativeEdit(_browser, command, completion);
}
- (CrackWebUndoState)webUndoState {
    CrackClient* client = AsCrackClient([self cefClient].get());
    return !self.isClosed && client && _browser ? client->NativeEditState(_browser) : CrackWebUndoStateUnknown;
}
- (void)requestWebUndoState {
    CrackClient* client = AsCrackClient([self cefClient].get());
    if (!self.isClosed && client && _browser) client->QueryNativeEditState(_browser);
}
- (BOOL)webUndoStateInFlight {
    CrackClient* client = AsCrackClient([self cefClient].get());
    return !self.isClosed && client && client->NativeEditStateInFlight();
}
- (void)reload { if (_browser) { _client->BeginOwnerNavigation(_browser->GetMainFrame()->GetURL().ToString()); _browser->Reload(); _client->SynchronizeVisibleURL(_browser); } }
- (void)reloadIgnoringCache { if (_browser) { _client->BeginOwnerNavigation(_browser->GetMainFrame()->GetURL().ToString()); _browser->ReloadIgnoreCache(); _client->SynchronizeVisibleURL(_browser); } }
- (void)stopLoading { if (_browser) { _browser->StopLoad(); _client->SynchronizeVisibleURL(_browser); } }

- (BOOL)isPageFullscreen { return _browser && !_isClosed && _browser->GetHost()->IsFullscreen(); }

- (void)exitPageFullscreen {
    if (_browser && !_isClosed) _browser->GetHost()->ExitFullscreen(true);
}

- (void)setFocused:(BOOL)focused {
    if (CrackInputTraceEnabled()) {
        CrackInputTraceEvent(@"cef.setFocused.begin", self.hostWindow,
                          @{@"owner": CrackInputTraceIdentity(self), @"requestedFocus": @(focused),
                            @"pendingFocus": @(_pendingFocus), @"hasBrowser": @(_browser != nullptr),
                            @"stack": [NSThread.callStackSymbols subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)14, NSThread.callStackSymbols.count))]});
    }
    if (getenv("CRACK_FOCUS_DIAGNOSTICS")) {
        NSWindow* w = self.hostWindow;
        NSLog(@"Crack focus request=%d active=%d page=%ld key=%d parent=%ld parentKey=%d visible=%d hidden=%d responder=%@",
            focused, NSApp.isActive, (long)w.windowNumber, w.isKeyWindow, (long)w.parentWindow.windowNumber,
            w.parentWindow.isKeyWindow, w.isVisible, w.contentView.isHiddenOrHasHiddenAncestor,
            w.firstResponder ? NSStringFromClass([w.firstResponder class]) : @"nil");
    }
    if ([self wantsPaneHosting]) {
        // Pane hosting: focus is the first responder of the window that holds
        // the container view; key and main windows never change.
        NSWindow* w = _containerView.window;
        if (!self.paneHosted || !_browser) {
            if (focused) _pendingFocus = YES;
        } else if (focused) {
            if (w && !_containerView.isHiddenOrHasHiddenAncestor) LoadPaneHostEngine().focus(_browser->GetIdentifier());
        } else if ([w.firstResponder isKindOfClass:NSView.class]
                   && [(NSView*)w.firstResponder isDescendantOf:_containerView]) {
            [w makeFirstResponder:nil];
        }
        CrackInputTraceEvent(@"cef.setFocused.end", w,
                          @{@"owner": CrackInputTraceIdentity(self), @"requestedFocus": @(focused),
                            @"pendingFocus": @(_pendingFocus), @"paneHosted": @(self.paneHosted)});
        return;
    }
    // Embedded Alloy auxiliary views do not own a Chrome window either.
    if (_browser) _browser->GetHost()->SetFocus(focused);
    else if (focused) _pendingFocus = YES;
    CrackInputTraceEvent(@"cef.setFocused.end", _containerView.window,
                      @{@"owner": CrackInputTraceIdentity(self), @"requestedFocus": @(focused),
                        @"pendingFocus": @(_pendingFocus)});
}

- (NSArray<CrackSiteSetting*>*)changedSiteSettingsForOrigin:(NSString*)origin {
    if (!_browser || !_browser->IsValid() || self.isClosed || self.closeRequested) return @[];
    auto engine = LoadSitePermissionEngine();
    if (!engine.available()) return @[];
    NSMutableArray<CrackSiteSetting*>* settings = [NSMutableArray array];
    for (NSInteger i = 0; i < std::size(kSiteSettingTypes); ++i) {
        // Arc excludes the transitional geolocation variant and keeps PiP
        // outside the generic rows.
        if (i == 1 || i == 29) continue;
        int entry = engine.changedSetting(_browser->GetIdentifier(), origin.UTF8String, kSiteSettingTypes[i]);
        int value = entry & 0xff;
        if (value == CrackSiteSettingValueAllow || value == CrackSiteSettingValueBlock) {
            [settings addObject:[CrackSiteSetting settingWithType:i value:static_cast<CrackSiteSettingValue>(value)
                                                       editable:(entry & 0x100) != 0]];
        }
    }
    return settings;
}

- (BOOL)setSiteSetting:(CrackSiteSettingValue)value type:(NSInteger)type origin:(NSString*)origin {
    if (!_browser || !_browser->IsValid() || self.isClosed || self.closeRequested ||
        type < 0 || type >= std::size(kSiteSettingTypes) || type == 1 || type == 29 ||
        (value != CrackSiteSettingValueAllow && value != CrackSiteSettingValueBlock)) return NO;
    auto engine = LoadSitePermissionEngine();
    if (!engine.available() ||
        !(engine.changedSetting(_browser->GetIdentifier(), origin.UTF8String, kSiteSettingTypes[type]) & 0x100))
        return NO;
    const auto site = CefStringFromNS(origin);
    _browser->GetHost()->GetRequestContext()->SetContentSetting(site, site, kSiteSettingTypes[type],
        value == CrackSiteSettingValueAllow ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_BLOCK);
    return YES;
}

// PiP "Turn off" and the Site Control Center PiP row use the automatic
// picture-in-picture content setting with the web content's URL. CEF's
// default scope derives the origin pattern.
- (CrackSiteSettingValue)autoPictureInPictureSettingForURL:(NSString*)url {
    if (!_browser || !_browser->IsValid() || self.isClosed || self.closeRequested || !url.length)
        return CrackSiteSettingValueDefault;
    const auto site = CefStringFromNS(url);
    switch (_browser->GetHost()->GetRequestContext()->GetContentSetting(
                site, site, CEF_CONTENT_SETTING_TYPE_AUTO_PICTURE_IN_PICTURE)) {
        case CEF_CONTENT_SETTING_VALUE_ALLOW: return CrackSiteSettingValueAllow;
        case CEF_CONTENT_SETTING_VALUE_BLOCK: return CrackSiteSettingValueBlock;
        case CEF_CONTENT_SETTING_VALUE_ASK: return CrackSiteSettingValueAsk;
        default: return CrackSiteSettingValueDefault;
    }
}

- (BOOL)setAutoPictureInPictureSetting:(CrackSiteSettingValue)value forURL:(NSString*)url {
    if (!_browser || !_browser->IsValid() || self.isClosed || self.closeRequested || !url.length ||
        (value != CrackSiteSettingValueAllow && value != CrackSiteSettingValueBlock)) return NO;
    const auto site = CefStringFromNS(url);
    _browser->GetHost()->GetRequestContext()->SetContentSetting(site, site,
        CEF_CONTENT_SETTING_TYPE_AUTO_PICTURE_IN_PICTURE,
        value == CrackSiteSettingValueAllow ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_BLOCK);
    return YES;
}

- (void)showDevToolsInspectingPoint:(NSPoint)point {
    if (!_browser) return;
    if (self.hostWindow || self.paneHosted) {
        // Chrome-style: Chrome's own dockable frontend, in a window or pane of ours.
        _browser->GetHost()->ShowDevTools(CefWindowInfo(), new DevToolsClient(NSZeroRect, self, nil), CefBrowserSettings(), CefPoint((int)point.x, (int)point.y));
        return;
    }
    if (_browser->GetHost()->HasDevTools()) {
        _browser->GetHost()->ShowDevTools(CefWindowInfo(), nullptr, CefBrowserSettings(),
                                          CefPoint((int)point.x, (int)point.y));
        return;
    }
    NSView* host = [self.delegate devToolsHostViewForBrowser:self];
    CefWindowInfo windowInfo;
    NSRect target = NSZeroRect;
    if (host) {
        NSRect b = host.bounds;
        windowInfo.bounds = CefRect(0, 0, (int)MAX(b.size.width, 1), (int)MAX(b.size.height, 1));
        windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
        windowInfo.hidden = true;
        CefString(&windowInfo.window_name) = "DevTools";
    } else {
        // No parent view: CEF creates its own top-level DevTools window (what
        // cefclient does on macOS); we resize it once it exists.
        NSWindow* w = _containerView.window;
        NSRect f = w ? w.frame : NSMakeRect(100, 100, 1100, 760);
        CGFloat width = MIN(1100, MAX(700, f.size.width * 0.8));
        CGFloat height = MIN(800, MAX(500, f.size.height * 0.8));
        target = NSMakeRect(NSMidX(f) - width / 2 + 40, NSMidY(f) - height / 2 - 20, width, height);
        CefString(&windowInfo.window_name) = "DevTools";
    }
    CefBrowserSettings settings;
    _browser->GetHost()->ShowDevTools(windowInfo, new DevToolsClient(target, self, host), settings,
                                      CefPoint((int)point.x, (int)point.y));
}

- (void)showDevTools { [self showDevToolsInspectingPoint:NSZeroPoint]; }
- (void)toggleDevToolsPanel:(NSString*)panel {
    if (![panel isEqualToString:@"console"] && ![panel isEqualToString:@"network"]) return;
    if (self.hasDevTools && [_devToolsPanel isEqualToString:panel]) {
        [self closeDevTools];
        return;
    }
    _pendingDevToolsPanel = [panel copy];
    _pendingInspectElement = NO;
    ++_devToolsRequestID;
    CrackDevToolsLog(@"request=%lu panel=%@", (unsigned long)_devToolsRequestID, panel);
    [self showDevTools];
    [self devToolsFrontendLoaded];
}
- (void)toggleInspectElement {
    _pendingDevToolsPanel = @"elements";
    _pendingInspectElement = YES;
    ++_devToolsRequestID;
    CrackDevToolsLog(@"request=%lu panel=elements inspect=1", (unsigned long)_devToolsRequestID);
    [self showDevTools];
    [self devToolsFrontendLoaded];
}
- (void)closeDevTools {
    _pendingDevToolsPanel = nil;
    _pendingInspectElement = NO;
    ++_devToolsRequestID;
    if (_browser) _browser->GetHost()->CloseDevTools();
}
- (void)devToolsBrowserCreated:(CefRefPtr<CefBrowser>)browser {
    _devToolsBrowser = browser;
    CrackDevToolsLog(@"created browser=%d runtime=%d", browser->GetIdentifier(), browser->GetHost()->GetRuntimeStyle());
}
- (void)devToolsBrowserClosed {
    _devToolsBrowser = nullptr;
    _devToolsPanel = nil;
    _devToolsCefWindow = nullptr;
    _devToolsPaneDetached = NO;
    [_devToolsContainerView removeFromSuperview];
    _devToolsContainerView = nil;
    _devToolsWebContentsView = nil;
}

- (BOOL)presentDevToolsInPane:(CefRefPtr<CefBrowser>)browser {
    if (!browser || !_devToolsWebContentsView || !_devToolsContainerView) return NO;
    return LoadPaneHostEngine().present(browser->GetIdentifier(),
                                       (__bridge void*)_devToolsWebContentsView,
                                       (__bridge void*)_devToolsContainerView, 0) != nullptr;
}

- (void)devToolsPaneWindowCreated:(CefRefPtr<CefWindow>)window browser:(CefRefPtr<CefBrowser>)browser {
    _devToolsCefWindow = window;
    _devToolsPaneDetached = NO;
    // CEF creates the widget before inserting its WebContents into the new
    // Browser and associating that Browser with its host. Wait until the
    // Views WebView owns the frontend so pane presentation can detach it.
    __weak CrackBrowser* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        CrackBrowser* owner = weakSelf;
        if (!owner || owner->_devToolsCefWindow.get() != window.get() ||
            !browser || !browser->IsValid()) return;
        [owner finishDevToolsPaneCreation:window browser:browser];
    });
}

- (void)finishDevToolsPaneCreation:(CefRefPtr<CefWindow>)window browser:(CefRefPtr<CefBrowser>)browser {
    if (!_devToolsContainerView) {
        _devToolsContainerView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
        _devToolsContainerView.wantsLayer = YES;
        _devToolsContainerView.autoresizesSubviews = YES;
        _devToolsWebContentsView = [[NSView alloc] initWithFrame:_devToolsContainerView.bounds];
        _devToolsWebContentsView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [_devToolsContainerView addSubview:_devToolsWebContentsView];
    }
    if (![self presentDevToolsInPane:browser]) {
        // Keep DevTools usable in its own window, as without pane hosting.
        NSLog(@"CrackCEF: DevTools pane attach failed; showing its window");
        _devToolsPaneDetached = YES;
        window->Show();
    } else {
        // Chromium shows its undockable model window during startup.
        window->Hide();
    }
    [self.delegate browser:self didCreateDevToolsView:_devToolsContainerView];
}

// Crack adaptation (no Arc counterpart: Arc has no Chrome model window). A pane-hosted
// page's Views window only carries the Browser model and must stay unshown. Extension
// popups no longer need it ordered in (engine layer extension-popup hands their page
// view to Crack). Such a window was seen shown opaque at the screen origin (10 x 42 pt,
// key) after a failed link drop on the content area. The Chromium caller that ordered
// it in is not known; this guard restores the invariant whenever the window becomes
// visible or key.
- (void)observeUnshownChromeWindow:(NSWindow*)window {
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidChangeOcclusionStateNotification])
        [center removeObserver:self name:name object:nil];
    if (!window || !self.paneHosted) return;
    for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidChangeOcclusionStateNotification])
        [center addObserver:self selector:@selector(unshownChromeWindowChanged:) name:name object:window];
}

- (void)unshownChromeWindowChanged:(NSNotification*)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow* chrome = self.chromeWindow;
        if (!chrome || note.object != chrome || !self.paneHosted || self->_isClosed) return;
        if (!chrome.isVisible) return;
        BOOL wasKey = chrome.isKeyWindow;
        CrackInputTraceEvent(@"cef.chromeWindow.strayVisibleHidden", chrome, @{@"owner": CrackInputTraceIdentity(self), @"wasKey": @(wasKey)});
        NSLog(@"CrackCEF: an unshown page model window became visible%@; hiding it", wasKey ? @" and key" : @"");
        [chrome orderOut:nil];
        NSWindow* host = self->_containerView.window;
        if (wasKey && host.isVisible && host.canBecomeKeyWindow) [host makeKeyWindow];
    });
}

- (BOOL)runExtensionAction:(NSString*)extensionID {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    if (!engine.available() || _isClosed || !_browser || !extensionID.length) return NO;
    return engine.runAction(_browser->GetIdentifier(), extensionID.UTF8String);
}

// Arc handles extension `commands` in its engine, for keys the page left alone:
// a keyDown with a device-independent modifier goes to the main menu's
// performKeyEquivalent: first, then to its extension registry, which runs a
// matching `_execute_action` action or fires a named command. Crack's own
// unhandled shortcuts and the menu fallback have already declined the key
// here. When the menu has not been tried yet, it is tried only for a key that
// is an extension shortcut, so other keys keep their current path.
- (BOOL)runExtensionShortcutForUnhandledKeyEvent:(NSEvent*)event menuTried:(BOOL)menuTried {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    if (!engine.commandKey || _isClosed || !_browser || event.type != NSEventTypeKeyDown) return NO;
    const int browserID = _browser->GetIdentifier();
    if (!menuTried) {
        if (!engine.commandKey(browserID, (__bridge void*)event, false)) return NO;
        if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) &&
            [NSApp.mainMenu performKeyEquivalent:event]) return YES;
        if (_isClosed || !_browser) return YES;
    }
    const int ran = engine.commandKey(browserID, (__bridge void*)event, true);
    CrackInputTraceEvent(@"cef.onKeyEvent.extensionCommand", event.window, @{@"result": @(ran)});
    return ran != 0;
}

- (CrackExtensionActionDetails*)extensionActionDetails:(NSString*)extensionID {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    if (!engine.detailsAvailable() || _isClosed || !_browser || !extensionID.length) return nil;
    CrackExtensionActionDetails* details = [[CrackExtensionActionDetails alloc] init];
    if (!engine.details(_browser->GetIdentifier(), extensionID.UTF8String, CrackExtensionActionDetailsSink,
                        (__bridge void*)details)) return nil;
    return details;
}

- (id)observeExtensionAction:(NSString*)extensionID handler:(void (^)(void))handler {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    if (!engine.detailsAvailable() || _isClosed || !_browser || !extensionID.length || !handler) return nil;
    uint64_t subscription = engine.subscribe(_browser->GetIdentifier(), extensionID.UTF8String,
                                             CrackExtensionActionUpdated, nullptr);
    if (!subscription) return nil;
    CrackExtensionActionObservation* observation = [[CrackExtensionActionObservation alloc] init];
    observation->_subscription = subscription;
    observation->_handler = [handler copy];
    if (!g_extensionActionObservations)
        g_extensionActionObservations = [NSMapTable strongToWeakObjectsMapTable];
    [g_extensionActionObservations setObject:observation forKey:@(subscription)];
    return observation;
}

- (NSView*)presentPendingPaneForBrowserID:(int)browserID {
    NSView* root = _pendingPaneRoot;
    // A profile initialization can finish after another selection or a pane
    // removal. A stale browser must never replace that pane's current content.
    if (!root || _containerView.superview != root || _containerView.isHidden) {
        _pendingPaneRoot = nil;
        _pendingPaneSource = nil;
        return nil;
    }
    CrackBrowser* sourceBrowser = _pendingPaneSource;
    CefRefPtr<CefBrowser> source = sourceBrowser ? [sourceBrowser cefBrowser] : nullptr;
    const int sourceID = source && source->IsValid() ? source->GetIdentifier() : 0;
    NSView* hosted = (__bridge NSView*)LoadPaneHostEngine().present(
        browserID, (__bridge void*)_containerView, (__bridge void*)root, sourceID);
    if (hosted) {
        _pendingPaneSource = nil;
        _standalonePageView = nil;
    }
    CrackInputTraceEvent(@"cef.panePresented", root.window,
                      @{@"owner": CrackInputTraceIdentity(self), @"paneRoot": CrackInputTraceIdentity(root),
                        @"browserID": @(browserID), @"sourceBrowserID": @(sourceID), @"attached": @(hosted != nil)});
    return hosted;
}

- (void)presentInPaneView:(NSView*)paneRoot fromBrowser:(CrackBrowser*)source {
    _pendingPaneRoot = paneRoot;
    _pendingPaneSource = source;
    if (_browser && self.paneHosted) {
        if (![self presentPendingPaneForBrowserID:_browser->GetIdentifier()])
            NSLog(@"CrackCEF: shared pane presentation failed");
    }
}

- (void)cancelPendingPanePresentation {
    _pendingPaneRoot = nil;
    _pendingPaneSource = nil;
    _pendingFocus = NO;
}

- (void)takeFallbackContentFrom:(CrackBrowser*)source {
    if (!self.paneHosted || !source.paneHosted || !_browser) return;
    CefRefPtr<CefBrowser> other = [source cefBrowser];
    if (!other || other->IsSame(_browser)) return;
    LoadPaneHostEngine().takeFallback(_browser->GetIdentifier(), other->GetIdentifier());
}

- (NSWindow*)devToolsDetachedWindow {
    if (!_devToolsPaneDetached || !_devToolsCefWindow) return nil;
    return ((__bridge NSView*)_devToolsCefWindow->GetWindowHandle()).window;
}

- (NSWindow*)setDevToolsDetached:(BOOL)detached {
    if (!self.paneHosted || !_devToolsBrowser || !_devToolsCefWindow) return nil;
    NSWindow* window = ((__bridge NSView*)_devToolsCefWindow->GetWindowHandle()).window;
    if (detached == _devToolsPaneDetached) return detached ? window : nil;
    const int browserID = _devToolsBrowser->GetIdentifier();
    if (detached) {
        // Hand the frontend back to its Views window, which must be shown
        // through Views for its compositor to run.
        LoadPaneHostEngine().detach(browserID, true);
        _devToolsCefWindow->Show();
    } else {
        _devToolsCefWindow->Hide();
        if (![self presentDevToolsInPane:_devToolsBrowser]) {
            _devToolsCefWindow->Show();
            return window;
        }
    }
    _devToolsPaneDetached = detached;
    return detached ? window : nil;
}
- (void)devToolsPanelChanged:(NSString*)panel browser:(CefRefPtr<CefBrowser>)browser {
    if (!_devToolsBrowser || !_devToolsBrowser->IsSame(browser)) return;
    _devToolsPanel = [panel copy];
    CrackDevToolsLog(@"selected browser=%d panel=%@", browser->GetIdentifier(), panel);
}
- (void)devToolsRequestApplied:(NSDictionary*)state browser:(CefRefPtr<CefBrowser>)browser {
    if (!_devToolsBrowser || !_devToolsBrowser->IsSame(browser)) return;
    NSNumber* request = state[@"id"];
    NSString* panel = state[@"panel"];
    NSNumber* inspect = state[@"inspect"];
    if (![request isKindOfClass:[NSNumber class]] || ![panel isKindOfClass:[NSString class]] ||
        ![inspect isKindOfClass:[NSNumber class]] || request.unsignedIntegerValue != _devToolsRequestID) return;
    if (_pendingDevToolsPanel && ![_pendingDevToolsPanel isEqualToString:panel]) return;
    if (_pendingInspectElement && !inspect.boolValue) return;
    _pendingDevToolsPanel = nil;
    _pendingInspectElement = NO;
    CrackDevToolsLog(@"applied request=%lu browser=%d panel=%@ inspect=%d", (unsigned long)_devToolsRequestID,
                   browser->GetIdentifier(), panel, inspect.boolValue);
}
- (void)devToolsFrontendLoaded {
    if (!_devToolsBrowser || _devToolsBrowser->IsLoading()) return;
    CefRefPtr<CefFrame> frame = _devToolsBrowser->GetMainFrame();
    if (!frame || frame->GetURL().ToString().rfind("devtools://", 0) != 0) return;
    // CEF 156's bundled frontend exports this module and its TabSelected event.
    // Track actual panel selections, including clicks inside DevTools, so a
    // toolbar toggle only closes the panel it names. No web-page script runs here.
    NSDictionary* request = @{@"id": @(_devToolsRequestID), @"panel": _pendingDevToolsPanel ?: @"",
                              @"inspect": @(_pendingInspectElement)};
    NSData* data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    NSString* json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSString* js = [NSString stringWithFormat:@"%s(%@);", kCrackDevToolsPanelRoute, json];
    CrackDevToolsLog(@"inject request=%lu browser=%d panel=%@ %s", (unsigned long)_devToolsRequestID,
                   _devToolsBrowser->GetIdentifier(), _pendingDevToolsPanel ?: @"", frame->GetURL().ToString().c_str());
    frame->ExecuteJavaScript(CefStringFromNS(js), frame->GetURL(), 0);
}
- (void)executeJavaScript:(NSString*)script inDevTools:(BOOL)inDevTools {
    if (!inDevTools) { [self executeJavaScript:script]; return; }
    if (!_devToolsBrowser) return;
    CefRefPtr<CefFrame> f = _devToolsBrowser->GetMainFrame();
    if (f) f->ExecuteJavaScript(CefStringFromNS(script), f->GetURL(), 0);
}

- (double)zoomLevel { return _browser ? _browser->GetHost()->GetZoomLevel() : 0; }
- (void)setZoomLevel:(double)level { if (_browser) _browser->GetHost()->SetZoomLevel(level); }

- (void)findText:(NSString*)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext {
    if (_browser) _browser->GetHost()->Find(CefStringFromNS(text), forward, matchCase, findNext);
}
- (void)stopFinding:(BOOL)clearSelection { if (_browser) _browser->GetHost()->StopFinding(clearSelection); }
- (void)setAudioMuted:(BOOL)muted {
    _pendingMuted = muted;
    if (_browser) _browser->GetHost()->SetAudioMuted(muted);
}

// MARK: Picture in Picture
//
// These commands use the original Chromium MediaSession routed frame/player.
// Crack's in-process CEF adapter supplies browser privileges; no fabricated page
// key event, guessed video size, or DOM-wide race between embedded frames.
// This view lookup is also used by ordinary native focus/edit routing.
static NSView* FindRenderWidgetHostView(NSView* root) {
    if (!root) return nil;
    if (CrackIsWebContentView(root)) return root;
    for (NSView* view in root.subviews) {
        if (NSView* found = FindRenderWidgetHostView(view)) return found;
    }
    return nil;
}

- (void)queryNativeMediaSessionWithCompletion:(void (^)(NSString*, NSString*))completion {
    __weak CrackBrowser* weakSelf = self;
    [self sendDevToolsMethod:@"CrackMedia.snapshot" params:@"{}" completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weakSelf;
        if (!owner || owner.isClosed) { completion(nil, @"Browser closed"); return; }
        if (!error && json) {
            NSDictionary* state = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if ([state isKindOfClass:NSDictionary.class] && state[@"available"] != nil) {
                BOOL active = [state[@"pip"] boolValue];
                BOOL playing = active && [state[@"playing"] boolValue];
                if (owner.isInPictureInPicture != active) {
                    owner.isInPictureInPicture = active;
                    if ([owner.delegate respondsToSelector:@selector(browser:didChangePictureInPicture:)])
                        [owner.delegate browser:owner didChangePictureInPicture:active];
                }
                if (owner.isPictureInPicturePlaying != playing) {
                    owner.isPictureInPicturePlaying = playing;
                    if ([owner.delegate respondsToSelector:@selector(browser:didChangePictureInPicturePlayback:)])
                        [owner.delegate browser:owner didChangePictureInPicturePlayback:playing];
                }
            }
        }
        completion(json, error);
    }];
}

- (void)performNativeMediaAction:(NSString*)action seconds:(NSNumber*)seconds {
    __weak CrackBrowser* weakSelf = self;
    [self sendDevToolsMethod:@"CrackMedia.snapshot" params:@"{}" completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weakSelf;
        if (!owner || owner.isClosed || error || !json) return;
        NSDictionary* snapshot = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSString* identity = snapshot[@"sessionID"];
        if (![identity isKindOfClass:[NSString class]]) return;
        NSString* resolved = [action isEqual:@"toggle"] ? ([snapshot[@"playing"] boolValue] ? @"pause" : @"play") : action;
        NSMutableDictionary* params = [@{@"sessionID": identity, @"action": resolved} mutableCopy];
        if (seconds) params[@"seconds"] = seconds;
        [owner sendDevToolsMethod:@"CrackMedia.action" params:CrackJSONString(params) completion:^(NSString* reply, NSString* failure) {
            if (failure) NSLog(@"CrackCEF native media action failed: %@", failure);
        }];
    }];
}

- (void)requestPictureInPictureAutomatic:(BOOL)automatic {
    if (!_browser) return;
    __weak CrackBrowser* weakSelf = self;
    [self sendDevToolsMethod:@"CrackMedia.snapshot" params:@"{}" completion:^(NSString* json, NSString* error) {
        CrackBrowser* owner = weakSelf;
        if (!owner || owner.isClosed || error || !json) return;
        NSDictionary* state = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if ([state[@"pip"] boolValue]) {
            if (!automatic) [owner performNativeMediaAction:@"exitPiP" seconds:nil];
        } else {
            [owner performNativeMediaAction:@"enterPiP" seconds:nil];
        }
    }];
}

- (BOOL)setPictureInPictureViewportSize:(NSSize)size {
    if (!g_pipHostSetViewport || !CefCurrentlyOn(TID_UI) || !std::isfinite(size.width) ||
        !std::isfinite(size.height)) return NO;
    const long width = std::lround(size.width), height = std::lround(size.height);
    if (width <= 0 || height <= 0 || width > INT_MAX || height > INT_MAX) return NO;
    for (CrackPipHost* host in g_pipHosts.allValues) {
        if (host.browser == self && host.shown) {
            return g_pipHostSetViewport(host.identifier, static_cast<int>(width), static_cast<int>(height));
        }
    }
    return NO;
}

- (void)skipPictureInPictureBy:(double)seconds {
    if (std::isfinite(seconds) && seconds != 0) [self performNativeMediaAction:@"skip" seconds:@(seconds)];
}
- (void)togglePictureInPicturePlayback { [self performNativeMediaAction:@"toggle" seconds:nil]; }
- (void)exitPictureInPicture { [self performNativeMediaAction:@"exitPiP" seconds:nil]; }
- (void)print { if (_browser) _browser->GetHost()->Print(); }
- (void)viewSource { if (_browser) _browser->GetMainFrame()->ViewSource(); }
- (void)executeJavaScript:(NSString*)script {
    if (_browser) _browser->GetMainFrame()->ExecuteJavaScript(CefStringFromNS(script), _browser->GetMainFrame()->GetURL(), 0);
}
- (void)evaluateJavaScript:(NSString*)script completion:(void (^)(id, NSString*))completion {
    [self evaluateJavaScript:script attempts:100 completion:completion];
}
- (void)evaluateJavaScript:(NSString*)script attempts:(int)attempts completion:(void (^)(id, NSString*))completion {
    if (!_browser && !_isClosed && attempts > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [self evaluateJavaScript:script attempts:attempts - 1 completion:completion];
        });
        return;
    }
    NSDictionary* params = @{@"expression": script, @"awaitPromise": @YES,
                              @"returnByValue": @YES, @"userGesture": @YES, @"timeout": @25000};
    [self sendOneShotDevToolsMethod:@"Runtime.evaluate" params:CrackJSONString(params) completion:^(NSString* json, NSString* error) {
        if (error) {
            if (attempts > 0 && [error rangeOfString:@"context" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    [self evaluateJavaScript:script attempts:attempts - 1 completion:completion];
                });
            } else { completion(nil, error); }
            return;
        }
        NSDictionary* response = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSDictionary* exception = response[@"exceptionDetails"];
        if (exception) {
            completion(nil, exception[@"exception"][@"description"] ?: exception[@"text"] ?: @"JavaScript exception");
            return;
        }
        NSDictionary* result = response[@"result"];
        if (!result) { completion(nil, @"Invalid JavaScript result"); return; }
        if (result[@"unserializableValue"]) { completion(result[@"unserializableValue"], nil); return; }
        if (result[@"value"]) { completion(result[@"value"], nil); return; }
        if ([result[@"type"] isEqual:@"undefined"]) { completion(nil, nil); return; }
        completion(nil, @"JavaScript result cannot be serialized");
    }];
}
- (void)probeBackgroundColor {
    if (_browser) _browser->GetMainFrame()->ExecuteJavaScript(kBackgroundProbe, _browser->GetMainFrame()->GetURL(), 0);
}
- (void)sendDevToolsMethod:(NSString*)method params:(NSString*)params
                completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
    [self sendDevToolsMethod:method params:params transient:NO completion:completion];
}
- (void)sendOneShotDevToolsMethod:(NSString*)method params:(NSString*)params
                     completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
    [self sendDevToolsMethod:method params:params transient:YES completion:completion];
}
- (void)releaseTransientDevToolsSessionIfIdle {
    if (!_browser || !_cdpObserver || !_cdpNeedsTransientDetach || _cdpPersistentSession ||
        _cdpObserver->transient_requests.count != 0) return;
    _cdpNeedsTransientDetach = NO;
    // Only this controller's client is released. A real DevTools frontend or
    // remote debugger keeps its independent Chromium session and mouse policy.
    constexpr char release[] = "{\"method\":\"CrackProtocol.releaseTransientSession\"}";
    _browser->GetHost()->SendDevToolsMessage(release, sizeof(release) - 1);
}
- (void)sendDevToolsMethod:(NSString*)method params:(NSString*)params transient:(BOOL)transient
                completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
    if (!_browser) { completion(nil, @"no browser"); return; }
    if (!_cdpObserver) {
        _cdpObserver = new CrackDevToolsObserver();
        __weak CrackBrowser* weak_owner = self;
        _cdpObserver->did_complete_request = ^{ [weak_owner releaseTransientDevToolsSessionIfIdle]; };
        _cdpObserver->native_dialog_event = ^(NSString* name, NSDictionary* payload) {
            [weak_owner receiveNativeDialogEvent:name payload:payload];
        };
        _cdpRegistration = _browser->GetHost()->AddDevToolsMessageObserver(_cdpObserver);
    }
    int messageID = ++_cdpNextID + 100000;  // clear of ids Chromium's own clients use
    // Register both callback and exact visual-action classification before
    // SendDevToolsMessage: the private native gateway replies synchronously.
    _cdpObserver->pending[@(messageID)] = [completion copy];
    const BOOL native = [method hasPrefix:@"CrackMedia."] || [method hasPrefix:@"CrackSiteData."] ||
                        [method hasPrefix:@"CrackSnapshot."] ||
                        (_nativeDialogGatewayAvailable && [method hasPrefix:@"CrackDialogs."]) ||
                        (_authenticationTrustGatewayAvailable && [method isEqualToString:@"CrackDialogs.originTrust"]);
    if (!native) {
        if (transient) {
            [_cdpObserver->transient_requests addObject:@(messageID)];
            _cdpNeedsTransientDetach = YES;
        } else {
            // The raw API intentionally retains session state and subscriptions.
            _cdpPersistentSession = YES;
            _cdpNeedsTransientDetach = NO;
        }
    }
    NSMutableDictionary* callbacks = _cdpObserver->pending;
    NSMutableSet* transient_requests = _cdpObserver->transient_requests;
    __weak CrackBrowser* weak_owner = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        void (^done)(NSString*, NSString*) = callbacks[@(messageID)];
        [callbacks removeObjectForKey:@(messageID)];
        [transient_requests removeObject:@(messageID)];
        if (done) done(nil, @"DevTools request timed out");
        [weak_owner releaseTransientDevToolsSessionIfIdle];
    });
    // Method names are plain identifiers ("Domain.method"), so no escaping is needed.
    NSString* message = [NSString stringWithFormat:@"{\"id\":%d,\"method\":\"%@\",\"params\":%@}", messageID, method,
                         params.length ? params : @"{}"];
    NSData* data = [message dataUsingEncoding:NSUTF8StringEncoding];
    if (!_browser->GetHost()->SendDevToolsMessage(data.bytes, data.length)) {
        [_cdpObserver->pending removeObjectForKey:@(messageID)];
        [_cdpObserver->transient_requests removeObject:@(messageID)];
        completion(nil, @"SendDevToolsMessage failed");
        [self releaseTransientDevToolsSessionIfIdle];
    }
}
- (void)notifyMoveOrResizeStarted { if (_browser) _browser->GetHost()->NotifyMoveOrResizeStarted(); }

- (void)requestClose {
    if (_browser) _browser->GetHost()->CloseBrowser(false);
    else [self close];
}

- (NSInteger)javascriptPopupsDisplayedCount {
    return _client ? _client->JavaScriptPopupsDisplayedCount() : 0;
}
- (BOOL)isBlockingJavascriptPopups {
    return _client && _client->IsBlockingJavaScriptPopups();
}
- (void)setIsBlockingJavascriptPopups:(BOOL)blocked {
    if (!_isClosed && !self.closeRequested && _client)
        _client->SetBlockingJavaScriptPopups(blocked);
}

- (void)cancelHTTPAuthenticationRequests {
    NSAssert(NSThread.isMainThread, @"HTTP authentication reset belongs to the main thread");
    if (_client) _client->ResetHTTPAuthentication();
}

- (void)close {
    if (_isClosed || self.closeRequested) return;
    self.closeRequested = YES;
    // CloseBrowser(true) is asynchronous. Consume dialog ownership before a
    // queued result or old sheet action can use the live but closing source.
    [self cancelNativeDialogRequests];
    if (_client) _client->ResetJavaScriptDialogs(true);
    [self cancelHTTPAuthenticationRequests];
    if (_browser) {
        if (!CrackTerminationClosePage(_browser)) _browser->GetHost()->CloseBrowser(true);
    } else {
        // Never created; drop it from the pending list and report closed.
        [g_pendingCreation removeObject:self];
        [g_pendingProfileCreation removeObject:self];
        [self browserClosed];
    }
}

@end

// MARK: - Runtime

// Chrome's crash recovery: when the previous run did not quit cleanly (killed,
// crashed), the profile is left with profile.exit_type = "Crashed" and the
// Chrome runtime restores the last session (Default/Sessions) into a stock
// Chrome window (title bar, location bar) the moment the first browser is
// created. Crack restores its own tabs, so the saved session is dropped and the
// profile marked clean before Chromium reads it.
static void MarkProfileExitedCleanly(NSString* cachePath) {
    // A second launch must let CEF notify the live instance without touching
    // its Preferences or Sessions. The startup migration uses the same root.
    NSString* singleton = [g_rootCachePath stringByAppendingPathComponent:@"SingletonLock"];
    NSString* owner = [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:singleton error:nil];
    if (owner) {
        NSString* last = [owner componentsSeparatedByString:@"-"].lastObject;
        NSScanner* scanner = [NSScanner scannerWithString:last ?: @""];
        long long parsed = 0;
        if (![scanner scanLongLong:&parsed] || !scanner.isAtEnd || parsed <= 0 || parsed > INT_MAX) return;
        pid_t pid = (pid_t)parsed;
        if (pid != getpid() && (kill(pid, 0) == 0 || errno == EPERM)) return;
    }
    NSString* profileDir = [cachePath isEqualToString:g_rootCachePath]
        ? [cachePath stringByAppendingPathComponent:@"Default"] : cachePath;
    NSString* sessions = [profileDir stringByAppendingPathComponent:@"Sessions"];
    [[NSFileManager defaultManager] removeItemAtPath:sessions error:nil];
    NSString* prefs = [profileDir stringByAppendingPathComponent:@"Preferences"];
    NSData* data = [NSData dataWithContentsOfFile:prefs];
    if (!data) return;
    NSError* error = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
    if (![root isKindOfClass:[NSMutableDictionary class]]) return;
    NSMutableDictionary* profile = root[@"profile"];
    if (![profile isKindOfClass:[NSMutableDictionary class]]) return;
    if ([profile[@"exit_type"] isEqual:@"Normal"] && [profile[@"exited_cleanly"] boolValue]) return;
    profile[@"exit_type"] = @"Normal";
    profile[@"exited_cleanly"] = @YES;
    NSData* out = [NSJSONSerialization dataWithJSONObject:root options:0 error:&error];
    if (out) [out writeToFile:prefs atomically:YES];
}

class CrackNotificationSettingReady : public CefCompletionCallback {
public:
    CrackNotificationSettingReady(CefRefPtr<CefRequestContext> context, NSNumber* setting,
                                  void (^completion)(NSNumber*))
        : context_(context), setting_(setting), completion_([completion copy]) {}

    void OnComplete() override {
        CEF_REQUIRE_UI_THREAD();
        if (!g_runtimeInitialized || g_quitting || context_->GetCachePath().empty()) {
            completion_(nil);
            return;
        }
        if (setting_) {
            context_->SetContentSetting({}, {}, CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS,
                setting_.boolValue ? CEF_CONTENT_SETTING_VALUE_ASK : CEF_CONTENT_SETTING_VALUE_BLOCK);
        }
        completion_(@(context_->GetContentSetting({}, {}, CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS)
                       != CEF_CONTENT_SETTING_VALUE_BLOCK));
    }
private:
    CefRefPtr<CefRequestContext> context_;
    NSNumber* setting_;
    void (^completion_)(NSNumber*);
    IMPLEMENT_REFCOUNTING(CrackNotificationSettingReady);
};

static void ReadOrSetProfileNotifications(NSString* cachePath, NSNumber* setting,
                                          void (^completion)(NSNumber*)) {
    CEF_REQUIRE_UI_THREAD();
    NSString* path = cachePath.stringByStandardizingPath;
    if (!g_runtimeInitialized || !g_contextInitialized || g_quitting || !path.length ||
        (![path isEqualToString:g_rootCachePath] &&
         ![path.stringByDeletingLastPathComponent isEqualToString:g_rootCachePath])) {
        completion(nil);
        return;
    }
    auto context = ContextForProfile(path, nil);
    if (!context) { completion(nil); return; }
    context->GetCookieManager(new CrackNotificationSettingReady(context, setting, completion));
}

@implementation CrackCEFRuntime

+ (BOOL)hasNativeSitePermissionEngine { return g_runtimeInitialized && LoadSitePermissionEngine().available(); }
+ (BOOL)hasDetachedDownloadTransport { return g_setDetachedDownloadObserver != nullptr; }

+ (void)readNotificationRequestsForProfile:(NSString*)cachePath completion:(void (^)(NSNumber*))completion {
    ReadOrSetProfileNotifications(cachePath, nil, completion);
}

+ (void)setNotificationRequestsEnabled:(BOOL)enabled forProfile:(NSString*)cachePath
                            completion:(void (^)(NSNumber*))completion {
    ReadOrSetProfileNotifications(cachePath, @(enabled), completion);
}

+ (BOOL)prepareBrowserDevToolsPipe { return CrackPrepareCDPPipe("main-before-AppKit"); }

+ (void)setChromeHosting:(BOOL)enabled { g_chromeHosting = enabled; }
+ (BOOL)chromeHosting { return g_chromeHosting; }
+ (BOOL)paneHosting { return PaneHostingActive(); }
+ (void)clearPaneHostView:(NSView*)paneRoot {
    if (LoadPaneHostEngine().clear) LoadPaneHostEngine().clear((__bridge void*)paneRoot);
}

+ (void)configureKeychainService:(NSString*)service account:(NSString*)account {
    if (g_libraryLoader) return;
    g_keychainService = [service copy];
    g_keychainAccount = [account copy];
}

+ (BOOL)initializeWithCachePath:(NSString*)cachePath
               userAgentProduct:(NSString*)product
                        logPath:(NSString*)logPath
                 useChromeStyle:(BOOL)useChromeStyle {
    if (g_libraryLoader) return g_runtimeInitialized;
    if (!g_keychainService.length || !g_keychainAccount.length) {
        NSLog(@"CrackCEF: Safe Storage must be prepared before Chromium starts");
        CrackCDPCloseClient(@"Chromium initialization aborted before loader");
        return NO;
    }
    if (!g_cdpPreparationAttempted) CrackPrepareCDPPipe("initialize-before-loader");
    g_useChromeStyle = useChromeStyle;
    g_rootCachePath = [cachePath.stringByStandardizingPath copy];
    g_libraryLoader = new CefScopedLibraryLoader();
    if (!g_libraryLoader->LoadInMain()) {
        NSLog(@"CrackCEF: failed to load Chromium Embedded Framework");
        CrackCDPCloseClient(@"Chromium framework failed to load");
        return NO;
    }
    if (g_chromeHosting && !LoadPaneHostEngine().available()) {
        NSLog(@"CrackCEF: this Chromium framework lacks the required pane-host transport; rebuild Crack with its matching combined CEF engine");
        CrackCDPCloseClient(@"Required pane-host engine exports are missing");
        return NO;
    }
    // Make sure the CefAppProtocol NSApplication exists before CefInitialize.
    [CrackApplication sharedApplication];

    CefMainArgs mainArgs(*_NSGetArgc(), *_NSGetArgv());
    CefSettings settings;
    // Each helper initializes CefScopedSandboxContext before loading CEF.
    // This preserves the Arc/Dia fail-closed Seatbelt startup sequence.
    settings.no_sandbox = false;
    CefString(&settings.keychain_service_name) = CefStringFromNS(g_keychainService);
    CefString(&settings.keychain_account_name) = CefStringFromNS(g_keychainAccount);
    CefString(&settings.cache_path) = CefStringFromNS(cachePath);
    CefString(&settings.root_cache_path) = CefStringFromNS(cachePath);
    settings.persist_session_cookies = true;
    CefString(&settings.user_agent_product) = CefStringFromNS(product);
    CefString(&settings.log_file) = CefStringFromNS(logPath);
    settings.log_severity = LOGSEVERITY_WARNING;
    settings.background_color = CefColorSetARGB(255, 255, 255, 255);

    MarkProfileExitedCleanly(cachePath);
    CefRefPtr<CrackApp> app(new CrackApp());
    if (!CefInitialize(mainArgs, settings, app.get(), nullptr)) {
        int code = CefGetExitCode();
        g_alreadyRunning = (code == CEF_RESULT_CODE_NORMAL_EXIT_PROCESS_NOTIFIED);
        snprintf(g_cdpFailure, sizeof(g_cdpFailure), "CefInitialize failed (exit code %d)", code);
        CrackCDPCloseClient([NSString stringWithUTF8String:g_cdpFailure]);
        NSLog(@"CrackCEF: CefInitialize failed (exit code %d%@)", code, g_alreadyRunning ? @", another instance is running" : @"");
        return NO;
    }
    g_runtimeInitialized = true;
    if (CrackKeyEventAckSetHandlerV1 setHandler = ResolveKeyEventAckSetter()) {
        g_keyEventAcknowledgements = setHandler(CrackKeyEventConsumed, nullptr);
    }
    if (void* handle = OpenLoadedCEFFramework()) {
        auto setHandler = reinterpret_cast<CrackExternalProtocolSetHandlerV1>(dlsym(handle, "cef_crack_external_protocol_set_handler_v1"));
        auto respond = reinterpret_cast<CrackExternalProtocolRespondV1>(dlsym(handle, "cef_crack_external_protocol_respond_v1"));
        auto launch = reinterpret_cast<CrackExternalProtocolLaunchV1>(dlsym(handle, "cef_crack_external_protocol_launch_v1"));
        dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
        static const CrackExternalProtocolHandlerV1 handler = {CrackExternalProtocolPresent, CrackExternalProtocolWithdrawn};
        if (setHandler && respond) {
            g_externalProtocolRespond = respond;
            g_externalProtocolSetHandler = setHandler(&handler, nullptr) ? setHandler : nullptr;
        }
        g_externalProtocolLaunch = launch;
    }
    if (void* handle = OpenLoadedCEFFramework()) {
        auto take = reinterpret_cast<CrackOpenURLRequestTakeV1>(dlsym(handle, "cef_crack_open_url_request_take_v1"));
        auto load = reinterpret_cast<CrackOpenURLRequestLoadV1>(dlsym(handle, "cef_crack_open_url_request_load_v1"));
        auto discard = reinterpret_cast<CrackOpenURLRequestDiscardV1>(dlsym(handle, "cef_crack_open_url_request_discard_v1"));
        dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
        if (take && load && discard) {
            g_openURLRequestTake = take;
            g_openURLRequestLoad = load;
            g_openURLRequestDiscard = discard;
        }
    }
    if (void* handle = OpenLoadedCEFFramework()) {
        auto start = reinterpret_cast<CrackShutdownConfirmationStartV1>(dlsym(handle, "cef_crack_shutdown_confirmation_start_v1"));
        auto cancel = reinterpret_cast<CrackShutdownConfirmationCancelV1>(dlsym(handle, "cef_crack_shutdown_confirmation_cancel_v1"));
        auto closeBrowser = reinterpret_cast<CrackShutdownConfirmationCloseBrowserV1>(
            dlsym(handle, "cef_crack_shutdown_confirmation_close_browser_v1"));
        dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
        if (start && cancel && closeBrowser) {
            g_shutdownConfirmationStart = start;
            g_shutdownConfirmationCancel = cancel;
            g_shutdownConfirmationCloseBrowser = closeBrowser;
        }
    }
    if (void* handle = OpenLoadedCEFFramework()) {
        auto enableBasic = reinterpret_cast<CrackAccessibilityModeV1>(dlsym(handle, "cef_crack_accessibility_enable_basic_v1"));
        auto enableScreenReader = reinterpret_cast<CrackAccessibilityModeV1>(dlsym(handle, "cef_crack_accessibility_enable_screen_reader_v1"));
        auto disable = reinterpret_cast<CrackAccessibilityModeV1>(dlsym(handle, "cef_crack_accessibility_disable_v1"));
        dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
        if (enableBasic && enableScreenReader && disable) {
            g_accessibilityEnableBasic = enableBasic;
            g_accessibilityEnableScreenReader = enableScreenReader;
            g_accessibilityDisable = disable;
            // Requests that arrived before the engine was running.
            CrackUpdateWebAccessibility();
        }
    }
    if (void* handle = OpenLoadedCEFFramework()) {
        auto setHandler = reinterpret_cast<CrackPipHostSetHandlerV1>(dlsym(handle, "cef_crack_pip_host_set_handler_v1"));
        auto setViewport = reinterpret_cast<CrackPipHostSetViewportV1>(dlsym(handle, "cef_crack_pip_host_set_viewport_v1"));
        dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
        static const CrackPipHostHandlerV1 handler = {CrackPipHostAccepts, CrackPipHostCreated,
            CrackPipHostNaturalSizeChanged, CrackPipHostShow, CrackPipHostEnded, CrackPipHostEnded, CrackPipHostDestroyed};
        if (setHandler && setViewport && setHandler(&handler, nullptr, CrackPipHostDisplayVSync())) {
            g_pipHostSetViewport = setViewport;
        } else {
            NSLog(@"CrackCEF: no Picture in Picture host in the engine; Chromium's own window is used");
        }
    }
    return YES;
}

+ (BOOL)anotherInstanceWasNotified { return g_alreadyRunning; }
+ (void)setRelaunchHandler:(void (^)(NSArray<NSString*>*))handler { g_relaunchHandler = [handler copy]; }
+ (void)setStrayPageHandler:(void (^)(NSString*))handler { g_strayPageHandler = [handler copy]; }
+ (void)setProfileStrayPageHandler:(void (^)(NSString*, NSString*, NSString*))handler { g_profileStrayPageHandler = [handler copy]; }

+ (void)releasePrivateSession:(NSString*)sessionID {
    if (!sessionID.length) return;
    const std::string prefix = std::string("private:") + sessionID.UTF8String + ":";
    for (auto it = g_profileContexts.begin(); it != g_profileContexts.end();) {
        if (it->first.compare(0, prefix.size(), prefix) != 0) { ++it; continue; }
        CefRefPtr<CefRequestContext> context = it->second;
        g_readyProfileContexts.erase(std::remove_if(g_readyProfileContexts.begin(), g_readyProfileContexts.end(),
            [&](const CefRefPtr<CefRequestContext>& ready) { return ready->IsSame(context); }),
            g_readyProfileContexts.end());
        it = g_profileContexts.erase(it);
    }
}
+ (BOOL)isExtensionWindow:(NSWindow*)window { return window && [g_extensionWindows containsObject:window]; }
+ (BOOL)isWebContentKeyboardEvent:(NSEvent*)event {
    NSWindow* window = event.window ?: NSApp.keyWindow;
    if (!window) return NO;
    NSView* responder = [window.firstResponder isKindOfClass:[NSView class]] ? (NSView*)window.firstResponder : nil;
    for (CrackBrowser* browser in [g_allBrowsers allObjects]) {
        if (browser.hostWindow && window == browser.hostWindow) return YES;
        if (responder && [responder isDescendantOf:browser.containerView]) return YES;
    }
    return NO;
}
+ (BOOL)isPageWindow:(NSWindow*)window {
    for (CrackBrowser* b in g_allBrowsers) if (window && (b.hostWindow == window || b.chromeWindow == window)) return YES;
    return NO;
}

static void CrackExternalProtocolPresent(uint64_t requestID, int browserID, const char* url, const char* origin,
                                         const char* programName, bool mayRemember, void*) {
    CrackExternalProtocolRequest* request = [CrackExternalProtocolRequest new];
    request.identifier = requestID;
    request.URLString = CrackStringFromUTF8(url);
    request.origin = CrackStringFromUTF8(origin);
    request.programName = CrackStringFromUTF8(programName);
    request.mayRemember = mayRemember;
    if (!g_externalProtocolRequests) g_externalProtocolRequests = [NSMutableDictionary dictionary];
    g_externalProtocolRequests[@(requestID)] = request;
    for (CrackBrowser* b in [g_allBrowsers allObjects]) {
        CefRefPtr<CefBrowser> cef = [b cefBrowser];
        if (!cef || cef->GetIdentifier() != browserID || b.isClosed) continue;
        request.browser = b;
        id<CrackBrowserDelegate> delegate = b.delegate;
        if ([delegate respondsToSelector:@selector(browser:requestsExternalProtocolLaunch:)]) {
            [delegate browser:b requestsExternalProtocolLaunch:request];
            return;
        }
        break;
    }
    [request respond:CrackExternalProtocolResponseCancel];
}

static void CrackExternalProtocolWithdrawn(uint64_t requestID, void*) {
    CrackExternalProtocolRequest* request = g_externalProtocolRequests[@(requestID)];
    if (!request) return;
    [g_externalProtocolRequests removeObjectForKey:@(requestID)];
    request.finished = YES;
    CrackBrowser* b = request.browser;
    id<CrackBrowserDelegate> delegate = b.delegate;
    if (b && [delegate respondsToSelector:@selector(browser:didWithdrawExternalProtocolLaunch:)]) {
        [delegate browser:b didWithdrawExternalProtocolLaunch:request];
    }
}

static CrackBrowser* CrackPipHostBrowser(int browserID) {
    for (CrackBrowser* b in [g_allBrowsers allObjects]) {
        CefRefPtr<CefBrowser> cef = [b cefBrowser];
        if (cef && cef->GetIdentifier() == browserID && !b.isClosed) return b;
    }
    return nil;
}

static bool CrackPipHostAccepts(int browserID, void*) {
    CrackBrowser* b = CrackPipHostBrowser(browserID);
    id<CrackBrowserDelegate> delegate = b.delegate;
    return [delegate respondsToSelector:@selector(browserHostsPictureInPictureVideo:)] &&
        [delegate respondsToSelector:@selector(browser:showPictureInPictureVideoView:videoSize:)] &&
        [delegate browserHostsPictureInPictureVideo:b];
}

static void CrackPipHostCreated(int64_t hostID, int browserID, void* nsView, int, int, void*) {
    CrackPipHost* host = [CrackPipHost new];
    host.identifier = hostID;
    host.browser = CrackPipHostBrowser(browserID);
    host.view = (__bridge NSView*)nsView;
    if (!g_pipHosts) g_pipHosts = [NSMutableDictionary dictionary];
    g_pipHosts[@(hostID)] = host;
}

static void CrackPipHostNaturalSizeChanged(int64_t hostID, int width, int height, void*) {
    CrackPipHost* host = g_pipHosts[@(hostID)];
    if (!host) return;
    host.videoSize = NSMakeSize(width, height);
    if (!host.shown) return;
    CrackBrowser* b = host.browser;
    id<CrackBrowserDelegate> delegate = b.delegate;
    if ([delegate respondsToSelector:@selector(browser:didChangePictureInPictureVideoSize:)]) {
        [delegate browser:b didChangePictureInPictureVideoSize:host.videoSize];
    }
}

static bool CrackPipHostShow(int64_t hostID, void*) {
    CrackPipHost* host = g_pipHosts[@(hostID)];
    CrackBrowser* b = host.browser;
    id<CrackBrowserDelegate> delegate = b.delegate;
    if (!host || !b || b.isClosed ||
        ![delegate respondsToSelector:@selector(browser:showPictureInPictureVideoView:videoSize:)]) return false;
    host.shown = YES;
    if ([delegate browser:b showPictureInPictureVideoView:host.view videoSize:host.videoSize]) return true;
    host.shown = NO;
    return false;
}

// The engine reports the end of a session as `hide` and a page going away as
// `close`; the shell takes its window down for both.
static void CrackPipHostEnded(int64_t hostID, void*) {
    CrackPipHost* host = g_pipHosts[@(hostID)];
    if (!host.shown) return;
    host.shown = NO;
    CrackBrowser* b = host.browser;
    id<CrackBrowserDelegate> delegate = b.delegate;
    if ([delegate respondsToSelector:@selector(browserHidePictureInPictureVideo:)]) {
        [delegate browserHidePictureInPictureVideo:b];
    }
}

static void CrackPipHostDestroyed(int64_t hostID, void* context) {
    CrackPipHostEnded(hostID, context);
    // The engine has released the video's compositor: the view draws nothing
    // from here on, so it leaves whatever window still holds it.
    [g_pipHosts[@(hostID)].view removeFromSuperview];
    [g_pipHosts removeObjectForKey:@(hostID)];
}

static void CrackKeyEventConsumed(int browserID, void* nsEvent, int eventType, bool editable, void*) {
    NSEvent* event = (__bridge NSEvent*)nsEvent;
    if (![event isKindOfClass:NSEvent.class]) return;
    // The renderer acknowledges a key after handling it, so a query sent now
    // is answered after any edit the key made.
    CrackScheduleWebUndoStateRefresh();
    for (CrackBrowser* b in [g_allBrowsers allObjects]) {
        CefRefPtr<CefBrowser> cef = [b cefBrowser];
        if (!cef || cef->GetIdentifier() != browserID || b.isClosed) continue;
        id<CrackBrowserDelegate> delegate = b.delegate;
        if ([delegate respondsToSelector:@selector(browser:didAcknowledgeKeyEvent:eventType:consumed:fromDebugger:focusedEditableField:)]) {
            [delegate browser:b didAcknowledgeKeyEvent:event eventType:eventType consumed:YES
                 fromDebugger:NO focusedEditableField:editable];
        }
        return;
    }
}

static __weak id<CrackExtensionPopupHost> g_extensionPopupHost = nil;

static void CrackExtensionPopupOpened(uint64_t popupID, void* nsView, int width, int height,
                                      int browserID, const char* extensionID, void*) {
    id<CrackExtensionPopupHost> host = g_extensionPopupHost;
    NSView* view = (__bridge NSView*)nsView;
    if (!host || ![view isKindOfClass:NSView.class]) {
        if (LoadExtensionPopupEngine().available()) LoadExtensionPopupEngine().close(popupID);
        return;
    }
    CrackBrowser* owner = nil;
    for (CrackBrowser* b in [g_allBrowsers allObjects]) {
        CefRefPtr<CefBrowser> cef = [b cefBrowser];
        if (cef && cef->GetIdentifier() == browserID && !b.isClosed) { owner = b; break; }
    }
    [host extensionPopupOpened:popupID view:view size:NSMakeSize(MAX(width, 0), MAX(height, 0))
                       browser:owner extensionID:extensionID ? @(extensionID) : @""];
}

static void CrackExtensionPopupResized(uint64_t popupID, int width, int height, void*) {
    [g_extensionPopupHost extensionPopup:popupID didResize:NSMakeSize(MAX(width, 0), MAX(height, 0))];
}

static void CrackExtensionPopupClosed(uint64_t popupID, void*) {
    [g_extensionPopupHost extensionPopupClosed:popupID];
}

static bool CrackExtensionPopupUnhandledKey(uint64_t popupID, void* nsEvent, void*) {
    NSEvent* event = (__bridge NSEvent*)nsEvent;
    id<CrackExtensionPopupHost> host = g_extensionPopupHost;
    return host && [event isKindOfClass:NSEvent.class] && [host extensionPopup:popupID handleUnhandledKeyEvent:event];
}

+ (BOOL)hasExtensionPopupHosting { return LoadExtensionPopupEngine().available(); }

+ (void)setExtensionPopupHost:(id<CrackExtensionPopupHost>)host {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    g_extensionPopupHost = host;
    if (!engine.available()) return;
    // Crack runs extension keyboard shortcuts itself, after the page and the
    // menu (runExtensionShortcutForUnhandledKeyEvent:), whenever it hosts
    // extension UI; without both exports Chrome keeps its own handling.
    if (engine.commandKey && engine.commandSetHandled) engine.commandSetHandled(host != nil);
    if (!host) { engine.setHandler(nullptr, nullptr); return; }
    static const CrackExtensionPopupHandlerV1 handler = {
        CrackExtensionPopupOpened, CrackExtensionPopupResized, CrackExtensionPopupClosed,
        CrackExtensionPopupUnhandledKey,
    };
    engine.setHandler(&handler, nullptr);
}

+ (void)closeExtensionPopup:(uint64_t)popupID {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    if (engine.available()) engine.close(popupID);
}

+ (BOOL)focusExtensionPopup:(uint64_t)popupID {
    const ExtensionPopupEngine& engine = LoadExtensionPopupEngine();
    return engine.available() && engine.focus(popupID);
}

+ (BOOL)hasKeyEventAcknowledgements { return g_keyEventAcknowledgements; }

+ (void)runMessageLoop { CefRunMessageLoop(); }
+ (void)quitMessageLoop { CrackQuitMessageLoop(); }
+ (void)shutdown {
    if (!g_runtimeInitialized) return;
    if (g_setDetachedDownloadObserver && CefCurrentlyOn(TID_UI)) g_setDetachedDownloadObserver(nullptr);
    g_setDetachedDownloadObserver = nullptr;
    [g_downloadObservations removeAllObjects];
    g_readyProfileContexts.clear();
    g_profileContexts.clear();
    // AppKit pane views can outlive Chromium. Destroy their compositor owners
    // while the GPU/HostFrameSink infrastructure still exists.
    if (LoadPaneHostEngine().shutdown) LoadPaneHostEngine().shutdown();
    if (g_keyEventAcknowledgements && CefCurrentlyOn(TID_UI)) {
        if (CrackKeyEventAckSetHandlerV1 setHandler = ResolveKeyEventAckSetter()) setHandler(nullptr, nullptr);
    }
    g_keyEventAcknowledgements = false;
    // Withdraws outstanding prompts before their pages go away.
    if (g_externalProtocolSetHandler && CefCurrentlyOn(TID_UI)) g_externalProtocolSetHandler(nullptr, nullptr);
    g_externalProtocolSetHandler = nullptr;
    g_externalProtocolRespond = nullptr;
    g_shutdownConfirmationStart = nullptr;
    g_shutdownConfirmationCancel = nullptr;
    g_shutdownConfirmationCloseBrowser = nullptr;
    CefShutdown();
    g_runtimeInitialized = false;
}

+ (BOOL)askPagesBeforeTermination:(void (^)(BOOL proceed))completion {
    NSAssert(NSThread.isMainThread, @"The quit is decided on the main thread");
    if (g_terminationCompletion) return YES;
    g_terminationConfirmed = false;
    // An engine without the layer cannot ask; the pages are then closed unasked.
    if (!g_shutdownConfirmationStart || g_quitting) return NO;
    const uintptr_t request = ++g_terminationRequest;
    g_terminationCompletion = [completion copy];
    const int started = g_shutdownConfirmationStart(&CrackTerminationAnswered, reinterpret_cast<void*>(request));
    if (started == 1) return YES;
    g_terminationCompletion = nil;
    if (started < 0) {
        // A page refused before the call returned.
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        return YES;
    }
    // 2: no page has anything to say. 0: the engine is not in a state to ask.
    g_terminationConfirmed = started == 2;
    return NO;
}

+ (BOOL)isAskingPagesBeforeTermination { return CrackTerminationIsAsking(); }

+ (void)cancelTerminationConfirmation {
    NSAssert(NSThread.isMainThread, @"The quit is decided on the main thread");
    const bool pending = g_terminationCompletion != nil || g_terminationConfirmed;
    g_terminationCompletion = nil;
    ++g_terminationRequest;
    g_terminationConfirmed = false;
    if (pending && !g_quitting && g_shutdownConfirmationCancel) g_shutdownConfirmationCancel();
}

+ (void)closeAllBrowsersAndQuit {
    // An unanswered question no longer matters; its pages leave unasked.
    g_terminationCompletion = nil;
    ++g_terminationRequest;
    g_quitting = true;
    if (g_strayClient) g_strayClient->CloseWindows();
    NSArray<CrackBrowser*>* all = [g_allBrowsers allObjects];
    if (all.count == 0 || g_liveBrowsers <= 0) {
        CrackQuitMessageLoop();
        return;
    }
    for (CrackBrowser* b in all) [b close];
}

+ (NSInteger)liveBrowserCount { return g_liveBrowsers; }
+ (NSString*)chromiumVersion {
    return [NSString stringWithFormat:@"%d.%d.%d.%d", CHROME_VERSION_MAJOR, CHROME_VERSION_MINOR,
            CHROME_VERSION_BUILD, CHROME_VERSION_PATCH];
}
+ (NSString*)cefVersion { return @CEF_VERSION; }
+ (BOOL)hasBrowserDevTools { return g_cdpEnabled && g_cdpWriteFD >= 0; }
+ (void)setBrowserDevToolsEventHandler:(void (^)(NSString*, NSString*, NSString* _Nullable))handler {
    g_cdpEventHandler = [handler copy];
}
+ (void)sendBrowserDevToolsMethod:(NSString*)method params:(NSString*)params
                       completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
    [self sendBrowserDevToolsMethod:method params:params sessionID:nil completion:completion];
}
+ (void)sendBrowserDevToolsMethod:(NSString*)method params:(NSString*)params sessionID:(NSString*)sessionID
                       completion:(void (^)(NSString* _Nullable, NSString* _Nullable))completion {
    if (!g_cdpEnabled || g_cdpWriteFD < 0) {
        NSString* reason = [NSString stringWithFormat:@"no DevTools pipe: %s", g_cdpFailure[0] ? g_cdpFailure : "not enabled"];
        fprintf(stderr, "CrackCDP: rejected method=%s reason=%s\n", method.UTF8String, reason.UTF8String);
        completion(nil, reason); return;
    }
    int messageID = ++g_cdpNextID;
    g_cdpPending[@(messageID)] = [completion copy];
    if (CrackCDPVerbose()) fprintf(stderr, "CrackCDP: send id=%d method=%s\n", messageID, method.UTF8String);
    NSString* session = sessionID.length ? [NSString stringWithFormat:@",\"sessionId\":\"%@\"", sessionID] : @"";
    NSString* message = [NSString stringWithFormat:@"{\"id\":%d,\"method\":\"%@\",\"params\":%@%@}", messageID, method,
                         params.length ? params : @"{}", session];
    NSMutableData* data = [[message dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [data appendBytes:"" length:1];
    const char* bytes = (const char*)data.bytes;
    for (size_t sent = 0; sent < data.length;) {
        ssize_t n = write(g_cdpWriteFD, bytes + sent, data.length - sent);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            snprintf(g_cdpFailure, sizeof(g_cdpFailure), "DevTools pipe write failed (%d: %s)", errno, strerror(errno));
            fprintf(stderr, "CrackCDP: %s\n", g_cdpFailure);
            CrackCDPCloseClient([NSString stringWithUTF8String:g_cdpFailure]);
            return;
        }
        sent += (size_t)n;
    }
}

@end

// MARK: - NSApplication subclass

// The verified system document-cycle defaults must reach AppKit before the
// general Command-to-CEF path. Status flags such as Caps Lock do not change
// this physical shortcut; Control/Option variants retain normal web routing.
static BOOL CrackIsNativeWindowCycleKey(NSEvent* event) {
    if (event.type != NSEventTypeKeyDown || event.keyCode != 50) return NO;
    const NSEventModifierFlags shortcutFlags = event.modifierFlags &
        (NSEventModifierFlagCommand | NSEventModifierFlagShift |
         NSEventModifierFlagControl | NSEventModifierFlagOption);
    return shortcutFlags == NSEventModifierFlagCommand ||
        shortcutFlags == (NSEventModifierFlagCommand | NSEventModifierFlagShift);
}


// Edit > Undo/Redo for page views (CrackWebUndoRoute.h). Menu validation and
// dispatch share this resolution: the key window's first responder when it is
// a page view, the browser hosting it and that browser's application undo
// manager. A page view no browser routes (DevTools, an extension popup) keeps
// its exact Cocoa command but still gets the generic titles.
static CrackWebUndoRoute* CrackResolveWebUndoRoute(id<CrackWebUndoPerformer> performer, SEL action, id target,
                                                   id firstResponder) {
    NSView* view = CrackWebUndoReceiver(action, target, firstResponder);
    if (!view) return nil;
    CrackBrowser* owner = nil;
    NSUndoManager* manager = nil;
    for (CrackBrowser* browser in [g_allBrowsers allObjects]) {
        NSView* render = FindRenderWidgetHostView(browser.hostWindow.contentView ?: browser.containerView);
        if (view != render || browser.isClosed ||
            ![browser.delegate respondsToSelector:@selector(applicationUndoManagerForBrowser:)]) continue;
        owner = browser;
        manager = [browser.delegate applicationUndoManagerForBrowser:browser];
        break;
    }
    const CrackWebUndoState state = owner ? [owner webUndoState] : CrackWebUndoStateUnknown;
    return [[CrackWebUndoRoute alloc] initWithWebView:view browser:owner applicationUndoManager:manager
                                             webState:state menuTracking:g_menuTrackingDepth > 0
                                            performer:performer];
}

// Menu validation replaces AppKit's choice only when a lookup sent to the first
// responder resolved to the page view itself. Explicit targets, including the
// route's own Cocoa fallback, keep ordinary traversal.
static id CrackWebUndoValidationTarget(id<CrackWebUndoPerformer> performer, SEL action, id target,
                                       id firstResponder, id resolved) {
    if (target || (action != @selector(undo:) && action != @selector(redo:))) return resolved;
    CrackWebUndoRoute* route = CrackResolveWebUndoRoute(performer, action, nil, firstResponder);
    if (!route || resolved != route.webView) return resolved;
    // An open menu asks the page again when its answer is not current; the
    // reply revalidates the menu (CrackWebUndoStateDidChange).
    CrackBrowser* browser = route.browser;
    if (route.menuTracking && browser && !route.webState.known && ![browser webUndoStateInFlight])
        [browser requestWebUndoState];
    return route;
}

static void CrackCollectWebUndoMenus(NSMenu* menu, NSMutableArray<NSMenu*>* found) {
    for (NSMenuItem* item in menu.itemArray) {
        if ((item.action == @selector(undo:) || item.action == @selector(redo:)) && ![found containsObject:menu])
            [found addObject:menu];
        if (item.submenu) CrackCollectWebUndoMenus(item.submenu, found);
    }
}

// A new answer from a page: an open menu shows it at once.
static void CrackWebUndoStateDidChange(void) {
    if (g_menuTrackingDepth <= 0) return;
    NSMutableArray<NSMenu*>* menus = [NSMutableArray array];
    if (NSMenu* main = NSApp.mainMenu) CrackCollectWebUndoMenus(main, menus);
    for (NSMenu* menu in menus) [menu update];
}

// Asks the page that would receive Undo/Redo, after page input settles, so the
// answer is usually current when a menu opens. Coalesces bursts of input.
static void CrackScheduleWebUndoStateRefresh(void) {
    static uint64_t token = 0;
    const uint64_t scheduled = ++token;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (scheduled != token || !g_runtimeInitialized || g_quitting) return;
        CrackWebUndoRoute* route = CrackResolveWebUndoRoute((id<CrackWebUndoPerformer>)NSApp, @selector(undo:), nil,
                                                            NSApp.keyWindow.firstResponder);
        [(CrackBrowser*)route.browser requestWebUndoState];
    });
}

@interface CrackApplication () <CefAppProtocol, CrackWebUndoPerformer>
- (BOOL)dispatchWebUndoRoute:(CrackWebUndoRoute*)route action:(SEL)action sender:(id)sender;
@end

@implementation CrackApplication {
    BOOL _handlingSendEvent;
    NSHashTable<NSEvent*>* _forwardedKeyEvents;
}

- (BOOL)isHandlingSendEvent { return _handlingSendEvent; }
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent { _handlingSendEvent = handlingSendEvent; }

static void* CrackVoiceOverObservationContext = &CrackVoiceOverObservationContext;

- (void)finishLaunching {
    [super finishLaunching];
    // VoiceOver's state, now and on every change, drives the complete web
    // accessibility mode (CrackUpdateWebAccessibility).
    [NSWorkspace.sharedWorkspace addObserver:self forKeyPath:@"voiceOverEnabled"
                                     options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                                     context:CrackVoiceOverObservationContext];
    // Edit > Undo/Redo: an open menu asks the page for its current answer and
    // is revalidated when the reply arrives (CrackWebUndoStateDidChange).
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil
                    usingBlock:^(NSNotification*) {
        ++g_menuTrackingDepth;
        CrackWebUndoRoute* route = CrackResolveWebUndoRoute((id<CrackWebUndoPerformer>)NSApp, @selector(undo:), nil,
                                                            NSApp.keyWindow.firstResponder);
        [(CrackBrowser*)route.browser requestWebUndoState];
    }];
    [center addObserverForName:NSMenuDidEndTrackingNotification object:nil queue:nil
                    usingBlock:^(NSNotification*) { if (g_menuTrackingDepth > 0) --g_menuTrackingDepth; }];
}

static BOOL CrackIsNativeWindowMenuSender(id sender, NSMenu* windowsMenu) {
    if (!windowsMenu || ![sender isKindOfClass:[NSMenuItem class]]) return NO;
    for (NSMenu* menu = [(NSMenuItem*)sender menu]; menu; menu = menu.supermenu) {
        if (menu == windowsMenu) return YES;
    }
    return NO;
}

- (id)targetForAction:(SEL)action to:(id)target from:(id)sender {
    id resolved = [super targetForAction:action to:target from:sender];
    if (action == @selector(undo:) || action == @selector(redo:))
        return CrackWebUndoValidationTarget(self, action, target, self.keyWindow.firstResponder, resolved);
    // Arc delegates these commands to its NSWindow. In Crack, AppKit otherwise
    // finds the nonresizable Chromium child first and disables Zoom/Fill/etc.
    // Resolve only native window-menu actions; editing, web zoom, auxiliary
    // windows and explicit document-window targets retain normal traversal.
    if (![resolved isKindOfClass:[NSWindow class]] || resolved != self.keyWindow ||
        !CrackIsNativeWindowMenuSender(sender, self.windowsMenu)) return resolved;
    id router = self.delegate;
    if (![router conformsToProtocol:@protocol(CrackApplicationNativeWindowRouting)]) return resolved;
    NSWindow* document = [(id<CrackApplicationNativeWindowRouting>)router
        crackApplication:self windowForNativeWindowCommand:(NSWindow*)resolved];
    if (!document || document == resolved) return resolved;
    return [super targetForAction:action to:document from:sender] ?: resolved;
}

- (BOOL)sendAction:(SEL)action to:(id)target from:(id)sender {
    // NSMenu validation and invocation can resolve their targets separately.
    // Pass the same document target explicitly when dispatching the action.
    if (CrackIsNativeWindowMenuSender(sender, self.windowsMenu)) {
        id documentTarget = [self targetForAction:action to:target from:sender];
        if (documentTarget) target = documentTarget;
    }
    if (action == @selector(undo:) || action == @selector(redo:)) {
        // This is the native menu-command boundary, after Chromium/JavaScript
        // processed the key. OnKeyEvent is too early on macOS: native Undo has
        // not executed yet there. Never redirect native fields or DevTools.
        CrackWebUndoRoute* route = CrackResolveWebUndoRoute(self, action, target, self.keyWindow.firstResponder);
        if (route) return [self dispatchWebUndoRoute:route action:action sender:sender];
    }
    return [super sendAction:action to:target from:sender];
}

- (void)performWebUndoRoute:(CrackWebUndoRoute*)route action:(SEL)action sender:(id)sender {
    [self dispatchWebUndoRoute:route action:action sender:sender];
}

// The page edits first; only the engine's genuine "not handled" result reaches
// the application undo manager. Without that manager, or on an engine without
// the native edit transport, the page view receives the exact Cocoa command.
- (BOOL)dispatchWebUndoRoute:(CrackWebUndoRoute*)route action:(SEL)action sender:(id)sender {
    const BOOL redo = action == @selector(redo:);
    CrackBrowser* browser = route.browser;
    NSUndoManager* manager = route.applicationUndoManager;
    if (browser && manager) {
        __weak CrackBrowser* weak_browser = browser;
        __weak NSUndoManager* weak_manager = manager;
        BOOL sent = [browser performNativeEditCommand:redo ? @"Redo" : @"Undo" completion:^(BOOL handled) {
            CrackBrowser* source = weak_browser;
            NSUndoManager* source_manager = weak_manager;
            if (handled || !source || source.isClosed || !source_manager ||
                ![source.delegate respondsToSelector:@selector(applicationUndoManagerForBrowser:)] ||
                [source.delegate applicationUndoManagerForBrowser:source] != source_manager) return;
            if (redo) { if (source_manager.canRedo) [source_manager redo]; }
            else { if (source_manager.canUndo) [source_manager undo]; }
        }];
        if (sent) return YES;
    }
    return [super sendAction:action to:route.webView from:sender];
}

// Observe only the public AppKit queue-return boundary; preserve its requested
// mask/mode/dequeue behavior. A tracking loop can fetch events separately from
// NSApplication.sendEvent, so entry diagnostics alone cannot cover that path.
- (NSEvent*)nextEventMatchingMask:(NSEventMask)mask
                       untilDate:(NSDate*)expiration
                          inMode:(NSString*)mode
                         dequeue:(BOOL)dequeue {
    NSEvent* event = [super nextEventMatchingMask:mask untilDate:expiration inMode:mode dequeue:dequeue];
    if ((event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) && event.keyCode == 53) {
        CrackCaptureKeyRoutingTrace(self, event, @"nextEvent.return", @{
            @"requestedMask": @(mask), @"requestedMode": mode ?: @"nil", @"dequeue": @(dequeue),
            @"keyDownIncluded": @((mask & NSEventMaskKeyDown) != 0),
            @"keyUpIncluded": @((mask & NSEventMaskKeyUp) != 0)
        });
    }
    return event;
}

// Chrome's rule: when a web view has focus, ⌘-shortcuts go to the page
// first and only reach the menu bar if the page leaves them alone (so ⌘F in
// Google Docs or ⌘← in a text field keep working). Reserved shortcuts are
// taken in OnPreKeyEvent, the rest in OnKeyEvent. Keys the page leaves alone
// come back here from Chromium's CommandDispatcher (redispatchKeyEvent:), and
// those must take the normal path so the menu bar sees them: ⌘C/⌘V/⌘X/⌘A/⌘Z
// only exist as Edit menu items sent to the page's first responder.
- (void)sendEvent:(NSEvent*)event {
    CrackCaptureKeyRoutingTrace(self, event, @"entry");
    // A page's earlier Undo/Redo answer is no longer current after its input.
    if (CrackEventMayEditPage(event, self.keyWindow.firstResponder)) {
        ++g_webUndoEventSequence;
        CrackScheduleWebUndoStateRefresh();
    }
    CefScopedSendingEvent sendingEventScoper;
    // Preserve the CEF sending-event scope while owned native panels get their
    // source-bound handler before AppKit's menu/global shortcut interception.
    id nativeRouter = self.delegate;
    if (event.type == NSEventTypeKeyDown &&
        [nativeRouter conformsToProtocol:@protocol(CrackApplicationNativeKeyRouting)] &&
        [(id<CrackApplicationNativeKeyRouting>)nativeRouter crackApplication:self handleNativeKeyEvent:event]) {
        CrackCaptureKeyRoutingTrace(self, event, @"nativeRouter");
        return;
    }
    if ([_forwardedKeyEvents containsObject:event]) {
        [_forwardedKeyEvents removeObject:event];
        CrackCaptureKeyRoutingTrace(self, event, @"redispatch");
        [super sendEvent:event];
        return;
    }
    if (CrackIsNativeWindowCycleKey(event)) {
        CrackCaptureKeyRoutingTrace(self, event, @"nativeWindowCycle");
        [super sendEvent:event];
        return;
    }
    if (event.type == NSEventTypeKeyDown && CrackHasNativePageKeyboardResponder(self.keyWindow)) {
        CrackCaptureKeyRoutingTrace(self, event, @"nativePageResponder");
        [super sendEvent:event];
        return;
    }
    if (event.type == NSEventTypeKeyDown && (event.modifierFlags & NSEventModifierFlagCommand)) {
        NSWindow* key = self.keyWindow;
        NSResponder* fr = key.firstResponder;
        if ([fr isKindOfClass:[NSView class]]) {
            NSView* v = (NSView*)fr;
            for (CrackBrowser* b in [g_allBrowsers allObjects]) {
                if ([v isDescendantOf:b.containerView] || (b.hostWindow && key == b.hostWindow)) {
                    if (!_forwardedKeyEvents) _forwardedKeyEvents = [NSHashTable weakObjectsHashTable];
                    [_forwardedKeyEvents addObject:event];
                    CrackCaptureKeyRoutingTrace(self, event, @"cefCommandFastPath");
                    [key sendEvent:event];
                    return;
                }
            }
        }
    }
    CrackCaptureKeyRoutingTrace(self, event, @"appKit");
    [super sendEvent:event];
}

// Pages, DevTools and panels are child windows docked over the main window, and
// the page is usually key. Window managers (Rectangle, Magnet, Raycast) move
// the AX focused window, which tore the page off its dock instead of moving
// Crack; hand them the top-level window the child belongs to.
static id CrackTopLevelWindow(id element) {
    if (![element isKindOfClass:[NSWindow class]]) return element;
    NSWindow* w = element;
    while (w.parentWindow) w = w.parentWindow;
    return w;
}

- (id)accessibilityFocusedWindow { return CrackTopLevelWindow([super accessibilityFocusedWindow]); }
- (id)accessibilityMainWindow { return CrackTopLevelWindow([super accessibilityMainWindow]); }

// An assistive client that reads the application's role is using it: hold the
// basic web accessibility mode from then on, as Arc does.
- (NSAccessibilityRole)accessibilityRole {
    CrackRequestBasicWebAccessibility();
    return [super accessibilityRole];
}

// AXManualAccessibility (the attribute clients set on Chromium based apps) or
// AXEnhancedUserInterface set to true asks for the basic mode. Like Arc, the
// application takes no other attribute through this method and does nothing
// for false.
- (void)accessibilitySetValue:(id)value forAttribute:(NSAccessibilityAttributeName)attribute {
    if (![attribute isEqualToString:@"AXManualAccessibility"] &&
        ![attribute isEqualToString:@"AXEnhancedUserInterface"]) return;
    if ([value isKindOfClass:[NSNumber class]] && [value boolValue]) CrackRequestBasicWebAccessibility();
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id>*)change context:(void*)context {
    if (context != CrackVoiceOverObservationContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    const bool running = [change[NSKeyValueChangeNewKey] respondsToSelector:@selector(boolValue)] &&
        [change[NSKeyValueChangeNewKey] boolValue];
    dispatch_block_t update = ^{
        g_accessibilityVoiceOverRunning = running;
        CrackUpdateWebAccessibility();
    };
    if (NSThread.isMainThread) update(); else dispatch_async(dispatch_get_main_queue(), update);
}

// Cmd-Q, the Dock, logout: give the delegate a say, then tear Chromium down
// in order (browsers first, then the message loop, then CefShutdown in main).
- (void)terminate:(id)sender {
    // A quit that is waiting for its pages' answers is not started again.
    if (CrackTerminationIsAsking()) return;
    id<NSApplicationDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(applicationShouldTerminate:)]) {
        NSApplicationTerminateReply reply = [delegate applicationShouldTerminate:self];
        if (reply == NSTerminateCancel) return;
    }
    [CrackCEFRuntime closeAllBrowsersAndQuit];
}

@end
