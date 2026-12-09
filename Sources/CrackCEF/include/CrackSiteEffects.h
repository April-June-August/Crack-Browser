// Per-site effects (Boosts) handed to the engine. Main thread only.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The engine keeps one plan per host and applies it to that host's pages in
/// every profile: at document start for later navigations, and at once for the
/// pages already open. See engine-patches/cef/effects/README.md.
@interface CrackSiteEffects : NSObject
/// False while Chromium is not running, or when the engine lacks this entry point.
@property (class, readonly) BOOL available;
/// Replaces the plan of `host`, or removes it when `planJSON` is nil.
/// Returns NO when the engine is unavailable or rejects the plan; nothing changes then.
+ (BOOL)setPlanJSON:(nullable NSString *)planJSON forHost:(NSString *)host NS_SWIFT_NAME(setPlan(json:forHost:));
@end

NS_ASSUME_NONNULL_END
