#import "CrackWebUndoRoute.h"


const CrackWebUndoState CrackWebUndoStateUnknown = {NO, NO, NO};

BOOL CrackIsWebContentView(NSView* view) {
    return view && [NSStringFromClass(view.class) hasPrefix:@"RenderWidgetHostViewCocoa"];
}

NSView* CrackWebUndoReceiver(SEL action, id target, id firstResponder) {
    if (action != @selector(undo:) && action != @selector(redo:)) return nil;
    if (![firstResponder isKindOfClass:NSView.class] || (target && target != firstResponder)) return nil;
    return CrackIsWebContentView(firstResponder) ? firstResponder : nil;
}

BOOL CrackEventMayEditPage(NSEvent* event, id keyFirstResponder) {
    switch (event.type) {
        case NSEventTypeKeyDown:
            return [keyFirstResponder isKindOfClass:NSView.class] && CrackIsWebContentView(keyFirstResponder);
        case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp:
        case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp:
        case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp: {
            NSView* content = event.window.contentView;
            // hitTest: takes the point in the receiver's superview; the frame
            // view has none, so that is the window's own coordinate space.
            NSView* root = content.superview ?: content;
            for (NSView* view = [root hitTest:event.locationInWindow]; view; view = view.superview) {
                if (CrackIsWebContentView(view)) return YES;
            }
            return NO;
        }
        default:
            return NO;
    }
}

// The generic titles exactly as a window's undo manager writes them when it
// has no named action. (undoMenuTitleForUndoActionName: with an empty name
// leaves a trailing space.)
static NSUndoManager* CrackWebUndoTitleFormatter(void) {
    static NSUndoManager* formatter = nil;
    if (!formatter) formatter = [NSUndoManager new];
    return formatter;
}

@implementation CrackWebUndoRoute {
    id<CrackWebUndoPerformer> _performer;
}

- (instancetype)initWithWebView:(NSView*)webView
                         browser:(id)browser
          applicationUndoManager:(NSUndoManager*)manager
                        webState:(CrackWebUndoState)webState
                    menuTracking:(BOOL)menuTracking
                       performer:(id<CrackWebUndoPerformer>)performer {
    if ((self = [super init])) {
        _webView = webView;
        _browser = browser;
        _applicationUndoManager = manager;
        _webState = webState;
        _menuTracking = menuTracking;
        _performer = performer;
    }
    return self;
}

- (IBAction)undo:(id)sender { [_performer performWebUndoRoute:self action:@selector(undo:) sender:sender]; }
- (IBAction)redo:(id)sender { [_performer performWebUndoRoute:self action:@selector(redo:) sender:sender]; }

// The page view's own answer, asked the way AppKit asks a validator.
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    NSView* view = _webView;
    if ([(id)item isKindOfClass:NSMenuItem.class] && [view respondsToSelector:@selector(validateMenuItem:)])
        return [(id<NSMenuItemValidation>)view validateMenuItem:(NSMenuItem*)item];
    if ([view respondsToSelector:@selector(validateUserInterfaceItem:)])
        return [(id<NSUserInterfaceValidations>)view validateUserInterfaceItem:item];
    return YES;
}

- (BOOL)validateMenuItem:(NSMenuItem*)item {
    const BOOL page = [self validateUserInterfaceItem:item];
    const BOOL redo = item.action == @selector(redo:);
    if (!redo && item.action != @selector(undo:)) return page;
    NSUndoManager* manager = _applicationUndoManager;
    NSUndoManager* formatter = CrackWebUndoTitleFormatter();
    NSString* title = redo ? formatter.redoMenuItemTitle : formatter.undoMenuItemTitle;
    BOOL enabled = page;
    if (page && _webState.known) {
        const BOOL web = redo ? _webState.canRedo : _webState.canUndo;
        const BOOL application = !web && manager && (redo ? manager.canRedo : manager.canUndo);
        if (application) title = redo ? manager.redoMenuItemTitle : manager.undoMenuItemTitle;
        if (!web && !application && _menuTracking) enabled = NO;
    }
    if (![item.title isEqualToString:title]) item.title = title;
    return enabled;
}

@end
