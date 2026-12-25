//
//  FHKeychain.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHKeychain : NSObject
+ (BOOL)saveUsername:(NSString *)username password:(NSString *)password;
+ (BOOL)loadUsername:(NSString * _Nullable * _Nullable)username password:(NSString * _Nullable * _Nullable)password;
+ (void)clearCredentials;
+ (BOOL)hasCredentials;

+ (BOOL)saveApiToken:(NSString *)token;
+ (nullable NSString *)loadApiToken;
+ (void)clearApiToken;
+ (BOOL)hasApiToken;

+ (void)clear;
+ (BOOL)hasAnyAuth;

/// Возвращает стабильный идентификатор устройства (до 100 символов) для /gamer/pc/play.
+ (NSString *)loadOrCreateDeviceId;
@end

NS_ASSUME_NONNULL_END
