//
//  FHModels.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Профиль пользователя из API (/gamer/user/login, login-2fa, register, me, update, regenerate-api-token).
@interface FHUser : NSObject
@property (nonatomic) NSInteger userId;
@property (nonatomic, copy) NSString *login;
@property (nonatomic) int64_t balanceKopecks;             // Баланс в копейках
@property (nonatomic, strong, nullable) NSNumber *region; // ID региона или nil
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic, copy, nullable) NSString *referral;   // Код пригласившего
@property (nonatomic, copy, nullable) NSString *referralMy; // Собственный реферальный код
@property (nonatomic) BOOL resume;                        // Функция "продолжить" в Moonlight
@property (nonatomic) BOOL onlyFh;                        // Скрывать МТС Fogplay
@property (nonatomic) BOOL with2fa;                       // Включена ли настройка 2FA
@property (nonatomic) BOOL is2faEnabled;                  // Фактически ли активна 2FA (настройка + Telegram/VK)
@property (nonatomic) NSInteger interval;                 // Интервал обновления плагина, минут
@property (nonatomic) BOOL telegramConnected;
@property (nonatomic) BOOL vkConnected;

/// Баланс в рублях с копейками, например "10.00".
- (NSString *)formattedBalanceRub;
+ (NSString *)formatBalanceKopecks:(int64_t)kopecks;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Настройки уведомлений (/gamer/user/notifications).
@interface FHNotificationsSettings : NSObject
@property (nonatomic) BOOL notifyFavoritePc;
@property (nonatomic) BOOL notifyFavoriteGame;
@property (nonatomic) BOOL notifySave;
@property (nonatomic) BOOL notifyCloudSave;
@property (nonatomic) BOOL notifySession;
@property (nonatomic) BOOL notifyPcOffline;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Регион (собирается из <select id="pcsearch-region"> на /pc/list и дополняется данными API).
@interface FHRegion : NSObject
@property (nonatomic) NSInteger regionId;
@property (nonatomic, copy) NSString *name;
+ (instancetype)regionWithId:(NSInteger)regionId name:(NSString *)name;
@end

/// Информация об ограничениях частоты запросов из заголовков X-Rate-Limit-*.
@interface FHRateLimitInfo : NSObject
@property (nonatomic) NSInteger limit;
@property (nonatomic) NSInteger remaining;
@property (nonatomic) NSInteger resetSeconds;
@property (nonatomic, strong) NSDate *updatedAt;
@end

typedef NS_ENUM(NSInteger, FHLoginOutcome) {
    FHLoginOutcomeError = 0,
    FHLoginOutcomeSuccess,
    FHLoginOutcomeRequires2FA,
};

/// Итог вызова /gamer/user/login, /login-2fa, /register или /regenerate-api-token.
@interface FHLoginResult : NSObject
@property (nonatomic) FHLoginOutcome outcome;
@property (nonatomic, copy, nullable) NSString *token;
@property (nonatomic, copy, nullable) NSString *tokenType;
@property (nonatomic, strong, nullable) FHUser *user;
@property (nonatomic) BOOL registered;
@property (nonatomic, copy, nullable) NSString *twoFactorToken;
@property (nonatomic) NSInteger expiresIn;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, strong, nullable) NSError *error;
@end

/// Тег/жанр игры из API (Tag в Game / GameViewResponse).
@interface FHTag : NSObject
@property (nonatomic) NSInteger tagId;
@property (nonatomic, copy) NSString *name;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Игра из API: PcGame (expand=games) или Game (/gamer/game, /gamer/game/search, /gamer/game/view).
@interface FHGame : NSObject
@property (nonatomic) NSInteger gameId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *launcherType;     // Из API PcGame: "Steam мерчанта", "Другой" и т. д.
@property (nonatomic, copy, nullable) NSString *logoURL;          // Совместимый URL обложки (из urlCapsuleImage/urlImage или кэша)
@property (nonatomic) NSInteger fhPcCount;                        // fh_count (-1, если не передано)
@property (nonatomic) NSInteger pcCount;                          // pc_count (-1, если не передано)
@property (nonatomic, copy, nullable) NSString *nameOriginal;
@property (nonatomic, copy, nullable) NSString *gameDescription;
@property (nonatomic, copy, nullable) NSString *urlImage;
@property (nonatomic, copy, nullable) NSString *urlCapsuleImage;
@property (nonatomic, strong, nullable) NSNumber *ratingMetacritic;
@property (nonatomic) BOOL important;
@property (nonatomic, copy, nullable) NSString *dateRelease;
@property (nonatomic) NSInteger favoriteCount;
@property (nonatomic, copy, nullable) NSArray<FHTag *> *tags;

