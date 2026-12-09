#import "include/CrackCEF.h"

NS_ASSUME_NONNULL_BEGIN
@interface CrackHTTPAuthenticationRequest (Internal)
+ (nullable instancetype)requestWithOriginURL:(NSString *)originURL
                                      host:(NSString *)host
                                      port:(NSInteger)port
                                     realm:(NSString *)realm
                      authenticationScheme:(NSString *)authenticationScheme
                                   isProxy:(BOOL)isProxy
                                completion:(void (^)(BOOL submitted, NSString * _Nullable username,
                                                      NSString * _Nullable password))completion;
/// Resolves the engine's actual trust bit once, before UI presentation.
- (BOOL)resolvePotentialTrust:(BOOL)value;
/// Source reset consumes ownership without submitting credentials.
- (void)invalidate;
@end
NS_ASSUME_NONNULL_END
