//
//  FHClient.h
//  Moonlight (форк FogHub)
//
//  Клиент foghub.ru (логика перенесена из Telegram-бота foghub_bot/client.py).
//  Сайт работает на Yii2 без JSON API: HTML-страницы, cookie-сессия (PHPSESSID, _csrf, _identity) и CSRF-токен в форме.
//  Cookie живут только в памяти (ephemeral NSURLSession), логин и пароль только в Keychain (FHKeychain).
//
//  Платные действия (бронь, завершение сессии, оценка) запускаются только после подтверждения в интерфейсе.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"
#import "FHParser.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const FHBaseURL;
extern NSString *const FHAddMoonlightHostNotification;   // userInfo: @{@"address": "host:port", @"pcId": @N}
extern NSString *const FHErrorDomain;

typedef NS_ENUM(NSInteger, FHListMode) {
    FHListModeAll = 0,        // /pc/list?mode=0 ("Все")
    FHListModeFavorites = 4,  // /pc/list?mode=4 ("Избранные", нужен вход)
    FHListModeFH = 5,         // /pc/list?mode=5 ("Все FH")
};

/// Итог одного POST-запроса брони (без секретов).
@interface FHBookingResult : NSObject
@property (nonatomic) FHBookingOutcome outcome;
@property (nonatomic) NSInteger httpStatus;               // 0, если ответа HTTP не было
@property (nonatomic, copy, nullable) NSString *location; // Заголовок Location для ответов 30x
@property (nonatomic, copy, nullable) NSString *finalURL; // URL ответа (редиректы клиент не выполняет)
@property (nonatomic, copy, nullable) NSString *pageTitle;
@property (nonatomic, copy) NSArray<NSString *> *siteMessages;   // Уведомления Yii и ошибки полей со страницы
@property (nonatomic, strong, nullable) NSError *error;
/// Краткая сводка ответа, например: "сайт ответил HTTP 200 (форма снова, «…»)".
- (NSString *)summary;
@end

/// Результат проверки активной сессии для ПК на странице /session/list.
typedef NS_ENUM(NSInteger, FHSessionCheck) {
    FHSessionCheckActive = 0,     // Найдена активная сессия на этом ПК
    FHSessionCheckNone,           // Страница прочитана и распознана, активной сессии на этом ПК нет
    FHSessionCheckFailed,         // Не удалось прочитать или распознать страницу
};

@interface FHClient : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL loggedIn;
@property (nonatomic, copy, readonly, nullable) NSString *lastBalance;

// ---- Авторизация ----
- (void)loginWithUsername:(NSString *)username password:(NSString *)password
               completion:(void (^)(BOOL ok, NSString * _Nullable error))completion;   // При успехе сохраняет данные в Keychain
- (void)loginFromKeychain:(void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)logout;   // Сбрасывает cookie и удаляет запись из Keychain

// ---- Запросы без списаний ----
- (void)fetchList:(FHListMode)mode page:(NSInteger)page search:(nullable NSString *)search
       completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, BOOL hasMore, NSError * _Nullable error))completion;
- (void)fetchPc:(NSInteger)pcId completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)fetchBalance:(void (^)(NSString * _Nullable balance, NSError * _Nullable error))completion;
- (void)fetchSessions:(void (^)(NSArray<FHSession *> * _Nullable sessions, NSError * _Nullable error))completion;
- (void)fetchRateLinks:(void (^)(NSArray<FHRateLink *> * _Nullable links, NSError * _Nullable error))completion;
/// GET /pc/play?id=N (без брони): возвращает адрес Moonlight "host:port".
- (void)fetchMoonlightAddress:(NSInteger)pcId completion:(void (^)(NSString * _Nullable address, NSError * _Nullable error))completion;
- (nullable NSString *)cachedMoonlightAddress:(NSInteger)pcId;