- (nullable NSString *)preferredThumbnailURL;
- (nullable NSString *)preferredHeaderURL;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Страница каталога игр (ответ GameIndexResponse: GET /gamer/game).
@interface FHGameListPage : NSObject
@property (nonatomic, copy) NSArray<FHGame *> *items;
@property (nonatomic) NSInteger totalCount;                       // -1, если сервер не вернул
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

/// Карточка ПК из официального API (GET /gamer/pc и GET /gamer/pc/view).
@interface FHPc : NSObject
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) NSInteger statusCode;                           // Код статуса из API (1 = Онлайн, 5 = Занят; -1 если неизвестен)
@property (nonatomic, copy) NSString *status;                         // Текст статуса (status_text), например "Онлайн", "Занят"
@property (nonatomic) int64_t priceKopecks;                           // Цена FH за час в копейках
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks; // Цена insecure за час в копейках или nil
@property (nonatomic) double ratingTotal;                             // Общий рейтинг
@property (nonatomic) double ratingHardware;                          // Рейтинг железа
@property (nonatomic) NSInteger siteLatencyMs;                        // Серверный пинг из API (для отображения используется живой TCP-пинг с устройства)
@property (nonatomic) NSInteger resolutionCode;                       // Код разрешения
@property (nonatomic, copy, nullable) NSString *resolutionText;       // Текст разрешения, например "4K", "FULLHD", "FHD|2K|4K"
@property (nonatomic) NSInteger ramGb;                                // ОЗУ, ГБ
@property (nonatomic) BOOL ramAuto;                                   // Авто-ОЗУ
@property (nonatomic) BOOL virtualDisplay;                            // Виртуальный дисплей
@property (nonatomic) BOOL microphone;                                // Микрофон
@property (nonatomic) BOOL streamingMicrophone;                       // Микрофон в стриме
@property (nonatomic) BOOL dlss5;                                     // DLSS 5
@property (nonatomic) BOOL freeInstall;                               // Бесплатная установка игр
@property (nonatomic) NSInteger favoriteCount;                        // Сколько раз добавлен в избранное
@property (nonatomic) NSInteger gameCount;                            // Число игр
@property (nonatomic, copy, nullable) NSString *cpu;
@property (nonatomic, copy, nullable) NSString *gpu;
@property (nonatomic, copy, nullable) NSString *merchant;             // Ник мерчанта
@property (nonatomic, strong, nullable) NSNumber *region;             // ID региона
@property (nonatomic, copy, nullable) NSString *regionName;           // Название региона
@property (nonatomic, copy, nullable) NSString *dateUpdate;           // Время обновления (формат dd.MM.yyyy HH:mm:ss)
@property (nonatomic, copy, nullable) NSArray<FHGame *> *games;       // Заполнено при expand=games

// Поля ответа PcViewResponse (GET /gamer/pc/view)
@property (nonatomic) BOOL hasViewDetails;
@property (nonatomic) BOOL viewLoadedWithAuth;
@property (nonatomic) BOOL canPlay;
@property (nonatomic) BOOL isFavorite;
@property (nonatomic, copy, nullable) NSString *favoriteComment;
@property (nonatomic) NSInteger hourback;                             // Процент бонусов/кешбэка за час игры у мерчанта

// Поле с HTML-страницы /pc/preview (в схеме Pc его нет)
@property (nonatomic) BOOL playStation;

// Вычисляемые и совместимые свойства
@property (nonatomic, copy, nullable) NSString *specs;                // Краткая строка железа
@property (nonatomic, copy, nullable) NSString *city;                 // Название региона/города
@property (nonatomic, readonly) NSInteger priceRubPerHour;            // Округлённая цена в рублях
@property (nonatomic, readonly) BOOL online;
@property (nonatomic, readonly) BOOL busy;
@property (nonatomic, readonly) BOOL bookable;

