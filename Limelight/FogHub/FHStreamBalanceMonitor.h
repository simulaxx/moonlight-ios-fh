//
//  FHStreamBalanceMonitor.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Монитор остатка времени активной сессии FogHub во время стрима.
/// Использует только read-only GET-методы FHClient и вызывает warningHandler на main queue.
@interface FHStreamBalanceMonitor : NSObject

@property (nonatomic, readonly, getter=isRunning) BOOL running;

- (instancetype)initWithHostAddress:(nullable NSString *)hostAddress
                          httpsPort:(unsigned short)httpsPort
                     warningHandler:(void (^)(NSInteger remainingMinutes))warningHandler NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)start;
- (void)stop;
- (void)appWillResignActive;
- (void)appDidBecomeActive;

@end

NS_ASSUME_NONNULL_END
