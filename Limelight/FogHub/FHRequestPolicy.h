//
//  FHRequestPolicy.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHRequestPolicy : NSObject

+ (BOOL)isSafeMethod:(nullable NSString *)method;
+ (BOOL)mayResendAfterAuthFailureForMethod:(nullable NSString *)method;
+ (BOOL)shouldCoalesceMethod:(nullable NSString *)method;
+ (BOOL)isRetryableNetworkError:(nullable NSError *)error;
+ (NSUInteger)networkRetryCountForMethod:(nullable NSString *)method;

@end

NS_ASSUME_NONNULL_END
