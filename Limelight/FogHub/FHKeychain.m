//
//  FHKeychain.m
//  Moonlight (форк FogHub)
//

#import "FHKeychain.h"
#import <Security/Security.h>

static NSString *const kService = @"ru.foghub.moonlight.credentials";
static NSString *const kAccount = @"foghub";

@implementation FHKeychain

+ (NSMutableDictionary *)baseQuery {
    return [@{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
               (__bridge id)kSecAttrService: kService,
               (__bridge id)kSecAttrAccount: kAccount } mutableCopy];
}

+ (BOOL)saveUsername:(NSString *)username password:(NSString *)password {
    NSData *blob = [NSJSONSerialization dataWithJSONObject:@{@"u": username, @"p": password} options:0 error:nil];
    if (!blob) return NO;
    [self clear];
    NSMutableDictionary *q = [self baseQuery];
    q[(__bridge id)kSecValueData] = blob;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess;
}

+ (BOOL)loadUsername:(NSString **)username password:(NSString **)password {
    NSMutableDictionary *q = [self baseQuery];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess || result == NULL) return NO;
    NSData *blob = (__bridge_transfer NSData *)result;
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:blob options:0 error:nil];
    if (![d isKindOfClass:[NSDictionary class]] || ![d[@"u"] isKindOfClass:[NSString class]] || ![d[@"p"] isKindOfClass:[NSString class]]) return NO;
    if (username) *username = d[@"u"];
    if (password) *password = d[@"p"];
    return YES;
}

+ (void)clear {
    SecItemDelete((__bridge CFDictionaryRef)[self baseQuery]);
}

+ (BOOL)hasCredentials {
    return [self loadUsername:NULL password:NULL];
}

@end
