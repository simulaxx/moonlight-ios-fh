//
//  FHParser.h
//  Moonlight (форк FogHub)
//
//  Разбор HTML-страниц foghub.ru (Yii2 и Bootstrap, JSON API у сайта нет).
//  Перенесено из Telegram-бота foghub_bot/parser.py. Зависит только от Foundation.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

/// Как трактовать ответ на POST /pc/play (редиректы клиент не выполняет; см. FHClient).
typedef NS_ENUM(NSInteger, FHBookingOutcome) {
    FHBookingOutcomeUnknown = 0,     // Сетевая ошибка, неожиданный редирект или неизвестная страница -> проверяем /session/list
    FHBookingOutcomeBooked,          // 302 на /pc/play-success или сама страница успеха
    FHBookingOutcomeNotLoggedIn,     // 302 на /site/login: сессия авторизации истекла
    FHBookingOutcomeFormReturned,    // 200 с повторным показом формы (ошибка валидации или условий брони)
    FHBookingOutcomeRejected,        // Ответ 4xx (например, 400 при неверном CSRF)
};

/// Форма <form> со страницы GET /pc/play, разобранная по полям.
/// На сайте встречаются два варианта:
///  - обычный: _csrf, moonlight_url (host:port), Pc[pin], Pc[use_bonus], кнопка «Играть»;
///  - «Продолжить» (если аккаунт уже играл на этом ПК): _csrf, Pc[use_bonus], скрытое Pc[resume]=1
///    и ссылка "/pc/play?id=N&resume=0" («подключите его снова») на обычную форму с PIN.
@interface FHPlayForm : NSObject
@property (nonatomic, copy) NSString *action;                         // Например, "/pc/play?id=1229"
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *fields;   // Пары [name, value] в порядке на странице
@property (nonatomic, readonly) NSArray<NSString *> *fieldNames;
+ (NSArray<NSString *> *)namesOf:(NSArray<NSArray<NSString *> *> *)fields;
@property (nonatomic, copy, nullable) NSString *moonlightURL;
@property (nonatomic, copy, nullable) NSString *csrf;
@property (nonatomic) BOOL hasPin;
@property (nonatomic) BOOL resume;                                    // Есть Pc[resume]=1 и нет поля PIN
@property (nonatomic, copy, nullable) NSString *resumeOffPath;        // Ссылка "/pc/play?id=N&resume=0", если есть на странице
/// В select Pc[use_bonus] есть вариант "1" («использовать N мин.»): пользователь может списать бонусные минуты.
@property (nonatomic) BOOL bonusOffered;
@property (nonatomic, copy, nullable) NSString *bonusLabel;           // Текст опции "1", например "использовать 7 мин."
/// Поля для POST: заполняет Pc[pin] (если он есть в форме) и ставит Pc[use_bonus]=1, только если useBonus=YES и сайт дал такой выбор.
- (NSArray<NSArray<NSString *> *> *)postFieldsWithPin:(nullable NSString *)pin useBonus:(BOOL)useBonus;
@end

@interface FHParser : NSObject
+ (NSString *)htmlText:(NSString *)html;
+ (NSArray<FHPc *> *)parseCards:(NSString *)page;        // /pc/list (список) или /pc/preview (1 карточка)
+ (nullable FHPc *)parsePc:(NSString *)page pcId:(NSInteger)pcId;
+ (BOOL)hasPlayStation:(NSString *)previewPage;
+ (nullable NSString *)csrfToken:(NSString *)page;
+ (BOOL)isLoginPage:(NSString *)page;
+ (NSInteger)pcIdFromText:(NSString *)text;             // URL или числовой id; 0, если не найден
+ (NSArray<FHRateLink *> *)rateLinks:(NSString *)page;
+ (NSArray<FHSession *> *)parseSessions:(NSString *)page;
+ (nullable NSString *)moonlightURL:(NSString *)playForm; // "host:port" из GET /pc/play (без брони)
+ (BOOL)playSucceeded:(NSString *)location;
+ (nullable NSString *)balanceFromJSON:(NSData *)data;   // {"balance":"80.20"}
+ (nullable NSString *)balanceFromPage:(NSString *)page; // Строка "Баланс: 80.20₽" из шапки сайта
+ (BOOL)hasNextListPage:(NSString *)page currentPage:(NSInteger)page1;
+ (NSInteger)priceFromLabel:(NSString *)label;           // "Играть FH 28₽/час" -> 28
/// Общий пагинатор Yii2: проверяет наличие ссылки на страницу currentPage+1 (/pc/list, /game/list, /game/preview).
+ (BOOL)hasNextPage:(NSString *)page currentPage:(NSInteger)page1;
/// "Отображается 1–24 из 767 игр" -> 767; -1, если не найдено.
+ (NSInteger)totalCount:(NSString *)page;
/// На публичной /pc/preview сайт вставляет скрипт замера measureAverage("https://HOST:PORT") для веб-интерфейса Sunshine.
/// Возвращает "HOST:PORT" или nil.
+ (nullable NSString *)previewProbeAddress:(NSString *)previewPage;
/// Адрес Moonlight (HTTP Sunshine): порт веб-интерфейса минус 1 ("HOST:PORT-1") или nil.
+ (nullable NSString *)moonlightAddressFromPreview:(NSString *)previewPage;
/// Игры на ПК (/pc/preview): все <option> из селектора и логотипы с карточек на странице.
+ (NSArray<FHGame *> *)parsePcGames:(NSString *)previewPage;
/// Карточки игр на /game/list: id, название, обложка, количество ПК (FH и всего).
+ (NSArray<FHGame *> *)parseGameCards:(NSString *)page;
/// Текст тега <title>, или nil.
+ (nullable NSString *)pageTitle:(NSString *)page;
/// Проверяет наличие таблицы фильтров /session/list, чтобы не принять постороннюю страницу за пустой список сессий.
+ (BOOL)isSessionListPage:(NSString *)page;
/// Первая форма на странице, ведущая на /pc/play (любой из двух вариантов), или nil.
+ (nullable FHPlayForm *)parsePlayForm:(NSString *)page;
/// Обычная форма /pc/play с полями moonlight_url и Pc[pin].
+ (BOOL)isPlayForm:(NSString *)page;
/// Сообщения сайта для пользователя: уведомления Yii (.alert) и ошибки полей (.help-block / .invalid-feedback).
+ (NSArray<NSString *> *)siteMessages:(NSString *)page;
/// Значения action="..." всех форм на странице по порядку.
+ (NSArray<NSString *> *)formActions:(NSString *)page;
+ (FHBookingOutcome)bookingOutcomeForStatus:(NSInteger)status location:(nullable NSString *)location body:(nullable NSString *)body;
@end

NS_ASSUME_NONNULL_END
