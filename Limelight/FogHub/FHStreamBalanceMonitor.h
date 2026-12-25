//
//  FHStreamBalanceMonitor.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Делает только GET-запросы через FHClient и вызывает warningHandler на главной очереди.
@interface FHStreamBalanceMonitor : NSObject

@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly) BOOL hasKnownRemaining;
@property (nonatomic, readonly) NSInteger currentRemainingMinutes;
@property (nonatomic, readonly) NSInteger resolvedPcId;
@property (nonatomic, readonly) NSInteger resolvedSessionId;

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
