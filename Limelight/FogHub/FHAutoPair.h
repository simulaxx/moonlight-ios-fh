//
//  FHAutoPair.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

@class TemporaryHost;

NS_ASSUME_NONNULL_BEGIN

@interface FHMoonlightBridge : NSObject
+ (instancetype)shared;
@property (nonatomic, strong, nullable) NSData *clientCert;
/// Обработчик может вызваться из любой очереди.
@property (nonatomic, copy, nullable) void (^discover)(NSString *address, void (^done)(TemporaryHost * _Nullable host, NSString * _Nullable error));
@property (nonatomic, copy, nullable) void (^pauseDiscovery)(void);     // Останавливаем опрос хостов на время сопряжения, чтобы не сбить процесс.
@property (nonatomic, copy, nullable) void (^resumeDiscovery)(void);
@property (nonatomic, copy, nullable) void (^hostPaired)(TemporaryHost *host);
@property (nonatomic, copy, nullable) void (^openHost)(TemporaryHost *host);
@property (nonatomic, copy, nullable) TemporaryHost * _Nullable (^hostForAddress)(NSString *address);
@property (nonatomic, copy, nullable) void (^cancelPendingPair)(void);
@property (nonatomic, copy, nullable) void (^showMoonlight)(void);
@property (nonatomic, copy, nullable) void (^returnToFogHub)(void);
@property (nonatomic, copy, nullable) void (^openMoonlightSettings)(void);
@property (nonatomic, readonly) BOOL ready;
@end

@interface FHAutoPair : NSObject
/// Читает GET /gamer/pc/play без списания; бронь уходит только после подтверждения пользователя.
+ (void)confirmAndRunForPcId:(NSInteger)pcId
                        name:(nullable NSString *)name
                      gameId:(nullable NSNumber *)gameId
                priceKopecks:(int64_t)priceKopecks
                        from:(UIViewController *)vc
                  completion:(nullable void (^)(BOOL booked))completion;

+ (void)confirmAndRunForPcId:(NSInteger)pcId name:(nullable NSString *)name price:(NSInteger)price
                        from:(UIViewController *)vc completion:(nullable void (^)(BOOL booked))completion;
@end

NS_ASSUME_NONNULL_END
