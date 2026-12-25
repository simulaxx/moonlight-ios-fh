//
//  FHKeychain.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHKeychain.h"
#import <Security/Security.h>
#import <UIKit/UIKit.h>

static NSString *const kService = @"ru.foghub.moonlight.credentials";
static NSString *const kTokenService = @"ru.foghub.moonlight.apitoken";
static NSString *const kDeviceIdService = @"ru.foghub.moonlight.deviceid";
static NSString *const kDeviceIdDefaultsKey = @"FHClientDeviceId";
static NSString *const kAccount = @"foghub";

@implementation FHKeychain

+ (NSMutableDictionary *)baseQueryForService:(NSString *)service {
    return [@{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
               (__bridge id)kSecAttrService: service,
               (__bridge id)kSecAttrAccount: kAccount } mutableCopy];
}

+ (BOOL)saveUsername:(NSString *)username password:(NSString *)password {
    NSData *blob = [NSJSONSerialization dataWithJSONObject:@{@"u": username, @"p": password} options:0 error:nil];
    if (!blob) return NO;
    [self clearCredentials];
    NSMutableDictionary *q = [self baseQueryForService:kService];
    q[(__bridge id)kSecValueData] = blob;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess;
}

+ (BOOL)loadUsername:(NSString **)username password:(NSString **)password {
    NSMutableDictionary *q = [self baseQueryForService:kService];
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

+ (void)clearCredentials {
    SecItemDelete((__bridge CFDictionaryRef)[self baseQueryForService:kService]);
}

+ (BOOL)hasCredentials {
    return [self loadUsername:NULL password:NULL];
}

+ (BOOL)saveApiToken:(NSString *)token {
    if (token.length == 0) return NO;
    NSData *blob = [token dataUsingEncoding:NSUTF8StringEncoding];
    if (!blob) return NO;
    [self clearApiToken];
    NSMutableDictionary *q = [self baseQueryForService:kTokenService];
    q[(__bridge id)kSecValueData] = blob;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess;
}

+ (NSString *)loadApiToken {
    NSMutableDictionary *q = [self baseQueryForService:kTokenService];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess || result == NULL) return nil;
    NSData *blob = (__bridge_transfer NSData *)result;
    NSString *token = [[NSString alloc] initWithData:blob encoding:NSUTF8StringEncoding];
    return token.length > 0 ? token : nil;
}

+ (void)clearApiToken {
    SecItemDelete((__bridge CFDictionaryRef)[self baseQueryForService:kTokenService]);
}

+ (BOOL)hasApiToken {
    return [self loadApiToken].length > 0;
}

+ (void)clear {
    [self clearCredentials];
    [self clearApiToken];
}

+ (BOOL)hasAnyAuth {
    return [self hasApiToken] || [self hasCredentials];
}

+ (nullable NSString *)loadKeychainDeviceId {
    NSMutableDictionary *q = [self baseQueryForService:kDeviceIdService];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess || result == NULL) return nil;
    NSData *blob = (__bridge_transfer NSData *)result;
    NSString *val = [[NSString alloc] initWithData:blob encoding:NSUTF8StringEncoding];
    NSString *trimmed = [val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

+ (void)saveKeychainDeviceId:(NSString *)deviceId {
    if (deviceId.length == 0) return;
    NSData *blob = [deviceId dataUsingEncoding:NSUTF8StringEncoding];
    if (!blob) return;
    SecItemDelete((__bridge CFDictionaryRef)[self baseQueryForService:kDeviceIdService]);
    NSMutableDictionary *q = [self baseQueryForService:kDeviceIdService];
    q[(__bridge id)kSecValueData] = blob;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    SecItemAdd((__bridge CFDictionaryRef)q, NULL);
}

+ (NSString *)loadOrCreateDeviceId {
    static NSString *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *stored = [self loadKeychainDeviceId];
        if (stored.length == 0) {
            id rawDefaults = [defaults objectForKey:kDeviceIdDefaultsKey];
            if ([rawDefaults isKindOfClass:[NSString class]]) {
                NSString *trimmed = [(NSString *)rawDefaults stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (trimmed.length > 0) stored = trimmed;
            }
        }
        if (stored.length == 0) {
            NSString *uuid = [UIDevice currentDevice].identifierForVendor.UUIDString ?: [NSUUID UUID].UUIDString;
            stored = [NSString stringWithFormat:@"ios_%@", [uuid lowercaseString]];
        }
        if (stored.length > 100) {
            stored = [stored substringToIndex:100];
        }
        [self saveKeychainDeviceId:stored];
        [defaults setObject:stored forKey:kDeviceIdDefaultsKey];
        cached = [stored copy];
    });
    return cached;
}

@end
