//
//  FHClient.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"
#import "FHParser.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const FHBaseURL;
extern NSString *const FHApiBasePath;
extern NSString *const FHApiPcBasePath;
extern NSString *const FHApiGameBasePath;
extern NSString *const FHApiSessionBasePath;
extern NSString *const FHAddMoonlightHostNotification;   // userInfo: @{@"address": "host:port", @"pcId": @N}
extern NSString *const FHAuthStateDidChangeNotification;
extern NSString *const FHErrorDomain;
extern NSString *const FHRequires2FAErrorKey;   // @(YES) в userInfo, если при входе по Keychain потребовался код 2FA
extern NSString *const FHSessionRefreshedErrorKey; // @(YES) в userInfo, если сессия обновлена, но небезопасный запрос не повторялся

typedef NS_ENUM(NSInteger, FHListMode) {
    FHListModeAll = 0,
    FHListModePowerful = 1,
    FHListModeValue = 2,
    FHListModePopular = 3,
    FHListModeFavorites = 4,
    FHListModeFH = 5,
    FHListModePowerfulFH = 7,
};

typedef NS_ENUM(NSInteger, FHGameListMode) {
    FHGameListModeAll = 0,
    FHGameListModePopular = 1,
    FHGameListModeNew = 2,
    FHGameListModeFavorites = 12,
};

