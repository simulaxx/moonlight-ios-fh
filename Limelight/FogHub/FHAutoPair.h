//
//  FHAutoPair.h
//  Moonlight (форк FogHub)
//
//  Бронь и сопряжение в одно нажатие через официальный API (/gamer/pc/play, /gamer/pc/play-success и /gamer/session*):
//  после чтения параметров запуска (без списания) и явного подтверждения пользователя берёт адрес Moonlight
//  из url_moonlight (HTML-парсер только как fallback), добавляет ПК в Moonlight, запускает сопряжение
//  (PIN создаёт PairManager), отправляет POST /gamer/pc/play с PIN или resume=true, проверяет объект Session
//  через GET /gamer/pc/play-success (и при сбое GET /gamer/session) и дожидается готовности хоста.
//  Порядок шагов и обработка ошибок вынесены в FHBookingFlow. Лицензия GPLv3, как и у остального Moonlight.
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
@property (nonatomic, copy, nullable) void (^cancelPendingPair)(void);   // Отменить фоновое сопряжение, если пользователь ушёл с брони по PIN
@property (nonatomic, readonly) BOOL ready;
@end

@interface FHAutoPair : NSObject
/// Загружает GET /gamer/pc/play (без списания), показывает параметры брони и после явного подтверждения
/// запускает сценарий бронирования и сопряжения.
+ (void)confirmAndRunForPcId:(NSInteger)pcId
                        name:(nullable NSString *)name
                      gameId:(nullable NSNumber *)gameId
                priceKopecks:(int64_t)priceKopecks
                        from:(UIViewController *)vc
                  completion:(nullable void (^)(BOOL booked))completion;

/// Совместимая обёртка с ценой в рублях.
+ (void)confirmAndRunForPcId:(NSInteger)pcId name:(nullable NSString *)name price:(NSInteger)price
                        from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked))completion;
@end

NS_ASSUME_NONNULL_END
