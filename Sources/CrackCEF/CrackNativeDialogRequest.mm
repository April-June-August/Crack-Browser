#import "CrackNativeDialogsInternal.h"

static NSString *CrackDialogString(NSDictionary *payload, NSString *key) {
    id value = payload[key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static BOOL CrackDialogStringArray(id value) {
    if (![value isKindOfClass:NSArray.class]) return NO;
    for (id item in value) if (![item isKindOfClass:NSString.class]) return NO;
    return YES;
}

@implementation CrackNativeDialogRequest {
    void (^_completion)(NSString *response);
    BOOL _finished;
}

+ (instancetype)requestWithPayload:(NSDictionary *)payload completion:(void (^)(NSString *))completion {
    if (![payload isKindOfClass:NSDictionary.class] || ![payload[@"version"] isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)payload[@"version"]) == CFBooleanGetTypeID() ||
        ![payload[@"version"] isEqualToNumber:@1]) return nil;
    NSString *kind = CrackDialogString(payload, @"kind");
    NSArray *kinds = @[@"extension-install", @"extension-uninstall", @"extension-permissions",
                       @"password-save", @"credit-card-save", @"address-save", @"devtools-confirmation"];
    if (![kinds containsObject:kind]) return nil;
    if ([kind hasPrefix:@"extension-"] && !CrackDialogString(payload, @"extensionName").length) return nil;
    for (NSString *key in @[@"requestID", @"sourceID", @"title", @"primaryLabel", @"cancelLabel"])
        if (!CrackDialogString(payload, key).length) return nil;
    id responses = payload[@"allowedResponses"];
    if (!CrackDialogStringArray(responses) || ![responses containsObject:@"confirm"] ||
        ![responses containsObject:@"cancel"] || [NSSet setWithArray:responses].count != [responses count]) return nil;
    BOOL passwordSave = [kind isEqualToString:@"password-save"];
    BOOL saveRequest = passwordSave || [kind isEqualToString:@"credit-card-save"] ||
        [kind isEqualToString:@"address-save"];
    // A native parent/owner disappearing is distinct from the user's Cancel.
    // Only save-model requests advertise this lifecycle result. Extension and
    // DevTools decisions retain their original explicit Bool-shaped contract.
    NSSet *valid = passwordSave
        ? [NSSet setWithArray:@[@"confirm", @"cancel", @"never", @"dismiss"]]
        : saveRequest
            ? [NSSet setWithArray:@[@"confirm", @"cancel", @"dismiss"]]
            : [NSSet setWithArray:@[@"confirm", @"cancel"]];
    for (NSString *response in responses) if (![valid containsObject:response]) return nil;
    id permissions = payload[@"permissions"];
    if (permissions && permissions != NSNull.null && !CrackDialogStringArray(permissions)) return nil;
    if ([responses containsObject:@"never"] && !CrackDialogString(payload, @"auxiliaryLabel").length) return nil;
    CrackNativeDialogRequest *request = [[self alloc] init];
    request->_requestIdentifier = [payload[@"requestID"] copy];
    request->_sourceIdentifier = [payload[@"sourceID"] copy];
    request->_kind = [kind copy];
    request->_title = [payload[@"title"] copy];
    request->_message = [CrackDialogString(payload, @"message") copy];
    request->_extensionName = [CrackDialogString(payload, @"extensionName") copy];
    request->_permissions = permissions == NSNull.null ? nil : [permissions copy];
    NSString *iconPNG = CrackDialogString(payload, @"iconPNG");
    if (iconPNG.length) {
        NSData *bytes = [[NSData alloc] initWithBase64EncodedString:iconPNG options:0];
        if (bytes) request->_icon = [[NSImage alloc] initWithData:bytes];
    }
    request->_primaryLabel = [payload[@"primaryLabel"] copy];
    request->_cancelLabel = [payload[@"cancelLabel"] copy];
    request->_auxiliaryLabel = [CrackDialogString(payload, @"auxiliaryLabel") copy];
    request->_allowedResponses = [responses copy];
    request->_completion = [completion copy];
    return request;
}

- (BOOL)isFinished { return _finished; }

- (BOOL)respond:(NSString *)response {
    NSAssert(NSThread.isMainThread, @"Native dialog responses belong to the main thread");
    if (_finished || ![_allowedResponses containsObject:response]) return NO;
    _finished = YES;
    void (^completion)(NSString *) = _completion;
    _completion = nil;
    if (completion) completion(response);
    return YES;
}

- (void)invalidate {
    NSAssert(NSThread.isMainThread, @"Native dialog cancellation belongs to the main thread");
    _finished = YES;
    _completion = nil;
}
@end