// ---- Публичные страницы (вход не нужен) ----
/// GET /pc/preview?id=N: статус ПК, флаг PS5, список игр и адрес из скрипта проверки на сайте.
- (void)fetchPreview:(NSInteger)pcId
          completion:(void (^)(FHPc * _Nullable pc, NSArray<FHGame *> * _Nullable games, NSError * _Nullable error))completion;
/// Адрес Moonlight "host:port" с публичной страницы (порт веб-интерфейса минус 1).
- (nullable NSString *)previewMoonlightAddress:(NSInteger)pcId;
/// Лучший известный адрес: сначала из /pc/play, иначе из /pc/preview.
- (nullable NSString *)bestMoonlightAddress:(NSInteger)pcId;
- (nullable NSArray<FHGame *> *)cachedGamesForPc:(NSInteger)pcId;
/// GET /game/list?GameSearch[name]=q: карточки игр с обложками и числом ПК.
- (void)searchGames:(nullable NSString *)query page:(NSInteger)page
         completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;
/// GET /game/preview?id=G&mode=M (без входа, кроме «Избранных»): ПК с выбранной игрой.
- (void)fetchPcsForGame:(NSInteger)gameId mode:(FHListMode)mode page:(NSInteger)page search:(nullable NSString *)search
             completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, BOOL hasMore, NSError * _Nullable error))completion;

// ---- Действия с последствиями (вызывать только после подтверждения пользователя) ----
/// POST /pc/play?id=N с _csrf, moonlight_url, Pc[pin] (до 4 символов) и Pc[use_bonus]=0. Запускает платную сессию.
- (void)bookPc:(NSInteger)pcId pin:(NSString *)pin
    completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
/// То же самое, но с адресом и CSRF из fetchPlayForm (без лишнего GET).
- (void)postBookingPc:(NSInteger)pcId address:(NSString *)address csrf:(NSString *)csrf pin:(NSString *)pin
           completion:(void (^)(FHBookingResult *result))completion;
/// GET /pc/play?id=N (без брони). При resumeOff=YES берёт форму по ссылке "&resume=0" для ввода PIN на ранее использованном ПК.
- (void)fetchPlayFormInfo:(NSInteger)pcId resumeOff:(BOOL)resumeOff
               completion:(void (^)(FHPlayForm * _Nullable form, NSError * _Nullable err))completion;
/// Единственный POST разобранной формы по её action. Запускает платную сессию.
/// Параметр useBonus=YES отправляет Pc[use_bonus]=1, только если сайт предложил такой выбор.
- (void)submitPlayForm:(FHPlayForm *)form pcId:(NSInteger)pcId pin:(nullable NSString *)pin useBonus:(BOOL)useBonus
            completion:(void (^)(FHBookingResult *result))completion;
/// Читает /session/list до attempts раз с паузой interval с, пока на ПК не появится активная сессия.
- (void)checkSessionForPc:(NSInteger)pcId attempts:(NSInteger)attempts interval:(NSTimeInterval)interval
               completion:(void (^)(FHSessionCheck check, FHSession * _Nullable session, NSString *note))completion;
/// GET /pc/play?id=N (без брони): адрес Moonlight и свежий CSRF-токен.
- (void)fetchPlayForm:(NSInteger)pcId completion:(void (^)(NSString * _Nullable address, NSString * _Nullable csrf, NSError * _Nullable err))completion;
/// Активная сессия на этом ПК из /session/list, или nil.
- (void)activeSessionForPc:(NSInteger)pcId completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion;
/// GET /session/close?id=S с проверкой через /session/list.
- (void)closeSession:(NSInteger)sessionId completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
/// GET и POST /session/review?id=S с полями Review[rating]=1..5 и Review[message].
- (void)rateSession:(NSInteger)sessionId stars:(NSInteger)stars message:(NSString *)message
         completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;

// ---- Связь с Moonlight ----
/// Ищет id ПК по известному адресу Moonlight (с портом или без), 0 если не найден.
- (NSInteger)pcIdForMoonlightAddress:(nullable NSString *)address;
@end

NS_ASSUME_NONNULL_END
