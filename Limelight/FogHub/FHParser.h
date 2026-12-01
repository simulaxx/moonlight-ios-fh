//
//  FHParser.h
//  Moonlight (форк FogHub)
//
//  Разбор HTML-страниц foghub.ru только там, где в официальном JSON API ещё есть пробелы:
//   - признак PS5 и резервный адрес Sunshine/Moonlight для живого TCP-пинга (/pc/preview,
//     крайний резерв /pc/play, если PcPlayInfoResponse.url_moonlight пуст);
//   - полный справочник регионов (/pc/list <select id="pcsearch-region">);
//   - CSRF и определение формы входа (/site/login) для ленивой cookie-сессии.
//  Также содержит разбор ошибок, пагинации и заголовков rate limit официального API (/gamer/*).
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHParser : NSObject
+ (NSString *)htmlText:(NSString *)html;
+ (nullable NSString *)csrfToken:(NSString *)page;
+ (BOOL)isLoginPage:(NSString *)page;
+ (NSInteger)pcIdFromText:(NSString *)text;             // URL или числовой id; 0, если не найден
+ (nullable NSString *)pageTitle:(NSString *)page;
+ (NSArray<NSString *> *)siteMessages:(NSString *)page;
+ (NSArray<NSString *> *)formActions:(NSString *)page;

// Оставлено на HTML-парсере: в API ещё нет признака PS5 и резервного адреса ПК
/// На публичной /pc/preview сайт вставляет скрипт замера measureAverage("https://HOST:PORT") для веб-интерфейса Sunshine.
/// Возвращает "HOST:PORT" или nil (нужно для живого TCP-пинга до открытия /gamer/pc/play и как fallback, если url_moonlight пуст).
+ (nullable NSString *)previewProbeAddress:(NSString *)previewPage;
/// Адрес Moonlight (HTTP Sunshine): порт веб-интерфейса минус 1 ("HOST:PORT-1") или nil.
+ (nullable NSString *)moonlightAddressFromPreview:(NSString *)previewPage;
/// Резервный разбор hidden-поля name="moonlight_url" из GET /pc/play (если пусты и url_moonlight в API, и /pc/preview).
+ (nullable NSString *)moonlightURL:(NSString *)playForm;
/// Признак консоли PS5 на /pc/preview (в объекте Pc API такого поля нет).
+ (BOOL)hasPlayStation:(NSString *)previewPage;

// Оставлено на HTML-парсере: в API нет полного справочника регионов
/// Полный список регионов из фильтра <select id="pcsearch-region"> на /pc/list
/// (в GET /gamer/pc видны только регионы текущих онлайн-ПК).
+ (NSArray<FHRegion *> *)parseRegions:(NSString *)page;

// Разбор ответов официального JSON API (/gamer/*)
/// Разбор ошибок API: стандартная ошибка Yii ({name, message, code, status}), массив валидации 422 ([{field, message}]) и 429.
+ (NSError *)apiErrorFromStatus:(NSInteger)status data:(nullable NSData *)data headers:(nullable NSDictionary *)headers domain:(NSString *)domain;
/// Разбор заголовков X-Rate-Limit-Limit, X-Rate-Limit-Remaining, X-Rate-Limit-Reset.
+ (nullable FHRateLimitInfo *)rateLimitFromHeaders:(nullable NSDictionary *)headers;
/// Разбор заголовков X-Pagination-*.
+ (void)parsePaginationHeaders:(nullable NSDictionary *)headers
                    totalCount:(NSInteger *)totalCount
                     pageCount:(NSInteger *)pageCount
                   currentPage:(NSInteger *)currentPage
                       perPage:(NSInteger *)perPage;
@end

NS_ASSUME_NONNULL_END
