//
//  FHSentryManager.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHSentryManager : NSObject

/// Запускает SentrySDK только при FHSentryEnabled=YES и валидном FHSentryDSN в Info.plist.
+ (void)startIfEnabled;

/// YES, если SentrySDK был успешно инициализирован в текущем запуске.
+ (BOOL)isEnabled;

/// Отправляет критичную неожиданную нефатальную ошибку. Игнорирует обычные сетевые сбои, 401/403 и отмены.
+ (void)captureNonFatalError:(nullable NSError *)error
                     context:(nullable NSDictionary<NSString *, id> *)context;

@end

NS_ASSUME_NONNULL_END
