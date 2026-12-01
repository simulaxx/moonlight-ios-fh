//
//  FHKeychain.h
//  Moonlight (форк FogHub)
//
//  Учётные данные и Bearer-токен API FogHub хранятся только в Keychain
//  этого устройства (доступны после первой разблокировки) и не попадают в код и журнал.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHKeychain : NSObject
+ (BOOL)saveUsername:(NSString *)username password:(NSString *)password;
/// Возвращает NO, если учётные данные не сохранены.
+ (BOOL)loadUsername:(NSString * _Nullable * _Nullable)username password:(NSString * _Nullable * _Nullable)password;
+ (void)clearCredentials;
+ (BOOL)hasCredentials;

/// Bearer-токен официального API (/gamer/user/*).
+ (BOOL)saveApiToken:(NSString *)token;
+ (nullable NSString *)loadApiToken;
+ (void)clearApiToken;
+ (BOOL)hasApiToken;

/// Удаляет и токен API, и логин/пароль из Keychain.
+ (void)clear;
+ (BOOL)hasAnyAuth;
@end

NS_ASSUME_NONNULL_END
