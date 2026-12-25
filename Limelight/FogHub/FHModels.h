//
//  FHModels.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHUser : NSObject
@property (nonatomic) NSInteger userId;
@property (nonatomic, copy) NSString *login;
@property (nonatomic) int64_t balanceKopecks;
@property (nonatomic) NSInteger points;
@property (nonatomic, strong, nullable) NSNumber *region;
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic, copy, nullable) NSString *referral;
@property (nonatomic, copy, nullable) NSString *referralMy;
@property (nonatomic) BOOL resume;
@property (nonatomic) BOOL onlyFh;
@property (nonatomic) BOOL with2fa;
@property (nonatomic) BOOL is2faEnabled;                  // Фактически активна только при привязанном Telegram или VK.
@property (nonatomic) NSInteger interval;
@property (nonatomic) BOOL telegramConnected;
@property (nonatomic) BOOL vkConnected;

- (NSString *)formattedBalanceRub;
+ (NSString *)formatBalanceKopecks:(int64_t)kopecks;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHNotificationsSettings : NSObject
@property (nonatomic) BOOL notifyFavoritePc;
@property (nonatomic) BOOL notifyFavoriteGame;
@property (nonatomic) BOOL notifySave;
@property (nonatomic) BOOL notifyCloudSave;
@property (nonatomic) BOOL notifySession;
@property (nonatomic) BOOL notifyPcOffline;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHUserMessage : NSObject
@property (nonatomic, copy) NSString *type;
@property (nonatomic, copy) NSString *message;
- (NSString *)localizedTypeTitle;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHRegion : NSObject
@property (nonatomic) NSInteger regionId;
@property (nonatomic, copy) NSString *name;
+ (instancetype)regionWithId:(NSInteger)regionId name:(NSString *)name;
@end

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

@interface FHTag : NSObject
@property (nonatomic) NSInteger tagId;
@property (nonatomic, copy) NSString *name;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHGame : NSObject
@property (nonatomic) NSInteger gameId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *launcherType;
@property (nonatomic, copy, nullable) NSString *logoURL;
@property (nonatomic) NSInteger fhPcCount;
@property (nonatomic) NSInteger pcCount;
@property (nonatomic, copy, nullable) NSString *nameOriginal;
@property (nonatomic, copy, nullable) NSString *gameDescription;
@property (nonatomic, copy, nullable) NSString *urlImage;
@property (nonatomic, copy, nullable) NSString *urlCapsuleImage;
@property (nonatomic, strong, nullable) NSNumber *ratingMetacritic;
@property (nonatomic) BOOL important;
@property (nonatomic, copy, nullable) NSString *dateRelease;
@property (nonatomic) NSInteger favoriteCount;
@property (nonatomic) BOOL isFavorite;
@property (nonatomic, copy, nullable) NSArray<FHTag *> *tags;
@property (nonatomic) BOOL fhSave;
@property (nonatomic) BOOL rusVoice;
@property (nonatomic) BOOL originalVoice;
@property (nonatomic, copy, nullable) NSString *tag;

- (nullable NSString *)preferredThumbnailURL;
- (nullable NSString *)preferredHeaderURL;
- (nullable NSString *)pcGameMetadataSummary;
- (nullable NSString *)voiceSummary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHGameListPage : NSObject
@property (nonatomic, copy) NSArray<FHGame *> *items;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

@interface FHPcBookingInfo : NSObject
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL canBook;
@property (nonatomic) NSInteger maxLength;
@property (nonatomic) NSInteger days;
@property (nonatomic) NSInteger penalty;
@property (nonatomic) NSInteger delay;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHPc : NSObject
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) NSInteger statusCode;
@property (nonatomic, copy) NSString *status;
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@property (nonatomic) double ratingTotal;
@property (nonatomic) double ratingHardware;
@property (nonatomic) NSInteger siteLatencyMs;                        // Серверный замер из API; для отображения используется TCP-пинг с устройства.
@property (nonatomic) NSInteger resolutionCode;
@property (nonatomic, copy, nullable) NSString *resolutionText;
@property (nonatomic) NSInteger ramGb;
@property (nonatomic) BOOL ramAuto;
@property (nonatomic) BOOL virtualDisplay;
@property (nonatomic) BOOL microphone;
@property (nonatomic) BOOL streamingMicrophone;
@property (nonatomic) BOOL dlss5;
@property (nonatomic) BOOL freeInstall;
@property (nonatomic) BOOL hasAllowBonus;
@property (nonatomic) BOOL allowBonus;
@property (nonatomic) NSInteger bonusMinutes;
@property (nonatomic) NSInteger favoriteCount;
@property (nonatomic) NSInteger gameCount;
@property (nonatomic, copy, nullable) NSString *launcherType;
@property (nonatomic, copy, nullable) NSString *cpu;
@property (nonatomic, copy, nullable) NSString *gpu;
@property (nonatomic, copy, nullable) NSString *merchant;
@property (nonatomic, strong, nullable) NSNumber *region;
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic, copy, nullable) NSString *dateUpdate;
@property (nonatomic, copy, nullable) NSArray<FHGame *> *games;
@property (nonatomic, strong, nullable) FHPcBookingInfo *booking;

@property (nonatomic) BOOL hasViewDetails;
@property (nonatomic) BOOL viewLoadedWithAuth;
@property (nonatomic) BOOL canPlay;
@property (nonatomic) BOOL canBook;
@property (nonatomic) BOOL isFavorite;
@property (nonatomic, copy, nullable) NSString *favoriteComment;
@property (nonatomic) NSInteger hourback;

