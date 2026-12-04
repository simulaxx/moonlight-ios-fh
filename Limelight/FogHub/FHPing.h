//
//  FHPing.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHPing : NSObject
/// Замеряет время connect() (ICMP в песочнице iOS недоступен, DNS не учитывается); на главной очереди передаёт мс или -1.
+ (void)tcpPingHost:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout
         completion:(void (^)(NSInteger ms))completion;
+ (BOOL)splitHostPort:(NSString *)hostPort host:(NSString * _Nullable * _Nullable)host port:(uint16_t *)port defaultPort:(uint16_t)def;
@end

NS_ASSUME_NONNULL_END
