//
//  FHClient.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//
//  Клиент foghub.ru:
//   - официальный JSON API (/gamer/user/*) для входа (включая 2FA), регистрации,
//     восстановления и смены пароля, профиля и баланса (/me), настроек (/update),
//     уведомлений (/notifications) и перевыпуска токена (/regenerate-api-token);
//   - официальный JSON API (/gamer/pc, /gamer/pc/view, /favorite, /play, /play-success)
//     для списка и карточки ПК, избранного, параметров запуска (включая url_moonlight),
//     брони и активной сессии;
//   - официальный JSON API (/gamer/game, /gamer/game/search, /gamer/game/view)
//     для каталога игр, поиска и карточки игры;
//   - официальный JSON API (/gamer/session, /gamer/session/view, /close, /review)
//     для списка сессий, закрытия и отзывов;
//   - HTML-парсеры только для оставшихся пробелов API: признак PS5 и адрес measureAverage
//     на /pc/preview (для живого TCP-пинга / fallback при пустом url_moonlight), крайний
//     резерв /pc/play?resume=0 и полный справочник регионов (/pc/list).
//
//  Bearer-токен API и учётные данные хранятся только в Keychain (FHKeychain);
//  cookie веб-сессии сайта живут только в оперативной памяти (ephemeral NSURLSession)
//  и поднимаются лениво только при обращении к authGetPath: (резервный /pc/play).
//
//  Платные действия (POST /gamer/pc/play, завершение сессии, оценка) запускаются
//  только после подтверждения пользователя в интерфейсе.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"
#import "FHParser.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const FHBaseURL;           // Единый хост сайта и API: https://foghub.ru
extern NSString *const FHApiBasePath;       // Базовый путь API пользователя: /gamer/user
extern NSString *const FHApiPcBasePath;     // Базовый путь API компьютеров: /gamer/pc
extern NSString *const FHApiGameBasePath;   // Базовый путь API игр: /gamer/game
extern NSString *const FHApiSessionBasePath;// Базовый путь API сессий: /gamer/session
extern NSString *const FHAddMoonlightHostNotification;   // userInfo: @{@"address": "host:port", @"pcId": @N}
extern NSString *const FHErrorDomain;
extern NSString *const FHRequires2FAErrorKey;   // @(YES) в userInfo, если при входе по Keychain потребовался код 2FA
extern NSString *const FHSessionRefreshedErrorKey; // @(YES) в userInfo, если сессия обновлена, но небезопасный запрос не повторялся

typedef NS_ENUM(NSInteger, FHListMode) {
    FHListModeAll = 0,         // GET /gamer/pc?mode=0 (все FH)
    FHListModePowerful = 1,    // GET /gamer/pc?mode=1 (мощные)
    FHListModeValue = 2,       // GET /gamer/pc?mode=2 (выгодные)
    FHListModePopular = 3,     // GET /gamer/pc?mode=3 (популярные)
    FHListModeFavorites = 4,   // GET /gamer/pc?mode=4 (избранные, нужен Bearer)
    FHListModeFH = 5,          // GET /gamer/pc?mode=5 (FH)
    FHListModePowerfulFH = 7,  // GET /gamer/pc?mode=7 (мощные FH)
};

typedef NS_ENUM(NSInteger, FHGameListMode) {
    FHGameListModeAll = 0,
    FHGameListModePopular = 1,
    FHGameListModeNew = 2,
    FHGameListModeFavorites = 12,
};

/// Результат проверки активной сессии для ПК (через GET /gamer/pc/play-success и резервно GET /gamer/session).
typedef NS_ENUM(NSInteger, FHSessionCheck) {
    FHSessionCheckActive = 0,     // Найдена активная сессия на этом ПК
    FHSessionCheckNone,           // Ответ получен, активной сессии на этом ПК нет
    FHSessionCheckFailed,         // Не удалось проверить
};

@interface FHClient : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL loggedIn;
@property (nonatomic, readonly) BOOL hasStoredAuth;
@property (nonatomic, readonly) BOOL webLoggedIn;
@property (nonatomic, readonly) BOOL webLoginBlockedBy2FA;
@property (nonatomic, strong, readonly, nullable) FHUser *currentUser;
@property (nonatomic, strong, readonly, nullable) FHNotificationsSettings *notificationsSettings;
@property (nonatomic, copy, readonly, nullable) NSString *lastBalance;
@property (nonatomic, strong, readonly, nullable) FHRateLimitInfo *lastRateLimit;
@property (nonatomic, copy, readonly) NSArray<FHRegion *> *regions;

/// Временные данные незавершённой 2FA (живут только в памяти).
@property (nonatomic, copy, readonly, nullable) NSString *pendingTwoFactorToken;
@property (nonatomic, copy, readonly, nullable) NSString *pendingTwoFactorMessage;

// ---- Авторизация (официальный API + ленивая веб-сессия для резерва /pc/play) ----
- (void)apiLoginWithUsername:(NSString *)username password:(NSString *)password
                  completion:(void (^)(FHLoginResult *result))completion;
