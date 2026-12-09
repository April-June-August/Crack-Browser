#import "CrackCEF.h"

NS_ASSUME_NONNULL_BEGIN
@interface CrackSitePermissionItem (Internal)
+ (instancetype)itemWithType:(uint32_t)type origin:(NSString *)origin protocolScheme:(nullable NSString *)scheme;
@end

@interface CrackSitePermissionRequest (Internal)
+ (instancetype)requestWithIdentifier:(uint64_t)identifier origin:(NSString *)origin
                     embeddingOrigin:(NSString *)embeddingOrigin items:(NSArray<CrackSitePermissionItem *> *)items
                          completion:(BOOL (^)(CrackSitePermissionResponse response))completion;
- (void)invalidate;
@end

@interface CrackSiteSetting (Internal)
+ (instancetype)settingWithType:(NSInteger)type value:(CrackSiteSettingValue)value editable:(BOOL)editable;
@end
NS_ASSUME_NONNULL_END
