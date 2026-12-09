#import "CrackSiteEffects.h"

#import <AppKit/AppKit.h>
#include <dlfcn.h>

// engine-patches/cef/effects: resolved by name once the framework is loaded.
using SetEffects = int (*)(const char*, const char*);

static SetEffects LoadSetEffects() {
    static SetEffects function = nullptr;
    if (function) return function;
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:
        @"Chromium Embedded Framework.framework/Chromium Embedded Framework"];
    void* handle = path.length ? dlopen(path.fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY | RTLD_LOCAL) : nullptr;
    if (!handle) return nullptr;
    function = reinterpret_cast<SetEffects>(dlsym(handle, "cef_crack_effects_set_v1"));
    dlclose(handle); // The existing CefScopedLibraryLoader still owns the framework.
    return function;
}

@implementation CrackSiteEffects
+ (BOOL)available {
    NSAssert(NSThread.isMainThread, @"Site effects belong to the browser UI thread");
    return LoadSetEffects() != nullptr;
}

+ (BOOL)setPlanJSON:(NSString *)planJSON forHost:(NSString *)host {
    NSAssert(NSThread.isMainThread, @"Site effects belong to the browser UI thread");
    SetEffects function = LoadSetEffects();
    if (!function || host.length == 0) return NO;
    return function(host.UTF8String, planJSON.UTF8String) != 0;
}
@end
