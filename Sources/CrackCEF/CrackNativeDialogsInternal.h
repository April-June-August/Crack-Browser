#import "include/CrackCEF.h"

NS_ASSUME_NONNULL_BEGIN
@interface CrackNativeDialogRequest (Transport)
+ (nullable instancetype)requestWithPayload:(NSDictionary *)payload
                                completion:(void (^)(NSString *response))completion;
/// Remote cancellation consumes the request without sending another response.
- (void)invalidate;
@end
NS_ASSUME_NONNULL_END
