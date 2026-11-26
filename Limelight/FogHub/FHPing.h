//
//  FHPing.h
//  Moonlight (форк FogHub)
//
//  Пинг как время TCP-рукопожатия (connect()) до host:port.
//  ICMP недоступен приложениям в песочнице iOS, поэтому замеряем один обмен SYN/SYN-ACK
//  (время разрешения DNS не учитывается).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHPing : NSObject
/// Замеряет время TCP-подключения в мс на фоновой очереди; в главную очередь передаёт мс или -1 при сбое/таймауте.
+ (void)tcpPingHost:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout
         completion:(void (^)(NSInteger ms))completion;
/// Разбирает "host:port" (включая "[v6]:port"). Возвращает NO при некорректной строке.
+ (BOOL)splitHostPort:(NSString *)hostPort host:(NSString * _Nullable * _Nullable)host port:(uint16_t *)port defaultPort:(uint16_t)def;
@end

NS_ASSUME_NONNULL_END
