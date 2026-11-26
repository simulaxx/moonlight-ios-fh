//
//  FHKeychain.h
//  Moonlight (форк FogHub)
//
//  Логин и пароль от FogHub вводит сам пользователь. Данные хранятся только в Keychain
//  этого устройства (доступны после первой разблокировки) и не попадают в код и журнал.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHKeychain : NSObject
+ (BOOL)saveUsername:(NSString *)username password:(NSString *)password;
/// Возвращает NO, если учётные данные не сохранены.
+ (BOOL)loadUsername:(NSString * _Nullable * _Nullable)username password:(NSString * _Nullable * _Nullable)password;
+ (void)clear;
+ (BOOL)hasCredentials;
@end

NS_ASSUME_NONNULL_END
