#ifndef CRACK_WEB_UNDO_ROUTE_H_
#define CRACK_WEB_UNDO_ROUTE_H_

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@class CrackWebUndoRoute;

/// Runs Edit > Undo or Redo for a resolved route.
@protocol CrackWebUndoPerformer <NSObject>
- (void)performWebUndoRoute:(CrackWebUndoRoute*)route action:(SEL)action sender:(nullable id)sender;
@end

/// What the page reported about its own Undo and Redo: whether the native
/// commands would be handled now. Unknown until the engine answers, and again
/// after any later event that may have edited the page.
typedef struct {
    BOOL known;
    BOOL canUndo;
    BOOL canRedo;
} CrackWebUndoState;

FOUNDATION_EXTERN const CrackWebUndoState CrackWebUndoStateUnknown;

/// Edit > Undo and Redo while a page view would receive them.
///
/// Chromium's page view validates both items itself: it enables them for any
/// main-frame page and never sets their titles, so the items keep the names
/// the window's undo manager wrote the last time it validated them (for
/// example "Redo Archive Tab" while a text field on the page has focus).
/// Arc shows the same stale names. Crack adapts this.
///
/// Dispatch offers the command to the page first and to the application undo
/// history only when the page did not handle it. While the page's answer is
/// known, the items show what that would do: the page's generic Undo or Redo
/// when the page would handle it, otherwise the application history's named
/// action, otherwise a disabled item in an open menu. A key equivalent keeps
/// the item enabled, because the page can change its undo history without an
/// event the browser sees; the command itself then decides. While the answer
/// is unknown (an engine without the state query, or an event since the last
/// answer) the items show the generic titles and the page view's own answer.
///
/// Menu validation and dispatch share one resolution: the page view, the
/// browser hosting it and that browser's application undo manager.
@interface CrackWebUndoRoute : NSObject <NSMenuItemValidation, NSUserInterfaceValidations>
- (instancetype)initWithWebView:(NSView*)webView
                         browser:(nullable id)browser
          applicationUndoManager:(nullable NSUndoManager*)manager
                        webState:(CrackWebUndoState)webState
                    menuTracking:(BOOL)menuTracking
                       performer:(id<CrackWebUndoPerformer>)performer NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@property (nonatomic, readonly) NSView* webView;
/// The browser hosting the page view, when that browser routes application
/// undo. Opaque here; the bridge owns its type.
@property (nonatomic, readonly, weak, nullable) id browser;
@property (nonatomic, readonly, weak, nullable) NSUndoManager* applicationUndoManager;
@property (nonatomic, readonly) CrackWebUndoState webState;
/// YES while a menu is open (tracking), NO for a key equivalent.
@property (nonatomic, readonly) BOOL menuTracking;
- (IBAction)undo:(nullable id)sender;
- (IBAction)redo:(nullable id)sender;
@end

/// YES for Chromium's page view (RenderWidgetHostViewCocoa).
FOUNDATION_EXTERN BOOL CrackIsWebContentView(NSView* _Nullable view);

/// The page view that receives Undo or Redo sent to the first responder, or
/// to that responder explicitly: the first responder itself when it is a page
/// view. Nil for any other action, responder or explicit target, which keep
/// ordinary Cocoa dispatch (native text fields among them).
FOUNDATION_EXTERN NSView* _Nullable CrackWebUndoReceiver(SEL action, id _Nullable target, id _Nullable firstResponder);

/// YES when an event may edit a page, so an earlier answer about the page's
/// Undo/Redo is no longer current: a key down while a page view is the key
/// window's first responder, or a mouse press or release on a page view.
/// Clicks in the menu bar, the sidebar or other native views do not count.
FOUNDATION_EXTERN BOOL CrackEventMayEditPage(NSEvent* event, id _Nullable keyFirstResponder);

NS_ASSUME_NONNULL_END

#endif  // CRACK_WEB_UNDO_ROUTE_H_