// Берётся с /pc/preview, в JSON-модели Pc этого поля нет.
@property (nonatomic) BOOL playStation;

@property (nonatomic, copy, nullable) NSString *specs;
@property (nonatomic, copy, nullable) NSString *city;
@property (nonatomic, readonly) NSInteger priceRubPerHour;
@property (nonatomic, readonly) BOOL online;
@property (nonatomic, readonly) BOOL busy;
@property (nonatomic, readonly) BOOL bookable;
@property (nonatomic, readonly) BOOL canScheduleBooking;

+ (NSString *)formatKopecks:(int64_t)kopecks;
- (NSString *)formattedPricePerHour;
- (nullable NSString *)formattedInsecurePricePerHour;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
- (void)applyViewResponse:(NSDictionary *)dict withAuth:(BOOL)withAuth;
@end

@interface FHPcListPage : NSObject
@property (nonatomic, copy) NSArray<FHPc *> *items;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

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

@interface FHSession : NSObject
@property (nonatomic) NSInteger sessionId;
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *pcName;
@property (nonatomic) BOOL active;
@property (nonatomic, copy, nullable) NSString *closePath;
@property (nonatomic, copy, nullable) NSString *reviewPath;
@property (nonatomic, copy, nullable) NSString *rating;

@property (nonatomic, strong, nullable) NSNumber *gameId;
@property (nonatomic, copy, nullable) NSString *dateStart;
@property (nonatomic, copy, nullable) NSString *dateEnd;
@property (nonatomic, strong, nullable) NSNumber *duration;
@property (nonatomic) NSInteger statusCode;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL insecure;
@property (nonatomic, copy, nullable) NSString *statusText;
@property (nonatomic, copy, nullable) NSString *gameName;
@property (nonatomic, strong, nullable) NSNumber *incomeGamerKopecks;
@property (nonatomic) BOOL hasReview;
@property (nonatomic, strong, nullable) FHReview *review;

@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@property (nonatomic) NSInteger bonusMinutesAtStart;

- (nullable NSString *)formattedIncomeGamer;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHSessionListPage : NSObject
@property (nonatomic, copy) NSArray<FHSession *> *items;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

@interface FHPlayInfo : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic, strong, nullable) FHGame *game;
@property (nonatomic) NSInteger gameId;
@property (nonatomic) BOOL resume;
@property (nonatomic) BOOL requiresPin;
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@property (nonatomic) int64_t balanceKopecks;
@property (nonatomic) NSInteger bonusMinutes;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL hasCanUseBonus;
@property (nonatomic) BOOL canUseBonus;
@property (nonatomic, copy, nullable) NSString *bonusKeepLabel;
@property (nonatomic, copy, nullable) NSString *bonusUseLabel;
@property (nonatomic) BOOL allowInsecure;
@property (nonatomic) BOOL insecure;
@property (nonatomic, copy, nullable) NSString *urlMoonlight;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHPlaySuccess : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic) BOOL withResume;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic, strong, nullable) FHSession *session;
@property (nonatomic, copy, nullable) NSString *urlMicrophone;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHFavoriteResult : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic) BOOL isFavorite;
@property (nonatomic) BOOL isWant;
@property (nonatomic, copy, nullable) NSString *comment;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHPcBooking : NSObject
@property (nonatomic) NSInteger bookingId;
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy, nullable) NSString *pcName;               // В ответе API нет имени ПК, заполняется клиентом.
@property (nonatomic, copy) NSString *dateStart;
@property (nonatomic, copy, nullable) NSString *dateEnd;
@property (nonatomic) NSInteger length;
@property (nonatomic) NSInteger status;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic) NSInteger penalty;
@property (nonatomic, strong, nullable) NSNumber *sessionId;
@property (nonatomic) BOOL isOwn;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
- (nullable NSDate *)parsedStartDate;
- (nullable NSDate *)parsedEndDate;
@end

@interface FHPcBookingListPage : NSObject
@property (nonatomic, copy) NSArray<FHPcBooking *> *items;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

@interface FHPlan : NSObject
@property (nonatomic) NSInteger planId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *title;
@property (nonatomic) NSInteger priceRub;
@property (nonatomic) NSInteger bonusRub;
@property (nonatomic) NSInteger length;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHOperation : NSObject
@property (nonatomic) NSInteger operationId;
@property (nonatomic, copy) NSString *dateIn;
@property (nonatomic) NSInteger type;
@property (nonatomic, copy) NSString *typeText;
@property (nonatomic) int64_t valueKopecks;
@property (nonatomic, strong, nullable) NSNumber *sessionId;
@property (nonatomic, strong, nullable) NSNumber *sessionPriceKopecks;
@property (nonatomic, copy, nullable) NSString *operationDescription;
- (NSString *)formattedValue;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

@interface FHOperationListPage : NSObject
@property (nonatomic, copy) NSArray<FHOperation *> *items;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger pageCount;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) NSInteger perPage;
@property (nonatomic) BOOL hasMore;
@end

@interface FHPayResult : NSObject
@property (nonatomic, copy, nullable) NSString *result;
@property (nonatomic) NSInteger paymentId;
@property (nonatomic, copy, nullable) NSString *provider;
@property (nonatomic) NSInteger amountRub;
@property (nonatomic, copy, nullable) NSString *confirmationURL;
@property (nonatomic, copy, nullable) NSString *paymentURL;
- (nullable NSString *)checkoutURLString;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
@end

NS_ASSUME_NONNULL_END
