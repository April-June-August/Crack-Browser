#import "CrackHTTPAuthenticationInternal.h"

@implementation CrackHTTPAuthenticationRequest {
    void (^_completion)(BOOL, NSString *, NSString *);
    BOOL _finished;
}

+ (instancetype)requestWithOriginURL:(NSString *)originURL host:(NSString *)host
                               port:(NSInteger)port realm:(NSString *)realm
               authenticationScheme:(NSString *)authenticationScheme isProxy:(BOOL)isProxy
                         completion:(void (^)(BOOL, NSString *, NSString *))completion {
    if (![originURL isKindOfClass:NSString.class] || !originURL.length ||
        ![host isKindOfClass:NSString.class] || !host.length || port < 1 || port > 65535 ||
        ![realm isKindOfClass:NSString.class] || ![authenticationScheme isKindOfClass:NSString.class] ||
        !completion) return nil;
    CrackHTTPAuthenticationRequest *request = [[self alloc] init];
    request->_requestIdentifier = NSUUID.UUID.UUIDString;
    request->_originURL = [originURL copy];
    request->_host = [host copy];
    request->_port = port;
    request->_realm = [realm copy];
    request->_authenticationScheme = [authenticationScheme copy];
    request->_proxyChallenge = isProxy;
    request->_completion = [completion copy];
    return request;
}

- (BOOL)isFinished { return _finished; }

- (BOOL)resolvePotentialTrust:(BOOL)value {
    NSAssert(NSThread.isMainThread, @"HTTP authentication metadata belongs to the main thread");
    if (_finished || _potentiallyTrustworthy) return NO;
    _potentiallyTrustworthy = @(value);
    return YES;
}

- (BOOL)submitWithUsername:(NSString *)username password:(NSString *)password {
    NSAssert(NSThread.isMainThread, @"HTTP authentication responses belong to the main thread");
    if (_finished || ![username isKindOfClass:NSString.class] ||
        ![password isKindOfClass:NSString.class]) return NO;
    _finished = YES;
    void (^completion)(BOOL, NSString *, NSString *) = _completion;
    _completion = nil; // consume before calling re-entrant application/engine code
    if (completion) completion(YES, username, password);
    return YES;
}

- (BOOL)cancel {
    NSAssert(NSThread.isMainThread, @"HTTP authentication responses belong to the main thread");
    if (_finished) return NO;
    _finished = YES;
    void (^completion)(BOOL, NSString *, NSString *) = _completion;
    _completion = nil;
    if (completion) completion(NO, nil, nil);
    return YES;
}

- (void)invalidate {
    NSAssert(NSThread.isMainThread, @"HTTP authentication reset belongs to the main thread");
    _finished = YES;
    _completion = nil;
}
@end
