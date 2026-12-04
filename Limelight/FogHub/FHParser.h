//
//  FHParser.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHParser : NSObject
+ (NSString *)htmlText:(NSString *)html;
+ (nullable NSString *)csrfToken:(NSString *)page;
+ (BOOL)isLoginPage:(NSString *)page;
+ (NSInteger)pcIdFromText:(NSString *)text;
+ (nullable NSString *)pageTitle:(NSString *)page;
+ (NSArray<NSString *> *)siteMessages:(NSString *)page;
+ (NSArray<NSString *> *)formActions:(NSString *)page;

/// Достаёт адрес "HOST:PORT" из скрипта measureAverage на /pc/preview (веб-интерфейс Sunshine).
+ (nullable NSString *)previewProbeAddress:(NSString *)previewPage;
/// Адрес Moonlight для Sunshine: порт веб-интерфейса минус 1 ("HOST:PORT-1").
+ (nullable NSString *)moonlightAddressFromPreview:(NSString *)previewPage;
+ (nullable NSString *)moonlightURL:(NSString *)playForm;
/// Признак PS5 с /pc/preview (в API нет этого поля).
+ (BOOL)hasPlayStation:(NSString *)previewPage;

/// Полный список регионов из <select id="pcsearch-region"> на /pc/list (в /gamer/pc только онлайн-ПК).
+ (NSArray<FHRegion *> *)parseRegions:(NSString *)page;

/// Разбирает ошибки Yii ({name, message, code, status}), валидацию 422 ([{field, message}]) и 429.
+ (NSError *)apiErrorFromStatus:(NSInteger)status data:(nullable NSData *)data headers:(nullable NSDictionary *)headers domain:(NSString *)domain;
+ (nullable FHRateLimitInfo *)rateLimitFromHeaders:(nullable NSDictionary *)headers;
+ (void)parsePaginationHeaders:(nullable NSDictionary *)headers
                    totalCount:(NSInteger *)totalCount
                     pageCount:(NSInteger *)pageCount
                   currentPage:(NSInteger *)currentPage
                       perPage:(NSInteger *)perPage;
@end

NS_ASSUME_NONNULL_END