/// Форматирует сумму в копейках в рубли без лишних нулей ("28" или "28.50").
+ (NSString *)formatKopecks:(int64_t)kopecks;
- (NSString *)formattedPricePerHour;
- (nullable NSString *)formattedInsecurePricePerHour;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
- (void)applyViewResponse:(NSDictionary *)dict withAuth:(BOOL)withAuth;
@end

/// Страница списка ПК (ответ PcIndexResponse: GET /gamer/pc).
@interface FHPcListPage : NSObject
@property (nonatomic, copy) NSArray<FHPc *> *items;
@property (nonatomic) NSInteger totalCount;                           // -1, если сервер не вернул
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

/// Отзыв по сессии из API (Review: GET/POST /gamer/session/review и expand=review).
@interface FHReview : NSObject
@property (nonatomic) NSInteger reviewId;
@property (nonatomic, strong, nullable) NSNumber *sessionId;
@property (nonatomic, strong, nullable) NSNumber *pcId;
@property (nonatomic) NSInteger rating;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, copy, nullable) NSString *answer;
@property (nonatomic, copy, nullable) NSString *dateStart;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Объект Session из официального API (/gamer/session, /gamer/session/view, /gamer/session/close, /gamer/pc/play, /gamer/pc/play-success).
@interface FHSession : NSObject
@property (nonatomic) NSInteger sessionId;
@property (nonatomic) NSInteger pcId;                                 // 0, если неизвестен
@property (nonatomic, copy) NSString *pcName;
@property (nonatomic) BOOL active;
@property (nonatomic, copy, nullable) NSString *closePath;
@property (nonatomic, copy, nullable) NSString *reviewPath;
@property (nonatomic, copy, nullable) NSString *rating;

@property (nonatomic, strong, nullable) NSNumber *gameId;
@property (nonatomic, copy, nullable) NSString *dateStart;            // Формат "dd.MM.yyyy HH:mm:ss"
@property (nonatomic, copy, nullable) NSString *dateEnd;              // nil у активной сессии
@property (nonatomic, strong, nullable) NSNumber *duration;
@property (nonatomic) NSInteger statusCode;                           // 1 = активна; -1 если не передан
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL insecure;
@property (nonatomic, copy, nullable) NSString *statusText;
@property (nonatomic, copy, nullable) NSString *gameName;
@property (nonatomic, strong, nullable) NSNumber *incomeGamerKopecks; // Стоимость для игрока в копейках
@property (nonatomic) BOOL hasReview;
@property (nonatomic, strong, nullable) FHReview *review;

// Задел для будущей оценки остатка времени (без UI в этом релизе)
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@property (nonatomic) NSInteger bonusMinutesAtStart;

- (nullable NSString *)formattedIncomeGamer;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Страница списка сессий (ответ SessionIndexResponse: GET /gamer/session).
@interface FHSessionListPage : NSObject
@property (nonatomic, copy) NSArray<FHSession *> *items;
@property (nonatomic) NSInteger totalCount;                           // -1, если сервер не вернул
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

/// Параметры запуска без списания (ответ PcPlayInfoResponse: GET /gamer/pc/play).
@interface FHPlayInfo : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic, strong, nullable) FHGame *game;
@property (nonatomic) NSInteger gameId;
@property (nonatomic) BOOL resume;
@property (nonatomic) BOOL requiresPin;
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic) int64_t balanceKopecks;
@property (nonatomic) NSInteger bonusMinutes;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL allowInsecure;
@property (nonatomic) BOOL insecure;
@property (nonatomic, copy, nullable) NSString *urlMoonlight;         // Адрес ip:port из API или nil
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Результат успешного старта или чтения активной сессии (POST /gamer/pc/play, GET /gamer/pc/play-success).
@interface FHPlaySuccess : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic) BOOL withResume;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic, strong, nullable) FHSession *session;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

/// Результат изменения избранного (POST /gamer/pc/favorite).
@interface FHFavoriteResult : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic) BOOL isFavorite;
@property (nonatomic, copy, nullable) NSString *comment;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

NS_ASSUME_NONNULL_END