- (void)complete2FALoginWithToken:(NSString *)twoFactorToken code:(NSString *)code
                       completion:(void (^)(FHLoginResult *result))completion;
- (void)registerWithLogin:(NSString *)login password:(NSString *)password align:(BOOL)align
                 referral:(nullable NSString *)referral region:(nullable NSNumber *)region
               completion:(void (^)(FHLoginResult *result))completion;
- (void)restorePasswordForLogin:(NSString *)login
                     completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
- (void)changePasswordWithToken:(NSString *)token newPassword:(NSString *)password
                     completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;

/// Совместимая обёртка над apiLoginWithUsername:password: (если требуется 2FA, возвращает ok=NO).
- (void)loginWithUsername:(NSString *)username password:(NSString *)password
               completion:(void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)loginFromKeychain:(void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)ensureWebSessionWithCompletion:(nullable void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)logout;   // Сбрасывает токен API, cookie и удаляет все записи из Keychain

// ---- Профиль, настройки, уведомления и токен (официальный API /gamer/user/*) ----
- (void)fetchMe:(void (^)(FHUser * _Nullable user, NSError * _Nullable error))completion;
- (void)updateUserFields:(NSDictionary *)fields
              completion:(void (^)(FHUser * _Nullable user, NSError * _Nullable error))completion;
- (void)fetchNotifications:(void (^)(FHNotificationsSettings * _Nullable settings, NSError * _Nullable error))completion;
- (void)updateNotificationsFields:(NSDictionary *)fields
                       completion:(void (^)(FHNotificationsSettings * _Nullable settings, NSError * _Nullable error))completion;
/// POST /gamer/user/regenerate-api-token: выпускает новый Bearer-токен, сохраняет в Keychain и забывает старый.
/// Вызывать только по явному подтверждению пользователя.
- (void)regenerateApiTokenWithCompletion:(void (^)(FHLoginResult *result))completion;
/// Возвращает баланс из GET /gamer/user/me (в рублях с копейками).
- (void)fetchBalance:(void (^)(NSString * _Nullable balance, NSError * _Nullable error))completion;

// ---- ПК и избранное (официальный API /gamer/pc, /gamer/pc/view, /gamer/pc/favorite) ----
- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
           search:(nullable NSString *)search
         regionId:(nullable NSNumber *)regionId
           gameId:(nullable NSNumber *)gameId
      expandGames:(BOOL)expandGames
       completion:(void (^)(FHPcListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchPcView:(NSInteger)pcId
        expandGames:(BOOL)expandGames
         completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)fetchPc:(NSInteger)pcId completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)setFavoritePc:(NSInteger)pcId
               remove:(BOOL)remove
              comment:(nullable NSString *)comment
           completion:(void (^)(FHFavoriteResult * _Nullable result, NSError * _Nullable error))completion;

