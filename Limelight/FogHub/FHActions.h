//
//  FHActions.h
//  Moonlight (форк FogHub)
//
//  Диалоги подтверждения для действий с балансом и сессиями: бронь, закрытие и оценка
//  не запускаются без явного нажатия пользователя.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHActions : NSObject
+ (void)showError:(NSString *)message from:(UIViewController *)vc;
+ (void)presentLoginFrom:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;
/// Предупреждает о платной сессии, показывает цену, поле для PIN сопряжения (если известен) и кнопку подтверждения.
+ (void)confirmBookPcId:(NSInteger)pcId name:(nullable NSString *)name price:(NSInteger)price pin:(nullable NSString *)pin
                   from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked, NSString * _Nullable address))completion;
+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;
+ (void)askRateSession:(NSInteger)sessionId title:(NSString *)title from:(UIViewController *)vc completion:(nullable void (^)(BOOL ok))completion;
/// Адрес Moonlight без префикса "foghub://".
+ (NSString *)plainAddress:(NSString *)address;
+ (void)addToMoonlight:(NSString *)address pcId:(NSInteger)pcId;
/// Устанавливается из MainFrameViewController: добавляет хост по "host:port" тем же способом, что и «Add Host Manually».
+ (void)setAddHostHandler:(nullable void (^)(NSString *address))handler;
@end

NS_ASSUME_NONNULL_END
