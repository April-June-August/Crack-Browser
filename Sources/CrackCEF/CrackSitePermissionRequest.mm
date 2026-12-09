#import "CrackSitePermissionsInternal.h"

@implementation CrackSitePermissionItem
+ (instancetype)itemWithType:(uint32_t)type origin:(NSString *)origin protocolScheme:(NSString *)scheme {
    CrackSitePermissionItem *item = [self new];
    item->_type = type;
    item->_origin = [origin copy];
    item->_protocolScheme = [scheme copy];
    return item;
}
@end

@implementation CrackSitePermissionRequest {
    BOOL (^_completion)(CrackSitePermissionResponse);
}
+ (instancetype)requestWithIdentifier:(uint64_t)identifier origin:(NSString *)origin
                     embeddingOrigin:(NSString *)embeddingOrigin items:(NSArray<CrackSitePermissionItem *> *)items
                          completion:(BOOL (^)(CrackSitePermissionResponse))completion {
    CrackSitePermissionRequest *request = [self new];
    request->_identifier = identifier;
    request->_origin = [origin copy];
    request->_embeddingOrigin = [embeddingOrigin copy];
    request->_items = [items copy];
    request->_completion = [completion copy];
    return request;
}
- (BOOL)isFinished { return _completion == nil; }
- (BOOL)respond:(CrackSitePermissionResponse)response {
    NSAssert(NSThread.isMainThread, @"Permission responses belong to the browser UI thread");
    if (response < CrackSitePermissionResponseAllow || response > CrackSitePermissionResponseDismiss) return NO;
    BOOL (^completion)(CrackSitePermissionResponse) = _completion;
    _completion = nil;
    return completion ? completion(response) : NO;
}
- (void)invalidate { _completion = nil; }
@end

@implementation CrackSiteSetting
+ (instancetype)settingWithType:(NSInteger)type value:(CrackSiteSettingValue)value editable:(BOOL)editable {
    CrackSiteSetting *setting = [self new];
    setting->_type = type;
    setting->_value = value;
    setting->_editable = editable;
    return setting;
}
@end
