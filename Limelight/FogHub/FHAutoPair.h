//
//  FHAutoPair.h
//  Moonlight (форк FogHub)
//
//  Бронь и сопряжение в одно нажатие: после подтверждения оплаты добавляет ПК в Moonlight,
//  запускает сопряжение (PIN создаёт PairManager), отправляет этот PIN в POST брони, пока хост его ждёт,
//  и дожидается завершения сопряжения. Порядок шагов и обработка ошибок вынесены в FHBookingFlow.
//

#import <UIKit/UIKit.h>

@class TemporaryHost;

NS_ASSUME_NONNULL_BEGIN

/// Связка с главным экраном Moonlight (заполняется один раз в MainFrameViewController, только на iOS).
@interface FHMoonlightBridge : NSObject
+ (instancetype)shared;
@property (nonatomic, strong, nullable) NSData *clientCert;
/// Найти уже добавленный хост по "host:port" или добавить через serverinfo. Коллбэк может прийти с любой очереди.
@property (nonatomic, copy, nullable) void (^discover)(NSString *address, void (^done)(TemporaryHost * _Nullable host, NSString * _Nullable error));
@property (nonatomic, copy, nullable) void (^pauseDiscovery)(void);     // Останавливаем опрос хостов на время сопряжения, чтобы не сбить его
@property (nonatomic, copy, nullable) void (^resumeDiscovery)(void);
@property (nonatomic, copy, nullable) void (^hostPaired)(TemporaryHost *host);   // Сохранить хост и обновить список
@property (nonatomic, copy, nullable) void (^openHost)(TemporaryHost *host);     // Закрыть все экраны FogHub и открыть список приложений ПК
@property (nonatomic, copy, nullable) TemporaryHost * _Nullable (^hostForAddress)(NSString *address);   // Хост Moonlight для "host:port", если уже добавлен
@property (nonatomic, readonly) BOOL ready;
@end

@interface FHAutoPair : NSObject
/// Показывает диалог подтверждения оплаты (и вход при необходимости), затем ведёт сценарий с экраном прогресса.
+ (void)confirmAndRunForPcId:(NSInteger)pcId name:(nullable NSString *)name price:(NSInteger)price
                        from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked))completion;
@end

NS_ASSUME_NONNULL_END
