//
//  FHModels.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHModels.h"
#include <stdlib.h>

static id FHNonNull(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id v = d[key];
    return (v == nil || v == [NSNull null]) ? nil : v;
}

static BOOL FHBool(NSDictionary *d, NSString *key) {
    id v = FHNonNull(d, key);
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [[(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        return [s isEqualToString:@"1"] || [s isEqualToString:@"true"] || [s isEqualToString:@"yes"];
    }
    return NO;
}

static NSNumber * _Nullable FHNumberInt64(NSDictionary *d, NSString *key) {
    id v = FHNonNull(d, key);
    if ([v isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return nil;
        return @([v longLongValue]);
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (s.length == 0) return nil;
        NSScanner *sc = [NSScanner scannerWithString:s];
        sc.charactersToBeSkipped = nil;
        long long val = 0;
        if ([sc scanLongLong:&val] && sc.isAtEnd) return @(val);
    }
    return nil;
}

static NSNumber * _Nullable FHNumberInt(NSDictionary *d, NSString *key) {
    id v = FHNonNull(d, key);
    if ([v isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return nil;
        return @([v integerValue]);
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (s.length == 0) return nil;
        NSScanner *sc = [NSScanner scannerWithString:s];
        sc.charactersToBeSkipped = nil;
        NSInteger val = 0;
        if ([sc scanInteger:&val] && sc.isAtEnd) return @(val);
    }
    return nil;
}

static NSInteger FHInt(NSDictionary *d, NSString *key) {
    NSNumber *n = FHNumberInt(d, key);
    return n ? n.integerValue : 0;
}

static int64_t FHInt64(NSDictionary *d, NSString *key) {
    NSNumber *n = FHNumberInt64(d, key);
    return n ? n.longLongValue : 0;
}

static double FHDouble(NSDictionary *d, NSString *key) {
    id v = FHNonNull(d, key);
    if ([v isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return 0.0;
        return [v doubleValue];
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (s.length == 0) return 0.0;
        NSScanner *sc = [NSScanner scannerWithString:s];
        sc.charactersToBeSkipped = nil;
        double val = 0.0;
        if ([sc scanDouble:&val] && sc.isAtEnd) return val;
    }
    return 0.0;
}

static NSString * _Nullable FHStr(NSDictionary *d, NSString *key) {
    id v = FHNonNull(d, key);
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return nil;
}

@implementation FHUser

- (instancetype)init {
    if ((self = [super init])) {
        _login = @"";
    }
    return self;
}

+ (NSString *)formatBalanceKopecks:(int64_t)k {
    int64_t rub = k / 100;
    int64_t kop = llabs(k % 100);
    if (k < 0 && rub == 0) {
        return [NSString stringWithFormat:@"-0.%02lld", kop];
    }
    return [NSString stringWithFormat:@"%lld.%02lld", rub, kop];
}

- (NSString *)formattedBalanceRub {
    return [FHUser formatBalanceKopecks:self.balanceKopecks];
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHUser *u = [FHUser new];
    u.userId = FHInt(dict, @"id");
    u.login = FHStr(dict, @"login") ?: @"";
    u.balanceKopecks = FHInt64(dict, @"balance");
    u.points = FHInt(dict, @"points");
    u.region = FHNumberInt(dict, @"region");
    u.regionName = FHStr(dict, @"region_name");
    u.referral = FHStr(dict, @"referral");
    u.referralMy = FHStr(dict, @"referral_my");
    u.resume = FHBool(dict, @"resume");
    u.onlyFh = FHBool(dict, @"only_fh");
    u.with2fa = FHBool(dict, @"with_2fa");
    u.is2faEnabled = FHBool(dict, @"is_2fa_enabled");
    u.interval = FHInt(dict, @"interval");
    u.telegramConnected = FHBool(dict, @"telegram_connected");
    u.vkConnected = FHBool(dict, @"vk_connected");
    return u;
}

@end

@implementation FHNotificationsSettings

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHNotificationsSettings *n = [FHNotificationsSettings new];
    n.notifyFavoritePc = FHBool(dict, @"notify_favorite_pc");
    n.notifyFavoriteGame = FHBool(dict, @"notify_favorite_game");
    n.notifySave = FHBool(dict, @"notify_save");
    n.notifyCloudSave = FHBool(dict, @"notify_cloud_save");
    n.notifySession = FHBool(dict, @"notify_session");
    n.notifyPcOffline = FHBool(dict, @"notify_pc_offline");
    return n;
}

@end

@implementation FHUserMessage

- (instancetype)init {
    if ((self = [super init])) {
        _type = @"";
        _message = @"";
    }
    return self;
}

- (NSString *)localizedTypeTitle {
    NSString *t = [self.type lowercaseString];
    if ([t isEqualToString:@"balance"]) return @"Баланс";
    if ([t isEqualToString:@"saves"]) return @"Сохранения";
    if ([t isEqualToString:@"booking"]) return @"Бронирование";
    return @"Сообщение";
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *msg = [FHStr(dict, @"message") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (msg.length == 0) return nil;
    FHUserMessage *m = [FHUserMessage new];
    m.type = [FHStr(dict, @"type") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    m.message = msg;
    return m;
}

@end

@implementation FHRegion
- (instancetype)init {
    if ((self = [super init])) { _name = @""; }
    return self;
}
+ (instancetype)regionWithId:(NSInteger)regionId name:(NSString *)name {
    FHRegion *r = [FHRegion new];
    r.regionId = regionId;
    r.name = name ?: @"";
    return r;
}
@end

@implementation FHRateLimitInfo
@end

@implementation FHLoginResult
@end

@implementation FHTag

- (instancetype)init {
    if ((self = [super init])) { _name = @""; }
    return self;
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHTag *t = [FHTag new];
    t.tagId = FHInt(dict, @"id");
    t.name = FHStr(dict, @"name") ?: @"";
    return t;
}

@end

@implementation FHGame

- (instancetype)init {
    if ((self = [super init])) { _name = @""; _fhPcCount = -1; _pcCount = -1; }
    return self;
}

- (NSString *)preferredThumbnailURL {
    if (self.urlCapsuleImage.length) return self.urlCapsuleImage;
    if (self.urlImage.length) return self.urlImage;
    return self.logoURL.length ? self.logoURL : nil;
}

- (NSString *)preferredHeaderURL {
    if (self.urlImage.length) return self.urlImage;
    if (self.urlCapsuleImage.length) return self.urlCapsuleImage;
    return self.logoURL.length ? self.logoURL : nil;
}

- (nullable NSString *)voiceSummary {
    if (self.rusVoice && self.originalVoice) return @"Русская и оригинальная";
    if (self.rusVoice) return @"Русская";
    if (self.originalVoice) return @"Оригинальная";
    return nil;
}

- (nullable NSString *)pcGameMetadataSummary {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.launcherType.length > 0) [parts addObject:self.launcherType];
    if (self.tag.length > 0) [parts addObject:self.tag];
    if (self.fhSave) [parts addObject:@"Облако FH"];
    if (self.rusVoice && self.originalVoice) [parts addObject:@"Озвучка: RU/ориг."];
    else if (self.rusVoice) [parts addObject:@"Озвучка: RU"];
    else if (self.originalVoice) [parts addObject:@"Озвучка: ориг."];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : nil;
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHGame *g = [FHGame new];
    g.gameId = FHInt(dict, @"game_id");
    if (g.gameId == 0) g.gameId = FHInt(dict, @"id");
    g.name = FHStr(dict, @"name") ?: @"";
    g.nameOriginal = FHStr(dict, @"name_original");
    g.gameDescription = FHStr(dict, @"description");
    g.launcherType = FHStr(dict, @"launcher_type");

    NSString *img = [FHStr(dict, @"url_image") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    g.urlImage = img.length ? img : nil;
    NSString *cap = [FHStr(dict, @"url_capsule_image") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    g.urlCapsuleImage = cap.length ? cap : nil;
    NSString *apiLogo = g.urlCapsuleImage.length ? g.urlCapsuleImage : g.urlImage;
    if (apiLogo.length) g.logoURL = apiLogo;

    g.ratingMetacritic = FHNumberInt(dict, @"rating_metacritic");
    g.important = FHBool(dict, @"important");
    g.dateRelease = FHStr(dict, @"date_release");

    NSNumber *fhCount = FHNumberInt(dict, @"fh_count");
    if (fhCount) g.fhPcCount = fhCount.integerValue;
    NSNumber *pcCount = FHNumberInt(dict, @"pc_count");
    if (pcCount) g.pcCount = pcCount.integerValue;
    g.favoriteCount = FHInt(dict, @"favorite_count");
    g.isFavorite = FHBool(dict, @"is_favorite");
    g.fhSave = FHBool(dict, @"fh_save");
    g.rusVoice = FHBool(dict, @"rus_voice");
    g.originalVoice = FHBool(dict, @"original_voice");
    NSString *rawTag = [FHStr(dict, @"tag") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    g.tag = rawTag.length > 0 ? rawTag : nil;

    id rawTags = FHNonNull(dict, @"tags");
    if ([rawTags isKindOfClass:[NSArray class]]) {
        NSMutableArray<FHTag *> *tags = [NSMutableArray arrayWithCapacity:[(NSArray *)rawTags count]];
        for (id item in (NSArray *)rawTags) {
            FHTag *t = [FHTag fromDictionary:item];
            if (t && (t.tagId > 0 || t.name.length > 0)) [tags addObject:t];
        }
        g.tags = tags;
    }
    return g;
}

@end

@implementation FHGameListPage
- (instancetype)init {
    if ((self = [super init])) {
        _items = @[];
        _totalCount = -1;
    }
    return self;
}
@end

@implementation FHPcBookingInfo

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPcBookingInfo *info = [FHPcBookingInfo new];
    info.enabled = FHBool(dict, @"enabled");
    info.canBook = FHBool(dict, @"can_book");
    info.maxLength = FHInt(dict, @"max_length");
    info.days = FHInt(dict, @"days");
    info.penalty = FHInt(dict, @"penalty");
    info.delay = FHInt(dict, @"delay");
    return info;
}

@end

@implementation FHPc {
    NSString *_customSpecs;
    NSString *_customCity;
}

- (instancetype)init {
    if ((self = [super init])) {
        _name = @"";
        _statusCode = -1;
        _status = @"?";
        _siteLatencyMs = -1;
    }
    return self;
}

+ (NSString *)formatKopecks:(int64_t)kopecks {
    int64_t rub = kopecks / 100;
    int64_t kop = llabs(kopecks % 100);
    if (kop == 0) {
        return [NSString stringWithFormat:@"%lld", rub];
    }
    if (kopecks < 0 && rub == 0) {
        return [NSString stringWithFormat:@"-0.%02lld", kop];
    }
    return [NSString stringWithFormat:@"%lld.%02lld", rub, kop];
}

- (NSString *)formattedPricePerHour {
    if (self.priceKopecks <= 0) return @"-";
    return [NSString stringWithFormat:@"%@ ₽/ч", [FHPc formatKopecks:self.priceKopecks]];
}

- (NSString *)formattedInsecurePricePerHour {
    if (!self.priceInsecureKopecks || self.priceInsecureKopecks.longLongValue <= 0) return nil;
    return [NSString stringWithFormat:@"%@ ₽/ч", [FHPc formatKopecks:self.priceInsecureKopecks.longLongValue]];
}

- (NSInteger)priceRubPerHour {
    return self.priceKopecks > 0 ? (NSInteger)((self.priceKopecks + 50) / 100) : 0;
}

- (BOOL)online {
    return self.statusCode == 1 || [self.status rangeOfString:@"Онлайн" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (BOOL)busy {
    return self.statusCode == 5 || [self.status rangeOfString:@"Занят" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (BOOL)bookable {
    return self.online && !self.busy;
}

- (BOOL)canScheduleBooking {
    if (!self.booking || !self.booking.enabled || !self.booking.canBook) return NO;
    if (self.hasViewDetails && !self.canBook) return NO;
    return YES;
}

- (NSString *)specs {
    if (_customSpecs.length) return _customSpecs;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.cpu.length) [parts addObject:self.cpu];
    if (self.ramGb > 0) {
        [parts addObject:self.ramAuto ? [NSString stringWithFormat:@"%ld ГБ (авто)", (long)self.ramGb]
                                      : [NSString stringWithFormat:@"%ld ГБ", (long)self.ramGb]];
    }
    if (self.gpu.length) [parts addObject:self.gpu];
    if (self.resolutionText.length) [parts addObject:self.resolutionText];
    return parts.count ? [parts componentsJoinedByString:@", "] : nil;
}

- (void)setSpecs:(NSString *)specs {
    _customSpecs = [specs copy];
}

- (NSString *)city {
    return _customCity.length ? _customCity : self.regionName;
}

- (void)setCity:(NSString *)city {
    _customCity = [city copy];
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPc *pc = [FHPc new];
    pc.pcId = FHInt(dict, @"id");
    pc.name = FHStr(dict, @"name") ?: @"";
    NSNumber *st = FHNumberInt(dict, @"status");
    pc.statusCode = st ? st.integerValue : -1;
    pc.status = FHStr(dict, @"status_text") ?: @"?";
    pc.priceKopecks = FHInt64(dict, @"price");
    pc.priceInsecureKopecks = FHNumberInt64(dict, @"price_insecure");
    pc.ratingTotal = FHDouble(dict, @"rating_total");
    pc.ratingHardware = FHDouble(dict, @"rating_hardware");
    NSNumber *ping = FHNumberInt(dict, @"ping");
    pc.siteLatencyMs = ping ? ping.integerValue : -1;
    pc.resolutionCode = FHInt(dict, @"resolution");
    pc.resolutionText = FHStr(dict, @"resolution_text");
    pc.ramGb = FHInt(dict, @"ram");
    pc.ramAuto = FHBool(dict, @"ram_auto");
    pc.virtualDisplay = FHBool(dict, @"virtual_display");
    pc.microphone = FHBool(dict, @"microphone");
    pc.streamingMicrophone = FHBool(dict, @"streaming_microphone");
    pc.dlss5 = FHBool(dict, @"dlss5");
    pc.freeInstall = FHBool(dict, @"free_install");
    if (FHNonNull(dict, @"allow_bonus") != nil) {
        pc.hasAllowBonus = YES;
        pc.allowBonus = FHBool(dict, @"allow_bonus");
    }
    pc.bonusMinutes = FHInt(dict, @"bonus_minutes");
    pc.favoriteCount = FHInt(dict, @"favorite_count");
    pc.gameCount = FHInt(dict, @"game_count");
    NSString *lt = FHStr(dict, @"launcher_type");
    pc.launcherType = lt.length > 0 ? lt : nil;
    pc.cpu = FHStr(dict, @"cpu");
    pc.gpu = FHStr(dict, @"gpu");
    pc.merchant = FHStr(dict, @"merchant");
    pc.region = FHNumberInt(dict, @"region");
    pc.regionName = FHStr(dict, @"region_name");
    pc.dateUpdate = FHStr(dict, @"date_update");
    pc.booking = [FHPcBookingInfo fromDictionary:FHNonNull(dict, @"booking")];
    id rawGames = FHNonNull(dict, @"games");
    if ([rawGames isKindOfClass:[NSArray class]]) {
        NSMutableArray<FHGame *> *games = [NSMutableArray arrayWithCapacity:[(NSArray *)rawGames count]];
        for (id item in (NSArray *)rawGames) {
            FHGame *g = [FHGame fromDictionary:item];
            if (g && g.gameId > 0) [games addObject:g];
        }
        pc.games = games;
    }
    return pc;
}

- (void)applyViewResponse:(NSDictionary *)dict withAuth:(BOOL)withAuth {
    if (![dict isKindOfClass:[NSDictionary class]]) return;
    self.hasViewDetails = YES;
    self.viewLoadedWithAuth = withAuth;
    self.canPlay = FHBool(dict, @"can_play");
    NSDictionary *pcDict = FHNonNull(dict, @"pc");
    if ([pcDict isKindOfClass:[NSDictionary class]] && FHNonNull(pcDict, @"booking") != nil) {
        self.booking = [FHPcBookingInfo fromDictionary:pcDict[@"booking"]];
    }
    if ([pcDict isKindOfClass:[NSDictionary class]] && FHNonNull(pcDict, @"allow_bonus") != nil) {
        self.hasAllowBonus = YES;
        self.allowBonus = FHBool(pcDict, @"allow_bonus");
    }
    if ([pcDict isKindOfClass:[NSDictionary class]] && FHNonNull(pcDict, @"bonus_minutes") != nil) {
        self.bonusMinutes = FHInt(pcDict, @"bonus_minutes");
    }
    if (FHNonNull(dict, @"can_book") != nil) self.canBook = FHBool(dict, @"can_book");
    else if (self.booking) self.canBook = self.booking.canBook;
    self.isFavorite = FHBool(dict, @"is_favorite");
    self.favoriteComment = FHStr(dict, @"favorite_comment");
    self.hourback = FHInt(dict, @"hourback");
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<FHPc %ld %@ %@ %@>", (long)self.pcId, self.name, self.status, [self formattedPricePerHour]];
}

@end

@implementation FHPcListPage
- (instancetype)init {
    if ((self = [super init])) {
        _items = @[];
        _totalCount = -1;
    }
    return self;
}
@end

@implementation FHReview

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHReview *r = [FHReview new];
    r.reviewId = FHInt(dict, @"id");
    r.sessionId = FHNumberInt(dict, @"session_id");
    r.pcId = FHNumberInt(dict, @"pc_id");
    r.rating = FHInt(dict, @"rating");
    r.message = FHStr(dict, @"message");
    r.answer = FHStr(dict, @"answer");
    r.dateStart = FHStr(dict, @"date_start");
    return r;
}

@end

@implementation FHSession

- (instancetype)init {
    if ((self = [super init])) {
        _pcName = @"";
        _statusCode = -1;
    }
    return self;
}

- (NSString *)formattedIncomeGamer {
    if (self.incomeGamerKopecks == nil) return nil;
    return [NSString stringWithFormat:@"%@ ₽", [FHPc formatKopecks:self.incomeGamerKopecks.longLongValue]];
}

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHSession *s = [FHSession new];
    s.sessionId = FHInt(dict, @"id");
    s.pcId = FHInt(dict, @"pc_id");
    s.pcName = FHStr(dict, @"pc_name") ?: @"";
    s.gameId = FHNumberInt(dict, @"game_id");
    s.gameName = FHStr(dict, @"game_name");
    s.dateStart = FHStr(dict, @"date_start");
    s.dateEnd = FHStr(dict, @"date_end");
    s.duration = FHNumberInt(dict, @"duration");
    NSNumber *st = FHNumberInt(dict, @"status");
    s.statusCode = st ? st.integerValue : -1;
    s.statusText = FHStr(dict, @"status_text");
    s.useBonus = FHBool(dict, @"use_bonus");
    s.insecure = FHBool(dict, @"insecure");
    s.incomeGamerKopecks = FHNumberInt64(dict, @"income_gamer");
    s.hasReview = FHBool(dict, @"has_review");

    id rawReview = FHNonNull(dict, @"review");
    if ([rawReview isKindOfClass:[NSDictionary class]]) {
        s.review = [FHReview fromDictionary:(NSDictionary *)rawReview];
        if (s.review.rating > 0) {
            s.rating = [@(s.review.rating) stringValue];
        }
    }

    s.active = (s.dateEnd.length == 0)
        && (s.statusCode == 1
            || (s.statusCode < 0 && s.statusText.length > 0 && [s.statusText rangeOfString:@"Актив" options:NSCaseInsensitiveSearch].location != NSNotFound));
    return s;
}

@end

@implementation FHSessionListPage
- (instancetype)init {
    if ((self = [super init])) {
        _items = @[];
        _totalCount = -1;
    }
    return self;
}
@end

@implementation FHPlayInfo

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPlayInfo *info = [FHPlayInfo new];
    info.result = FHStr(dict, @"result");
    info.pc = [FHPc fromDictionary:FHNonNull(dict, @"pc")];
    info.game = [FHGame fromDictionary:FHNonNull(dict, @"game")];
    info.gameId = FHInt(dict, @"game_id");
    if (info.gameId == 0 && info.game) info.gameId = info.game.gameId;
    info.resume = FHBool(dict, @"resume");
    info.requiresPin = FHBool(dict, @"requires_pin");
    info.priceKopecks = FHInt64(dict, @"price");
    info.priceInsecureKopecks = FHNumberInt64(dict, @"price_insecure");
    info.balanceKopecks = FHInt64(dict, @"balance");
    info.bonusMinutes = FHInt(dict, @"bonus_minutes");
    info.useBonus = FHBool(dict, @"use_bonus");
    if (FHNonNull(dict, @"can_use_bonus") != nil) {
        info.hasCanUseBonus = YES;
        info.canUseBonus = FHBool(dict, @"can_use_bonus");
    } else {
        info.canUseBonus = (info.bonusMinutes > 0);
    }
    id bonusOpts = FHNonNull(dict, @"bonus_options");
    NSString *keepLabel = nil;
    NSString *useLabel = nil;
    if ([bonusOpts isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)bonusOpts;
        if (arr.count > 0 && [arr[0] isKindOfClass:[NSString class]]) {
            keepLabel = arr[0];
        }
        if (arr.count > 1 && [arr[1] isKindOfClass:[NSString class]]) {
            useLabel = arr[1];
        }
    } else if ([bonusOpts isKindOfClass:[NSDictionary class]]) {
        NSDictionary *optDict = (NSDictionary *)bonusOpts;
        id rawKeep = optDict[@"0"] ?: optDict[@0];
        id rawUse = optDict[@"1"] ?: optDict[@1];
        if ([rawKeep isKindOfClass:[NSString class]]) keepLabel = rawKeep;
        if ([rawUse isKindOfClass:[NSString class]]) useLabel = rawUse;
    }
    keepLabel = [keepLabel stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    useLabel = [useLabel stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    info.bonusKeepLabel = keepLabel.length > 0 ? keepLabel : nil;
    info.bonusUseLabel = useLabel.length > 0 ? useLabel : nil;
    info.allowInsecure = FHBool(dict, @"allow_insecure");
    info.insecure = FHBool(dict, @"insecure");
    NSString *um = [FHStr(dict, @"url_moonlight") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    info.urlMoonlight = um.length > 0 ? um : nil;
    return info;
}

@end

@implementation FHPlaySuccess

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPlaySuccess *ps = [FHPlaySuccess new];
    ps.result = FHStr(dict, @"result");
    ps.withResume = FHBool(dict, @"with_resume");
    ps.message = FHStr(dict, @"message");
    ps.pc = [FHPc fromDictionary:FHNonNull(dict, @"pc")];
    ps.session = [FHSession fromDictionary:FHNonNull(dict, @"session")];
    NSString *mic = [FHStr(dict, @"url_microphone") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    ps.urlMicrophone = mic.length > 0 ? mic : nil;
    if (ps.session && ps.pc) {
        if (ps.session.pcName.length == 0) ps.session.pcName = ps.pc.name;
        ps.session.priceKopecks = ps.pc.priceKopecks;
        ps.session.priceInsecureKopecks = ps.pc.priceInsecureKopecks;
    }
    return ps;
}

@end

@implementation FHFavoriteResult

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHFavoriteResult *r = [FHFavoriteResult new];
    r.result = FHStr(dict, @"result");
    r.isFavorite = FHBool(dict, @"is_favorite");
    r.isWant = FHBool(dict, @"is_want");
    r.comment = FHStr(dict, @"comment");
    return r;
}

@end

static NSDate * _Nullable FHParseServerDate(NSString * _Nullable raw) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;
    static NSDateFormatter *dmyHms, *ymdHms, *dmyHm;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSTimeZone *msk = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
        NSLocale *posix = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        NSCalendar *greg = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];

        dmyHms = [NSDateFormatter new];
        dmyHms.locale = posix; dmyHms.calendar = greg; dmyHms.timeZone = msk;
        dmyHms.dateFormat = @"dd.MM.yyyy HH:mm:ss";

        ymdHms = [NSDateFormatter new];
        ymdHms.locale = posix; ymdHms.calendar = greg; ymdHms.timeZone = msk;
        ymdHms.dateFormat = @"yyyy-MM-dd HH:mm:ss";

        dmyHm = [NSDateFormatter new];
        dmyHm.locale = posix; dmyHm.calendar = greg; dmyHm.timeZone = msk;
        dmyHm.dateFormat = @"dd.MM.yyyy HH:mm";
    });
    @synchronized (dmyHms) {
        return [dmyHms dateFromString:trimmed] ?: [ymdHms dateFromString:trimmed] ?: [dmyHm dateFromString:trimmed];
    }
}

@implementation FHPcBooking

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPcBooking *b = [FHPcBooking new];
    b.bookingId = FHInt(dict, @"id");
    b.pcId = FHInt(dict, @"pc_id");
    b.dateStart = FHStr(dict, @"date_start") ?: @"";
    b.dateEnd = FHStr(dict, @"date_end");
    b.length = FHInt(dict, @"length");
    b.status = FHInt(dict, @"status");
    b.statusText = FHStr(dict, @"status_text") ?: @"";
    b.penalty = FHInt(dict, @"penalty");
    b.sessionId = FHNumberInt(dict, @"session_id");
    b.isOwn = FHBool(dict, @"is_own");
    return b;
}

- (NSDate *)parsedStartDate {
    return FHParseServerDate(self.dateStart);
}

- (NSDate *)parsedEndDate {
    NSDate *end = FHParseServerDate(self.dateEnd);
    if (end) return end;
    NSDate *start = [self parsedStartDate];
    if (start && self.length > 0) {
        return [start dateByAddingTimeInterval:(NSTimeInterval)self.length * 3600.0];
    }
    return nil;
}

@end

@implementation FHPcBookingListPage
- (instancetype)init {
    if ((self = [super init])) {
        _items = @[];
        _totalCount = -1;
    }
    return self;
}
@end

@implementation FHPlan

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPlan *p = [FHPlan new];
    p.planId = FHInt(dict, @"id");
    p.name = FHStr(dict, @"name") ?: @"";
    p.title = FHStr(dict, @"title") ?: @"";
    p.priceRub = FHInt(dict, @"price");
    p.bonusRub = FHInt(dict, @"bonus");
    p.length = FHInt(dict, @"length");
    return p;
}

@end

@implementation FHOperation

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHOperation *op = [FHOperation new];
    op.operationId = FHInt(dict, @"id");
    op.dateIn = FHStr(dict, @"date_in") ?: @"";
    op.type = FHInt(dict, @"type");
    op.typeText = FHStr(dict, @"type_text") ?: @"";
    op.valueKopecks = FHInt64(dict, @"value");
    op.sessionId = FHNumberInt(dict, @"session_id");
    op.sessionPriceKopecks = FHNumberInt64(dict, @"session_price");
    op.operationDescription = FHStr(dict, @"description");
    return op;
}

- (NSString *)formattedValue {
    NSString *absText = [FHPc formatKopecks:llabs(self.valueKopecks)];
    if (self.valueKopecks > 0) return [NSString stringWithFormat:@"+%@ ₽", absText];
    if (self.valueKopecks < 0) return [NSString stringWithFormat:@"-%@ ₽", absText];
    return [NSString stringWithFormat:@"%@ ₽", absText];
}

@end

@implementation FHOperationListPage
- (instancetype)init {
    if ((self = [super init])) {
        _items = @[];
        _totalCount = -1;
    }
    return self;
}
@end

@implementation FHPayResult

+ (instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    FHPayResult *res = [FHPayResult new];
    res.result = FHStr(dict, @"result");
    res.paymentId = FHInt(dict, @"payment_id");
    res.provider = FHStr(dict, @"provider");
    res.amountRub = FHInt(dict, @"amount");
    res.confirmationURL = FHStr(dict, @"confirmation_url");
    res.paymentURL = FHStr(dict, @"payment_url");
    return res;
}

- (NSString *)checkoutURLString {
    if (self.paymentURL.length > 0) return self.paymentURL;
    if (self.confirmationURL.length > 0) return self.confirmationURL;
    return nil;
}

@end
