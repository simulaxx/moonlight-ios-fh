//
//  FHActions.h
//  Moonlight (форк FogHub)
//
//  Диалоги входа (включая 2FA), регистрации, восстановления пароля
//  и подтверждения для действий с балансом и сессиями: бронь, закрытие и оценка
//  не запускаются без явного нажатия пользователя.
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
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

/// Читает GET /gamer/pc/play (без списания), показывает параметры, поле для PIN сопряжения и запускает POST /gamer/pc/play только после явного подтверждения.
/// Адрес хоста берётся из url_moonlight ответа GET /gamer/pc/play (HTML-парсер используется только как fallback при пустом поле).
+ (void)confirmBookPcId:(NSInteger)pcId name:(nullable NSString *)name priceKopecks:(int64_t)priceKopecks pin:(nullable NSString *)pin
                   from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked, NSString * _Nullable address))completion;

/// Подтверждение и закрытие активной сессии через POST /gamer/session/close (только по явному действию пользователя).
+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

/// Открывает форму отзыва (GET/POST /gamer/session/review) по явному действию пользователя.
+ (void)askRateSession:(NSInteger)sessionId title:(nullable NSString *)title from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

/// Находит адрес Moonlight для ПК и открывает хост в Moonlight (или добавляет его, если ещё не сохранён).
+ (void)openPcInMoonlight:(NSInteger)pcId from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;

/// Адрес Moonlight без префикса "foghub://".
+ (NSString *)plainAddress:(nullable NSString *)address;
+ (void)addToMoonlight:(NSString *)address pcId:(NSInteger)pcId;
/// Устанавливается из MainFrameViewController: добавляет хост по "host:port" тем же способом, что и «Add Host Manually».
+ (void)setAddHostHandler:(nullable void (^)(NSString *address))handler;
@end

NS_ASSUME_NONNULL_END