// ---- Каталог игр (официальный API /gamer/game, /gamer/game/search, /gamer/game/view) ----
- (void)fetchGamesWithMode:(NSInteger)mode
                      name:(nullable NSString *)name
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
                completion:(void (^)(FHGameListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)searchGamesQuery:(NSString *)query
                    page:(NSInteger)page
              completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;
- (void)fetchGameView:(NSInteger)gameId
           completion:(void (^)(FHGame * _Nullable game, NSError * _Nullable error))completion;
/// Обёртка каталога/поиска игр: при длине запроса >= 3 использует /gamer/game/search, иначе /gamer/game.
- (void)searchGames:(nullable NSString *)query
               page:(NSInteger)page
         completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;

// ---- Параметры запуска, бронь и активная сессия (официальный API /gamer/pc/play, /gamer/pc/play-success) ----
/// GET /gamer/pc/play?id=&gameId=&resume= (только чтение параметров и url_moonlight, баланс не списывает).
- (void)fetchPlayInfoForPc:(NSInteger)pcId
                    gameId:(nullable NSNumber *)gameId
                    resume:(BOOL)resume
                completion:(void (^)(FHPlayInfo * _Nullable info, NSError * _Nullable error))completion;
/// POST /gamer/pc/play: ОПАСНЫЙ метод, запускает платную сессию и/или списывает бонусы.
/// Вызывать ТОЛЬКО по явному нажатию пользователя в UI.
- (void)playPc:(NSInteger)pcId
        gameId:(nullable NSNumber *)gameId
        resume:(BOOL)resume
           pin:(nullable NSString *)pin
      useBonus:(BOOL)useBonus
      insecure:(BOOL)insecure
    completion:(void (^)(FHPlaySuccess * _Nullable success, NSInteger httpStatus, NSError * _Nullable error))completion;
/// GET /gamer/pc/play-success?id=&withResume=: возвращает активную сессию на указанном ПК.
- (void)fetchPlaySuccessForPc:(NSInteger)pcId
                   withResume:(BOOL)withResume
                   completion:(void (^)(FHPlaySuccess * _Nullable success, NSInteger httpStatus, NSError * _Nullable error))completion;

// ---- Сессии и отзывы (официальный API /gamer/session/*) ----
- (void)fetchSessionsWithStatus:(nullable NSNumber *)status
                           pcId:(nullable NSNumber *)pcId
                         gameId:(nullable NSNumber *)gameId
                      dateStart:(nullable NSString *)dateStart
                        dateEnd:(nullable NSString *)dateEnd
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   expandReview:(BOOL)expandReview
                     completion:(void (^)(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchSessionView:(NSInteger)sessionId
            expandReview:(BOOL)expandReview
              completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion;
/// POST /gamer/session/close: завершает активную FH-сессию. Вызывать только после подтверждения пользователя.
- (void)closeSessionWithResult:(NSInteger)sessionId
                    completion:(void (^)(FHSession * _Nullable session, BOOL ok, NSString * _Nullable message))completion;
- (void)fetchReviewForSession:(NSInteger)sessionId
                   completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion;
/// POST /gamer/session/review: создаёт или обновляет отзыв по сессии. Вызывать только по действию пользователя.
- (void)submitReviewForSession:(NSInteger)sessionId
                        rating:(NSInteger)rating
                       message:(nullable NSString *)message
                    completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion;

/// Проверяет активную сессию на ПК до attempts раз с паузой interval с: сначала через GET /gamer/pc/play-success,
/// при 403/5xx/сетевых сбоях резервно через GET /gamer/session?status=1&pc_id=.
- (void)checkSessionForPc:(NSInteger)pcId attempts:(NSInteger)attempts interval:(NSTimeInterval)interval
               completion:(void (^)(FHSessionCheck check, FHSession * _Nullable session, NSString * _Nullable note))completion;
/// Активная сессия на ПК: для pcId > 0 сначала GET /gamer/pc/play-success, иначе или при 403/ошибке - GET /gamer/session?status=1.
- (void)activeSessionForPc:(NSInteger)pcId completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion;
/// Совместимая обёртка над fetchSessionsWithStatus: (загружает до 50 сессий с expand=review).
- (void)fetchSessions:(void (^)(NSArray<FHSession *> * _Nullable sessions, NSError * _Nullable error))completion;
/// Совместимая обёртка над closeSessionWithResult:.
- (void)closeSession:(NSInteger)sessionId completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
/// Совместимая обёртка над submitReviewForSession:.
- (void)rateSession:(NSInteger)sessionId stars:(NSInteger)stars message:(NSString *)message
         completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;

// ---- Разделы, где в API ещё есть пробелы (HTML-парсеры сайта) ----
/// Полный список регионов из <select id="pcsearch-region"> на /pc/list (в API отдельного справочника регионов нет;
/// дополняется регионами, встреченными в GET /gamer/pc и /gamer/user/me).
- (void)fetchRegionsWithCompletion:(void (^)(NSArray<FHRegion *> *regions, NSError * _Nullable error))completion;
/// GET /pc/preview?id=N: достаёт признак PS5 и адрес Moonlight (measureAverage, порт-1) для живого TCP-пинга
/// и fallback-брони, если url_moonlight в API пуст.
- (void)fetchPreviewExtras:(NSInteger)pcId
                completion:(void (^)(BOOL playStation, NSString * _Nullable moonlightAddress, NSError * _Nullable error))completion;
/// Находит адрес Moonlight "host:port": сначала кэш (url_moonlight / /pc/play / /pc/preview), затем GET /pc/preview,
/// и только в крайнем fallback - GET /pc/play?id=N&resume=0 (без брони).
- (void)resolveMoonlightAddressForPc:(NSInteger)pcId
                          completion:(void (^)(NSString * _Nullable address, NSError * _Nullable error))completion;
/// GET /pc/play?id=N&resume=0 (без брони): резервный способ получить moonlight_url, если пусты url_moonlight и /pc/preview.
- (void)fetchMoonlightAddress:(NSInteger)pcId completion:(void (^)(NSString * _Nullable address, NSError * _Nullable error))completion;
- (void)rememberMoonlightAddress:(nullable NSString *)address forPc:(NSInteger)pcId;
- (nullable NSString *)cachedMoonlightAddress:(NSInteger)pcId;
- (nullable NSString *)previewMoonlightAddress:(NSInteger)pcId;
- (nullable NSString *)bestMoonlightAddress:(NSInteger)pcId;
- (nullable NSArray<FHGame *> *)cachedGamesForPc:(NSInteger)pcId;
- (nullable NSString *)cachedLogoForGameId:(NSInteger)gameId;
- (nullable FHPlayInfo *)cachedPlayInfoForPc:(NSInteger)pcId;
- (BOOL)cachedStartContextForSessionId:(NSInteger)sessionId
                          bonusMinutes:(nullable NSInteger *)outBonusMinutes
                             startDate:(NSDate * _Nullable * _Nullable)outStartDate
                          priceKopecks:(nullable int64_t *)outPrice
                  priceInsecureKopecks:(NSNumber * _Nullable * _Nullable)outInsecurePrice;

// ---- Связь с Moonlight ----
/// Ищет id ПК по известному адресу Moonlight (с портом или без), 0 если не найден.
- (NSInteger)pcIdForMoonlightAddress:(nullable NSString *)address;
@end

NS_ASSUME_NONNULL_END
