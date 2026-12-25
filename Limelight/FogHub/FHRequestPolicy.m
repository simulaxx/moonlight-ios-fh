//
//  FHRequestPolicy.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHRequestPolicy.h"

@implementation FHRequestPolicy

+ (BOOL)isSafeMethod:(nullable NSString *)method {
    if (![method isKindOfClass:[NSString class]]) return NO;
    NSString *m = [method uppercaseString];
    return [m isEqualToString:@"GET"] || [m isEqualToString:@"HEAD"];
}

+ (BOOL)mayResendAfterAuthFailureForMethod:(nullable NSString *)method {
    return [self isSafeMethod:method];
}

+ (BOOL)shouldCoalesceMethod:(nullable NSString *)method {
    return [self isSafeMethod:method];
}

+ (BOOL)isRetryableNetworkError:(nullable NSError *)error {
    if (!error || ![error.domain isEqualToString:NSURLErrorDomain]) return NO;
    return error.code == NSURLErrorNetworkConnectionLost
        || error.code == NSURLErrorTimedOut
        || error.code == NSURLErrorNotConnectedToInternet;
}

+ (NSUInteger)networkRetryCountForMethod:(nullable NSString *)method {
    if (![method isKindOfClass:[NSString class]]) return 0;
    return [[method uppercaseString] isEqualToString:@"GET"] ? 1 : 0;
}

@end
