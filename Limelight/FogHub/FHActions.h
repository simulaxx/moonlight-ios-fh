//
//  FHActions.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHActions : NSObject
+ (void)showError:(NSString *)message from:(UIViewController *)vc;
+ (void)presentLoginFrom:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;
+ (void)present2FAFrom:(UIViewController *)vc
                 token:(NSString *)twoFactorToken
             expiresIn:(NSInteger)expiresIn
               message:(nullable NSString *)message
            completion:(nullable void (^)(BOOL ok))completion;
+ (void)presentPasswordRestoreFrom:(UIViewController *)vc
                      initialLogin:(nullable NSString *)login
                        completion:(nullable void (^)(BOOL changed))completion;
+ (void)presentChangePasswordWithTokenFrom:(UIViewController *)vc
                                completion:(nullable void (^)(BOOL changed))completion;
+ (void)presentRegistrationFrom:(UIViewController *)vc completion:(nullable void (^)(BOOL registered))completion;

/// Читает GET /gamer/pc/play без списания; POST /gamer/pc/play уходит только после подтверждения.
/// Адрес берётся из поля url_moonlight, HTML-парсер используется лишь при пустом поле.
+ (void)confirmBookPcId:(NSInteger)pcId name:(nullable NSString *)name priceKopecks:(int64_t)priceKopecks pin:(nullable NSString *)pin
                   from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked, NSString * _Nullable address))completion;

/// Закрывает сессию через POST /gamer/session/close только после подтверждения пользователя.
+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

+ (void)askRateSession:(NSInteger)sessionId title:(nullable NSString *)title from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

+ (void)openPcInMoonlight:(NSInteger)pcId from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

/// Проверяет, что ссылка микрофона имеет корректную схему fogmic:// и непустой хост.
+ (BOOL)isValidMicrophoneURLString:(nullable NSString *)rawURL;
/// Открывает ссылку микрофона (fogmic://) через UIApplication и показывает подсказку, если приложение не установлено.
+ (void)openMicrophoneURLString:(nullable NSString *)rawURL from:(UIViewController *)vc;

+ (NSString *)plainAddress:(nullable NSString *)address;
+ (void)addToMoonlight:(NSString *)address pcId:(NSInteger)pcId;
+ (void)setAddHostHandler:(nullable void (^)(NSString *address))handler;
@end

NS_ASSUME_NONNULL_END