typedef NS_ENUM(NSInteger, FHSessionCheck) {
    FHSessionCheckActive = 0,
    FHSessionCheckNone,
    FHSessionCheckFailed,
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

/// Временные данные 2FA: хранятся только в памяти.
@property (nonatomic, copy, readonly, nullable) NSString *pendingTwoFactorToken;
@property (nonatomic, copy, readonly, nullable) NSString *pendingTwoFactorMessage;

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

- (void)loginWithUsername:(NSString *)username password:(NSString *)password
               completion:(void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)loginFromKeychain:(void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)ensureWebSessionWithCompletion:(nullable void (^)(BOOL ok, NSString * _Nullable error))completion;
- (void)logout;

- (void)fetchMe:(void (^)(FHUser * _Nullable user, NSError * _Nullable error))completion;
- (void)fetchMeWithForceRefresh:(BOOL)forceRefresh
                     completion:(void (^)(FHUser * _Nullable user, NSError * _Nullable error))completion;
- (void)updateUserFields:(NSDictionary *)fields
              completion:(void (^)(FHUser * _Nullable user, NSError * _Nullable error))completion;
- (void)fetchNotifications:(void (^)(FHNotificationsSettings * _Nullable settings, NSError * _Nullable error))completion;
- (void)fetchNotificationsWithForceRefresh:(BOOL)forceRefresh
                                completion:(void (^)(FHNotificationsSettings * _Nullable settings, NSError * _Nullable error))completion;
- (void)updateNotificationsFields:(NSDictionary *)fields
                       completion:(void (^)(FHNotificationsSettings * _Nullable settings, NSError * _Nullable error))completion;
/// GET /gamer/user/messages: сервер очищает прочитанные сообщения из кеша, клиент их не кеширует.
- (void)fetchUserMessagesWithCompletion:(void (^)(NSArray<FHUserMessage *> * _Nullable messages, NSError * _Nullable error))completion;
/// POST /gamer/user/regenerate-api-token: вызывать только по явному подтверждению пользователя.
- (void)regenerateApiTokenWithCompletion:(void (^)(FHLoginResult *result))completion;
- (void)fetchBalance:(void (^)(NSString * _Nullable balance, NSError * _Nullable error))completion;

- (void)fetchPlansWithCompletion:(void (^)(NSArray<FHPlan *> * _Nullable plans, NSError * _Nullable error))completion;
- (void)fetchPlansWithForceRefresh:(BOOL)forceRefresh
                        completion:(void (^)(NSArray<FHPlan *> * _Nullable plans, NSError * _Nullable error))completion;
- (void)fetchOperationsWithType:(nullable NSNumber *)type
                         dateIn:(nullable NSString *)dateIn
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                     completion:(void (^)(FHOperationListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchOperationsWithType:(nullable NSNumber *)type
                         dateIn:(nullable NSString *)dateIn
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   forceRefresh:(BOOL)forceRefresh
                     completion:(void (^)(FHOperationListPage * _Nullable pageResult, NSError * _Nullable error))completion;
/// POST /gamer/user/pay: вызывать только после подтверждения пользователя.
- (void)createPaymentForPlan:(NSInteger)planId
                       email:(nullable NSString *)email
                  completion:(void (^)(FHPayResult * _Nullable payResult, NSError * _Nullable error))completion;

- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
           search:(nullable NSString *)search
         regionId:(nullable NSNumber *)regionId
           gameId:(nullable NSNumber *)gameId
      expandGames:(BOOL)expandGames
       completion:(void (^)(FHPcListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
          perPage:(NSInteger)perPage
           search:(nullable NSString *)search
         regionId:(nullable NSNumber *)regionId
           gameId:(nullable NSNumber *)gameId
      expandGames:(BOOL)expandGames
       completion:(void (^)(FHPcListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
          perPage:(NSInteger)perPage
           search:(nullable NSString *)search
         regionId:(nullable NSNumber *)regionId
           gameId:(nullable NSNumber *)gameId
      expandGames:(BOOL)expandGames
     forceRefresh:(BOOL)forceRefresh
       completion:(void (^)(FHPcListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchAllList:(FHListMode)mode
              search:(nullable NSString *)search
            regionId:(nullable NSNumber *)regionId
              gameId:(nullable NSNumber *)gameId
         expandGames:(BOOL)expandGames
            maxPages:(NSInteger)maxPages
          completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error))completion;
- (void)fetchAllList:(FHListMode)mode
              search:(nullable NSString *)search
            regionId:(nullable NSNumber *)regionId
              gameId:(nullable NSNumber *)gameId
         expandGames:(BOOL)expandGames
            maxPages:(NSInteger)maxPages
        forceRefresh:(BOOL)forceRefresh
          completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error))completion;

- (void)fetchBookingsForPc:(NSInteger)pcId
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
                completion:(void (^)(FHPcBookingListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchAllBookingsForPc:(NSInteger)pcId
                   completion:(void (^)(NSArray<FHPcBooking *> * _Nullable bookings, NSError * _Nullable error))completion;
/// POST /gamer/pc/book: вызывать только после подтверждения пользователя.
- (void)createBookingForPc:(NSInteger)pcId
                      date:(NSString *)date
                      time:(NSString *)time
                    length:(NSInteger)length
                completion:(void (^)(FHPcBooking * _Nullable booking, NSError * _Nullable error))completion;
/// PATCH /gamer/pc/book: вызывать только после подтверждения пользователя.
- (void)updateBooking:(NSInteger)bookingId
                 date:(NSString *)date
                 time:(NSString *)time
               length:(NSInteger)length
           completion:(void (^)(FHPcBooking * _Nullable booking, NSError * _Nullable error))completion;
/// DELETE /gamer/pc/book: вызывать только после подтверждения пользователя.
- (void)deleteBooking:(NSInteger)bookingId
           completion:(void (^)(NSString * _Nullable message, NSError * _Nullable error))completion;
- (void)fetchMyBookingsWithCompletion:(void (^)(NSArray<FHPcBooking *> * _Nullable bookings,
                                                NSDictionary<NSNumber *, FHPc *> * _Nullable pcsById,
                                                NSError * _Nullable error))completion;
- (void)fetchMyBookingsWithForceRefresh:(BOOL)forceRefresh
                             completion:(void (^)(NSArray<FHPcBooking *> * _Nullable bookings,
                                                NSDictionary<NSNumber *, FHPc *> * _Nullable pcsById,
                                                NSError * _Nullable error))completion;
- (void)fetchPcView:(NSInteger)pcId
        expandGames:(BOOL)expandGames
         completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)fetchPcView:(NSInteger)pcId
        expandGames:(BOOL)expandGames
       forceRefresh:(BOOL)forceRefresh
         completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)fetchPc:(NSInteger)pcId completion:(void (^)(FHPc * _Nullable pc, NSError * _Nullable error))completion;
- (void)setFavoritePc:(NSInteger)pcId
               remove:(BOOL)remove
              comment:(nullable NSString *)comment
           completion:(void (^)(FHFavoriteResult * _Nullable result, NSError * _Nullable error))completion;

- (void)fetchGamesWithMode:(NSInteger)mode
                      name:(nullable NSString *)name
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
                completion:(void (^)(FHGameListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchGamesWithMode:(NSInteger)mode
                      name:(nullable NSString *)name
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
              forceRefresh:(BOOL)forceRefresh
                completion:(void (^)(FHGameListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)searchGamesQuery:(NSString *)query
                    page:(NSInteger)page
              completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;
- (void)searchGamesQuery:(NSString *)query
                    page:(NSInteger)page
            forceRefresh:(BOOL)forceRefresh
              completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;
- (void)fetchGameView:(NSInteger)gameId
           completion:(void (^)(FHGame * _Nullable game, NSError * _Nullable error))completion;
- (void)fetchGameView:(NSInteger)gameId
         forceRefresh:(BOOL)forceRefresh
           completion:(void (^)(FHGame * _Nullable game, NSError * _Nullable error))completion;
- (void)setFavoriteGame:(NSInteger)gameId
                 remove:(BOOL)remove
                 isWant:(BOOL)isWant
                comment:(nullable NSString *)comment
             completion:(void (^)(FHFavoriteResult * _Nullable result, NSError * _Nullable error))completion;
- (void)searchGames:(nullable NSString *)query
               page:(NSInteger)page
         completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion;

/// GET /gamer/pc/play: читает параметры запуска и url_moonlight без списания баланса.
- (void)fetchPlayInfoForPc:(NSInteger)pcId
                    gameId:(nullable NSNumber *)gameId
                    resume:(BOOL)resume
                completion:(void (^)(FHPlayInfo * _Nullable info, NSError * _Nullable error))completion;
/// POST /gamer/pc/play: запускает платную сессию и списывает бонусы. Вызывать только по действию пользователя.
- (void)playPc:(NSInteger)pcId
        gameId:(nullable NSNumber *)gameId
        resume:(BOOL)resume
           pin:(nullable NSString *)pin
      useBonus:(BOOL)useBonus
      insecure:(BOOL)insecure
    completion:(void (^)(FHPlaySuccess * _Nullable success, NSInteger httpStatus, NSError * _Nullable error))completion;
- (void)fetchPlaySuccessForPc:(NSInteger)pcId
                   withResume:(BOOL)withResume
                   completion:(void (^)(FHPlaySuccess * _Nullable success, NSInteger httpStatus, NSError * _Nullable error))completion;

- (void)fetchSessionsWithStatus:(nullable NSNumber *)status
                           pcId:(nullable NSNumber *)pcId
                         gameId:(nullable NSNumber *)gameId
                      dateStart:(nullable NSString *)dateStart
                        dateEnd:(nullable NSString *)dateEnd
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   expandReview:(BOOL)expandReview
                     completion:(void (^)(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchSessionsWithStatus:(nullable NSNumber *)status
                           pcId:(nullable NSNumber *)pcId
                         gameId:(nullable NSNumber *)gameId
                      dateStart:(nullable NSString *)dateStart
                        dateEnd:(nullable NSString *)dateEnd
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   expandReview:(BOOL)expandReview
                   forceRefresh:(BOOL)forceRefresh
                     completion:(void (^)(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error))completion;
- (void)fetchSessionView:(NSInteger)sessionId
            expandReview:(BOOL)expandReview
              completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion;
/// POST /gamer/session/close: вызывать только после подтверждения пользователя.
- (void)closeSessionWithResult:(NSInteger)sessionId
                    completion:(void (^)(FHSession * _Nullable session, BOOL ok, NSString * _Nullable message))completion;
- (void)fetchReviewForSession:(NSInteger)sessionId
                   completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion;
/// POST /gamer/session/review: вызывать только по действию пользователя.
- (void)submitReviewForSession:(NSInteger)sessionId
                        rating:(NSInteger)rating
                       message:(nullable NSString *)message
                    completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion;

- (void)checkSessionForPc:(NSInteger)pcId attempts:(NSInteger)attempts interval:(NSTimeInterval)interval
               completion:(void (^)(FHSessionCheck check, FHSession * _Nullable session, NSString * _Nullable note))completion;
- (void)activeSessionForPc:(NSInteger)pcId completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion;
- (void)fetchSessions:(void (^)(NSArray<FHSession *> * _Nullable sessions, NSError * _Nullable error))completion;
- (void)closeSession:(NSInteger)sessionId completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;
- (void)rateSession:(NSInteger)sessionId stars:(NSInteger)stars message:(NSString *)message
         completion:(void (^)(BOOL ok, NSString * _Nullable message))completion;

/// Список регионов с /pc/list: в API нет отдельного справочника (в /gamer/pc видны только регионы онлайн-ПК).
- (void)fetchRegionsWithCompletion:(void (^)(NSArray<FHRegion *> *regions, NSError * _Nullable error))completion;
- (void)fetchRegionsWithForceRefresh:(BOOL)forceRefresh
                          completion:(void (^)(NSArray<FHRegion *> *regions, NSError * _Nullable error))completion;
/// Достаёт с /pc/preview признак PS5 (его нет в API) и резервный адрес Moonlight из measureAverage.
- (void)fetchPreviewExtras:(NSInteger)pcId
                completion:(void (^)(BOOL playStation, NSString * _Nullable moonlightAddress, NSError * _Nullable error))completion;
- (void)fetchPreviewExtras:(NSInteger)pcId
              forceRefresh:(BOOL)forceRefresh
                completion:(void (^)(BOOL playStation, NSString * _Nullable moonlightAddress, NSError * _Nullable error))completion;
- (void)resolveMoonlightAddressForPc:(NSInteger)pcId
                          completion:(void (^)(NSString * _Nullable address, NSError * _Nullable error))completion;
/// GET /pc/play?resume=0 (без старта сессии): резерв для адреса, если пусты url_moonlight и /pc/preview.
- (void)fetchMoonlightAddress:(NSInteger)pcId completion:(void (^)(NSString * _Nullable address, NSError * _Nullable error))completion;
- (void)rememberMoonlightAddress:(nullable NSString *)address forPc:(NSInteger)pcId;
- (nullable NSString *)cachedMoonlightAddress:(NSInteger)pcId;
- (nullable NSString *)previewMoonlightAddress:(NSInteger)pcId;
- (nullable NSString *)bestMoonlightAddress:(NSInteger)pcId;
- (nullable NSArray<FHGame *> *)cachedGamesForPc:(NSInteger)pcId;
- (nullable NSString *)cachedLogoForGameId:(NSInteger)gameId;
- (nullable FHPlayInfo *)cachedPlayInfoForPc:(NSInteger)pcId;
- (NSString *)deviceId;
- (nullable NSString *)cachedMicrophoneURLForPc:(NSInteger)pcId;
- (nullable NSString *)cachedMicrophoneURLForSession:(NSInteger)sessionId;
- (BOOL)cachedStartContextForSessionId:(NSInteger)sessionId
                          bonusMinutes:(nullable NSInteger *)outBonusMinutes
                             startDate:(NSDate * _Nullable * _Nullable)outStartDate
                          priceKopecks:(nullable int64_t *)outPrice
                  priceInsecureKopecks:(NSNumber * _Nullable * _Nullable)outInsecurePrice;

- (NSInteger)pcIdForMoonlightAddress:(nullable NSString *)address;
- (void)resolveActiveSessionForHostAddresses:(NSArray<NSString *> *)addresses
                                  completion:(void (^)(FHSession * _Nullable session))completion;
@end

NS_ASSUME_NONNULL_END
