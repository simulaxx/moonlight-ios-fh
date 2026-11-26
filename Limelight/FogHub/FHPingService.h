//
//  FHPingService.h
//  Moonlight (форк FogHub)
//
//  Замеры пинга с телефона до ПК FogHub.
//  Замеряется время TCP-подключения к порту Moonlight (HTTP Sunshine). ICMP на iOS недоступен.
//  Без входа адрес берётся со страницы /pc/preview из скрипта measureAverage("https://HOST:WEBUI_PORT"):
//  порт Moonlight на 1 меньше WEBUI_PORT. После чтения /pc/play используется moonlight_url.
//  Ограничения: максимум 3 одновременных замера и 2 загрузки страниц, повторный замер для ПК не чаще раза в 30 с.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const FHPingUpdatedNotification;   // userInfo: @{@"pcId": @N}

@interface FHPingResult : NSObject
@property (nonatomic) NSInteger ms;            // -1, если ПК не ответил
@property (nonatomic, strong) NSDate *at;
@property (nonatomic, copy) NSString *target;  // Измеренный адрес "host:port"
@end

@interface FHPingService : NSObject
+ (instancetype)shared;
@property (nonatomic) NSTimeInterval minInterval;   // По умолчанию 30 с
- (nullable FHPingResult *)resultForPc:(NSInteger)pcId;
- (BOOL)isMeasuring:(NSInteger)pcId;
/// Ставит ПК в очередь замеров по порядку; недавно измеренные пропускаются без force.
- (void)requestPcs:(NSArray<NSNumber *> *)pcIds force:(BOOL)force;
/// Удаляет ещё не запущенные задачи из очереди (например, при прокрутке или закрытии экрана).
- (void)cancelPending;
/// Примеры: "только что", "12 с назад", "3 мин назад".
+ (NSString *)ageText:(NSDate *)date;
/// Примеры: "📶 45 мс · 12 с назад", "📶 нет ответа · …", "📶 …".
+ (NSString *)shortText:(nullable FHPingResult *)r measuring:(BOOL)measuring;
@end

NS_ASSUME_NONNULL_END
