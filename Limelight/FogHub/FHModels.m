//
//  FHModels.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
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
    pc.favoriteCount = FHInt(dict, @"favorite_count");
    pc.gameCount = FHInt(dict, @"game_count");
    pc.cpu = FHStr(dict, @"cpu");
    pc.gpu = FHStr(dict, @"gpu");
    pc.merchant = FHStr(dict, @"merchant");
    pc.region = FHNumberInt(dict, @"region");
    pc.regionName = FHStr(dict, @"region_name");
    pc.dateUpdate = FHStr(dict, @"date_update");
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
    info.balanceKopecks = FHInt64(dict, @"balance");
    info.bonusMinutes = FHInt(dict, @"bonus_minutes");
    info.useBonus = FHBool(dict, @"use_bonus");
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
    r.comment = FHStr(dict, @"comment");
    return r;
}

@end
