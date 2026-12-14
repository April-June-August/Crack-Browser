// Dock tile plug-in: keeps the selected app icon on Crack's Dock tile while Crack is
// not running. The Dock loads it from Contents/PlugIns (NSDockTilePlugIn in the app's
// Info.plist). Crack posts the selected icon as a distributed notification; the
// plug-in remembers it and draws it again whenever the Dock hands it a tile.
//
//
// Arc's plug-in draws flat pictures from its own catalog, the default icon included.
// Crack's icons are layered: each alternate icon is a bundle in this plug-in's
// Resources/AppIcons whose icon the system draws in the current icon style. The
// default icon is drawn the same way from the app's Resources/AppIcons/Original.xpc,
// which shares the app's own icon catalog. Leaving the tile to the Dock instead
// shows whatever icon the Dock cached for the app, which can be an alternate icon
// the app has since removed.

#import <AppKit/AppKit.h>

static NSString *const CrackIconKey = @"appIcon";
static NSString *const CrackOriginalIcon = @"original";
// Posted by AppKit when the system icon style (default, dark, clear, tinted) changes.
static NSString *const CrackIconStyleDidChange = @"NSWorkspaceIconAppearanceConfigurationDidChangeNotification";

@interface CrackDockTilePlugIn : NSObject <NSDockTilePlugIn>
@end

@implementation CrackDockTilePlugIn {
    NSDockTile *_dockTile;
    id _iconObserver;
    NSArray *_styleObservers;
}

// The app this plug-in belongs to: …/Crack.app/Contents/PlugIns/<plug-in>.
- (NSString *)appIdentifier {
    NSURL *app = [NSBundle bundleForClass:self.class].bundleURL.URLByDeletingLastPathComponent
                     .URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
    return [NSBundle bundleWithURL:app].bundleIdentifier ?: @"com.mayjunejuly.crack";
}

// The plug-in host is shared by every app's plug-in, and so are its defaults.
- (NSString *)cacheKey {
    return [@"CrackDockTilePlugIn.AppIcon." stringByAppendingString:self.appIdentifier];
}

- (void)setDockTile:(NSDockTile *)dockTile {
    if (_iconObserver) {
        [NSDistributedNotificationCenter.defaultCenter removeObserver:_iconObserver];
        _iconObserver = nil;
    }
    for (id observer in _styleObservers) {
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:observer];
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    }
    _styleObservers = nil;
    _dockTile = dockTile;
    if (!dockTile) return;

    [self applyCachedIcon];
    __weak typeof(self) weakSelf = self;
    NSString *name = [self.appIdentifier stringByAppendingString:@".toDockTilePlugIn"];
    _iconObserver = [NSDistributedNotificationCenter.defaultCenter
        addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) { [weakSelf receive:notification]; }];
    NSMutableArray *observers = [NSMutableArray array];
    for (NSNotificationCenter *center in @[NSWorkspace.sharedWorkspace.notificationCenter,
                                           NSNotificationCenter.defaultCenter]) {
        [observers addObject:[center addObserverForName:CrackIconStyleDidChange object:nil
                                                  queue:NSOperationQueue.mainQueue
                                             usingBlock:^(__unused NSNotification *notification) {
            [weakSelf applyCachedIcon];
        }]];
    }
    _styleObservers = observers;
}

- (void)receive:(NSNotification *)notification {
    NSString *icon = notification.userInfo[CrackIconKey];
    if (![icon isKindOfClass:NSString.class] || ![self isIconName:icon]) return;
    [NSUserDefaults.standardUserDefaults setObject:icon forKey:self.cacheKey];
    [self applyIconNamed:icon];
}

- (void)applyCachedIcon {
    [self applyIconNamed:[NSUserDefaults.standardUserDefaults stringForKey:self.cacheKey]];
}

- (void)applyIconNamed:(NSString *)icon {
    NSImage *image = [self imageForIconNamed:icon];
    if (image) {
        NSImageView *view = [NSImageView imageViewWithImage:image];
        view.frame = NSMakeRect(0, 0, image.size.width, image.size.height);
        view.wantsLayer = YES;
        view.imageScaling = NSImageScaleProportionallyUpOrDown;
        _dockTile.contentView = view;
    } else {
        _dockTile.contentView = nil;
    }
    [_dockTile display];
}

// Any process can post the notification, and the name becomes part of a path.
- (BOOL)isIconName:(NSString *)icon {
    NSCharacterSet *letters = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"];
    return icon.length > 0 && [icon rangeOfCharacterFromSet:letters.invertedSet].location == NSNotFound;
}

// nil for an icon this build does not ship.
- (NSImage *)imageForIconNamed:(NSString *)icon {
    if (![self isIconName:icon]) return nil;
    NSString *bundle = [NSString stringWithFormat:@"AppIcons/%@%@.xpc",
                        [icon substringToIndex:1].uppercaseString, [icon substringFromIndex:1]];
    // The default icon's bundle is in the app's Resources: the plug-in sits in the
    // app's Contents/PlugIns.
    NSURL *resources = [icon isEqualToString:CrackOriginalIcon]
        ? [[NSBundle bundleForClass:self.class].bundleURL.URLByDeletingLastPathComponent
              .URLByDeletingLastPathComponent URLByAppendingPathComponent:@"Resources"]
        : [NSBundle bundleForClass:self.class].resourceURL;
    NSURL *url = [resources URLByAppendingPathComponent:bundle];
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) return nil;
    // A finished bitmap: the system's own icon image is drawn later when a view
    // shows it for the first time, which leaves a tile, drawn once, empty.
    NSRect rect = NSMakeRect(0, 0, 1024, 1024);
    CGImageRef picture = [[NSWorkspace.sharedWorkspace iconForFile:url.path] CGImageForProposedRect:&rect
                                                                                            context:nil
                                                                                              hints:nil];
    if (picture == NULL) return nil;
    return [[NSImage alloc] initWithCGImage:picture size:NSMakeSize(512, 512)];
}

@end
