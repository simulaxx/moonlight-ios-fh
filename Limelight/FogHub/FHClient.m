//
//  FHClient.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHClient.h"
#import "FHParser.h"
#import "FHKeychain.h"
#import "FHDiagLog.h"
#import "FHRequestPolicy.h"
#import "FHSchema.h"
#import "FHResponseCache.h"
#import "FHSentryManager.h"

NSString *const FHBaseURL = @"https://foghub.ru";
NSString *const FHApiBasePath = @"/gamer/user";
NSString *const FHApiPcBasePath = @"/gamer/pc";
NSString *const FHApiGameBasePath = @"/gamer/game";
NSString *const FHApiSessionBasePath = @"/gamer/session";
NSString *const FHAddMoonlightHostNotification = @"FHAddMoonlightHostNotification";
NSString *const FHAuthStateDidChangeNotification = @"FHAuthStateDidChangeNotification";
NSString *const FHErrorDomain = @"ru.foghub.moonlight";
NSString *const FHRequires2FAErrorKey = @"FHRequires2FA";
NSString *const FHSessionRefreshedErrorKey = @"FHSessionRefreshed";

static NSString *const kUA = @"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

static const NSTimeInterval kFHCacheTTLGameList = 600.0;
static const NSTimeInterval kFHCacheTTLGameFavorites = 60.0;
static const NSTimeInterval kFHCacheTTLGameSearch = 600.0;
static const NSTimeInterval kFHCacheTTLGameView = 1800.0;
static const NSTimeInterval kFHCacheTTLRegions = 86400.0;
static const NSTimeInterval kFHCacheTTLPlans = 1800.0;
static const NSTimeInterval kFHCacheTTLMe = 30.0;
static const NSTimeInterval kFHCacheTTLNotifications = 120.0;
static const NSTimeInterval kFHCacheTTLPcList = 25.0;
static const NSTimeInterval kFHCacheTTLPcView = 20.0;
static const NSTimeInterval kFHCacheTTLPcStatic = 86400.0;
static const NSTimeInterval kFHCacheTTLPcPreviewAddress = 3600.0;
static const NSTimeInterval kFHCacheTTLPcPreviewPS = 86400.0;
static const NSTimeInterval kFHCacheTTLOperations = 45.0;
static const NSTimeInterval kFHCacheTTLSessions = 45.0;
static const NSTimeInterval kFHCacheTTLReview = 300.0;
static const NSTimeInterval kFHCacheTTLMyBookings = 30.0;

typedef NS_ENUM(NSInteger, FHApiAuthMode) {
    FHApiAuthNone = 0,
    FHApiAuthOptional,     // При 401 после проверки Keychain допускает повтор без токена.
    FHApiAuthRequired,
};

typedef void (^FHResponseBlock)(NSHTTPURLResponse * _Nullable resp, NSString *body, NSData * _Nullable data, NSError * _Nullable err);

static NSError *FHError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:FHErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static NSError * _Nullable FHLocalizedNetworkError(NSError * _Nullable error) {
    if (!error || ![error.domain isEqualToString:NSURLErrorDomain]) return error;
    NSString *msg = nil;
    switch (error.code) {
        case NSURLErrorNotConnectedToInternet:
            msg = @"Нет подключения к интернету";
            break;
        case NSURLErrorTimedOut:
            msg = @"Сервер не ответил вовремя. Попробуйте ещё раз";
            break;
        case NSURLErrorCannotFindHost:
        case NSURLErrorDNSLookupFailed:
            msg = @"Не удалось найти сервер foghub.ru. Проверьте интернет или DNS";
            break;
        case NSURLErrorCannotConnectToHost:
            msg = @"Не удалось подключиться к серверу foghub.ru";
            break;
        case NSURLErrorNetworkConnectionLost:
            msg = @"Соединение с сервером прервалось";
            break;
        case NSURLErrorDataNotAllowed:
        case NSURLErrorInternationalRoamingOff:
            msg = @"Передача данных ограничена в настройках устройства";
            break;
        case NSURLErrorSecureConnectionFailed:
        case NSURLErrorServerCertificateHasBadDate:
        case NSURLErrorServerCertificateUntrusted:
        case NSURLErrorServerCertificateHasUnknownRoot:
        case NSURLErrorServerCertificateNotYetValid:
            msg = @"Ошибка защищённого соединения. Проверьте дату и время на устройстве";
            break;
        default:
            return error;
    }
    NSMutableDictionary *ui = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
    ui[NSLocalizedDescriptionKey] = msg;
    return [NSError errorWithDomain:error.domain code:error.code userInfo:ui];
}

static BOOL FHJsonBool(id _Nullable v) {
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v lowercaseString];
        return [s isEqualToString:@"1"] || [s isEqualToString:@"true"] || [s isEqualToString:@"yes"];
    }
    return NO;
}

static BOOL FHHasNumericValue(id _Nullable v) {
    if (v == nil || v == [NSNull null]) return NO;
    if ([v isKindOfClass:[NSNumber class]]) {
        return CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID();
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (s.length == 0) return NO;
        NSScanner *sc = [NSScanner scannerWithString:s];
        sc.charactersToBeSkipped = nil;
        double d = 0;
        return [sc scanDouble:&d] && sc.isAtEnd;
    }
    return NO;
}

static BOOL FHMetaInt(NSDictionary * _Nullable meta, NSString *key, NSInteger *outVal) {
    if (![meta isKindOfClass:[NSDictionary class]]) return NO;
    id v = meta[key];
    if (v == nil || v == [NSNull null]) return NO;
    if ([v isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return NO;
        if (outVal) *outVal = [v integerValue];
        return YES;
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (s.length == 0) return NO;
        NSScanner *sc = [NSScanner scannerWithString:s];
        sc.charactersToBeSkipped = nil;
        NSInteger iv = 0;
        if ([sc scanInteger:&iv] && sc.isAtEnd) {
            if (outVal) *outVal = iv;
            return YES;
        }
    }
    return NO;
}

static void FHDeliverCompletion(void (^ _Nullable block)(void)) {
    if (!block) return;
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static NSString *FHTruncateString(NSString * _Nullable s, NSUInteger maxLen) {
    NSString *trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (maxLen == 0 || trimmed.length <= maxLen) return trimmed;
    NSRange r = [trimmed rangeOfComposedCharacterSequenceAtIndex:maxLen - 1];
    NSUInteger cut = (NSMaxRange(r) <= maxLen) ? NSMaxRange(r) : r.location;
    return [trimmed substringToIndex:cut];
}

@interface FHCachedPlayInfoEntry : NSObject
@property (nonatomic, strong) FHPlayInfo *info;
@property (nonatomic, strong) NSDate *fetchedAt;
@end

@implementation FHCachedPlayInfoEntry
@end

@interface FHPendingBookingContext : NSObject
@property (nonatomic) NSInteger bonusMinutesAtStart;
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@property (nonatomic, strong) NSDate *createdAt;
@end

@implementation FHPendingBookingContext
@end

@interface FHSessionStartContext : NSObject
@property (nonatomic) NSInteger bonusMinutesAtStart;
@property (nonatomic, strong) NSDate *localStartDate;
@property (nonatomic) int64_t priceKopecks;
@property (nonatomic, strong, nullable) NSNumber *priceInsecureKopecks;
@end

@implementation FHSessionStartContext
@end

@interface FHMyBookingsJob : NSObject
@property (nonatomic, weak) FHClient *client;
@property (nonatomic) NSUInteger epoch;
@property (nonatomic, copy) NSArray<NSNumber *> *queueList;
@property (nonatomic, strong) NSDictionary<NSNumber *, FHPc *> *pcsById;
@property (nonatomic, strong) dispatch_queue_t stateQ;
@property (nonatomic) NSUInteger nextIndex;
@property (nonatomic) NSUInteger activeCount;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL hadPartialError;
@property (nonatomic, strong, nullable) NSError *fatalErr;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, FHPcBooking *> *ownById;
@property (nonatomic, copy) void (^completion)(NSArray<FHPcBooking *> * _Nullable, NSDictionary<NSNumber *, FHPc *> * _Nullable, NSError * _Nullable);
- (void)start;
@end

@interface FHClient () <NSURLSessionTaskDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, copy, nullable) NSString *apiToken;
@property (nonatomic, readwrite) BOOL webLoggedIn;
@property (nonatomic, readwrite) BOOL webLoginBlockedBy2FA;
@property (nonatomic, strong, readwrite, nullable) FHUser *currentUser;
@property (nonatomic, strong, readwrite, nullable) FHNotificationsSettings *notificationsSettings;
@property (nonatomic, copy, readwrite, nullable) NSString *lastBalance;
@property (nonatomic, strong, readwrite, nullable) FHRateLimitInfo *lastRateLimit;
@property (nonatomic, copy, readwrite) NSArray<FHRegion *> *regions;

@property (nonatomic, copy, readwrite, nullable) NSString *pendingTwoFactorToken;
@property (nonatomic, copy, readwrite, nullable) NSString *pendingTwoFactorMessage;
@property (nonatomic, copy, nullable) NSString *pendingUsername;
@property (nonatomic, copy, nullable) NSString *pendingPassword;

@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *moonlight;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *previewMoonlight;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *microphoneByPc;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *microphoneBySession;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<FHGame *> *> *pcGames;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *gameLogosById;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, FHCachedPlayInfoEntry *> *playInfoByPc;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, FHPendingBookingContext *> *pendingBookingByPc;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, FHSessionStartContext *> *sessionStartContextById;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *apiRegionNames;
@property (nonatomic, strong) NSMutableArray<FHRegion *> *siteRegions;
@property (nonatomic, strong) NSMutableArray *webLoginWaiters;
@property (nonatomic) BOOL webLoginRunning;
@property (atomic) NSUInteger authEpoch;
@property (nonatomic) BOOL apiLoginRunning;
@property (nonatomic, copy, nullable) NSString *apiLoginKey;
@property (nonatomic, strong) NSMutableArray *apiLoginWaiters;
@property (nonatomic) BOOL regenerateTokenRunning;
@property (nonatomic, strong) NSMutableArray *regenerateTokenWaiters;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *inFlightApiWaiters;
@property (nonatomic, strong) NSMutableArray *inFlightRegionsWaiters;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableArray *> *inFlightPreviewWaiters;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *inFlightMyBookingsWaiters;
@property (atomic) NSUInteger requestCounter;
@end

@implementation FHClient

+ (instancetype)shared {
    static FHClient *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [FHClient new]; });
    return c;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.HTTPAdditionalHeaders = @{@"User-Agent": kUA, @"Accept-Language": @"ru-RU,ru;q=0.9"};
        cfg.timeoutIntervalForRequest = 15;
        cfg.timeoutIntervalForResource = 30;
        cfg.HTTPShouldSetCookies = YES;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
        _moonlight = [NSMutableDictionary dictionary];
        _previewMoonlight = [NSMutableDictionary dictionary];
        _microphoneByPc = [NSMutableDictionary dictionary];
        _microphoneBySession = [NSMutableDictionary dictionary];
        _pcGames = [NSMutableDictionary dictionary];
        _gameLogosById = [NSMutableDictionary dictionary];
        _playInfoByPc = [NSMutableDictionary dictionary];
        _pendingBookingByPc = [NSMutableDictionary dictionary];
        _sessionStartContextById = [NSMutableDictionary dictionary];
        _apiRegionNames = [NSMutableDictionary dictionary];
        _siteRegions = [NSMutableArray array];
        _webLoginWaiters = [NSMutableArray array];
        _apiLoginWaiters = [NSMutableArray array];
        _regenerateTokenWaiters = [NSMutableArray array];
        _inFlightApiWaiters = [NSMutableDictionary dictionary];
        _inFlightPreviewWaiters = [NSMutableDictionary dictionary];
        _inFlightMyBookingsWaiters = [NSMutableDictionary dictionary];
        _regions = @[];
        _apiToken = [FHKeychain loadApiToken];
        if (_apiToken.length) [FHDiagLog addSecret:_apiToken];
    }
    return self;
}

- (BOOL)loggedIn {
    return self.apiToken.length > 0 || self.webLoggedIn;
}

- (BOOL)hasStoredAuth {
    return [FHKeychain hasAnyAuth] || self.loggedIn;
}

// Редиректы не выполняем: Yii2 сообщает о переходе на /site/login через 302 Location.
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ редирект НЕ выполняется: HTTP %ld -> %@",
                                          task.taskDescription ?: @"#?", (long)response.statusCode, request.URL.absoluteString ?: @"?"]];
    completionHandler(nil);
}

+ (NSString *)formEncode:(NSString *)s {
    static NSCharacterSet *allowed; static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

- (NSURL *)url:(NSString *)path query:(NSDictionary<NSString *, NSString *> *)query {
    NSURLComponents *c = [NSURLComponents componentsWithString:[FHBaseURL stringByAppendingString:path]];
    if (query.count) {
        NSMutableArray *items = [NSMutableArray arrayWithArray:c.queryItems ?: @[]];
        for (NSString *k in [query.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            [items addObject:[NSURLQueryItem queryItemWithName:k value:query[k]]];
        }
        c.queryItems = items;
        NSString *pq = c.percentEncodedQuery;
        if (pq.length) {
            c.percentEncodedQuery = [pq stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
        }
    }
    return c.URL;
}

+ (NSString *)location:(NSHTTPURLResponse *)r {
    NSString *loc = [r valueForHTTPHeaderField:@"Location"];
    return loc ?: @"";
}

+ (BOOL)isRedirect:(NSHTTPURLResponse *)r {
    return r.statusCode == 301 || r.statusCode == 302 || r.statusCode == 303 || r.statusCode == 307 || r.statusCode == 308;
}

+ (BOOL)isLoginRedirect:(NSHTTPURLResponse *)r {
    return [self isRedirect:r] && [[self location:r] rangeOfString:@"/site/login"].location != NSNotFound;
}

+ (NSError *)htmlHttpError:(NSHTTPURLResponse *)resp body:(NSString *)body {
    NSString *msg = [FHParser siteMessages:body].firstObject;
    if (!msg.length) msg = [FHParser pageTitle:body];
    if (!msg.length) msg = [NSString stringWithFormat:@"Ошибка сервера FogHub (HTTP %ld)", (long)resp.statusCode];
    return FHError(resp.statusCode, msg);
}

+ (BOOL)verbosePath:(NSString *)path {
    for (NSString *p in @[@"/gamer/user/", @"/gamer/pc/play", @"/gamer/pc/favorite", @"/gamer/session/", @"/pc/play", @"/session/", @"/site/login", @"/user/"]) {
        if ([path hasPrefix:p]) return YES;
    }
    return NO;
}

- (void)send:(NSURLRequest *)req completion:(FHResponseBlock)completion {
    NSUInteger startEpoch = self.authEpoch;
    NSUInteger retries = [FHRequestPolicy networkRetryCountForMethod:req.HTTPMethod];
    [self send:req retriesRemaining:retries startEpoch:startEpoch completion:completion];
}

- (void)send:(NSURLRequest *)req
retriesRemaining:(NSUInteger)retriesRemaining
  startEpoch:(NSUInteger)startEpoch
  completion:(FHResponseBlock)completion {
    NSURLRequest *reqCopy = [req copy];
    NSUInteger rid = 0;
    @synchronized (self) {
        rid = ++self.requestCounter;
    }
    NSString *tag = [NSString stringWithFormat:@"#%lu", (unsigned long)rid];
    NSString *reqPath = reqCopy.URL.path ?: @"";
    BOOL verbose = [FHClient verbosePath:reqPath];
    BOOL canRetryGet = (retriesRemaining > 0) && [FHRequestPolicy isSafeMethod:reqCopy.HTTPMethod];
    NSString *reqCtype = [reqCopy valueForHTTPHeaderField:@"Content-Type"] ?: @"";
    BOOL isJSONReq = [reqCtype containsString:@"json"];
    NSMutableString *reqLine = [NSMutableString stringWithFormat:@"%@ -> %@ %@", tag, reqCopy.HTTPMethod, reqCopy.URL.absoluteString];
    if ([reqCopy valueForHTTPHeaderField:@"Authorization"].length) {
        [reqLine appendString:@"\n  Authorization: Bearer ***"];
    }
    if (reqCopy.HTTPBody.length) {
        NSString *b = [[NSString alloc] initWithData:reqCopy.HTTPBody encoding:NSUTF8StringEncoding] ?: @"";
        if (isJSONReq) {
            [reqLine appendFormat:@"\n  json: %@", [FHDiagLog maskJSONBody:b]];
        } else {
            [reqLine appendFormat:@"\n  форма: %@", [FHDiagLog maskFormBody:b]];
            [reqLine appendFormat:@"\n  Origin: %@; Referer: %@",
                                  [reqCopy valueForHTTPHeaderField:@"Origin"] ?: @"-", [reqCopy valueForHTTPHeaderField:@"Referer"] ?: @"-"];
        }
        [reqLine appendFormat:@"\n  Content-Type: %@", reqCtype.length ? reqCtype : @"-"];
    }
    if (![reqPath hasPrefix:@"/gamer/"]) {
        NSHTTPCookieStorage *jar = self.session.configuration.HTTPCookieStorage;
        NSMutableArray *names = [NSMutableArray array];
        for (NSHTTPCookie *c in [jar cookiesForURL:reqCopy.URL]) [names addObject:c.name];
        [reqLine appendFormat:@"\n  cookies (имена): %@", names.count ? [names componentsJoinedByString:@", "] : @"нет"];
    }
    if (verbose || reqCopy.HTTPBody.length) [[FHDiagLog shared] add:@"http" text:reqLine];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    __weak FHClient *weakSelf = self;
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:reqCopy completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *body = @"";
        if (data.length) {
            body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithData:data encoding:NSWindowsCP1251StringEncoding] ?: @"";
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        FHRateLimitInfo *rl = http ? [FHParser rateLimitFromHeaders:http.allHeaderFields] : nil;
        long ms = lround((CFAbsoluteTimeGetCurrent() - t0) * 1000);
        NSMutableString *line = [NSMutableString stringWithFormat:@"%@ <- %@ %@: ", tag, reqCopy.HTTPMethod, reqPath];
        if (http) {
            [line appendFormat:@"HTTP %ld за %ld мс; итоговый URL %@", (long)http.statusCode, ms, http.URL.absoluteString ?: @"?"];
            NSString *loc = [http valueForHTTPHeaderField:@"Location"];
            if (loc) [line appendFormat:@"\n  Location: %@", loc];
            [line appendFormat:@"\n  Content-Type: %@", [http valueForHTTPHeaderField:@"Content-Type"] ?: @"-"];
            if (rl) [line appendFormat:@"\n  RateLimit: %ld/%ld (сброс %ld с)", (long)rl.remaining, (long)rl.limit, (long)rl.resetSeconds];
            NSString *sc = [http valueForHTTPHeaderField:@"Set-Cookie"];
            if (sc) [line appendFormat:@"\n  Set-Cookie (имена): %@", [FHDiagLog maskCookieHeader:sc]];
            [line appendFormat:@"\n  тело: %lu байт", (unsigned long)data.length];
        } else {
            [line appendFormat:@"нет ответа за %ld мс", ms];
        }
        if (error) [line appendFormat:@"\n  NSError %@ %ld: %@", error.domain, (long)error.code, error.localizedDescription];
        BOOL interesting = verbose || reqCopy.HTTPBody.length || error || (http && http.statusCode >= 300);
        if (interesting && body.length) {
            NSString *ctype = [http valueForHTTPHeaderField:@"Content-Type"] ?: @"";
            if ([ctype containsString:@"html"]) {
                [line appendFormat:@"\n  выжимка: %@", [FHDiagLog htmlExtract:body]];
            }
            if ([ctype containsString:@"json"]) {
                [line appendFormat:@"\n  json (маск.): %@", [FHDiagLog maskJSONBody:body]];
            } else {
                [line appendFormat:@"\n  тело (обрезано): %@", [FHDiagLog bodyExcerpt:body limit:2000]];
            }
        }
        if (interesting) [[FHDiagLog shared] add:@"http" text:line];
        else [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ %@ %@ -> %ld за %ld мс", tag, reqCopy.HTTPMethod, reqPath, (long)http.statusCode, ms]];

        FHClient *s = weakSelf;
        if (canRetryGet && s != nil && s.authEpoch == startEpoch && [FHRequestPolicy isRetryableNetworkError:error]) {
            static const NSTimeInterval kGetRetryDelay = 0.6;
            NSString *logPath = reqPath.length ? reqPath : @"/";
            [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ повтор GET %@ через %.1f с (%@ %ld)",
                                                  tag, logPath, kGetRetryDelay, error.domain, (long)error.code]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kGetRetryDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FHClient *s2 = weakSelf;
                if (!s2 || s2.authEpoch != startEpoch) {
                    if (s2) {
                        [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ повтор GET %@ отменён: сессия изменена", tag, logPath]];
                        if (rl) s2.lastRateLimit = rl;
                    }
                    completion(http, body, data, error);
                    return;
                }
                [s2 send:reqCopy retriesRemaining:(retriesRemaining - 1) startEpoch:startEpoch completion:completion];
            });
            return;
        }

        NSError *deliveredError = FHLocalizedNetworkError(error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (rl) weakSelf.lastRateLimit = rl;
            completion(http, body, data, deliveredError);
        });
    }];
    task.taskDescription = tag;
    [task resume];
}

- (void)getPath:(NSString *)path query:(NSDictionary *)query completion:(FHResponseBlock)completion {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self url:path query:query]];
    req.HTTPMethod = @"GET";
    [self send:req completion:completion];
}

- (void)postPath:(NSString *)path query:(NSDictionary *)query form:(NSArray<NSArray<NSString *> *> *)form
      completion:(FHResponseBlock)completion {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self url:path query:query]];
    req.HTTPMethod = @"POST";
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSArray<NSString *> *kv in form) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", [FHClient formEncode:kv[0]], [FHClient formEncode:kv[1]]]];
    }
    req.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    [req setValue:@"application/x-www-form-urlencoded; charset=UTF-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:FHBaseURL forHTTPHeaderField:@"Origin"];
    [req setValue:[[self url:path query:query] absoluteString] forHTTPHeaderField:@"Referer"];
    [self send:req completion:completion];
}

- (NSError *)sessionRefreshedError {
    return [NSError errorWithDomain:FHErrorDomain code:401 userInfo:@{
        NSLocalizedDescriptionKey: @"Сессия обновлена, повторите действие",
        FHSessionRefreshedErrorKey: @YES,
    }];
}

- (BOOL)resendIfSafeForMethod:(nullable NSString *)method path:(NSString *)fullPath reason:(NSString *)reason block:(void (^)(void))block {
    if (![FHRequestPolicy mayResendAfterAuthFailureForMethod:method]) {
        [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"повтор %@ %@ заблокирован (%@)",
                                              [method uppercaseString] ?: @"?", fullPath ?: @"?", reason ?: @"?"]];
        return NO;
    }
    block();
    return YES;
}

static NSString *FHCanonicalQueryString(NSDictionary<NSString *, NSString *> * _Nullable query) {
    if (query.count == 0) return @"";
    NSArray<NSString *> *keys = [query.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:keys.count];
    for (NSString *k in keys) {
        NSString *v = query[k] ?: @"";
        [parts addObject:[NSString stringWithFormat:@"%@=%@", [FHClient formEncode:k], [FHClient formEncode:v]]];
    }
    return [parts componentsJoinedByString:@"&"];
}

static NSDictionary<NSString *, NSString *> *FHSubsetPaginationHeaders(NSDictionary * _Nullable headers) {
    if (![headers isKindOfClass:[NSDictionary class]] || headers.count == 0) return @{};
    static NSArray<NSString *> *wanted;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        wanted = @[
            @"X-Pagination-Total-Count",
            @"X-Pagination-Page-Count",
            @"X-Pagination-Current-Page",
            @"X-Pagination-Per-Page",
        ];
    });
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    [headers enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
        if (![k isKindOfClass:[NSString class]]) return;
        for (NSString *w in wanted) {
            if ([(NSString *)k caseInsensitiveCompare:w] == NSOrderedSame) {
                if ([v isKindOfClass:[NSString class]]) out[w] = v;
                else if ([v isKindOfClass:[NSNumber class]]) out[w] = [v stringValue];
                break;
            }
        }
    }];
    return out;
}

static void FHUnwrapCachedPayload(id _Nullable cached, NSDictionary * _Nullable * _Nullable outJson, NSDictionary * _Nullable * _Nullable outHeaders) {
    if (![cached isKindOfClass:[NSDictionary class]]) {
        if (outJson) *outJson = nil;
        if (outHeaders) *outHeaders = nil;
        return;
    }
    NSDictionary *d = (NSDictionary *)cached;
    if ([d[@"json"] isKindOfClass:[NSDictionary class]]) {
        if (outJson) *outJson = d[@"json"];
        if (outHeaders) *outHeaders = [d[@"headers"] isKindOfClass:[NSDictionary class]] ? d[@"headers"] : nil;
    } else {
        if (outJson) *outJson = d;
        if (outHeaders) *outHeaders = nil;
    }
}

- (void)apiFullPath:(NSString *)fullPath
             method:(NSString *)method
              query:(nullable NSDictionary<NSString *, NSString *> *)query
               body:(nullable NSDictionary *)bodyDict
           authMode:(FHApiAuthMode)authMode
           endpoint:(FHEndpoint)endpoint
         retryOn401:(BOOL)retryOn401
         completion:(void (^)(NSDictionary * _Nullable json, NSDictionary * _Nullable headers, NSInteger status, BOOL usedAuth, NSError * _Nullable err))completion {
    [self apiFullPath:fullPath method:method query:query body:bodyDict authMode:authMode endpoint:endpoint retryOn401:retryOn401 allowCoalesce:YES completion:completion];
}

- (void)apiFullPath:(NSString *)fullPath
             method:(NSString *)method
              query:(nullable NSDictionary<NSString *, NSString *> *)query
               body:(nullable NSDictionary *)bodyDict
           authMode:(FHApiAuthMode)authMode
           endpoint:(FHEndpoint)endpoint
         retryOn401:(BOOL)retryOn401
      allowCoalesce:(BOOL)allowCoalesce
         completion:(void (^)(NSDictionary * _Nullable json, NSDictionary * _Nullable headers, NSInteger status, BOOL usedAuth, NSError * _Nullable err))completion {
    NSUInteger epoch = self.authEpoch;
    if (authMode != FHApiAuthNone && self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }

    BOOL canCoalesce = allowCoalesce && [FHRequestPolicy shouldCoalesceMethod:method] && (bodyDict == nil);
    NSString *coalesceKey = nil;
    NSMutableArray *batch = nil;
    if (canCoalesce) {
        BOOL hasToken = (authMode != FHApiAuthNone && self.apiToken.length > 0);
        coalesceKey = [NSString stringWithFormat:@"%lu|%ld|%d|%ld|%@|%@",
                       (unsigned long)epoch, (long)authMode, hasToken ? 1 : 0,
                       (long)endpoint, fullPath ?: @"", FHCanonicalQueryString(query)];
        void (^cbCopy)(NSDictionary *, NSDictionary *, NSInteger, BOOL, NSError *) = [completion copy];
        BOOL joinedExisting = NO;
        @synchronized (self) {
            NSMutableArray *existing = self.inFlightApiWaiters[coalesceKey];
            if (existing) {
                if (cbCopy) [existing addObject:cbCopy];
                joinedExisting = YES;
            } else {
                batch = [NSMutableArray array];
                if (cbCopy) [batch addObject:cbCopy];
                self.inFlightApiWaiters[coalesceKey] = batch;
            }
        }
        if (joinedExisting) return;
    }

    __weak FHClient *weakSelf = self;
    void (^deliver)(NSDictionary * _Nullable, NSDictionary * _Nullable, NSInteger, BOOL, NSError * _Nullable) =
        ^(NSDictionary * _Nullable json, NSDictionary * _Nullable headers, NSInteger status, BOOL usedAuth, NSError * _Nullable err) {
        if (!canCoalesce) {
            if (completion) completion(json, headers, status, usedAuth, err);
            return;
        }
        FHClient *s = weakSelf;
        if (!s) return;
        NSArray *waiters = nil;
        @synchronized (s) {
            if (s.inFlightApiWaiters[coalesceKey] == batch) {
                waiters = [batch copy];
                [s.inFlightApiWaiters removeObjectForKey:coalesceKey];
            }
        }
        if (waiters.count == 0) return;
        BOOL epochMismatch = (s.authEpoch != epoch);
        for (void (^cb)(NSDictionary *, NSDictionary *, NSInteger, BOOL, NSError *) in waiters) {
            if (epochMismatch) {
                cb(nil, headers, 0, usedAuth, FHError(NSURLErrorCancelled, @"Сессия изменена"));
            } else {
                cb(json, headers, status, usedAuth, err);
            }
        }
    };

    if (authMode == FHApiAuthRequired && self.apiToken.length == 0) {
        NSString *u = nil, *p = nil;
        if (retryOn401 && [FHKeychain loadUsername:&u password:&p]) {
            [self apiLoginWithUsername:u password:p completion:^(FHLoginResult *res) {
                FHClient *s = weakSelf;
                if (!s || s.authEpoch != epoch) {
                    deliver(nil, nil, 0, NO, FHError(NSURLErrorCancelled, @"Сессия изменена"));
                    return;
                }
                if (res.outcome == FHLoginOutcomeSuccess) {
                    [s apiFullPath:fullPath method:method query:query body:bodyDict authMode:authMode endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                } else if (res.outcome == FHLoginOutcomeRequires2FA) {
                    [s resetSessionClearingCredentials:NO clearPending2FA:NO];
                    NSDictionary *ui = @{
                        NSLocalizedDescriptionKey: res.message ?: @"Требуется код подтверждения 2FA",
                        FHRequires2FAErrorKey: @YES,
                    };
                    deliver(nil, nil, 401, NO, [NSError errorWithDomain:FHErrorDomain code:401 userInfo:ui]);
                } else {
                    if (res.error.code == 401) [s resetSessionClearingCredentials:YES clearPending2FA:YES];
                    deliver(nil, nil, (NSInteger)res.error.code, NO, res.error ?: FHError(401, @"Нужен вход в FogHub"));
                }
            }];
            return;
        }
        FHDeliverCompletion(^{ deliver(nil, nil, 401, NO, FHError(401, @"Нужен вход в FogHub")); });
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self url:fullPath query:query]];
    req.HTTPMethod = method;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (bodyDict != nil) {
        if (![NSJSONSerialization isValidJSONObject:bodyDict]) {
            NSError *serErr = FHError(0, @"Не удалось сериализовать JSON");
            [FHSentryManager captureNonFatalError:serErr context:@{@"area": @"api_request_json", @"path": fullPath ?: @""}];
            FHDeliverCompletion(^{ deliver(nil, nil, 0, NO, serErr); });
            return;
        }
        NSError *serErr = nil;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:bodyDict options:0 error:&serErr];
        if (!jsonData) {
            NSError *outErr = serErr ?: FHError(0, @"Не удалось сериализовать JSON");
            [FHSentryManager captureNonFatalError:outErr context:@{@"area": @"api_request_json", @"path": fullPath ?: @""}];
            FHDeliverCompletion(^{ deliver(nil, nil, 0, NO, outErr); });
            return;
        }
        req.HTTPBody = jsonData;
        [req setValue:@"application/json; charset=UTF-8" forHTTPHeaderField:@"Content-Type"];
        if ([bodyDict[@"password"] isKindOfClass:[NSString class]]) [FHDiagLog addSecret:bodyDict[@"password"]];
        if ([bodyDict[@"token"] isKindOfClass:[NSString class]]) [FHDiagLog addSecret:bodyDict[@"token"]];
        if ([bodyDict[@"two_factor_token"] isKindOfClass:[NSString class]]) [FHDiagLog addSecret:bodyDict[@"two_factor_token"]];
        if ([bodyDict[@"pin"] isKindOfClass:[NSString class]]) [FHDiagLog addSecret:bodyDict[@"pin"]];
    }
    NSString *usedToken = (authMode != FHApiAuthNone && self.apiToken.length > 0) ? [self.apiToken copy] : nil;
    BOOL attachBearer = (usedToken.length > 0);
    if (attachBearer) {
        [FHDiagLog addSecret:usedToken];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", usedToken] forHTTPHeaderField:@"Authorization"];
    }

    [self send:req completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (authMode != FHApiAuthNone && s.authEpoch != epoch) {
            deliver(nil, resp.allHeaderFields, 0, attachBearer, FHError(NSURLErrorCancelled, @"Сессия изменена"));
            return;
        }
        if (err || !resp) {
            deliver(nil, resp.allHeaderFields, 0, attachBearer, err ?: FHError(0, @"Нет связи с foghub.ru"));
            return;
        }
        if (resp.statusCode == 401 && attachBearer && retryOn401) {
            BOOL mayResend = [FHRequestPolicy mayResendAfterAuthFailureForMethod:method];
            if (!mayResend) {
                [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"401 %@ %@: повтор небезопасного запроса запрещён",
                                                      [method uppercaseString] ?: @"?", fullPath ?: @"?"]];
                if (s.apiToken.length > 0 && ![s.apiToken isEqualToString:usedToken]) {
                    deliver(nil, resp.allHeaderFields, 401, attachBearer, [s sessionRefreshedError]);
                    return;
                }
                NSString *u = nil, *p = nil;
                if ([FHKeychain loadUsername:&u password:&p]) {
                    [s apiLoginWithUsername:u password:p completion:^(FHLoginResult *res) {
                        FHClient *s2 = weakSelf;
                        if (!s2 || s2.authEpoch != epoch) {
                            deliver(nil, resp.allHeaderFields, 0, NO, FHError(NSURLErrorCancelled, @"Сессия изменена"));
                            return;
                        }
                        if (res.outcome == FHLoginOutcomeSuccess) {
                            deliver(nil, resp.allHeaderFields, 401, NO, [s2 sessionRefreshedError]);
                        } else if (res.outcome == FHLoginOutcomeRequires2FA) {
                            if (s2.apiToken.length == 0 || [s2.apiToken isEqualToString:usedToken]) {
                                [s2 resetSessionClearingCredentials:NO clearPending2FA:NO];
                            }
                            NSDictionary *ui = @{
                                NSLocalizedDescriptionKey: @"Нужен вход в FogHub",
                                FHRequires2FAErrorKey: @YES,
                            };
                            deliver(nil, resp.allHeaderFields, 401, NO, [NSError errorWithDomain:FHErrorDomain code:401 userInfo:ui]);
                        } else {
                            if (res.error.code == 401 && (s2.apiToken.length == 0 || [s2.apiToken isEqualToString:usedToken])) {
                                [s2 resetSessionClearingCredentials:YES clearPending2FA:YES];
                            }
                            deliver(nil, resp.allHeaderFields, 401, NO, FHError(401, @"Нужен вход в FogHub"));
                        }
                    }];
                    return;
                }
                [s resetSessionClearingCredentials:NO clearPending2FA:YES];
                deliver(nil, resp.allHeaderFields, 401, attachBearer, FHError(401, @"Нужен вход в FogHub"));
                return;
            }
            // Токен уже обновился во время запроса (например, параллельным входом): повторяем с новым.
            if (s.apiToken.length > 0 && ![s.apiToken isEqualToString:usedToken]) {
                if (![s resendIfSafeForMethod:method path:fullPath reason:@"токен обновился" block:^{
                    [s apiFullPath:fullPath method:method query:query body:bodyDict authMode:authMode endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                }]) {
                    deliver(nil, resp.allHeaderFields, 401, NO, [s sessionRefreshedError]);
                }
                return;
            }
            NSString *u = nil, *p = nil;
            if ([FHKeychain loadUsername:&u password:&p]) {
                [s apiLoginWithUsername:u password:p completion:^(FHLoginResult *res) {
                    FHClient *s2 = weakSelf;
                    if (!s2 || s2.authEpoch != epoch) {
                        deliver(nil, resp.allHeaderFields, 0, NO, FHError(NSURLErrorCancelled, @"Сессия изменена"));
                        return;
                    }
                    if (res.outcome == FHLoginOutcomeSuccess) {
                        if (![s2 resendIfSafeForMethod:method path:fullPath reason:@"вход по Keychain" block:^{
                            [s2 apiFullPath:fullPath method:method query:query body:bodyDict authMode:authMode endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                        }]) {
                            deliver(nil, resp.allHeaderFields, 401, NO, [s2 sessionRefreshedError]);
                        }
                    } else if (res.outcome == FHLoginOutcomeRequires2FA) {
                        if (s2.apiToken.length == 0 || [s2.apiToken isEqualToString:usedToken]) {
                            [s2 resetSessionClearingCredentials:NO clearPending2FA:NO];
                        }
                        if (authMode == FHApiAuthOptional) {
                            if (![s2 resendIfSafeForMethod:method path:fullPath reason:@"2FA, без авторизации" block:^{
                                [s2 apiFullPath:fullPath method:method query:query body:bodyDict authMode:FHApiAuthNone endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                            }]) {
                                deliver(nil, resp.allHeaderFields, 401, NO, [s2 sessionRefreshedError]);
                            }
                            return;
                        }
                        NSDictionary *ui = @{
                            NSLocalizedDescriptionKey: res.message ?: @"Сессия API истекла, требуется подтверждение 2FA",
                            FHRequires2FAErrorKey: @YES,
                        };
                        deliver(nil, resp.allHeaderFields, 401, NO, [NSError errorWithDomain:FHErrorDomain code:401 userInfo:ui]);
                    } else {
                        if (res.error.code == 401 && (s2.apiToken.length == 0 || [s2.apiToken isEqualToString:usedToken])) {
                            [s2 resetSessionClearingCredentials:YES clearPending2FA:YES];
                        }
                        if (authMode == FHApiAuthOptional) {
                            if (![s2 resendIfSafeForMethod:method path:fullPath reason:@"вход не удался, без авторизации" block:^{
                                [s2 apiFullPath:fullPath method:method query:query body:bodyDict authMode:FHApiAuthNone endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                            }]) {
                                deliver(nil, resp.allHeaderFields, 401, NO, [s2 sessionRefreshedError]);
                            }
                            return;
                        }
                        deliver(nil, resp.allHeaderFields, 401, NO, res.error ?: FHError(401, @"Сессия API недействительна, войдите снова"));
                    }
                }];
                return;
            }
            if (s.apiToken.length > 0 && ![s.apiToken isEqualToString:usedToken]) {
                if (![s resendIfSafeForMethod:method path:fullPath reason:@"токен обновился" block:^{
                    [s apiFullPath:fullPath method:method query:query body:bodyDict authMode:authMode endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                }]) {
                    deliver(nil, resp.allHeaderFields, 401, NO, [s sessionRefreshedError]);
                }
                return;
            }
            [s resetSessionClearingCredentials:NO clearPending2FA:YES];
            if (authMode == FHApiAuthOptional) {
                if (![s resendIfSafeForMethod:method path:fullPath reason:@"нет сохранённого входа, без авторизации" block:^{
                    [s apiFullPath:fullPath method:method query:query body:bodyDict authMode:FHApiAuthNone endpoint:endpoint retryOn401:NO allowCoalesce:NO completion:deliver];
                }]) {
                    deliver(nil, resp.allHeaderFields, 401, attachBearer, [s sessionRefreshedError]);
                }
                return;
            }
            deliver(nil, resp.allHeaderFields, 401, attachBearer, [FHParser apiErrorFromStatus:401 data:data headers:resp.allHeaderFields domain:FHErrorDomain]);
            return;
        }

        if (resp.statusCode < 200 || resp.statusCode >= 300) {
            deliver(nil, resp.allHeaderFields, resp.statusCode, attachBearer,
                    [FHParser apiErrorFromStatus:resp.statusCode data:data headers:resp.allHeaderFields domain:FHErrorDomain]);
            return;
        }
        id obj = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![obj isKindOfClass:[NSDictionary class]]) {
            NSError *jsonErr = FHError(resp.statusCode, @"Некорректный JSON-ответ от API");
            [FHSentryManager captureNonFatalError:jsonErr context:@{
                @"area": @"api_invalid_json",
                @"path": fullPath ?: @"",
                @"status": @(resp.statusCode),
            }];
            deliver(nil, resp.allHeaderFields, resp.statusCode, attachBearer, jsonErr);
            return;
        }
        if (endpoint != FHEndpointNone && ![FHSchema endpoint:endpoint acceptsJSON:(NSDictionary *)obj]) {
            NSString *name = [FHSchema nameForEndpoint:endpoint];
            [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ %@: ответ не соответствует схеме %@",
                                                  [method uppercaseString] ?: @"?", fullPath ?: @"?", name]];
            NSError *schemaErr = FHError(resp.statusCode, [NSString stringWithFormat:@"Некорректный ответ FogHub (%@)", name]);
            [FHSentryManager captureNonFatalError:schemaErr context:@{
                @"area": @"api_schema_mismatch",
                @"endpoint": name,
                @"status": @(resp.statusCode),
            }];
            deliver(nil, resp.allHeaderFields, resp.statusCode, attachBearer, schemaErr);
            return;
        }
        deliver((NSDictionary *)obj, resp.allHeaderFields, resp.statusCode, attachBearer, nil);
    }];
}

- (void)apiMethod:(NSString *)method
             path:(NSString *)subpath
             body:(nullable NSDictionary *)bodyDict
     requiresAuth:(BOOL)requiresAuth
         endpoint:(FHEndpoint)endpoint
       retryOn401:(BOOL)retryOn401
       completion:(void (^)(NSDictionary * _Nullable json, NSInteger status, NSError * _Nullable err))completion {
    NSString *fullPath = [FHApiBasePath stringByAppendingString:subpath];
    [self apiFullPath:fullPath method:method query:nil body:bodyDict
             authMode:(requiresAuth ? FHApiAuthRequired : FHApiAuthNone)
             endpoint:endpoint
           retryOn401:retryOn401
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        completion(json, status, err);
    }];
}

- (void)authGetPath:(NSString *)path allowRedirect:(BOOL)allowRedirect query:(NSDictionary *)query completion:(FHResponseBlock)completion {
    __weak FHClient *weakSelf = self;
    NSUInteger epoch = self.authEpoch;
    [self getPath:path query:query completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (s.authEpoch != epoch) {
            completion(resp, body, data, FHError(NSURLErrorCancelled, @"Сессия изменена"));
            return;
        }
        if (err || !resp) {
            completion(resp, body, data, err ?: FHError(0, @"Нет связи с foghub.ru"));
            return;
        }
        if ([FHClient isLoginRedirect:resp] || [FHParser isLoginPage:body]) {
            s.webLoggedIn = NO;
            if (s.webLoginBlockedBy2FA) {
                completion(resp, body, data, FHError(403, @"Веб-сессия сайта требует подтверждения 2FA на сайте; основные функции работают по API"));
                return;
            }
            [s ensureWebSessionWithCompletion:^(BOOL ok, NSString *msg) {
                FHClient *s2 = weakSelf;
                if (!s2 || s2.authEpoch != epoch) {
                    completion(resp, body, data, FHError(NSURLErrorCancelled, @"Сессия изменена"));
                    return;
                }
                if (!ok) {
                    completion(resp, body, data, FHError(s2.webLoginBlockedBy2FA ? 403 : 401, msg ?: @"Нужен вход в FogHub"));
                    return;
                }
                [s2 getPath:path query:query completion:^(NSHTTPURLResponse *r2, NSString *b2, NSData *d2, NSError *e2) {
                    FHClient *s3 = weakSelf;
                    if (!s3 || s3.authEpoch != epoch) {
                        completion(r2, b2, d2, FHError(NSURLErrorCancelled, @"Сессия изменена"));
                        return;
                    }
                    if (e2 || !r2) {
                        completion(r2, b2, d2, e2 ?: FHError(0, @"Нет связи с foghub.ru"));
                        return;
                    }
                    if ([FHClient isLoginRedirect:r2] || [FHParser isLoginPage:b2]) {
                        s3.webLoggedIn = NO;
                        completion(r2, b2, d2, FHError(401, @"Нужен вход в FogHub"));
                        return;
                    }
                    BOOL okStatus = (r2.statusCode >= 200 && r2.statusCode < 300) || (allowRedirect && [FHClient isRedirect:r2]);
                    if (!okStatus) {
                        if (r2.statusCode == 401) s3.webLoggedIn = NO;
                        completion(r2, b2, d2, [FHClient htmlHttpError:r2 body:b2]);
                        return;
                    }
                    s3.webLoggedIn = YES;
                    completion(r2, b2, d2, nil);
                }];
            }];
            return;
        }
        BOOL okStatus = (resp.statusCode >= 200 && resp.statusCode < 300) || (allowRedirect && [FHClient isRedirect:resp]);
        if (!okStatus) {
            if (resp.statusCode == 401) s.webLoggedIn = NO;
            completion(resp, body, data, [FHClient htmlHttpError:resp body:body]);
            return;
        }
        s.webLoggedIn = YES;
        completion(resp, body, data, nil);
    }];
}

- (void)authGetPath:(NSString *)path query:(NSDictionary *)query completion:(FHResponseBlock)completion {
    [self authGetPath:path allowRedirect:NO query:query completion:completion];
}

- (void)rememberRegionId:(nullable NSNumber *)regionId name:(nullable NSString *)name {
    if (!regionId || regionId.integerValue <= 0 || name.length == 0) return;
    if (!self.apiRegionNames[regionId]) {
        self.apiRegionNames[regionId] = name;
        [self rebuildRegions];
    }
}

- (void)rebuildRegions {
    NSMutableArray<FHRegion *> *merged = [NSMutableArray arrayWithArray:self.siteRegions ?: @[]];
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (FHRegion *r in merged) [seen addObject:@(r.regionId)];
    NSArray<NSNumber *> *extraIds = [[self.apiRegionNames allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [self.apiRegionNames[a] localizedCaseInsensitiveCompare:self.apiRegionNames[b]];
    }];
    for (NSNumber *rid in extraIds) {
        if (![seen containsObject:rid]) {
            [merged addObject:[FHRegion regionWithId:rid.integerValue name:self.apiRegionNames[rid]]];
            [seen addObject:rid];
        }
    }
    self.regions = merged;
}

- (void)applyCachedLogosToGames:(nullable NSArray<FHGame *> *)games {
    @synchronized (self) {
        for (FHGame *g in games) {
            if (g.gameId <= 0) continue;
            NSString *thumb = [g preferredThumbnailURL];
            if (thumb.length) {
                self.gameLogosById[@(g.gameId)] = thumb;
                if (g.logoURL.length == 0) g.logoURL = thumb;
            } else if (self.gameLogosById[@(g.gameId)].length) {
                g.logoURL = self.gameLogosById[@(g.gameId)];
            }
        }
    }
}

- (NSString *)userCacheKey:(NSString *)suffix epoch:(NSUInteger)epoch {
    return [NSString stringWithFormat:@"u:%lu:%@", (unsigned long)epoch, suffix];
}

- (void)invalidateMeCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectForKey:[self userCacheKey:@"me" epoch:epoch]];
}

- (void)invalidateNotificationsCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectForKey:[self userCacheKey:@"notifications" epoch:epoch]];
}

- (void)invalidateOperationsCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:@"operations:" epoch:epoch]];
}

- (void)invalidateSessionsCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:@"sessions:" epoch:epoch]];
}

- (void)invalidateReviewCacheForSession:(NSInteger)sessionId epoch:(NSUInteger)epoch {
    if (sessionId <= 0) return;
    [[FHResponseCache shared] removeObjectForKey:[self userCacheKey:[NSString stringWithFormat:@"review:%ld", (long)sessionId] epoch:epoch]];
}

- (void)invalidateMyBookingsCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectForKey:[self userCacheKey:@"myBookings" epoch:epoch]];
}

- (void)invalidatePcListCacheForEpoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectsWithPrefix:@"pc:"];
    [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:@"pc:" epoch:epoch]];
}

- (void)invalidatePcViewCacheForPcId:(NSInteger)pcId epoch:(NSUInteger)epoch {
    if (pcId > 0) {
        [[FHResponseCache shared] removeObjectsWithPrefix:[NSString stringWithFormat:@"pcView:%ld:", (long)pcId]];
        [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:[NSString stringWithFormat:@"pcView:%ld:", (long)pcId] epoch:epoch]];
    } else {
        [[FHResponseCache shared] removeObjectsWithPrefix:@"pcView:"];
        [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:@"pcView:" epoch:epoch]];
    }
}

- (void)invalidateGameCacheForGameId:(NSInteger)gameId epoch:(NSUInteger)epoch {
    [[FHResponseCache shared] removeObjectsWithPrefix:@"game:"];
    [[FHResponseCache shared] removeObjectsWithPrefix:[self userCacheKey:@"game:" epoch:epoch]];
    [[FHResponseCache shared] removeObjectsWithPrefix:@"game_search:"];
    if (gameId > 0) {
        [[FHResponseCache shared] removeObjectForKey:[NSString stringWithFormat:@"game_view:%ld", (long)gameId]];
    } else {
        [[FHResponseCache shared] removeObjectsWithPrefix:@"game_view:"];
    }
}

- (void)enrichPcFromStaticCache:(FHPc *)pc {
    if (!pc || pc.pcId <= 0) return;
    NSString *key = [NSString stringWithFormat:@"pc_static:%ld", (long)pc.pcId];
    NSDictionary *st = [[FHResponseCache shared] objectForKey:key ttl:kFHCacheTTLPcStatic persistToDisk:YES];
    if ([st isKindOfClass:[NSDictionary class]]) {
        BOOL missingHardware = (pc.cpu.length == 0 && pc.gpu.length == 0 && pc.ramGb <= 0);
        if (pc.name.length == 0 && [st[@"name"] isKindOfClass:[NSString class]]) pc.name = st[@"name"];
        if (pc.cpu.length == 0 && [st[@"cpu"] isKindOfClass:[NSString class]]) pc.cpu = st[@"cpu"];
        if (pc.gpu.length == 0 && [st[@"gpu"] isKindOfClass:[NSString class]]) pc.gpu = st[@"gpu"];
        if (pc.ramGb <= 0 && [st[@"ramGb"] isKindOfClass:[NSNumber class]]) {
            pc.ramGb = [st[@"ramGb"] integerValue];
            if ([st[@"ramAuto"] isKindOfClass:[NSNumber class]]) pc.ramAuto = [st[@"ramAuto"] boolValue];
        }
        if (pc.resolutionCode == 0 && [st[@"resolutionCode"] isKindOfClass:[NSNumber class]]) {
            pc.resolutionCode = [st[@"resolutionCode"] integerValue];
        }
        if (pc.resolutionText.length == 0 && [st[@"resolutionText"] isKindOfClass:[NSString class]]) {
            pc.resolutionText = st[@"resolutionText"];
        }
        if (missingHardware) {
            if ([st[@"virtualDisplay"] isKindOfClass:[NSNumber class]]) pc.virtualDisplay = [st[@"virtualDisplay"] boolValue];
            if ([st[@"microphone"] isKindOfClass:[NSNumber class]]) pc.microphone = [st[@"microphone"] boolValue];
            if ([st[@"streamingMicrophone"] isKindOfClass:[NSNumber class]]) pc.streamingMicrophone = [st[@"streamingMicrophone"] boolValue];
            if ([st[@"dlss5"] isKindOfClass:[NSNumber class]]) pc.dlss5 = [st[@"dlss5"] boolValue];
            if ([st[@"freeInstall"] isKindOfClass:[NSNumber class]]) pc.freeInstall = [st[@"freeInstall"] boolValue];
        }
        if (pc.merchant.length == 0 && [st[@"merchant"] isKindOfClass:[NSString class]]) pc.merchant = st[@"merchant"];
        if (pc.region == nil && [st[@"region"] isKindOfClass:[NSNumber class]]) pc.region = st[@"region"];
        if (pc.regionName.length == 0 && [st[@"regionName"] isKindOfClass:[NSString class]]) pc.regionName = st[@"regionName"];
        if (pc.games == nil && [st[@"games"] isKindOfClass:[NSArray class]]) {
            NSMutableArray<FHGame *> *games = [NSMutableArray array];
            for (id item in (NSArray *)st[@"games"]) {
                FHGame *g = [FHGame fromDictionary:item];
                if (g && g.gameId > 0) [games addObject:g];
            }
            pc.games = games;
        }
    }
    if (!pc.playStation) {
        NSString *psKey = [NSString stringWithFormat:@"pc_preview_ps:%ld", (long)pc.pcId];
        NSDictionary *psDict = [[FHResponseCache shared] objectForKey:psKey ttl:kFHCacheTTLPcPreviewPS persistToDisk:YES];
        if ([psDict isKindOfClass:[NSDictionary class]] && FHJsonBool(psDict[@"ps"])) {
            pc.playStation = YES;
        }
    }
}

- (void)saveStaticCacheForPc:(FHPc *)pc rawDict:(nullable NSDictionary *)rawDict {
    if (!pc || pc.pcId <= 0) return;
    NSString *key = [NSString stringWithFormat:@"pc_static:%ld", (long)pc.pcId];
    NSDictionary *prev = [[FHResponseCache shared] objectForKey:key ttl:kFHCacheTTLPcStatic persistToDisk:YES];
    NSMutableDictionary *d = [prev isKindOfClass:[NSDictionary class]] ? [prev mutableCopy] : [NSMutableDictionary dictionary];
    if (pc.name.length > 0) d[@"name"] = pc.name;
    if (pc.cpu.length > 0) d[@"cpu"] = pc.cpu;
    if (pc.gpu.length > 0) d[@"gpu"] = pc.gpu;
    if (pc.ramGb > 0) {
        d[@"ramGb"] = @(pc.ramGb);
        d[@"ramAuto"] = @(pc.ramAuto);
    }
    if (pc.resolutionCode != 0) d[@"resolutionCode"] = @(pc.resolutionCode);
    if (pc.resolutionText.length > 0) d[@"resolutionText"] = pc.resolutionText;
    d[@"virtualDisplay"] = @(pc.virtualDisplay);
    d[@"microphone"] = @(pc.microphone);
    d[@"streamingMicrophone"] = @(pc.streamingMicrophone);
    d[@"dlss5"] = @(pc.dlss5);
    d[@"freeInstall"] = @(pc.freeInstall);
    if (pc.merchant.length > 0) d[@"merchant"] = pc.merchant;
    if (pc.region != nil) d[@"region"] = pc.region;
    if (pc.regionName.length > 0) d[@"regionName"] = pc.regionName;
    if ([rawDict[@"games"] isKindOfClass:[NSArray class]]) {
        d[@"games"] = rawDict[@"games"];
    }
    if ([prev isKindOfClass:[NSDictionary class]] && [prev isEqualToDictionary:d]) return;
    [[FHResponseCache shared] setObject:d forKey:key persistToDisk:YES];
}

- (void)clearCookies {
    NSHTTPCookieStorage *jar = self.session.configuration.HTTPCookieStorage;
    for (NSHTTPCookie *c in [jar.cookies copy]) [jar deleteCookie:c];
}

- (void)resetSessionClearingCredentials:(BOOL)clearCreds clearPending2FA:(BOOL)clear2FA {
    if (clearCreds) {
        [FHKeychain clear];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"FHTrackedBookingPcIds"];
    } else {
        [FHKeychain clearApiToken];
    }
    [self clearCookies];
    [[FHResponseCache shared] removeObjectsWithPrefix:@"u:"];
    @synchronized (self) {
        [self.moonlight removeAllObjects];
        [self.microphoneByPc removeAllObjects];
        [self.microphoneBySession removeAllObjects];
        [self.playInfoByPc removeAllObjects];
        [self.pendingBookingByPc removeAllObjects];
        [self.sessionStartContextById removeAllObjects];
    }
    self.apiToken = nil;
    self.currentUser = nil;
    self.notificationsSettings = nil;
    self.lastBalance = nil;
    self.webLoggedIn = NO;
    self.webLoginBlockedBy2FA = NO;
    if (clear2FA) {
        self.pendingTwoFactorToken = nil;
        self.pendingTwoFactorMessage = nil;
        self.pendingUsername = nil;
        self.pendingPassword = nil;
    }
}

- (void)applyAuthenticatedUser:(nullable FHUser *)user token:(NSString *)token
                      username:(nullable NSString *)username password:(nullable NSString *)password
                syncWebSession:(BOOL)syncWeb {
    if (self.apiToken.length > 0 && ![self.apiToken isEqualToString:token]) {
        [[FHResponseCache shared] removeObjectsWithPrefix:@"u:"];
    }
    [[FHResponseCache shared] removeObjectsWithPrefix:@"pc:"];
    self.apiToken = token;
    [FHDiagLog addSecret:token];
    [FHKeychain saveApiToken:token];
    if (username.length && password.length) {
        [FHKeychain saveUsername:username password:password];
    }
    self.pendingTwoFactorToken = nil;
    self.pendingTwoFactorMessage = nil;
    self.pendingUsername = nil;
    self.pendingPassword = nil;
    if (syncWeb) {
        [self clearCookies];
        self.webLoggedIn = NO;
        self.webLoginBlockedBy2FA = NO;
    }
    if (user) {
        self.currentUser = user;
        self.lastBalance = [user formattedBalanceRub];
        [self rememberRegionId:user.region name:user.regionName];
    }
    FHDeliverCompletion(^{
        [[NSNotificationCenter defaultCenter] postNotificationName:FHAuthStateDidChangeNotification object:self];
    });
}

- (FHLoginResult *)parseLoginResponse:(NSDictionary *)json
                             username:(nullable NSString *)username
                             password:(nullable NSString *)password
                       syncWebSession:(BOOL)syncWeb {
    FHLoginResult *res = [FHLoginResult new];
    BOOL needs2fa = FHJsonBool(json[@"requires_2fa"]) || [json[@"result"] isEqual:@"2fa_required"];
    NSString *twoFactorToken = [json[@"two_factor_token"] isKindOfClass:[NSString class]] ? json[@"two_factor_token"] : nil;
    if (needs2fa || twoFactorToken.length > 0) {
        res.outcome = FHLoginOutcomeRequires2FA;
        res.twoFactorToken = twoFactorToken;
        id expRaw = json[@"expires_in"];
        res.expiresIn = ([expRaw isKindOfClass:[NSNumber class]] || [expRaw isKindOfClass:[NSString class]]) ? [expRaw integerValue] : 300;
        res.message = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"] : @"Код подтверждения отправлен в Telegram или VK.";
        if (twoFactorToken.length) [FHDiagLog addSecret:twoFactorToken];
        self.pendingTwoFactorToken = twoFactorToken;
        self.pendingTwoFactorMessage = res.message;
        if (username.length) self.pendingUsername = username;
        if (password.length) self.pendingPassword = password;
        return res;
    }

    NSString *token = [json[@"token"] isKindOfClass:[NSString class]] ? json[@"token"] : nil;
    FHUser *user = [json[@"user"] isKindOfClass:[NSDictionary class]] ? [FHUser fromDictionary:json[@"user"]] : nil;
    if (token.length == 0) {
        res.outcome = FHLoginOutcomeError;
        res.error = FHError(500, @"API не вернул токен авторизации");
        return res;
    }
    res.outcome = FHLoginOutcomeSuccess;
    res.token = token;
    res.tokenType = [json[@"token_type"] isKindOfClass:[NSString class]] ? json[@"token_type"] : @"Bearer";
    res.user = user;
    res.registered = FHJsonBool(json[@"registered"]);
    res.message = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"] : nil;
    [self applyAuthenticatedUser:user token:token username:username password:password syncWebSession:syncWeb];
    return res;
}

- (void)apiLoginWithUsername:(NSString *)username password:(NSString *)password
                  completion:(void (^)(FHLoginResult *))completion {
    NSString *uStr = username ?: @"";
    NSString *pStr = password ?: @"";
    NSString *key = [NSString stringWithFormat:@"%lu:%@\n%lu:%@",
                     (unsigned long)uStr.length, uStr, (unsigned long)pStr.length, pStr];
    if (self.apiLoginRunning && [self.apiLoginKey isEqualToString:key]) {
        if (completion) [self.apiLoginWaiters addObject:[completion copy]];
        return;
    }
    BOOL isLeader = !self.apiLoginRunning;
    if (isLeader) {
        self.apiLoginRunning = YES;
        self.apiLoginKey = key;
        if (completion) [self.apiLoginWaiters addObject:[completion copy]];
    }
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"POST" path:@"/login" body:@{@"login": username ?: @"", @"password": password ?: @""}
       requiresAuth:NO endpoint:FHEndpointLogin retryOn401:NO completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (s.authEpoch != epoch) {
            if (!isLeader && completion) {
                FHLoginResult *r = [FHLoginResult new];
                r.outcome = FHLoginOutcomeError;
                r.error = FHError(NSURLErrorCancelled, @"Сессия изменена");
                completion(r);
            }
            return;
        }
        FHLoginResult *res;
        if (err || !json) {
            res = [FHLoginResult new];
            res.outcome = FHLoginOutcomeError;
            res.error = err ?: FHError(status, @"Вход не удался");
        } else {
            res = [s parseLoginResponse:json username:username password:password syncWebSession:YES];
        }
        if (isLeader) {
            s.apiLoginRunning = NO;
            s.apiLoginKey = nil;
            NSArray *waiters = [s.apiLoginWaiters copy];
            [s.apiLoginWaiters removeAllObjects];
            for (void (^w)(FHLoginResult *) in waiters) w(res);
        } else if (completion) {
            completion(res);
        }
    }];
}

- (void)complete2FALoginWithToken:(NSString *)twoFactorToken code:(NSString *)code
                       completion:(void (^)(FHLoginResult *))completion {
    __weak FHClient *weakSelf = self;
    NSUInteger epoch = self.authEpoch;
    NSString *u = self.pendingUsername;
    NSString *p = self.pendingPassword;
    [self apiMethod:@"POST" path:@"/login-2fa" body:@{@"two_factor_token": twoFactorToken ?: @"", @"code": code ?: @""}
       requiresAuth:NO endpoint:FHEndpointLogin2FA retryOn401:NO completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (s.authEpoch != epoch) {
            FHLoginResult *r = [FHLoginResult new];
            r.outcome = FHLoginOutcomeError;
            r.error = FHError(NSURLErrorCancelled, @"Сессия изменена");
            completion(r);
            return;
        }
        if (err || !json) {
            if (status == 429) {
                s.pendingTwoFactorToken = nil;
                s.pendingTwoFactorMessage = nil;
            }
            FHLoginResult *r = [FHLoginResult new];
            r.outcome = FHLoginOutcomeError;
            r.error = err ?: FHError(status, @"Код подтверждения не подошёл");
            completion(r);
            return;
        }
        if (!u.length || !p.length) {
            NSString *ku = nil, *kp = nil;
            if ([FHKeychain loadUsername:&ku password:&kp]) {
                FHLoginResult *r = [s parseLoginResponse:json username:ku password:kp syncWebSession:YES];
                completion(r);
                return;
            }
        }
        completion([s parseLoginResponse:json username:u password:p syncWebSession:YES]);
    }];
}

- (void)registerWithLogin:(NSString *)login password:(NSString *)password align:(BOOL)align
                 referral:(NSString *)referral region:(NSNumber *)region
               completion:(void (^)(FHLoginResult *))completion {
    NSMutableDictionary *body = [@{
        @"login": login ?: @"",
        @"password": password ?: @"",
        @"align": align ? @YES : @NO,
    } mutableCopy];
    if (referral.length) body[@"referral"] = referral;
    if (region) body[@"region"] = region;
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"POST" path:@"/register" body:body requiresAuth:NO endpoint:FHEndpointRegister retryOn401:NO
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (s.authEpoch != epoch) {
            FHLoginResult *r = [FHLoginResult new];
            r.outcome = FHLoginOutcomeError;
            r.error = FHError(NSURLErrorCancelled, @"Сессия изменена");
            completion(r);
            return;
        }
        if (err || !json) {
            FHLoginResult *r = [FHLoginResult new];
            r.outcome = FHLoginOutcomeError;
            r.error = err ?: FHError(status, @"Регистрация не удалась");
            completion(r);
            return;
        }
        completion([s parseLoginResponse:json username:login password:password syncWebSession:YES]);
    }];
}

- (void)restorePasswordForLogin:(NSString *)login completion:(void (^)(BOOL, NSString *))completion {
    [self apiMethod:@"POST" path:@"/restore" body:@{@"login": login ?: @""} requiresAuth:NO endpoint:FHEndpointRestore retryOn401:NO
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        if (err || !json) {
            completion(NO, err.localizedDescription ?: @"Не удалось запросить восстановление пароля");
            return;
        }
        NSString *msg = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"]
            : @"Сообщение с ссылкой на восстановление пароля отправлено в Telegram или VK.";
        completion(YES, msg);
    }];
}

- (void)changePasswordWithToken:(NSString *)token newPassword:(NSString *)password
                     completion:(void (^)(BOOL, NSString *))completion {
    [self apiMethod:@"POST" path:@"/change-password" body:@{@"token": token ?: @"", @"password": password ?: @""}
       requiresAuth:NO endpoint:FHEndpointChangePassword retryOn401:NO completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        if (err || !json) {
            completion(NO, err.localizedDescription ?: @"Не удалось сменить пароль");
            return;
        }
        NSString *msg = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"] : @"Пароль успешно изменён.";
        completion(YES, msg);
    }];
}

- (void)loginWithUsername:(NSString *)username password:(NSString *)password
               completion:(void (^)(BOOL, NSString *))completion {
    [self apiLoginWithUsername:username password:password completion:^(FHLoginResult *res) {
        if (res.outcome == FHLoginOutcomeSuccess) {
            completion(YES, nil);
        } else if (res.outcome == FHLoginOutcomeRequires2FA) {
            completion(NO, res.message ?: @"Требуется код подтверждения 2FA");
        } else {
            completion(NO, res.error.localizedDescription ?: @"Вход не удался");
        }
    }];
}

- (void)loginFromKeychain:(void (^)(BOOL, NSString *))completion {
    if (self.apiToken.length > 0 || [FHKeychain hasApiToken]) {
        [self fetchMe:^(FHUser *user, NSError *err) {
            if (!user) {
                completion(NO, err.localizedDescription ?: @"Нужен вход в FogHub");
                return;
            }
            completion(YES, nil);
        }];
        return;
    }
    NSString *u = nil, *p = nil;
    if (![FHKeychain loadUsername:&u password:&p]) {
        completion(NO, @"Нужен вход в FogHub");
        return;
    }
    [self loginWithUsername:u password:p completion:completion];
}

- (void)ensureWebSessionWithCompletion:(void (^)(BOOL, NSString *))completion {
    if (self.webLoginBlockedBy2FA) {
        if (completion) completion(NO, @"Веб-сессия сайта требует подтверждения 2FA");
        return;
    }
    NSString *u = nil, *p = nil;
    if (![FHKeychain loadUsername:&u password:&p]) {
        if (completion) completion(NO, @"Нет сохранённых данных входа для веб-сессии сайта");
        return;
    }
    if (completion) [self.webLoginWaiters addObject:[completion copy]];
    if (self.webLoginRunning) return;
    self.webLoginRunning = YES;
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *msg) {
        FHClient *s = weakSelf;
        if (!s || s.authEpoch != epoch) return;
        s.webLoggedIn = ok;
        s.webLoginRunning = NO;
        NSArray *waiters = [s.webLoginWaiters copy];
        [s.webLoginWaiters removeAllObjects];
        for (void (^w)(BOOL, NSString *) in waiters) w(ok, msg);
    };
    [self getPath:@"/site/login" query:nil completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        FHClient *s = weakSelf;
        if (!s || s.authEpoch != epoch) return;
        if (err || !resp) { finish(NO, err.localizedDescription ?: @"Нет связи с foghub.ru"); return; }
        if ([FHClient isRedirect:resp]) {
            NSString *loc = [FHClient location:resp].lowercaseString;
            if ([loc containsString:@"2fa"] || [loc containsString:@"two-factor"]) {
                s.webLoginBlockedBy2FA = YES;
                finish(NO, @"Веб-сессия сайта требует 2FA");
                return;
            }
            finish(YES, nil);
            return;
        }
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
            finish(NO, [NSString stringWithFormat:@"Ошибка сайта при входе (HTTP %ld)", (long)resp.statusCode]);
            return;
        }
        NSString *csrf = [FHParser csrfToken:body];
        if (!csrf) { finish(NO, @"На странице входа нет CSRF-токена"); return; }
        [s postPath:@"/site/login" query:nil form:@[
            @[@"_csrf", csrf],
            @[@"LoginForm[username]", u],
            @[@"LoginForm[password]", p],
            @[@"LoginForm[rememberMe]", @"1"],
        ] completion:^(NSHTTPURLResponse *r2, NSString *b2, NSData *d2, NSError *e2) {
            FHClient *s2 = weakSelf;
            if (!s2 || s2.authEpoch != epoch) return;
            if (e2 || !r2) { finish(NO, e2.localizedDescription ?: @"Нет связи с foghub.ru"); return; }
            NSString *loc = [FHClient location:r2].lowercaseString;
            if ([FHClient isRedirect:r2]) {
                if ([loc containsString:@"2fa"] || [loc containsString:@"two-factor"]) {
                    s2.webLoginBlockedBy2FA = YES;
                    finish(NO, @"Веб-сессия сайта требует 2FA; API вход активен");
                    return;
                }
                BOOL ok = [loc rangeOfString:@"login"].location == NSNotFound;
                finish(ok, ok ? nil : @"Не удалось открыть веб-сессию сайта");
                return;
            }
            if (r2.statusCode < 200 || r2.statusCode >= 300) {
                finish(NO, [NSString stringWithFormat:@"Ошибка сайта при входе (HTTP %ld)", (long)r2.statusCode]);
                return;
            }
            NSString *low = (b2 ?: @"").lowercaseString;
            if ([low containsString:@"2fa"] || [low containsString:@"код подтверждения"]) {
                s2.webLoginBlockedBy2FA = YES;
                finish(NO, @"Веб-сессия сайта требует 2FA; API вход активен");
                return;
            }
            finish(NO, @"Неверный логин или пароль для сайта");
        }];
    }];
}

- (void)logout {
    self.authEpoch += 1;
    [self.session getAllTasksWithCompletionHandler:^(NSArray<__kindof NSURLSessionTask *> *tasks) {
        for (NSURLSessionTask *t in tasks) [t cancel];
    }];
    self.webLoginRunning = NO;
    NSArray *webWaiters = [self.webLoginWaiters copy];
    [self.webLoginWaiters removeAllObjects];
    for (void (^w)(BOOL, NSString *) in webWaiters) w(NO, @"Выполнен выход из аккаунта");

    self.apiLoginRunning = NO;
    self.apiLoginKey = nil;
    NSArray *apiWaiters = [self.apiLoginWaiters copy];
    [self.apiLoginWaiters removeAllObjects];
    for (void (^w)(FHLoginResult *) in apiWaiters) {
        FHLoginResult *r = [FHLoginResult new];
        r.outcome = FHLoginOutcomeError;
        r.error = FHError(NSURLErrorCancelled, @"Выполнен выход из аккаунта");
        w(r);
    }

    self.regenerateTokenRunning = NO;
    NSArray *regenWaiters = [self.regenerateTokenWaiters copy];
    [self.regenerateTokenWaiters removeAllObjects];
    for (void (^w)(FHLoginResult *) in regenWaiters) {
        FHLoginResult *r = [FHLoginResult new];
        r.outcome = FHLoginOutcomeError;
        r.error = FHError(NSURLErrorCancelled, @"Выполнен выход из аккаунта");
        w(r);
    }

    NSArray *apiBatches = nil;
    NSArray *regionsBatches = nil;
    NSArray *previewBatches = nil;
    NSArray *bookingsBatches = nil;
    @synchronized (self) {
        apiBatches = [self.inFlightApiWaiters.allValues copy];
        [self.inFlightApiWaiters removeAllObjects];
        regionsBatches = [self.inFlightRegionsWaiters copy];
        self.inFlightRegionsWaiters = nil;
        previewBatches = [self.inFlightPreviewWaiters.allValues copy];
        [self.inFlightPreviewWaiters removeAllObjects];
        bookingsBatches = [self.inFlightMyBookingsWaiters.allValues copy];
        [self.inFlightMyBookingsWaiters removeAllObjects];
    }
    NSError *logoutErr = FHError(NSURLErrorCancelled, @"Выполнен выход из аккаунта");
    FHDeliverCompletion(^{
        for (NSArray *batch in apiBatches) {
            for (void (^cb)(NSDictionary *, NSDictionary *, NSInteger, BOOL, NSError *) in batch) {
                cb(nil, nil, 0, NO, logoutErr);
            }
        }
        for (void (^cb)(NSArray<FHRegion *> *, NSError *) in regionsBatches) {
            cb(@[], logoutErr);
        }
        for (NSArray *batch in previewBatches) {
            for (void (^cb)(BOOL, NSString *, NSError *) in batch) {
                cb(NO, nil, logoutErr);
            }
        }
        for (NSArray *batch in bookingsBatches) {
            for (void (^cb)(NSArray<FHPcBooking *> *, NSDictionary<NSNumber *, FHPc *> *, NSError *) in batch) {
                cb(nil, nil, logoutErr);
            }
        }
    });

    [self resetSessionClearingCredentials:YES clearPending2FA:YES];
    [[FHResponseCache shared] clearMemoryOnly];
    self.lastRateLimit = nil;
    FHDeliverCompletion(^{
        [[NSNotificationCenter defaultCenter] postNotificationName:FHAuthStateDidChangeNotification object:self];
    });
}

- (void)fetchMe:(void (^)(FHUser *, NSError *))completion {
    [self fetchMeWithForceRefresh:NO completion:completion];
}

- (void)fetchMeWithForceRefresh:(BOOL)forceRefresh completion:(void (^)(FHUser *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *cacheKey = (self.apiToken.length > 0) ? [self userCacheKey:@"me" epoch:epoch] : nil;
    if (!forceRefresh && cacheKey) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLMe persistToDisk:NO];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            FHUser *u = [FHUser fromDictionary:cached[@"user"]];
            if (u) {
                self.currentUser = u;
                self.lastBalance = [u formattedBalanceRub];
                [self rememberRegionId:u.region name:u.regionName];
                FHDeliverCompletion(^{ if (completion) completion(u, nil); });
                return;
            }
        }
    }
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"GET" path:@"/me" body:nil requiresAuth:YES endpoint:FHEndpointMe retryOn401:YES
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }
        FHUser *u = [FHUser fromDictionary:json[@"user"]];
        if (!u) { if (completion) completion(nil, FHError(500, @"Профиль пользователя не найден в ответе API")); return; }
        if (s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:json forKey:[s userCacheKey:@"me" epoch:epoch] persistToDisk:NO];
        }
        s.currentUser = u;
        s.lastBalance = [u formattedBalanceRub];
        [s rememberRegionId:u.region name:u.regionName];
        if (completion) completion(u, nil);
    }];
}

- (void)updateUserFields:(NSDictionary *)fields completion:(void (^)(FHUser *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    NSString *newPassword = [fields[@"password"] isKindOfClass:[NSString class]] ? fields[@"password"] : nil;
    [self apiMethod:@"PATCH" path:@"/update" body:fields ?: @{} requiresAuth:YES endpoint:FHEndpointUpdate retryOn401:YES
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { completion(nil, err); return; }
        FHUser *u = [FHUser fromDictionary:json[@"user"]];
        if (u) {
            s.currentUser = u;
            s.lastBalance = [u formattedBalanceRub];
            [s rememberRegionId:u.region name:u.regionName];
            [s invalidateMeCacheForEpoch:epoch];
        }
        if (newPassword.length) {
            NSString *ku = nil, *kp = nil;
            [FHKeychain loadUsername:&ku password:&kp];
            NSString *loginToSave = ku.length ? ku : u.login;
            if (loginToSave.length) {
                [FHKeychain saveUsername:loginToSave password:newPassword];
                [s clearCookies];
                s.webLoggedIn = NO;
                s.webLoginBlockedBy2FA = NO;
            }
        }
        completion(u, u ? nil : FHError(500, @"API не вернул обновлённый профиль"));
    }];
}

- (void)fetchNotifications:(void (^)(FHNotificationsSettings *, NSError *))completion {
    [self fetchNotificationsWithForceRefresh:NO completion:completion];
}

- (void)fetchNotificationsWithForceRefresh:(BOOL)forceRefresh
                                completion:(void (^)(FHNotificationsSettings *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *cacheKey = (self.apiToken.length > 0) ? [self userCacheKey:@"notifications" epoch:epoch] : nil;
    if (!forceRefresh && cacheKey) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLNotifications persistToDisk:NO];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            FHNotificationsSettings *n = [FHNotificationsSettings fromDictionary:cached[@"notifications"]];
            if (n) {
                self.notificationsSettings = n;
                FHDeliverCompletion(^{ if (completion) completion(n, nil); });
                return;
            }
        }
    }
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"GET" path:@"/notifications" body:nil requiresAuth:YES endpoint:FHEndpointNotifications retryOn401:YES
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }
        FHNotificationsSettings *n = [FHNotificationsSettings fromDictionary:json[@"notifications"]];
        if (!n) { if (completion) completion(nil, FHError(500, @"Настройки уведомлений не найдены в ответе API")); return; }
        if (s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:json forKey:[s userCacheKey:@"notifications" epoch:epoch] persistToDisk:NO];
        }
        s.notificationsSettings = n;
        if (completion) completion(n, nil);
    }];
}

- (void)updateNotificationsFields:(NSDictionary *)fields
                       completion:(void (^)(FHNotificationsSettings *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"PATCH" path:@"/notifications" body:fields ?: @{} requiresAuth:YES endpoint:FHEndpointUpdateNotifications retryOn401:YES
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { completion(nil, err); return; }
        FHNotificationsSettings *n = [FHNotificationsSettings fromDictionary:json[@"notifications"]];
        if (n) {
            s.notificationsSettings = n;
            [s invalidateNotificationsCacheForEpoch:epoch];
        }
        completion(n, n ? nil : FHError(500, @"API не вернул настройки уведомлений"));
    }];
}

- (void)fetchUserMessagesWithCompletion:(void (^)(NSArray<FHUserMessage *> * _Nullable messages, NSError * _Nullable error))completion {
    // Сервер очищает кеш при чтении /gamer/user/messages, поэтому не кешируем и не коалесим запрос.
    [self apiFullPath:[FHApiBasePath stringByAppendingString:@"/messages"]
               method:@"GET"
                query:nil
                 body:nil
             authMode:FHApiAuthRequired
             endpoint:FHEndpointUserMessages
           retryOn401:YES
        allowCoalesce:NO
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) {
            if (completion) completion(nil, err);
            return;
        }
        NSMutableArray<FHUserMessage *> *items = [NSMutableArray array];
        id rawMessages = json[@"messages"];
        if ([rawMessages isKindOfClass:[NSArray class]]) {
            for (id entry in (NSArray *)rawMessages) {
                FHUserMessage *m = [FHUserMessage fromDictionary:entry];
                if (m) [items addObject:m];
            }
        }
        if (completion) completion(items, nil);
    }];
}

- (void)regenerateApiTokenWithCompletion:(void (^)(FHLoginResult *))completion {
    if (completion) [self.regenerateTokenWaiters addObject:[completion copy]];
    if (self.regenerateTokenRunning) return;
    self.regenerateTokenRunning = YES;
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [self apiMethod:@"POST" path:@"/regenerate-api-token" body:nil requiresAuth:YES endpoint:FHEndpointRegenerateApiToken retryOn401:YES
         completion:^(NSDictionary *json, NSInteger status, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (s.authEpoch != epoch) return;
        s.regenerateTokenRunning = NO;
        FHLoginResult *res;
        if (err || !json) {
            res = [FHLoginResult new];
            res.outcome = FHLoginOutcomeError;
            res.error = err ?: FHError(status, @"Не удалось перевыпустить токен");
        } else {
            // Обновляем только Bearer-токен в Keychain, не трогая сохранённый пароль и cookie.
            res = [s parseLoginResponse:json username:nil password:nil syncWebSession:NO];
        }
        NSArray *waiters = [s.regenerateTokenWaiters copy];
        [s.regenerateTokenWaiters removeAllObjects];
        for (void (^w)(FHLoginResult *) in waiters) w(res);
    }];
}

- (void)fetchBalance:(void (^)(NSString *, NSError *))completion {
    [self fetchMe:^(FHUser *user, NSError *err) {
        if (err || !user) {
            completion(nil, err ?: FHError(0, @"Баланс не найден"));
            return;
        }
        completion([user formattedBalanceRub], nil);
    }];
}

+ (void)parsePaginationFromJSON:(NSDictionary *)json
                        headers:(nullable NSDictionary *)headers
                    defaultPage:(NSInteger)defaultPage
                 defaultPerPage:(NSInteger)defaultPerPage
                      itemCount:(NSUInteger)itemCount
                     totalCount:(NSInteger *)outTotalCount
                      pageCount:(NSInteger *)outPageCount
                    currentPage:(NSInteger *)outCurrentPage
                        perPage:(NSInteger *)outPerPage
                        hasMore:(BOOL *)outHasMore {
    NSInteger totalCount = -1;
    NSInteger pageCount = 0;
    NSInteger currentPage = MAX(defaultPage, 1);
    NSInteger perPage = MAX(defaultPerPage, 1);
    [FHParser parsePaginationHeaders:headers totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&perPage];
    NSDictionary *meta = [json[@"_meta"] isKindOfClass:[NSDictionary class]] ? json[@"_meta"] : nil;
    if (meta) {
        FHMetaInt(meta, @"totalCount", &totalCount);
        FHMetaInt(meta, @"pageCount", &pageCount);
        FHMetaInt(meta, @"currentPage", &currentPage);
        FHMetaInt(meta, @"perPage", &perPage);
    }
    NSDictionary *links = [json[@"_links"] isKindOfClass:[NSDictionary class]] ? json[@"_links"] : nil;
    BOOL hasNextLink = [links[@"next"] isKindOfClass:[NSDictionary class]] || ([links[@"next"] isKindOfClass:[NSString class]] && [links[@"next"] length] > 0);
    BOOL hasMore = hasNextLink || (pageCount > 0 ? currentPage < pageCount : (itemCount >= (NSUInteger)MAX(perPage, 1)));
    if (outTotalCount) *outTotalCount = totalCount;
    if (outPageCount) *outPageCount = pageCount;
    if (outCurrentPage) *outCurrentPage = currentPage;
    if (outPerPage) *outPerPage = perPage;
    if (outHasMore) *outHasMore = hasMore;
}

- (FHPcListPage *)parsePcListJSON:(NSDictionary *)json
                          headers:(nullable NSDictionary *)headers
                          reqPage:(NSInteger)reqPage
                       reqPerPage:(NSInteger)reqPerPage
                        fromCache:(BOOL)fromCache {
    FHPcListPage *result = [FHPcListPage new];
    NSMutableArray<FHPc *> *pcs = [NSMutableArray array];
    id rawItems = json[@"items"];
    if ([rawItems isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawItems) {
            FHPc *pc = [FHPc fromDictionary:item];
            if (!pc || pc.pcId <= 0) continue;
            if (!fromCache) {
                [self saveStaticCacheForPc:pc rawDict:([item isKindOfClass:[NSDictionary class]] ? (NSDictionary *)item : nil)];
            }
            [self enrichPcFromStaticCache:pc];
            [self rememberRegionId:pc.region name:pc.regionName];
            if (pc.games) {
                [self applyCachedLogosToGames:pc.games];
                @synchronized (self) {
                    self.pcGames[@(pc.pcId)] = pc.games;
                }
            }
            [pcs addObject:pc];
        }
    }
    result.items = pcs;

    NSInteger totalCount = -1, pageCount = 0, currentPage = reqPage, actualPerPage = reqPerPage;
    BOOL hasMore = NO;
    [FHClient parsePaginationFromJSON:json headers:headers defaultPage:reqPage defaultPerPage:reqPerPage itemCount:pcs.count
                           totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&actualPerPage hasMore:&hasMore];
    result.totalCount = totalCount;
    result.pageCount = pageCount;
    result.currentPage = currentPage;
    result.perPage = actualPerPage;
    result.hasMore = hasMore;
    return result;
}

- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
           search:(NSString *)search
         regionId:(NSNumber *)regionId
           gameId:(NSNumber *)gameId
      expandGames:(BOOL)expandGames
       completion:(void (^)(FHPcListPage *, NSError *))completion {
    [self fetchList:mode page:page perPage:24 search:search regionId:regionId gameId:gameId expandGames:expandGames forceRefresh:NO completion:completion];
}

- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
          perPage:(NSInteger)perPage
           search:(NSString *)search
         regionId:(NSNumber *)regionId
           gameId:(NSNumber *)gameId
      expandGames:(BOOL)expandGames
       completion:(void (^)(FHPcListPage *, NSError *))completion {
    [self fetchList:mode page:page perPage:perPage search:search regionId:regionId gameId:gameId expandGames:expandGames forceRefresh:NO completion:completion];
}

- (void)fetchList:(FHListMode)mode
             page:(NSInteger)page
          perPage:(NSInteger)perPage
           search:(NSString *)search
         regionId:(NSNumber *)regionId
           gameId:(NSNumber *)gameId
      expandGames:(BOOL)expandGames
     forceRefresh:(BOOL)forceRefresh
       completion:(void (^)(FHPcListPage *, NSError *))completion {
    NSInteger reqPage = MAX(page, 1);
    NSInteger reqPerPage = MAX(1, MIN(perPage, 100));
    NSMutableDictionary<NSString *, NSString *> *q = [@{
        @"mode": [@(mode) stringValue],
        @"page": [@(reqPage) stringValue],
        @"per-page": [@(reqPerPage) stringValue],
    } mutableCopy];
    if (search.length) q[@"name"] = search;
    if (regionId && regionId.integerValue > 0) q[@"region"] = [regionId stringValue];
    if (gameId && gameId.integerValue > 0) q[@"gameId"] = [gameId stringValue];
    if (expandGames) q[@"expand"] = @"games";

    NSUInteger epoch = self.authEpoch;
    BOOL isFav = (mode == FHListModeFavorites);
    if (isFav && self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *queryPart = FHCanonicalQueryString(q);
    NSString *cacheKey = isFav
        ? ((self.apiToken.length > 0) ? [self userCacheKey:[@"pc:" stringByAppendingString:queryPart] epoch:epoch] : nil)
        : [@"pc:" stringByAppendingString:queryPart];

    if (!forceRefresh && cacheKey) {
        id cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLPcList persistToDisk:NO];
        NSDictionary *cJson = nil, *cHeaders = nil;
        FHUnwrapCachedPayload(cached, &cJson, &cHeaders);
        if (cJson) {
            FHPcListPage *res = [self parsePcListJSON:cJson headers:cHeaders reqPage:reqPage reqPerPage:reqPerPage fromCache:YES];
            FHDeliverCompletion(^{ if (completion) completion(res, nil); });
            return;
        }
    }

    FHApiAuthMode authMode = isFav ? FHApiAuthRequired : FHApiAuthOptional;
    FHEndpoint endpoint = isFav ? FHEndpointFavoritePcs : FHEndpointPcs;
    __weak FHClient *weakSelf = self;
    [self apiFullPath:FHApiPcBasePath method:@"GET" query:q body:nil authMode:authMode endpoint:endpoint retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }

        NSString *saveKey = isFav
            ? ((s.authEpoch == epoch) ? [s userCacheKey:[@"pc:" stringByAppendingString:queryPart] epoch:epoch] : nil)
            : [@"pc:" stringByAppendingString:queryPart];
        if (saveKey) {
            [[FHResponseCache shared] setObject:@{@"json": json, @"headers": FHSubsetPaginationHeaders(headers)}
                                         forKey:saveKey
                                  persistToDisk:NO];
        }
        FHPcListPage *result = [s parsePcListJSON:json headers:headers reqPage:reqPage reqPerPage:reqPerPage fromCache:NO];
        if (completion) completion(result, nil);
    }];
}

- (void)fetchAllListPage:(NSInteger)page
                    mode:(FHListMode)mode
                  search:(nullable NSString *)search
                regionId:(nullable NSNumber *)regionId
                  gameId:(nullable NSNumber *)gameId
             expandGames:(BOOL)expandGames
                maxPages:(NSInteger)maxPages
            forceRefresh:(BOOL)forceRefresh
             accumulated:(NSMutableArray<FHPc *> *)acc
                 seenIds:(NSMutableSet<NSNumber *> *)seenIds
              completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error))completion {
    __weak FHClient *weakSelf = self;
    [self fetchList:mode page:page perPage:100 search:search regionId:regionId gameId:gameId expandGames:expandGames forceRefresh:forceRefresh
         completion:^(FHPcListPage * _Nullable pageResult, NSError * _Nullable error) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (error || !pageResult) {
            if (acc.count > 0 && error.code != 401) {
                completion([acc copy], (NSInteger)acc.count, nil);
            } else {
                completion(nil, -1, error);
            }
            return;
        }
        NSUInteger added = 0;
        for (FHPc *pc in pageResult.items) {
            if (![seenIds containsObject:@(pc.pcId)]) {
                [seenIds addObject:@(pc.pcId)];
                [acc addObject:pc];
                added++;
            }
        }
        NSInteger total = pageResult.totalCount >= 0 ? pageResult.totalCount : (NSInteger)acc.count;
        if (!pageResult.hasMore || page >= maxPages || pageResult.items.count == 0 || added == 0) {
            completion([acc copy], total, nil);
            return;
        }
        [s fetchAllListPage:page + 1 mode:mode search:search regionId:regionId gameId:gameId
                expandGames:expandGames maxPages:maxPages forceRefresh:forceRefresh accumulated:acc seenIds:seenIds completion:completion];
    }];
}

- (void)fetchAllList:(FHListMode)mode
              search:(NSString *)search
            regionId:(NSNumber *)regionId
              gameId:(NSNumber *)gameId
         expandGames:(BOOL)expandGames
            maxPages:(NSInteger)maxPages
          completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error))completion {
    [self fetchAllList:mode search:search regionId:regionId gameId:gameId expandGames:expandGames maxPages:maxPages forceRefresh:NO completion:completion];
}

- (void)fetchAllList:(FHListMode)mode
              search:(NSString *)search
            regionId:(NSNumber *)regionId
              gameId:(NSNumber *)gameId
         expandGames:(BOOL)expandGames
            maxPages:(NSInteger)maxPages
        forceRefresh:(BOOL)forceRefresh
          completion:(void (^)(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error))completion {
    NSInteger cap = MAX(1, MIN(maxPages, 20));
    [self fetchAllListPage:1 mode:mode search:search regionId:regionId gameId:gameId
               expandGames:expandGames maxPages:cap forceRefresh:forceRefresh accumulated:[NSMutableArray array] seenIds:[NSMutableSet set] completion:completion];
}

- (nullable FHPc *)buildPcViewFromJSON:(NSDictionary *)json
                              withAuth:(BOOL)usedAuth
                                  pcId:(NSInteger)pcId
                             fromCache:(BOOL)fromCache {
    FHPc *pc = [FHPc fromDictionary:json[@"pc"]];
    if (!pc) return nil;
    [pc applyViewResponse:json withAuth:usedAuth];
    if (!fromCache) {
        NSDictionary *rawPc = [json[@"pc"] isKindOfClass:[NSDictionary class]] ? json[@"pc"] : nil;
        [self saveStaticCacheForPc:pc rawDict:rawPc];
    }
    [self enrichPcFromStaticCache:pc];
    [self rememberRegionId:pc.region name:pc.regionName];
    if (pc.games) {
        [self applyCachedLogosToGames:pc.games];
        @synchronized (self) {
            self.pcGames[@(pcId)] = pc.games;
        }
    }
    return pc;
}

- (void)fetchPcView:(NSInteger)pcId
        expandGames:(BOOL)expandGames
         completion:(void (^)(FHPc *, NSError *))completion {
    [self fetchPcView:pcId expandGames:expandGames forceRefresh:NO completion:completion];
}

- (void)fetchPcView:(NSInteger)pcId
        expandGames:(BOOL)expandGames
       forceRefresh:(BOOL)forceRefresh
         completion:(void (^)(FHPc *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    BOOL hasToken = (self.apiToken.length > 0);
    if (!forceRefresh) {
        NSString *prefix = hasToken
            ? [self userCacheKey:[NSString stringWithFormat:@"pcView:%ld:", (long)pcId] epoch:epoch]
            : [NSString stringWithFormat:@"pcView:%ld:", (long)pcId];
        id cached = [[FHResponseCache shared] objectForKey:[prefix stringByAppendingString:@"eg=1"]
                                                       ttl:kFHCacheTTLPcView
                                             persistToDisk:NO];
        if (!cached && !expandGames) {
            cached = [[FHResponseCache shared] objectForKey:[prefix stringByAppendingString:@"eg=0"]
                                                          ttl:kFHCacheTTLPcView
                                                persistToDisk:NO];
        }
        if ([cached isKindOfClass:[NSDictionary class]] && [cached[@"json"] isKindOfClass:[NSDictionary class]]) {
            BOOL cAuth = FHJsonBool(cached[@"usedAuth"]);
            FHPc *pc = [self buildPcViewFromJSON:cached[@"json"] withAuth:cAuth pcId:pcId fromCache:YES];
            if (pc) {
                FHDeliverCompletion(^{ if (completion) completion(pc, nil); });
                return;
            }
        }
    }

    NSMutableDictionary<NSString *, NSString *> *q = [@{@"id": [@(pcId) stringValue]} mutableCopy];
    if (expandGames) q[@"expand"] = @"games";
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/view"] method:@"GET" query:q body:nil
             authMode:FHApiAuthOptional endpoint:FHEndpointPc retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }
        FHPc *pc = [s buildPcViewFromJSON:json withAuth:usedAuth pcId:pcId fromCache:NO];
        if (!pc) { if (completion) completion(nil, FHError(404, @"ПК не найден в ответе API")); return; }
        if (!usedAuth || s.authEpoch == epoch) {
            NSString *prefix = usedAuth
                ? [s userCacheKey:[NSString stringWithFormat:@"pcView:%ld:", (long)pcId] epoch:epoch]
                : [NSString stringWithFormat:@"pcView:%ld:", (long)pcId];
            NSString *key = [prefix stringByAppendingString:(expandGames ? @"eg=1" : @"eg=0")];
            [[FHResponseCache shared] setObject:@{@"json": json, @"usedAuth": @(usedAuth)}
                                         forKey:key
                                  persistToDisk:NO];
        }
        if (completion) completion(pc, nil);
    }];
}

- (void)fetchPc:(NSInteger)pcId completion:(void (^)(FHPc *, NSError *))completion {
    [self fetchPcView:pcId expandGames:NO completion:completion];
}

- (void)setFavoritePc:(NSInteger)pcId
               remove:(BOOL)remove
              comment:(NSString *)comment
           completion:(void (^)(FHFavoriteResult *, NSError *))completion {
    NSUInteger epoch = self.authEpoch;
    NSMutableDictionary *body = [@{
        @"id": @(pcId),
        @"remove": remove ? @YES : @NO,
    } mutableCopy];
    if (!remove && comment != nil) {
        body[@"comment"] = FHTruncateString(comment, 200);
    }
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/favorite"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointSetPcFavorite retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) { completion(nil, err); return; }
        FHFavoriteResult *res = [FHFavoriteResult fromDictionary:json];
        if (res) {
            [weakSelf invalidatePcListCacheForEpoch:epoch];
            [weakSelf invalidatePcViewCacheForPcId:pcId epoch:epoch];
        }
        completion(res, res ? nil : FHError(500, @"Некорректный ответ избранного"));
    }];
}

- (FHGameListPage *)parseGameListJSON:(NSDictionary *)json
                              headers:(nullable NSDictionary *)headers
                              reqPage:(NSInteger)reqPage
                           reqPerPage:(NSInteger)reqPerPage {
    FHGameListPage *result = [FHGameListPage new];
    NSMutableArray<FHGame *> *games = [NSMutableArray array];
    id rawItems = json[@"items"];
    if ([rawItems isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawItems) {
            FHGame *g = [FHGame fromDictionary:item];
            if (!g || g.gameId <= 0) continue;
            [games addObject:g];
        }
    }
    [self applyCachedLogosToGames:games];
    result.items = games;

    NSInteger totalCount = -1, pageCount = 0, currentPage = reqPage, perPageVal = reqPerPage;
    BOOL hasMore = NO;
    [FHClient parsePaginationFromJSON:json headers:headers defaultPage:reqPage defaultPerPage:reqPerPage itemCount:games.count
                           totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&perPageVal hasMore:&hasMore];
    result.totalCount = totalCount;
    result.pageCount = pageCount;
    result.currentPage = currentPage;
    result.perPage = perPageVal;
    result.hasMore = hasMore;
    return result;
}

- (void)fetchGamesWithMode:(NSInteger)mode
                      name:(nullable NSString *)name
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
                completion:(void (^)(FHGameListPage * _Nullable pageResult, NSError * _Nullable error))completion {
    [self fetchGamesWithMode:mode name:name page:page perPage:perPage forceRefresh:NO completion:completion];
}

- (void)fetchGamesWithMode:(NSInteger)mode
                      name:(nullable NSString *)name
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
              forceRefresh:(BOOL)forceRefresh
                completion:(void (^)(FHGameListPage * _Nullable pageResult, NSError * _Nullable error))completion {
    NSInteger reqPage = MAX(page, 1);
    NSInteger reqPerPage = MAX(1, MIN(100, perPage > 0 ? perPage : 24));
    NSMutableDictionary<NSString *, NSString *> *q = [@{
        @"mode": [@(mode) stringValue],
        @"page": [@(reqPage) stringValue],
        @"per-page": [@(reqPerPage) stringValue],
    } mutableCopy];
    NSString *trimmedName = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmedName.length > 0) q[@"name"] = trimmedName;

    NSUInteger epoch = self.authEpoch;
    BOOL isFav = (mode == FHGameListModeFavorites);
    if (isFav && self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    BOOL persist = !isFav;
    NSTimeInterval ttl = isFav ? kFHCacheTTLGameFavorites : kFHCacheTTLGameList;
    NSString *queryPart = FHCanonicalQueryString(q);
    NSString *cacheKey = isFav
        ? ((self.apiToken.length > 0) ? [self userCacheKey:[@"game:" stringByAppendingString:queryPart] epoch:epoch] : nil)
        : [@"game:" stringByAppendingString:queryPart];

    if (!forceRefresh && cacheKey) {
        id cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:ttl persistToDisk:persist];
        NSDictionary *cJson = nil, *cHeaders = nil;
        FHUnwrapCachedPayload(cached, &cJson, &cHeaders);
        if (cJson) {
            FHGameListPage *res = [self parseGameListJSON:cJson headers:cHeaders reqPage:reqPage reqPerPage:reqPerPage];
            FHDeliverCompletion(^{ if (completion) completion(res, nil); });
            return;
        }
    }

    FHApiAuthMode authMode = isFav ? FHApiAuthRequired : FHApiAuthOptional;
    __weak FHClient *weakSelf = self;
    [self apiFullPath:FHApiGameBasePath method:@"GET" query:q body:nil authMode:authMode endpoint:FHEndpointGames retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { if (completion) completion(nil, err); return; }

        if (s) {
            NSString *saveKey = isFav
                ? ((s.authEpoch == epoch) ? [s userCacheKey:[@"game:" stringByAppendingString:queryPart] epoch:epoch] : nil)
                : [@"game:" stringByAppendingString:queryPart];
            if (saveKey) {
                [[FHResponseCache shared] setObject:@{@"json": json, @"headers": FHSubsetPaginationHeaders(headers)}
                                             forKey:saveKey
                                      persistToDisk:persist];
            }
            FHGameListPage *result = [s parseGameListJSON:json headers:headers reqPage:reqPage reqPerPage:reqPerPage];
            if (completion) completion(result, nil);
        } else if (completion) {
            completion(nil, FHError(NSURLErrorCancelled, @"Отменено"));
        }
    }];
}

- (void)searchGamesQuery:(NSString *)query
                    page:(NSInteger)page
              completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion {
    [self searchGamesQuery:query page:page forceRefresh:NO completion:completion];
}

- (void)searchGamesQuery:(NSString *)query
                    page:(NSInteger)page
            forceRefresh:(BOOL)forceRefresh
              completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSMutableDictionary<NSString *, NSString *> *q = [@{@"q": trimmed} mutableCopy];
    if (page > 1) q[@"page"] = [@(page) stringValue];

    NSString *cacheKey = [@"game_search:" stringByAppendingString:FHCanonicalQueryString(q)];
    if (!forceRefresh) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLGameSearch persistToDisk:YES];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            NSMutableArray<FHGame *> *games = [NSMutableArray array];
            id rawItems = cached[@"items"];
            if ([rawItems isKindOfClass:[NSArray class]]) {
                for (id item in (NSArray *)rawItems) {
                    FHGame *g = [FHGame fromDictionary:item];
                    if (g && g.gameId > 0) [games addObject:g];
                }
            }
            [self applyCachedLogosToGames:games];
            NSDictionary *pag = [cached[@"pagination"] isKindOfClass:[NSDictionary class]] ? cached[@"pagination"] : nil;
            BOOL hasMore = FHJsonBool(pag[@"more"]);
            FHDeliverCompletion(^{ if (completion) completion(games, hasMore, nil); });
            return;
        }
    }

    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiGameBasePath stringByAppendingString:@"/search"] method:@"GET" query:q body:nil
             authMode:FHApiAuthOptional endpoint:FHEndpointGameSearch retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { if (completion) completion(nil, NO, err); return; }

        [[FHResponseCache shared] setObject:json forKey:cacheKey persistToDisk:YES];
        NSMutableArray<FHGame *> *games = [NSMutableArray array];
        id rawItems = json[@"items"];
        if ([rawItems isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rawItems) {
                FHGame *g = [FHGame fromDictionary:item];
                if (!g || g.gameId <= 0) continue;
                [games addObject:g];
            }
        }
        if (s) [s applyCachedLogosToGames:games];
        NSDictionary *pag = [json[@"pagination"] isKindOfClass:[NSDictionary class]] ? json[@"pagination"] : nil;
        BOOL hasMore = FHJsonBool(pag[@"more"]);
        if (completion) completion(games, hasMore, nil);
    }];
}

- (void)fetchGameView:(NSInteger)gameId
           completion:(void (^)(FHGame * _Nullable game, NSError * _Nullable error))completion {
    [self fetchGameView:gameId forceRefresh:NO completion:completion];
}

- (void)fetchGameView:(NSInteger)gameId
         forceRefresh:(BOOL)forceRefresh
           completion:(void (^)(FHGame * _Nullable game, NSError * _Nullable error))completion {
    NSString *cacheKey = [NSString stringWithFormat:@"game_view:%ld", (long)gameId];
    if (!forceRefresh && gameId > 0) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLGameView persistToDisk:YES];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            FHGame *game = [FHGame fromDictionary:cached[@"game"]];
            if (game) {
                [self applyCachedLogosToGames:@[game]];
                FHDeliverCompletion(^{ if (completion) completion(game, nil); });
                return;
            }
        }
    }
    NSDictionary<NSString *, NSString *> *q = @{@"id": [@(gameId) stringValue]};
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiGameBasePath stringByAppendingString:@"/view"] method:@"GET" query:q body:nil
             authMode:FHApiAuthOptional endpoint:FHEndpointGame retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { if (completion) completion(nil, err); return; }
        FHGame *game = [FHGame fromDictionary:json[@"game"]];
        if (!game) { if (completion) completion(nil, FHError(404, @"Игра не найдена в ответе API")); return; }
        if (gameId > 0) {
            [[FHResponseCache shared] setObject:json forKey:cacheKey persistToDisk:YES];
        }
        if (s) [s applyCachedLogosToGames:@[game]];
        if (completion) completion(game, nil);
    }];
}

- (void)setFavoriteGame:(NSInteger)gameId
                 remove:(BOOL)remove
                 isWant:(BOOL)isWant
                comment:(nullable NSString *)comment
             completion:(void (^)(FHFavoriteResult * _Nullable result, NSError * _Nullable error))completion {
    NSUInteger epoch = self.authEpoch;
    NSMutableDictionary *body = [@{
        @"id": @(gameId),
        @"remove": remove ? @YES : @NO,
    } mutableCopy];
    if (!remove) {
        body[@"is_want"] = isWant ? @YES : @NO;
        if (comment != nil) {
            body[@"comment"] = FHTruncateString(comment, 200);
        }
    }
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiGameBasePath stringByAppendingString:@"/favorite"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointSetGameFavorite retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) {
            if (completion) completion(nil, err);
            return;
        }
        FHFavoriteResult *res = [FHFavoriteResult fromDictionary:json];
        if (res) {
            [weakSelf invalidateGameCacheForGameId:gameId epoch:epoch];
        }
        if (completion) completion(res, res ? nil : FHError(500, @"Некорректный ответ избранного"));
    }];
}

- (void)searchGames:(nullable NSString *)query
               page:(NSInteger)page
         completion:(void (^)(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error))completion {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (trimmed.length >= 2) {
        [self searchGamesQuery:trimmed page:page completion:completion];
        return;
    }
    [self fetchGamesWithMode:FHGameListModeAll
                        name:(trimmed.length ? trimmed : nil)
                        page:page
                     perPage:24
                  completion:^(FHGameListPage *pageResult, NSError *error) {
        completion(pageResult.items, pageResult.hasMore, error);
    }];
}

- (void)applyExistingStartContextToSession:(nullable FHSession *)ses {
    if (!ses || ses.sessionId <= 0) return;
    @synchronized (self) {
        FHSessionStartContext *ctx = self.sessionStartContextById[@(ses.sessionId)];
        if (!ctx) return;
        ses.bonusMinutesAtStart = ctx.bonusMinutesAtStart;
        if (ses.priceKopecks <= 0 && ctx.priceKopecks > 0) ses.priceKopecks = ctx.priceKopecks;
        if (ses.priceInsecureKopecks == nil && ctx.priceInsecureKopecks != nil) ses.priceInsecureKopecks = ctx.priceInsecureKopecks;
    }
}

- (void)recordAndApplyStartContextForSession:(nullable FHSession *)ses pc:(nullable FHPc *)pc fallbackPcId:(NSInteger)fallbackPcId {
    if (!ses || ses.sessionId <= 0) return;
    NSInteger resolvedPcId = ses.pcId > 0 ? ses.pcId : (pc.pcId > 0 ? pc.pcId : fallbackPcId);
    @synchronized (self) {
        FHSessionStartContext *ctx = self.sessionStartContextById[@(ses.sessionId)];
        FHPendingBookingContext *pending = (resolvedPcId > 0) ? self.pendingBookingByPc[@(resolvedPcId)] : nil;
        BOOL pendingFresh = (pending != nil && [[NSDate date] timeIntervalSinceDate:pending.createdAt] <= 20.0 * 60.0);

        if (ses.useBonus && (ctx != nil || pendingFresh)) {
            if (!ctx) {
                ctx = [FHSessionStartContext new];
                ctx.bonusMinutesAtStart = pending.bonusMinutesAtStart;
                ctx.localStartDate = [NSDate date];
                ctx.priceKopecks = pending.priceKopecks;
                ctx.priceInsecureKopecks = pending.priceInsecureKopecks;
                self.sessionStartContextById[@(ses.sessionId)] = ctx;
            }
            if (pc && pc.priceKopecks > 0) ctx.priceKopecks = pc.priceKopecks;
            else if (ctx.priceKopecks <= 0 && ses.priceKopecks > 0) ctx.priceKopecks = ses.priceKopecks;

            if (pc && pc.priceInsecureKopecks != nil) ctx.priceInsecureKopecks = pc.priceInsecureKopecks;
            else if (ctx.priceInsecureKopecks == nil && ses.priceInsecureKopecks != nil) ctx.priceInsecureKopecks = ses.priceInsecureKopecks;

            ses.bonusMinutesAtStart = ctx.bonusMinutesAtStart;
            if (ses.priceKopecks <= 0 && ctx.priceKopecks > 0) ses.priceKopecks = ctx.priceKopecks;
            if (ses.priceInsecureKopecks == nil && ctx.priceInsecureKopecks != nil) ses.priceInsecureKopecks = ctx.priceInsecureKopecks;
        } else if (ctx != nil) {
            ses.bonusMinutesAtStart = ctx.bonusMinutesAtStart;
            if (ses.priceKopecks <= 0 && ctx.priceKopecks > 0) ses.priceKopecks = ctx.priceKopecks;
            if (ses.priceInsecureKopecks == nil && ctx.priceInsecureKopecks != nil) ses.priceInsecureKopecks = ctx.priceInsecureKopecks;
        }

        if (pending && resolvedPcId > 0) {
            [self.pendingBookingByPc removeObjectForKey:@(resolvedPcId)];
        }
    }
}

- (NSString *)deviceId {
    return [FHKeychain loadOrCreateDeviceId];
}

- (void)rememberMicrophoneURL:(nullable NSString *)url forPc:(NSInteger)pcId sessionId:(NSInteger)sessionId {
    NSString *trimmed = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return;
    // Ссылка fogmic:// содержит учётные данные, маскируем её в журнале диагностики.
    [FHDiagLog addSecret:trimmed];
    @synchronized (self) {
        if (pcId > 0) self.microphoneByPc[@(pcId)] = trimmed;
        if (sessionId > 0) self.microphoneBySession[@(sessionId)] = trimmed;
    }
}

- (nullable NSString *)cachedMicrophoneURLForPc:(NSInteger)pcId {
    if (pcId <= 0) return nil;
    @synchronized (self) {
        return self.microphoneByPc[@(pcId)];
    }
}

- (nullable NSString *)cachedMicrophoneURLForSession:(NSInteger)sessionId {
    if (sessionId <= 0) return nil;
    @synchronized (self) {
        return self.microphoneBySession[@(sessionId)];
    }
}

- (void)fetchPlayInfoForPc:(NSInteger)pcId
                    gameId:(NSNumber *)gameId
                    resume:(BOOL)resume
                completion:(void (^)(FHPlayInfo *, NSError *))completion {
    NSMutableDictionary<NSString *, NSString *> *q = [@{
        @"id": [@(pcId) stringValue],
        @"resume": resume ? @"1" : @"0",
    } mutableCopy];
    NSString *devId = [self deviceId];
    if (devId.length > 0) q[@"deviceId"] = devId;
    if (gameId && gameId.integerValue > 0) q[@"gameId"] = [gameId stringValue];
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/play"] method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointPlayInfo retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { completion(nil, err); return; }
        FHPlayInfo *info = [FHPlayInfo fromDictionary:json];
        if (!info) { completion(nil, FHError(500, @"Некорректный ответ параметров запуска")); return; }
        if (pcId > 0) {
            @synchronized (s) {
                FHCachedPlayInfoEntry *entry = [FHCachedPlayInfoEntry new];
                entry.info = info;
                entry.fetchedAt = [NSDate date];
                s.playInfoByPc[@(pcId)] = entry;
            }
        }
        if (FHHasNumericValue(json[@"balance"])) s.lastBalance = [FHUser formatBalanceKopecks:info.balanceKopecks];
        if (info.pc) [s rememberRegionId:info.pc.region name:info.pc.regionName];
        if (info.urlMoonlight.length > 0) [s rememberMoonlightAddress:info.urlMoonlight forPc:pcId];
        [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"GET /gamer/pc/play?id=%ld&resume=%@: resume=%@, requires_pin=%@, price=%lld, balance=%@, bonus_minutes=%ld, allow_insecure=%@, insecure=%@, url_moonlight=%@",
                                              (long)pcId, resume ? @"1" : @"0",
                                              info.resume ? @"true" : @"false",
                                              info.requiresPin ? @"true" : @"false",
                                              info.priceKopecks,
                                              FHHasNumericValue(json[@"balance"]) ? @"есть" : @"нет",
                                              (long)info.bonusMinutes,
                                              info.allowInsecure ? @"true" : @"false",
                                              info.insecure ? @"true" : @"false",
                                              info.urlMoonlight.length > 0 ? @"есть" : @"нет"]];
        completion(info, nil);
    }];
}

- (void)playPc:(NSInteger)pcId
        gameId:(NSNumber *)gameId
        resume:(BOOL)resume
           pin:(NSString *)pin
      useBonus:(BOOL)useBonus
      insecure:(BOOL)insecure
    completion:(void (^)(FHPlaySuccess *, NSInteger, NSError *))completion {
    NSString *trimmedPin = [pin stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (trimmedPin.length > 0) [FHDiagLog addSecret:trimmedPin];

    FHPendingBookingContext *createdPending = nil;
    if (pcId > 0) {
        @synchronized (self) {
            if (useBonus) {
                FHCachedPlayInfoEntry *entry = self.playInfoByPc[@(pcId)];
                if (entry && [[NSDate date] timeIntervalSinceDate:entry.fetchedAt] <= 20.0 * 60.0) {
                    createdPending = [FHPendingBookingContext new];
                    createdPending.bonusMinutesAtStart = entry.info.bonusMinutes;
                    createdPending.priceKopecks = entry.info.priceKopecks > 0 ? entry.info.priceKopecks : entry.info.pc.priceKopecks;
                    createdPending.priceInsecureKopecks = entry.info.pc.priceInsecureKopecks;
                    createdPending.createdAt = [NSDate date];
                    self.pendingBookingByPc[@(pcId)] = createdPending;
                } else {
                    [self.pendingBookingByPc removeObjectForKey:@(pcId)];
                }
            } else {
                [self.pendingBookingByPc removeObjectForKey:@(pcId)];
            }
        }
    }

    NSMutableDictionary *body = [@{
        @"id": @(pcId),
        @"resume": resume ? @YES : @NO,
        @"use_bonus": useBonus ? @YES : @NO,
        @"insecure": insecure ? @YES : @NO,
    } mutableCopy];
    NSString *devId = [self deviceId];
    if (devId.length > 0) body[@"deviceId"] = devId;
    if (gameId && gameId.integerValue > 0) body[@"gameId"] = @(gameId.integerValue);
    if (!resume && trimmedPin.length > 0) body[@"pin"] = trimmedPin;

    [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"POST /gamer/pc/play id=%ld resume=%@ pin=%@ use_bonus=%@ insecure=%@",
                                          (long)pcId, resume ? @"true" : @"false",
                                          (!resume && trimmedPin.length) ? [NSString stringWithFormat:@"<%lu симв.>", (unsigned long)trimmedPin.length] : @"нет",
                                          useBonus ? @"true" : @"false", insecure ? @"true" : @"false"]];

    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/play"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointPlay retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) {
            if (createdPending && status >= 400 && status < 500) {
                @synchronized (s) {
                    if (s.pendingBookingByPc[@(pcId)] == createdPending) {
                        [s.pendingBookingByPc removeObjectForKey:@(pcId)];
                    }
                }
            }
            [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"POST /gamer/pc/play ошибка HTTP %ld: %@", (long)status, err.localizedDescription ?: @"?"]];
            completion(nil, status, err);
            return;
        }
        FHPlaySuccess *ps = [FHPlaySuccess fromDictionary:json];
        if (!ps) {
            completion(nil, status, FHError(500, @"API вернул некорректный ответ запуска сессии"));
            return;
        }
        if (ps.pc) [s rememberRegionId:ps.pc.region name:ps.pc.regionName];
        if (ps.urlMicrophone.length > 0) {
            [s rememberMicrophoneURL:ps.urlMicrophone forPc:(ps.pc.pcId > 0 ? ps.pc.pcId : pcId) sessionId:ps.session.sessionId];
        }
        if (ps.session.sessionId > 0) {
            [s recordAndApplyStartContextForSession:ps.session pc:ps.pc fallbackPcId:pcId];
        }
        [s invalidatePcListCacheForEpoch:epoch];
        [s invalidatePcViewCacheForPcId:0 epoch:epoch];
        [s invalidateSessionsCacheForEpoch:epoch];
        [s invalidateMeCacheForEpoch:epoch];
        [s invalidateMyBookingsCacheForEpoch:epoch];
        [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"POST /gamer/pc/play успех: session=%ld, with_resume=%@, date_start=%@",
                                              (long)ps.session.sessionId, ps.withResume ? @"true" : @"false", ps.session.dateStart ?: @"-"]];
        completion(ps, status, nil);
    }];
}

- (void)fetchPlaySuccessForPc:(NSInteger)pcId
                   withResume:(BOOL)withResume
                   completion:(void (^)(FHPlaySuccess *, NSInteger, NSError *))completion {
    NSDictionary<NSString *, NSString *> *q = @{
        @"id": [@(pcId) stringValue],
        @"withResume": withResume ? @"1" : @"0",
    };
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/play-success"] method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointPlaySuccess retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        if (err || !json) { completion(nil, status, err); return; }
        FHPlaySuccess *ps = [FHPlaySuccess fromDictionary:json];
        if (ps.pc) [s rememberRegionId:ps.pc.region name:ps.pc.regionName];
        if (ps.urlMicrophone.length > 0) {
            [s rememberMicrophoneURL:ps.urlMicrophone forPc:(ps.pc.pcId > 0 ? ps.pc.pcId : pcId) sessionId:ps.session.sessionId];
        }
        if (ps.session.sessionId > 0) {
            [s recordAndApplyStartContextForSession:ps.session pc:ps.pc fallbackPcId:pcId];
        }
        completion(ps, status, ps ? nil : FHError(500, @"Некорректный ответ play-success"));
    }];
}

- (void)fetchRegionsWithCompletion:(void (^)(NSArray<FHRegion *> *, NSError *))completion {
    [self fetchRegionsWithForceRefresh:NO completion:completion];
}

- (void)fetchRegionsWithForceRefresh:(BOOL)forceRefresh completion:(void (^)(NSArray<FHRegion *> *, NSError *))completion {
    if (!forceRefresh) {
        if (self.siteRegions.count > 0) {
            [self rebuildRegions];
            FHDeliverCompletion(^{ if (completion) completion(self.regions, nil); });
            return;
        }
        NSArray *cached = [[FHResponseCache shared] objectForKey:@"regions" ttl:kFHCacheTTLRegions persistToDisk:YES];
        if ([cached isKindOfClass:[NSArray class]] && cached.count > 0) {
            NSMutableArray<FHRegion *> *regs = [NSMutableArray arrayWithCapacity:cached.count];
            for (id item in cached) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                NSInteger rid = [item[@"id"] integerValue];
                NSString *rname = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : @"";
                if (rid > 0 && rname.length > 0) {
                    [regs addObject:[FHRegion regionWithId:rid name:rname]];
                }
            }
            if (regs.count > 0) {
                self.siteRegions = regs;
                [self rebuildRegions];
                FHDeliverCompletion(^{ if (completion) completion(self.regions, nil); });
                return;
            }
        }
    }

    NSMutableArray *batch = nil;
    BOOL joinedExisting = NO;
    void (^cbCopy)(NSArray<FHRegion *> *, NSError *) = [completion copy];
    @synchronized (self) {
        if (self.inFlightRegionsWaiters != nil) {
            if (cbCopy) [self.inFlightRegionsWaiters addObject:cbCopy];
            joinedExisting = YES;
        } else {
            batch = [NSMutableArray array];
            if (cbCopy) [batch addObject:cbCopy];
            self.inFlightRegionsWaiters = batch;
        }
    }
    if (joinedExisting) return;

    __weak FHClient *weakSelf = self;
    // В GET /gamer/pc приходят только регионы текущих онлайн-ПК, поэтому полный список берём из /pc/list.
    [self getPath:@"/pc/list" query:@{@"mode": @"0", @"page": @"1", @"per-page": @"24"} completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        NSError *outErr = nil;
        if (err || !resp || resp.statusCode < 200 || resp.statusCode >= 300) {
            [s rebuildRegions];
            outErr = err ?: (resp ? [FHClient htmlHttpError:resp body:body] : FHError(0, @"Нет ответа"));
        } else {
            NSArray<FHRegion *> *regs = [FHParser parseRegions:body];
            if (regs.count) {
                s.siteRegions = [regs mutableCopy];
                NSMutableArray<NSDictionary *> *serialized = [NSMutableArray arrayWithCapacity:regs.count];
                for (FHRegion *r in regs) {
                    [serialized addObject:@{@"id": @(r.regionId), @"name": r.name ?: @""}];
                }
                [[FHResponseCache shared] setObject:serialized forKey:@"regions" persistToDisk:YES];
            }
            [s rebuildRegions];
        }
        NSArray *waiters = nil;
        @synchronized (s) {
            if (s.inFlightRegionsWaiters == batch) {
                waiters = [batch copy];
                s.inFlightRegionsWaiters = nil;
            }
        }
        NSArray<FHRegion *> *resRegions = s.regions ?: @[];
        for (void (^cb)(NSArray<FHRegion *> *, NSError *) in waiters) {
            cb(resRegions, outErr);
        }
    }];
}

- (void)fetchPreviewExtras:(NSInteger)pcId
                completion:(void (^)(BOOL playStation, NSString * _Nullable moonlightAddress, NSError * _Nullable error))completion {
    [self fetchPreviewExtras:pcId forceRefresh:NO completion:completion];
}

- (void)fetchPreviewExtras:(NSInteger)pcId
              forceRefresh:(BOOL)forceRefresh
                completion:(void (^)(BOOL playStation, NSString * _Nullable moonlightAddress, NSError * _Nullable error))completion {
    if (pcId <= 0) {
        FHDeliverCompletion(^{ if (completion) completion(NO, nil, FHError(400, @"Не указан компьютер")); });
        return;
    }
    NSString *cacheKey = [NSString stringWithFormat:@"pc_preview:%ld", (long)pcId];
    if (!forceRefresh) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLPcPreviewAddress persistToDisk:YES];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            BOOL ps5 = FHJsonBool(cached[@"ps"]);
            NSString *rawAddr = [cached[@"addr"] isKindOfClass:[NSString class]] ? cached[@"addr"] : nil;
            NSString *addr = rawAddr.length > 0 ? rawAddr : nil;
            if (addr) {
                @synchronized (self) {
                    self.previewMoonlight[@(pcId)] = addr;
                }
            }
            FHDeliverCompletion(^{ if (completion) completion(ps5, addr, nil); });
            return;
        }
    }

    NSNumber *keyNum = @(pcId);
    NSMutableArray *batch = nil;
    BOOL joinedExisting = NO;
    void (^cbCopy)(BOOL, NSString *, NSError *) = [completion copy];
    @synchronized (self) {
        NSMutableArray *existing = self.inFlightPreviewWaiters[keyNum];
        if (existing) {
            if (cbCopy) [existing addObject:cbCopy];
            joinedExisting = YES;
        } else {
            batch = [NSMutableArray array];
            if (cbCopy) [batch addObject:cbCopy];
            self.inFlightPreviewWaiters[keyNum] = batch;
        }
    }
    if (joinedExisting) return;

    __weak FHClient *weakSelf = self;
    // Из /pc/preview берём флаг PS5 (его нет в API) и адрес measureAverage для TCP-пинга и резерва при пустом url_moonlight.
    [self getPath:@"/pc/preview" query:@{@"id": [@(pcId) stringValue]} completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        BOOL ps5 = NO;
        NSString *addr = nil;
        NSError *outErr = nil;
        if (err || !resp || resp.statusCode < 200 || resp.statusCode >= 300) {
            outErr = err ?: (resp ? [FHClient htmlHttpError:resp body:body] : FHError(0, @"Нет ответа"));
        } else {
            ps5 = [FHParser hasPlayStation:body];
            addr = [FHParser moonlightAddressFromPreview:body];
            if (addr) {
                @synchronized (s) {
                    s.previewMoonlight[@(pcId)] = addr;
                }
            }
            [[FHResponseCache shared] setObject:@{
                @"ps": @(ps5),
                @"addr": addr ?: @"",
                @"ts": @([[NSDate date] timeIntervalSince1970]),
            } forKey:cacheKey persistToDisk:YES];
            [[FHResponseCache shared] setObject:@{@"ps": @(ps5)}
                                         forKey:[NSString stringWithFormat:@"pc_preview_ps:%ld", (long)pcId]
                                  persistToDisk:YES];
        }
        NSArray *waiters = nil;
        @synchronized (s) {
            if (s.inFlightPreviewWaiters[keyNum] == batch) {
                waiters = [batch copy];
                [s.inFlightPreviewWaiters removeObjectForKey:keyNum];
            }
        }
        for (void (^cb)(BOOL, NSString *, NSError *) in waiters) {
            cb(ps5, addr, outErr);
        }
    }];
}

- (void)rememberMoonlightAddress:(nullable NSString *)address forPc:(NSInteger)pcId {
    if (pcId <= 0 || address.length == 0) return;
    NSString *clean = [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([[clean lowercaseString] hasPrefix:@"foghub://"]) {
        clean = [clean substringFromIndex:@"foghub://".length];
    }
    if (clean.length > 0) {
        @synchronized (self) {
            self.moonlight[@(pcId)] = clean;
        }
    }
}

- (void)fetchMoonlightAddress:(NSInteger)pcId completion:(void (^)(NSString *, NSError *))completion {
    __weak FHClient *weakSelf = self;
    // Открываем GET /pc/play?resume=0 без отправки формы: это резерв только для чтения адреса при пустых url_moonlight и /pc/preview.
    [self authGetPath:@"/pc/play" query:@{@"id": [@(pcId) stringValue], @"resume": @"0"}
           completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, err); return; }
        NSString *addr = [FHParser moonlightURL:body ?: @""];
        if (addr.length == 0) {
            completion(nil, FHError(409, @"Адрес Moonlight не найден на странице ПК"));
            return;
        }
        FHClient *s = weakSelf;
        [s rememberMoonlightAddress:addr forPc:pcId];
        completion([s cachedMoonlightAddress:pcId] ?: addr, nil);
    }];
}

- (void)resolveMoonlightAddressForPc:(NSInteger)pcId completion:(void (^)(NSString *, NSError *))completion {
    NSString *known = [self bestMoonlightAddress:pcId];
    if (known.length) {
        FHDeliverCompletion(^{ completion(known, nil); });
        return;
    }
    __weak FHClient *weakSelf = self;
    [self fetchPreviewExtras:pcId completion:^(BOOL ps5, NSString *addr, NSError *err) {
        FHClient *s = weakSelf; if (!s) return;
        NSString *best = [s bestMoonlightAddress:pcId] ?: addr;
        if (best.length) {
            completion(best, nil);
            return;
        }
        if (s.hasStoredAuth && !s.webLoginBlockedBy2FA) {
            [s fetchMoonlightAddress:pcId completion:completion];
            return;
        }
        completion(nil, err ?: FHError(404, @"Не удалось определить адрес Moonlight для ПК"));
    }];
}

- (NSString *)cachedMoonlightAddress:(NSInteger)pcId {
    @synchronized (self) { return self.moonlight[@(pcId)]; }
}
- (NSString *)previewMoonlightAddress:(NSInteger)pcId {
    @synchronized (self) { return self.previewMoonlight[@(pcId)]; }
}

- (NSString *)bestMoonlightAddress:(NSInteger)pcId {
    @synchronized (self) {
        NSString *a = self.moonlight[@(pcId)];
        if (a.length) {
            NSRange r = [a rangeOfString:@"://"];
            return r.location == NSNotFound ? a : [a substringFromIndex:NSMaxRange(r)];
        }
        return self.previewMoonlight[@(pcId)];
    }
}

- (NSArray<FHGame *> *)cachedGamesForPc:(NSInteger)pcId {
    @synchronized (self) { return self.pcGames[@(pcId)]; }
}
- (NSString *)cachedLogoForGameId:(NSInteger)gameId {
    @synchronized (self) { return self.gameLogosById[@(gameId)]; }
}

- (nullable FHPlayInfo *)cachedPlayInfoForPc:(NSInteger)pcId {
    if (pcId <= 0) return nil;
    @synchronized (self) {
        return self.playInfoByPc[@(pcId)].info;
    }
}

- (BOOL)cachedStartContextForSessionId:(NSInteger)sessionId
                          bonusMinutes:(nullable NSInteger *)outBonusMinutes
                             startDate:(NSDate * _Nullable * _Nullable)outStartDate
                          priceKopecks:(nullable int64_t *)outPrice
                  priceInsecureKopecks:(NSNumber * _Nullable * _Nullable)outInsecurePrice {
    if (sessionId <= 0) return NO;
    @synchronized (self) {
        FHSessionStartContext *ctx = self.sessionStartContextById[@(sessionId)];
        if (!ctx) return NO;
        if (outBonusMinutes) *outBonusMinutes = ctx.bonusMinutesAtStart;
        if (outStartDate) *outStartDate = ctx.localStartDate;
        if (outPrice) *outPrice = ctx.priceKopecks;
        if (outInsecurePrice) *outInsecurePrice = ctx.priceInsecureKopecks;
        return YES;
    }
}

- (FHSessionListPage *)parseSessionListJSON:(NSDictionary *)json
                                    headers:(nullable NSDictionary *)headers
                                    reqPage:(NSInteger)reqPage
                                 reqPerPage:(NSInteger)reqPerPage {
    FHSessionListPage *result = [FHSessionListPage new];
    NSMutableArray<FHSession *> *sessions = [NSMutableArray array];
    id rawItems = json[@"items"];
    if ([rawItems isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawItems) {
            FHSession *ses = [FHSession fromDictionary:item];
            if (!ses || ses.sessionId <= 0) continue;
            [self applyExistingStartContextToSession:ses];
            [sessions addObject:ses];
        }
    }
    result.items = sessions;

    NSInteger totalCount = -1, pageCount = 0, currentPage = reqPage, perPageVal = reqPerPage;
    BOOL hasMore = NO;
    [FHClient parsePaginationFromJSON:json headers:headers defaultPage:reqPage defaultPerPage:reqPerPage itemCount:sessions.count
                           totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&perPageVal hasMore:&hasMore];
    result.totalCount = totalCount;
    result.pageCount = pageCount;
    result.currentPage = currentPage;
    result.perPage = perPageVal;
    result.hasMore = hasMore;
    return result;
}

- (void)fetchSessionsWithStatus:(nullable NSNumber *)status
                           pcId:(nullable NSNumber *)pcId
                         gameId:(nullable NSNumber *)gameId
                      dateStart:(nullable NSString *)dateStart
                        dateEnd:(nullable NSString *)dateEnd
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   expandReview:(BOOL)expandReview
                     completion:(void (^)(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error))completion {
    [self fetchSessionsWithStatus:status pcId:pcId gameId:gameId dateStart:dateStart dateEnd:dateEnd page:page perPage:perPage expandReview:expandReview forceRefresh:NO completion:completion];
}

- (void)fetchSessionsWithStatus:(nullable NSNumber *)status
                           pcId:(nullable NSNumber *)pcId
                         gameId:(nullable NSNumber *)gameId
                      dateStart:(nullable NSString *)dateStart
                        dateEnd:(nullable NSString *)dateEnd
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   expandReview:(BOOL)expandReview
                   forceRefresh:(BOOL)forceRefresh
                     completion:(void (^)(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error))completion {
    NSInteger reqPage = MAX(page, 1);
    NSInteger reqPerPage = MAX(1, MIN(100, perPage > 0 ? perPage : 24));
    NSMutableDictionary<NSString *, NSString *> *q = [@{
        @"page": [@(reqPage) stringValue],
        @"per-page": [@(reqPerPage) stringValue],
    } mutableCopy];
    if (status) q[@"status"] = [@(status.integerValue) stringValue];
    if (pcId && pcId.integerValue > 0) q[@"pc_id"] = [pcId stringValue];
    if (gameId && gameId.integerValue > 0) q[@"game_id"] = [gameId stringValue];
    if (dateStart.length > 0) q[@"date_start"] = dateStart;
    if (dateEnd.length > 0) q[@"date_end"] = dateEnd;
    if (expandReview) q[@"expand"] = @"review";

    BOOL cacheable = (status == nil || status.integerValue == 2);
    NSUInteger epoch = self.authEpoch;
    if (cacheable && self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *queryPart = FHCanonicalQueryString(q);
    NSString *cacheKey = (cacheable && self.apiToken.length > 0)
        ? [self userCacheKey:[@"sessions:" stringByAppendingString:queryPart] epoch:epoch]
        : nil;

    if (cacheable && !forceRefresh && cacheKey) {
        id cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLSessions persistToDisk:NO];
        NSDictionary *cJson = nil, *cHeaders = nil;
        FHUnwrapCachedPayload(cached, &cJson, &cHeaders);
        if (cJson) {
            FHSessionListPage *res = [self parseSessionListJSON:cJson headers:cHeaders reqPage:reqPage reqPerPage:reqPerPage];
            FHDeliverCompletion(^{ if (completion) completion(res, nil); });
            return;
        }
    }

    __weak FHClient *weakSelf = self;
    [self apiFullPath:FHApiSessionBasePath method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointSessions retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger statusCode, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }
        if (cacheable && s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:@{@"json": json, @"headers": FHSubsetPaginationHeaders(headers)}
                                         forKey:[s userCacheKey:[@"sessions:" stringByAppendingString:queryPart] epoch:epoch]
                                  persistToDisk:NO];
        }
        FHSessionListPage *result = [s parseSessionListJSON:json headers:headers reqPage:reqPage reqPerPage:reqPerPage];
        if (completion) completion(result, nil);
    }];
}

- (void)fetchSessionView:(NSInteger)sessionId
            expandReview:(BOOL)expandReview
              completion:(void (^)(FHSession * _Nullable session, NSError * _Nullable error))completion {
    NSMutableDictionary<NSString *, NSString *> *q = [@{@"id": [@(sessionId) stringValue]} mutableCopy];
    if (expandReview) q[@"expand"] = @"review";
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiSessionBasePath stringByAppendingString:@"/view"] method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointSession retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger statusCode, BOOL usedAuth, NSError *err) {
        if (err || !json) { completion(nil, err); return; }
        FHSession *ses = [FHSession fromDictionary:json[@"session"]];
        if (ses) [weakSelf applyExistingStartContextToSession:ses];
        completion(ses, ses ? nil : FHError(404, @"Сессия не найдена в ответе API"));
    }];
}

- (void)closeSessionWithResult:(NSInteger)sessionId
                    completion:(void (^)(FHSession * _Nullable session, BOOL ok, NSString * _Nullable message))completion {
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [[FHDiagLog shared] add:@"session" text:[NSString stringWithFormat:@"POST /gamer/session/close id=%ld", (long)sessionId]];
    [self apiFullPath:[FHApiSessionBasePath stringByAppendingString:@"/close"] method:@"POST" query:nil
                 body:@{@"id": @(sessionId)}
             authMode:FHApiAuthRequired endpoint:FHEndpointCloseSession retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger statusCode, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) {
            if (completion) completion(nil, NO, err.localizedDescription ?: @"Не удалось завершить сессию");
            return;
        }
        FHSession *ses = [FHSession fromDictionary:json[@"session"]];
        NSString *msg = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"] : nil;
        BOOL ok = (ses != nil) || [json[@"result"] isEqual:@"success"];
        if (ok && s) {
            @synchronized (s) {
                [s.microphoneBySession removeObjectForKey:@(sessionId)];
                if (ses.pcId > 0) [s.microphoneByPc removeObjectForKey:@(ses.pcId)];
            }
            [s invalidateSessionsCacheForEpoch:epoch];
            [s invalidatePcListCacheForEpoch:epoch];
            [s invalidatePcViewCacheForPcId:(ses.pcId > 0 ? ses.pcId : 0) epoch:epoch];
            [s invalidateMeCacheForEpoch:epoch];
            [s invalidateOperationsCacheForEpoch:epoch];
        }
        if (!ok && !msg.length) msg = @"Не удалось завершить сессию";
        if (completion) completion(ses, ok, msg);
    }];
}

- (void)fetchReviewForSession:(NSInteger)sessionId
                   completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion {
    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *suffix = [NSString stringWithFormat:@"review:%ld", (long)sessionId];
    NSString *cacheKey = (sessionId > 0 && self.apiToken.length > 0) ? [self userCacheKey:suffix epoch:epoch] : nil;
    if (cacheKey) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLReview persistToDisk:NO];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            FHReview *rev = [FHReview fromDictionary:cached[@"review"]];
            if (rev) {
                FHDeliverCompletion(^{ if (completion) completion(rev, nil); });
                return;
            }
        }
    }
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiSessionBasePath stringByAppendingString:@"/review"] method:@"GET"
                query:@{@"id": [@(sessionId) stringValue]} body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointSessionReview retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger statusCode, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { if (completion) completion(nil, err); return; }
        FHReview *rev = [FHReview fromDictionary:json[@"review"]];
        if (rev && s && sessionId > 0 && s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:json forKey:[s userCacheKey:suffix epoch:epoch] persistToDisk:NO];
        }
        if (completion) completion(rev, rev ? nil : FHError(500, @"Отзыв не найден в ответе API"));
    }];
}

- (void)submitReviewForSession:(NSInteger)sessionId
                        rating:(NSInteger)rating
                       message:(nullable NSString *)message
                    completion:(void (^)(FHReview * _Nullable review, NSError * _Nullable error))completion {
    NSInteger clampedRating = MAX(1, MIN(5, rating));
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    [[FHDiagLog shared] add:@"session" text:[NSString stringWithFormat:@"POST /gamer/session/review id=%ld rating=%ld",
                                             (long)sessionId, (long)clampedRating]];
    NSMutableDictionary *body = [@{
        @"id": @(sessionId),
        @"rating": @(clampedRating),
    } mutableCopy];
    if (message != nil) {
        body[@"message"] = FHTruncateString(message, 2000);
    }
    [self apiFullPath:[FHApiSessionBasePath stringByAppendingString:@"/review"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointSaveSessionReview retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger statusCode, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) {
            completion(nil, err ?: FHError(statusCode, @"Оценка не сохранилась"));
            return;
        }
        FHReview *rev = [FHReview fromDictionary:json[@"review"]];
        if (rev && s) {
            [s invalidateReviewCacheForSession:sessionId epoch:epoch];
            [s invalidateSessionsCacheForEpoch:epoch];
        }
        completion(rev, rev ? nil : FHError(500, @"API не вернул данные отзыва"));
    }];
}

- (void)checkSessionForPc:(NSInteger)pcId attempts:(NSInteger)attempts interval:(NSTimeInterval)interval
               completion:(void (^)(FHSessionCheck, FHSession *, NSString *))completion {
    NSInteger maxAttempts = MAX(attempts, 1);
    [self runCheckSessionForPc:pcId
                  attemptIndex:1
                   maxAttempts:maxAttempts
                      interval:MAX(interval, 0)
                        readOK:0
                     lastError:nil
                         epoch:self.authEpoch
                    completion:completion];
}

- (void)runCheckSessionForPc:(NSInteger)pcId
                attemptIndex:(NSInteger)tries
                 maxAttempts:(NSInteger)maxAttempts
                    interval:(NSTimeInterval)interval
                      readOK:(NSInteger)readOK
                   lastError:(nullable NSString *)lastError
                       epoch:(NSUInteger)epoch
                  completion:(void (^)(FHSessionCheck check, FHSession * _Nullable session, NSString * _Nullable note))completion {
    if (self.authEpoch != epoch) {
        if (completion) completion(FHSessionCheckFailed, nil, @"Сессия изменена");
        return;
    }
    __weak FHClient *weakSelf = self;
    [self fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *ps, NSInteger status, NSError *err) {
        FHClient *s = weakSelf;
        if (!s || s.authEpoch != epoch) {
            if (completion) completion(FHSessionCheckFailed, nil, @"Сессия изменена");
            return;
        }
        if (ps && ps.session && status >= 200 && status < 300) {
            NSString *n = [NSString stringWithFormat:@"API /gamer/pc/play-success подтвердил активную сессию %ld на ПК %ld.",
                           (long)ps.session.sessionId, (long)pcId];
            [[FHDiagLog shared] add:@"book" text:n];
            if (completion) completion(FHSessionCheckActive, ps.session, n);
            return;
        }
        if (status == 404) {
            [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"проверка %ld/%ld: /gamer/pc/play-success вернул HTTP 404 (активной сессии нет)",
                                                  (long)tries, (long)maxAttempts]];
            [s finishOrScheduleNextSessionCheckForPc:pcId
                                         attemptIndex:tries
                                          maxAttempts:maxAttempts
                                             interval:interval
                                               readOK:readOK + 1
                                            lastError:lastError
                                                epoch:epoch
                                           completion:completion];
            return;
        }
        NSString *errText = err.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)status];
        if (status == 401) {
            [s finishOrScheduleNextSessionCheckForPc:pcId
                                         attemptIndex:tries
                                          maxAttempts:maxAttempts
                                             interval:interval
                                               readOK:readOK
                                            lastError:errText
                                                epoch:epoch
                                           completion:completion];
            return;
        }
        // На 403, 5xx или сетевом сбое play-success перепроверяем активную сессию через /gamer/session.
        [s fetchSessionsWithStatus:@1
                              pcId:(pcId > 0 ? @(pcId) : nil)
                            gameId:nil
                         dateStart:nil
                           dateEnd:nil
                              page:1
                           perPage:20
                      expandReview:NO
                        completion:^(FHSessionListPage *pageResult, NSError *e2) {
            FHClient *s2 = weakSelf;
            if (!s2 || s2.authEpoch != epoch) {
                if (completion) completion(FHSessionCheckFailed, nil, @"Сессия изменена");
                return;
            }
            NSInteger nextReadOK = readOK;
            NSString *nextLastError = errText;
            if (!e2 && pageResult) {
                for (FHSession *ses in pageResult.items) {
                    if (ses.active && (pcId <= 0 || ses.pcId == pcId)) {
                        [s2 recordAndApplyStartContextForSession:ses pc:nil fallbackPcId:(ses.pcId > 0 ? ses.pcId : pcId)];
                        NSString *n = [NSString stringWithFormat:@"API /gamer/session подтвердил активную сессию %ld на этом ПК.",
                                       (long)ses.sessionId];
                        [[FHDiagLog shared] add:@"book" text:n];
                        if (completion) completion(FHSessionCheckActive, ses, n);
                        return;
                    }
                }
                nextReadOK += 1;
            } else if (e2) {
                nextLastError = e2.localizedDescription ?: nextLastError;
            }
            [s2 finishOrScheduleNextSessionCheckForPc:pcId
                                          attemptIndex:tries
                                           maxAttempts:maxAttempts
                                              interval:interval
                                                readOK:nextReadOK
                                             lastError:nextLastError
                                                 epoch:epoch
                                            completion:completion];
        }];
    }];
}

- (void)finishOrScheduleNextSessionCheckForPc:(NSInteger)pcId
                                 attemptIndex:(NSInteger)tries
                                  maxAttempts:(NSInteger)maxAttempts
                                     interval:(NSTimeInterval)interval
                                       readOK:(NSInteger)readOK
                                    lastError:(nullable NSString *)lastError
                                        epoch:(NSUInteger)epoch
                                   completion:(void (^)(FHSessionCheck check, FHSession * _Nullable session, NSString * _Nullable note))completion {
    if (tries < maxAttempts) {
        __weak FHClient *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            FHClient *s = weakSelf;
            if (!s || s.authEpoch != epoch) {
                if (completion) completion(FHSessionCheckFailed, nil, @"Сессия изменена");
                return;
            }
            [s runCheckSessionForPc:pcId
                       attemptIndex:tries + 1
                        maxAttempts:maxAttempts
                           interval:interval
                             readOK:readOK
                          lastError:lastError
                              epoch:epoch
                         completion:completion];
        });
        return;
    }
    if (!completion) return;
    if (readOK == maxAttempts) {
        completion(FHSessionCheckNone, nil, [NSString stringWithFormat:@"Проверено %ld раз за ~%.0f с: активной сессии на этом ПК нет.",
                                             (long)maxAttempts, interval * MAX(maxAttempts - 1, 0)]);
    } else if (readOK > 0) {
        completion(FHSessionCheckFailed, nil, [NSString stringWithFormat:@"Статус сессии проверен %ld из %ld раз (сессии нет): %@",
                                               (long)readOK, (long)maxAttempts, lastError ?: @"ошибка"]);
    } else {
        completion(FHSessionCheckFailed, nil, [NSString stringWithFormat:@"Проверить статус сессии не удалось: %@", lastError ?: @"ошибка"]);
    }
}

- (void)activeSessionForPc:(NSInteger)pcId completion:(void (^)(FHSession *, NSError *))completion {
    if (pcId > 0) {
        __weak FHClient *weakSelf = self;
        [self fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *ps, NSInteger status, NSError *err) {
            if (ps && ps.session && status >= 200 && status < 300) {
                completion(ps.session, nil);
                return;
            }
            if (status == 404) {
                completion(nil, nil);
                return;
            }
            if (status == 401) {
                completion(nil, err);
                return;
            }
            [weakSelf fetchSessionsWithStatus:@1 pcId:@(pcId) gameId:nil dateStart:nil dateEnd:nil page:1 perPage:20 expandReview:NO
                                   completion:^(FHSessionListPage *pageResult, NSError *error) {
                if (error) { completion(nil, error); return; }
                for (FHSession *s in pageResult.items) {
                    if (s.active && s.pcId == pcId) { completion(s, nil); return; }
                }
                completion(nil, nil);
            }];
        }];
        return;
    }
    [self fetchSessionsWithStatus:@1 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:20 expandReview:NO
                       completion:^(FHSessionListPage *pageResult, NSError *error) {
        if (error) { completion(nil, error); return; }
        for (FHSession *s in pageResult.items) {
            if (s.active) { completion(s, nil); return; }
        }
        completion(nil, nil);
    }];
}

- (void)fetchSessions:(void (^)(NSArray<FHSession *> *, NSError *))completion {
    [self fetchSessionsWithStatus:nil pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:50 expandReview:YES
                       completion:^(FHSessionListPage *pageResult, NSError *error) {
        completion(pageResult.items, error);
    }];
}

- (void)closeSession:(NSInteger)sessionId completion:(void (^)(BOOL, NSString *))completion {
    [self closeSessionWithResult:sessionId completion:^(FHSession *session, BOOL ok, NSString *message) {
        completion(ok, message);
    }];
}

- (void)rateSession:(NSInteger)sessionId stars:(NSInteger)stars message:(NSString *)message
         completion:(void (^)(BOOL, NSString *))completion {
    [self submitReviewForSession:sessionId rating:stars message:message completion:^(FHReview *review, NSError *error) {
        completion(review != nil && !error, error.localizedDescription);
    }];
}

static NSString *const kFHTrackedBookingPcIdsKey = @"FHTrackedBookingPcIds";

- (NSString *)trackedBookingDefaultsKey {
    NSInteger uid = self.currentUser.userId;
    if (uid > 0) return [NSString stringWithFormat:@"%@_%ld", kFHTrackedBookingPcIdsKey, (long)uid];
    return kFHTrackedBookingPcIdsKey;
}

- (NSArray<NSNumber *> *)loadTrackedBookingPcIds {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    void (^appendFromKey)(NSString *) = ^(NSString *key) {
        NSArray *raw = [ud arrayForKey:key];
        for (id v in raw) {
            if ([v isKindOfClass:[NSNumber class]] && [v integerValue] > 0 && ![out containsObject:v]) {
                [out addObject:v];
            }
        }
    };
    NSString *primaryKey = [self trackedBookingDefaultsKey];
    appendFromKey(primaryKey);
    if (![primaryKey isEqualToString:kFHTrackedBookingPcIdsKey]) {
        appendFromKey(kFHTrackedBookingPcIdsKey);
    }
    return out;
}

- (void)rememberTrackedBookingPcId:(NSInteger)pcId {
    if (pcId <= 0) return;
    NSMutableArray<NSNumber *> *list = [[self loadTrackedBookingPcIds] mutableCopy];
    if (![list containsObject:@(pcId)]) {
        [list addObject:@(pcId)];
        [[NSUserDefaults standardUserDefaults] setObject:list forKey:[self trackedBookingDefaultsKey]];
    }
}

- (void)replaceTrackedBookingPcIds:(NSArray<NSNumber *> *)pcIds {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *primaryKey = [self trackedBookingDefaultsKey];
    [ud setObject:pcIds forKey:primaryKey];
    if (![primaryKey isEqualToString:kFHTrackedBookingPcIdsKey]) {
        [ud removeObjectForKey:kFHTrackedBookingPcIdsKey];
    }
}

- (void)fetchBookingsForPc:(NSInteger)pcId
                      page:(NSInteger)page
                   perPage:(NSInteger)perPage
                completion:(void (^)(FHPcBookingListPage * _Nullable, NSError * _Nullable))completion {
    if (pcId <= 0) {
        FHDeliverCompletion(^{ completion(nil, FHError(400, @"Не указан компьютер")); });
        return;
    }
    NSInteger reqPage = MAX(page, 1);
    NSInteger reqPerPage = MAX(1, MIN(perPage, 100));
    NSDictionary<NSString *, NSString *> *q = @{
        @"id": [@(pcId) stringValue],
        @"page": [@(reqPage) stringValue],
        @"per-page": [@(reqPerPage) stringValue],
    };
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/bookings"] method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointPcBookings retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) { completion(nil, err); return; }
        FHPcBookingListPage *result = [FHPcBookingListPage new];
        NSMutableArray<FHPcBooking *> *items = [NSMutableArray array];
        id rawItems = json[@"items"];
        if ([rawItems isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rawItems) {
                FHPcBooking *b = [FHPcBooking fromDictionary:item];
                if (b && b.bookingId > 0) [items addObject:b];
            }
        }
        result.items = items;
        NSInteger totalCount = -1, pageCount = 0, currentPage = reqPage, actualPerPage = reqPerPage;
        BOOL hasMore = NO;
        [FHClient parsePaginationFromJSON:json headers:headers defaultPage:reqPage defaultPerPage:reqPerPage itemCount:items.count
                               totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&actualPerPage hasMore:&hasMore];
        result.totalCount = totalCount;
        result.pageCount = pageCount;
        result.currentPage = currentPage;
        result.perPage = actualPerPage;
        result.hasMore = hasMore;
        completion(result, nil);
    }];
}

- (void)fetchAllBookingsPage:(NSInteger)page
                       forPc:(NSInteger)pcId
                    maxPages:(NSInteger)maxPages
                 accumulated:(NSMutableArray<FHPcBooking *> *)acc
                     seenIds:(NSMutableSet<NSNumber *> *)seenIds
                  completion:(void (^)(NSArray<FHPcBooking *> * _Nullable, NSError * _Nullable))completion {
    __weak FHClient *weakSelf = self;
    [self fetchBookingsForPc:pcId page:page perPage:100 completion:^(FHPcBookingListPage * _Nullable pageResult, NSError * _Nullable error) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (error || !pageResult) {
            if (acc.count > 0 && error.code != 401) completion([acc copy], nil);
            else completion(nil, error);
            return;
        }
        NSUInteger added = 0;
        for (FHPcBooking *b in pageResult.items) {
            if (![seenIds containsObject:@(b.bookingId)]) {
                [seenIds addObject:@(b.bookingId)];
                [acc addObject:b];
                added++;
            }
        }
        if (!pageResult.hasMore || page >= maxPages || pageResult.items.count == 0 || added == 0) {
            completion([acc copy], nil);
            return;
        }
        [s fetchAllBookingsPage:page + 1 forPc:pcId maxPages:maxPages accumulated:acc seenIds:seenIds completion:completion];
    }];
}

- (void)fetchAllBookingsForPc:(NSInteger)pcId
                   completion:(void (^)(NSArray<FHPcBooking *> * _Nullable, NSError * _Nullable))completion {
    [self fetchAllBookingsPage:1 forPc:pcId maxPages:5 accumulated:[NSMutableArray array] seenIds:[NSMutableSet set] completion:completion];
}

- (void)createBookingForPc:(NSInteger)pcId
                      date:(NSString *)date
                      time:(NSString *)time
                    length:(NSInteger)length
                completion:(void (^)(FHPcBooking * _Nullable, NSError * _Nullable))completion {
    NSUInteger epoch = self.authEpoch;
    NSDictionary *body = @{
        @"pc_id": @(pcId),
        @"date": date ?: @"",
        @"time": time ?: @"",
        @"length": @(MAX(length, 1)),
    };
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/book"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointPcBook retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { completion(nil, err); return; }
        FHPcBooking *b = [FHPcBooking fromDictionary:json[@"booking"]];
        if (!b || b.bookingId <= 0) {
            completion(nil, FHError(status, @"Некорректный ответ бронирования"));
            return;
        }
        b.isOwn = YES;
        NSInteger targetPcId = b.pcId > 0 ? b.pcId : pcId;
        [s rememberTrackedBookingPcId:targetPcId];
        [s invalidateMyBookingsCacheForEpoch:epoch];
        [s invalidatePcListCacheForEpoch:epoch];
        [s invalidatePcViewCacheForPcId:targetPcId epoch:epoch];
        completion(b, nil);
    }];
}

- (void)updateBooking:(NSInteger)bookingId
                 date:(NSString *)date
                 time:(NSString *)time
               length:(NSInteger)length
           completion:(void (^)(FHPcBooking * _Nullable, NSError * _Nullable))completion {
    NSUInteger epoch = self.authEpoch;
    NSDictionary *body = @{
        @"id": @(bookingId),
        @"date": date ?: @"",
        @"time": time ?: @"",
        @"length": @(MAX(length, 1)),
    };
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/book"] method:@"PATCH" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointPcBook retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { completion(nil, err); return; }
        FHPcBooking *b = [FHPcBooking fromDictionary:json[@"booking"]];
        if (!b || b.bookingId <= 0) {
            completion(nil, FHError(status, @"Некорректный ответ изменения брони"));
            return;
        }
        b.isOwn = YES;
        if (b.pcId > 0) [s rememberTrackedBookingPcId:b.pcId];
        [s invalidateMyBookingsCacheForEpoch:epoch];
        [s invalidatePcListCacheForEpoch:epoch];
        [s invalidatePcViewCacheForPcId:(b.pcId > 0 ? b.pcId : 0) epoch:epoch];
        completion(b, nil);
    }];
}

- (void)deleteBooking:(NSInteger)bookingId
           completion:(void (^)(NSString * _Nullable, NSError * _Nullable))completion {
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    NSDictionary<NSString *, NSString *> *q = @{@"id": [@(bookingId) stringValue]};
    [self apiFullPath:[FHApiPcBasePath stringByAppendingString:@"/book"] method:@"DELETE" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointPcBookDelete retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) { completion(nil, err); return; }
        FHClient *s = weakSelf;
        [s invalidateMyBookingsCacheForEpoch:epoch];
        [s invalidatePcListCacheForEpoch:epoch];
        [s invalidatePcViewCacheForPcId:0 epoch:epoch];
        NSString *msg = [json[@"message"] isKindOfClass:[NSString class]] ? json[@"message"] : @"Бронь удалена";
        completion(msg, nil);
    }];
}

- (void)fetchMyBookingsWithCompletion:(void (^)(NSArray<FHPcBooking *> * _Nullable,
                                                NSDictionary<NSNumber *, FHPc *> * _Nullable,
                                                NSError * _Nullable))completion {
    [self fetchMyBookingsWithForceRefresh:NO completion:completion];
}

- (void)fetchMyBookingsWithForceRefresh:(BOOL)forceRefresh
                             completion:(void (^)(NSArray<FHPcBooking *> * _Nullable,
                                                NSDictionary<NSNumber *, FHPc *> * _Nullable,
                                                NSError * _Nullable))completion {
    if (!self.hasStoredAuth) {
        FHDeliverCompletion(^{ if (completion) completion(nil, nil, FHError(401, @"Нужен вход в FogHub")); });
        return;
    }
    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *cacheKey = (self.apiToken.length > 0) ? [self userCacheKey:@"myBookings" epoch:epoch] : nil;
    if (!forceRefresh && cacheKey) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLMyBookings persistToDisk:NO];
        if ([cached isKindOfClass:[NSDictionary class]] && [cached[@"bookings"] isKindOfClass:[NSArray class]]) {
            NSArray<FHPcBooking *> *bookings = cached[@"bookings"];
            NSDictionary<NSNumber *, FHPc *> *pcsById = [cached[@"pcsById"] isKindOfClass:[NSDictionary class]] ? cached[@"pcsById"] : @{};
            FHDeliverCompletion(^{ if (completion) completion(bookings, pcsById, nil); });
            return;
        }
    }

    NSString *waiterKey = [NSString stringWithFormat:@"%@:%lu", forceRefresh ? @"force" : @"norm", (unsigned long)epoch];
    NSMutableArray *batch = nil;
    BOOL joinedExisting = NO;
    void (^cbCopy)(NSArray<FHPcBooking *> *, NSDictionary<NSNumber *, FHPc *> *, NSError *) = [completion copy];
    @synchronized (self) {
        NSMutableArray *existing = self.inFlightMyBookingsWaiters[waiterKey];
        if (existing) {
            if (cbCopy) [existing addObject:cbCopy];
            joinedExisting = YES;
        } else {
            batch = [NSMutableArray array];
            if (cbCopy) [batch addObject:cbCopy];
            self.inFlightMyBookingsWaiters[waiterKey] = batch;
        }
    }
    if (joinedExisting) return;

    __weak FHClient *weakSelf = self;
    void (^deliver)(NSArray<FHPcBooking *> * _Nullable, NSDictionary<NSNumber *, FHPc *> * _Nullable, NSError * _Nullable) =
        ^(NSArray<FHPcBooking *> * _Nullable bookings, NSDictionary<NSNumber *, FHPc *> * _Nullable pcsById, NSError * _Nullable err) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (!err && bookings && s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:@{
                @"bookings": bookings,
                @"pcsById": pcsById ?: @{},
            } forKey:[s userCacheKey:@"myBookings" epoch:epoch] persistToDisk:NO];
        }
        NSArray *waiters = nil;
        @synchronized (s) {
            if (s.inFlightMyBookingsWaiters[waiterKey] == batch) {
                waiters = [batch copy];
                [s.inFlightMyBookingsWaiters removeObjectForKey:waiterKey];
            }
        }
        if (waiters.count == 0) return;
        BOOL epochMismatch = (s.authEpoch != epoch);
        for (void (^cb)(NSArray<FHPcBooking *> *, NSDictionary<NSNumber *, FHPc *> *, NSError *) in waiters) {
            if (epochMismatch) {
                cb(nil, nil, FHError(NSURLErrorCancelled, @"Сессия изменена"));
            } else {
                cb(bookings, pcsById, err);
            }
        }
    };

    [self fetchAllList:FHListModeAll search:nil regionId:nil gameId:nil expandGames:NO maxPages:10 forceRefresh:forceRefresh
            completion:^(NSArray<FHPc *> * _Nullable pcs, NSInteger totalCount, NSError * _Nullable error) {
        FHClient *s = weakSelf;
        if (!s || s.authEpoch != epoch) {
            deliver(nil, nil, FHError(NSURLErrorCancelled, @"Сессия изменена"));
            return;
        }
        if (error) {
            deliver(nil, nil, error);
            return;
        }
        NSMutableDictionary<NSNumber *, FHPc *> *pcsById = [NSMutableDictionary dictionary];
        NSMutableOrderedSet<NSNumber *> *pcIds = [NSMutableOrderedSet orderedSet];
        for (FHPc *pc in pcs) {
            pcsById[@(pc.pcId)] = pc;
            if (pc.booking && pc.booking.enabled) {
                [pcIds addObject:@(pc.pcId)];
            }
        }
        for (NSNumber *trackedId in [s loadTrackedBookingPcIds]) {
            if (trackedId.integerValue > 0) [pcIds addObject:trackedId];
        }
        if (pcIds.count == 0) {
            deliver(@[], pcsById, nil);
            return;
        }

        FHMyBookingsJob *job = [FHMyBookingsJob new];
        job.client = s;
        job.epoch = epoch;
        job.queueList = [pcIds array];
        job.pcsById = pcsById;
        job.stateQ = dispatch_queue_create("ru.foghub.mybookings", DISPATCH_QUEUE_SERIAL);
        job.ownById = [NSMutableDictionary dictionary];
        job.completion = deliver;
        [job start];
    }];
}

- (NSArray<FHPlan *> *)parsePlansJSON:(NSDictionary *)json {
    NSMutableArray<FHPlan *> *plans = [NSMutableArray array];
    id rawItems = json[@"items"];
    if ([rawItems isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawItems) {
            FHPlan *p = [FHPlan fromDictionary:item];
            if (p && p.planId > 0) [plans addObject:p];
        }
    }
    return [plans copy];
}

- (void)fetchPlansWithCompletion:(void (^)(NSArray<FHPlan *> * _Nullable, NSError * _Nullable))completion {
    [self fetchPlansWithForceRefresh:NO completion:completion];
}

- (void)fetchPlansWithForceRefresh:(BOOL)forceRefresh
                        completion:(void (^)(NSArray<FHPlan *> * _Nullable, NSError * _Nullable))completion {
    if (!forceRefresh) {
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:@"plans" ttl:kFHCacheTTLPlans persistToDisk:YES];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            NSArray<FHPlan *> *plans = [self parsePlansJSON:cached];
            FHDeliverCompletion(^{ if (completion) completion(plans, nil); });
            return;
        }
    }
    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiBasePath stringByAppendingString:@"/plans"] method:@"GET" query:nil body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointPlans retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (err || !json) { if (completion) completion(nil, err); return; }
        [[FHResponseCache shared] setObject:json forKey:@"plans" persistToDisk:YES];
        NSArray<FHPlan *> *plans = s ? [s parsePlansJSON:json] : @[];
        if (completion) completion(plans, nil);
    }];
}

- (FHOperationListPage *)parseOperationsJSON:(NSDictionary *)json
                                     headers:(nullable NSDictionary *)headers
                                     reqPage:(NSInteger)reqPage
                                  reqPerPage:(NSInteger)reqPerPage {
    FHOperationListPage *result = [FHOperationListPage new];
    NSMutableArray<FHOperation *> *items = [NSMutableArray array];
    id rawItems = json[@"items"];
    if ([rawItems isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawItems) {
            FHOperation *op = [FHOperation fromDictionary:item];
            if (op && op.operationId > 0) [items addObject:op];
        }
    }
    result.items = items;
    NSInteger totalCount = -1, pageCount = 0, currentPage = reqPage, actualPerPage = reqPerPage;
    BOOL hasMore = NO;
    [FHClient parsePaginationFromJSON:json headers:headers defaultPage:reqPage defaultPerPage:reqPerPage itemCount:items.count
                           totalCount:&totalCount pageCount:&pageCount currentPage:&currentPage perPage:&actualPerPage hasMore:&hasMore];
    result.totalCount = totalCount;
    result.pageCount = pageCount;
    result.currentPage = currentPage;
    result.perPage = actualPerPage;
    result.hasMore = hasMore;
    return result;
}

- (void)fetchOperationsWithType:(nullable NSNumber *)type
                         dateIn:(nullable NSString *)dateIn
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                     completion:(void (^)(FHOperationListPage * _Nullable, NSError * _Nullable))completion {
    [self fetchOperationsWithType:type dateIn:dateIn page:page perPage:perPage forceRefresh:NO completion:completion];
}

- (void)fetchOperationsWithType:(nullable NSNumber *)type
                         dateIn:(nullable NSString *)dateIn
                           page:(NSInteger)page
                        perPage:(NSInteger)perPage
                   forceRefresh:(BOOL)forceRefresh
                     completion:(void (^)(FHOperationListPage * _Nullable, NSError * _Nullable))completion {
    NSInteger reqPage = MAX(page, 1);
    NSInteger reqPerPage = MAX(1, MIN(perPage, 100));
    NSMutableDictionary<NSString *, NSString *> *q = [@{
        @"page": [@(reqPage) stringValue],
        @"per-page": [@(reqPerPage) stringValue],
    } mutableCopy];
    if (type && type.integerValue > 0) q[@"type"] = [type stringValue];
    if (dateIn.length > 0) q[@"date_in"] = dateIn;

    NSUInteger epoch = self.authEpoch;
    if (self.apiToken.length == 0) {
        self.apiToken = [FHKeychain loadApiToken];
    }
    NSString *queryPart = FHCanonicalQueryString(q);
    NSString *cacheKey = (self.apiToken.length > 0)
        ? [self userCacheKey:[@"operations:" stringByAppendingString:queryPart] epoch:epoch]
        : nil;
    if (!forceRefresh && cacheKey) {
        id cached = [[FHResponseCache shared] objectForKey:cacheKey ttl:kFHCacheTTLOperations persistToDisk:NO];
        NSDictionary *cJson = nil, *cHeaders = nil;
        FHUnwrapCachedPayload(cached, &cJson, &cHeaders);
        if (cJson) {
            FHOperationListPage *res = [self parseOperationsJSON:cJson headers:cHeaders reqPage:reqPage reqPerPage:reqPerPage];
            FHDeliverCompletion(^{ if (completion) completion(res, nil); });
            return;
        }
    }

    __weak FHClient *weakSelf = self;
    [self apiFullPath:[FHApiBasePath stringByAppendingString:@"/operations"] method:@"GET" query:q body:nil
             authMode:FHApiAuthRequired endpoint:FHEndpointOperations retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        FHClient *s = weakSelf;
        if (!s) return;
        if (err || !json) { if (completion) completion(nil, err); return; }
        if (s.authEpoch == epoch) {
            [[FHResponseCache shared] setObject:@{@"json": json, @"headers": FHSubsetPaginationHeaders(headers)}
                                         forKey:[s userCacheKey:[@"operations:" stringByAppendingString:queryPart] epoch:epoch]
                                  persistToDisk:NO];
        }
        FHOperationListPage *result = [s parseOperationsJSON:json headers:headers reqPage:reqPage reqPerPage:reqPerPage];
        if (completion) completion(result, nil);
    }];
}

- (void)createPaymentForPlan:(NSInteger)planId
                       email:(nullable NSString *)email
                  completion:(void (^)(FHPayResult * _Nullable, NSError * _Nullable))completion {
    NSUInteger epoch = self.authEpoch;
    __weak FHClient *weakSelf = self;
    NSMutableDictionary *body = [@{@"plan_id": @(planId)} mutableCopy];
    NSString *trimmedEmail = [email stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmedEmail.length > 0) body[@"email"] = trimmedEmail;

    [self apiFullPath:[FHApiBasePath stringByAppendingString:@"/pay"] method:@"POST" query:nil body:body
             authMode:FHApiAuthRequired endpoint:FHEndpointPay retryOn401:YES
           completion:^(NSDictionary *json, NSDictionary *headers, NSInteger status, BOOL usedAuth, NSError *err) {
        if (err || !json) { completion(nil, err); return; }
        FHPayResult *res = [FHPayResult fromDictionary:json];
        if (!res || !res.checkoutURLString.length) {
            completion(nil, FHError(status, @"Сервер не вернул ссылку на оплату"));
            return;
        }
        FHClient *s = weakSelf;
        [s invalidateMeCacheForEpoch:epoch];
        [s invalidateOperationsCacheForEpoch:epoch];
        completion(res, nil);
    }];
}

- (NSInteger)pcIdForMoonlightAddress:(NSString *)address {
    if (address.length == 0) return 0;
    // Сравниваем строго по host:port: на одном IP у владельца бывает несколько ПК на разных портах.
    __block NSInteger found = 0;
    void (^scan)(NSNumber *, NSString *, BOOL *) = ^(NSNumber *pcId, NSString *addr, BOOL *stop) {
        NSString *a = [addr stringByReplacingOccurrencesOfString:@"foghub://" withString:@""];
        if ([a isEqualToString:address]) {
            found = pcId.integerValue; *stop = YES;
        }
    };
    @synchronized (self) {
        [self.moonlight enumerateKeysAndObjectsUsingBlock:scan];
        if (found == 0) [self.previewMoonlight enumerateKeysAndObjectsUsingBlock:scan];
    }
    return found;
}

static BOOL FHSplitHostPortSimple(NSString * _Nullable raw, NSString * _Nullable * _Nullable outHost, uint16_t * _Nullable outPort) {
    NSString *s = [[raw stringByReplacingOccurrencesOfString:@"foghub://" withString:@""]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    if ([s hasPrefix:@"["]) {
        NSRange close = [s rangeOfString:@"]"];
        if (close.location == NSNotFound) return NO;
        NSString *host = [s substringWithRange:NSMakeRange(1, close.location - 1)];
        uint16_t port = 0;
        if (close.location + 1 < s.length && [s characterAtIndex:close.location + 1] == ':') {
            NSInteger p = [[s substringFromIndex:close.location + 2] integerValue];
            if (p > 0 && p <= 65535) port = (uint16_t)p;
        }
        if (host.length == 0) return NO;
        if (outHost) *outHost = host;
        if (outPort) *outPort = port;
        return YES;
    }
    NSRange colon = [s rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound) {
        NSString *host = [s substringToIndex:colon.location];
        NSInteger p = [[s substringFromIndex:colon.location + 1] integerValue];
        if (host.length > 0 && p > 0 && p <= 65535) {
            if (outHost) *outHost = host;
            if (outPort) *outPort = (uint16_t)p;
            return YES;
        }
    }
    if (outHost) *outHost = s;
    if (outPort) *outPort = 0;
    return YES;
}

- (void)resolveActiveSessionForHostAddresses:(NSArray<NSString *> *)addresses
                                  completion:(void (^)(FHSession * _Nullable))completion {
    if (!completion) return;
    if (!self.hasStoredAuth || addresses.count == 0) {
        FHDeliverCompletion(^{ completion(nil); });
        return;
    }
    for (NSString *addr in addresses) {
        NSInteger pcId = [self pcIdForMoonlightAddress:addr];
        if (pcId > 0) {
            [self activeSessionForPc:pcId completion:^(FHSession * _Nullable session, NSError * _Nullable error) {
                completion(session);
            }];
            return;
        }
    }
    // При холодном старте кэш адресов пуст, поэтому ищем среди активных сессий пользователя.
    __weak FHClient *weakSelf = self;
    [self fetchSessionsWithStatus:@1 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:20 expandReview:NO
                       completion:^(FHSessionListPage * _Nullable pageResult, NSError * _Nullable error) {
        FHClient *s = weakSelf;
        if (!s || error || !pageResult || pageResult.items.count == 0) {
            completion(nil);
            return;
        }
        NSMutableArray<FHSession *> *active = [NSMutableArray array];
        for (FHSession *ses in pageResult.items) {
            if (ses.active && ses.pcId > 0) [active addObject:ses];
        }
        if (active.count == 0) {
            completion(nil);
            return;
        }
        [s matchActiveSessions:active index:0 hostAddresses:addresses completion:completion];
    }];
}

- (void)matchActiveSessions:(NSArray<FHSession *> *)sessions
                      index:(NSUInteger)index
              hostAddresses:(NSArray<NSString *> *)addresses
                 completion:(void (^)(FHSession * _Nullable))completion {
    if (index >= sessions.count) {
        completion(nil);
        return;
    }
    FHSession *ses = sessions[index];
    __weak FHClient *weakSelf = self;
    [self fetchPlayInfoForPc:ses.pcId gameId:nil resume:NO completion:^(FHPlayInfo * _Nullable info, NSError * _Nullable error) {
        FHClient *s = weakSelf;
        if (!s) { completion(nil); return; }
        NSString *pcAddr = info.urlMoonlight ?: [s bestMoonlightAddress:ses.pcId];
        if (pcAddr.length > 0) {
            NSString *pcHost = nil; uint16_t pcPort = 0;
            if (FHSplitHostPortSimple(pcAddr, &pcHost, &pcPort)) {
                for (NSString *cand in addresses) {
                    NSString *cHost = nil; uint16_t cPort = 0;
                    if (!FHSplitHostPortSimple(cand, &cHost, &cPort)) continue;
                    if ([pcHost caseInsensitiveCompare:cHost] == NSOrderedSame) {
                        if ((cPort > 0 && pcPort > 0 && cPort == pcPort) ||
                            (sessions.count == 1 && (cPort == 0 || pcPort == 0))) {
                            completion(ses);
                            return;
                        }
                    }
                }
            }
        }
        [s matchActiveSessions:sessions index:index + 1 hostAddresses:addresses completion:completion];
    }];
}

@end

@implementation FHMyBookingsJob

- (void)start {
    dispatch_async(self.stateQ, ^{
        [self pump];
    });
}

- (void)pump {
    if (self.finished) return;
    FHClient *c = self.client;
    if (!c || c.authEpoch != self.epoch) {
        if (!self.fatalErr) self.fatalErr = FHError(NSURLErrorCancelled, @"Сессия изменена");
    }
    while (!self.fatalErr && self.activeCount < 4 && self.nextIndex < self.queueList.count) {
        NSInteger pid = self.queueList[self.nextIndex].integerValue;
        self.nextIndex++;
        self.activeCount++;
        dispatch_async(dispatch_get_main_queue(), ^{
            [c fetchAllBookingsForPc:pid completion:^(NSArray<FHPcBooking *> * _Nullable list, NSError * _Nullable bErr) {
                dispatch_async(self.stateQ, ^{
                    self.activeCount--;
                    FHClient *cur = self.client;
                    if (!cur || cur.authEpoch != self.epoch) {
                        if (!self.fatalErr) self.fatalErr = FHError(NSURLErrorCancelled, @"Сессия изменена");
                    } else if (bErr) {
                        if (bErr.code == 401 || bErr.code == 429 || ([bErr.domain isEqualToString:NSURLErrorDomain] && bErr.code == NSURLErrorCancelled)) {
                            if (!self.fatalErr) self.fatalErr = bErr;
                        } else if (bErr.code != 403 && bErr.code != 404) {
                            self.hadPartialError = YES;
                        }
                    } else {
                        for (FHPcBooking *b in list) {
                            if (!b.isOwn) continue;
                            FHPc *pc = self.pcsById[@(b.pcId)];
                            if (pc.name.length > 0 && b.pcName.length == 0) b.pcName = pc.name;
                            self.ownById[@(b.bookingId)] = b;
                        }
                    }
                    if (!self.fatalErr && self.nextIndex < self.queueList.count) {
                        [self pump];
                    } else if (self.activeCount == 0 && !self.finished) {
                        [self finish];
                    }
                });
            }];
        });
    }
    if (self.fatalErr && self.activeCount == 0 && !self.finished) {
        [self finish];
    }
}

- (void)finish {
    self.finished = YES;
    void (^cb)(NSArray<FHPcBooking *> * _Nullable, NSDictionary<NSNumber *, FHPc *> * _Nullable, NSError * _Nullable) = self.completion;
    self.completion = nil;
    if (!cb) return;
    if (self.fatalErr) {
        NSError *err = self.fatalErr;
        NSDictionary *pcs = self.pcsById;
        dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, pcs, err); });
        return;
    }
    NSMutableSet<NSNumber *> *activeTrackedPcs = [NSMutableSet set];
    for (FHPcBooking *b in self.ownById.allValues) {
        if (b.pcId > 0) [activeTrackedPcs addObject:@(b.pcId)];
    }
    NSArray<FHPcBooking *> *sorted = [[self.ownById allValues] sortedArrayUsingComparator:^NSComparisonResult(FHPcBooking *a, FHPcBooking *b) {
        NSDate *da = [a parsedStartDate];
        NSDate *db = [b parsedStartDate];
        if (da && db) {
            NSComparisonResult cmp = [da compare:db];
            if (cmp != NSOrderedSame) return cmp;
        } else if (da || db) {
            return da ? NSOrderedAscending : NSOrderedDescending;
        }
        return a.bookingId < b.bookingId ? NSOrderedAscending : (a.bookingId > b.bookingId ? NSOrderedDescending : NSOrderedSame);
    }];
    BOOL canReplaceTracked = !self.hadPartialError;
    NSUInteger expectedEpoch = self.epoch;
    FHClient *c = self.client;
    NSDictionary *pcs = self.pcsById;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (canReplaceTracked && c && c.authEpoch == expectedEpoch) {
            [c replaceTrackedBookingPcIds:[activeTrackedPcs allObjects]];
        }
        cb(sorted, pcs, nil);
    });
}

@end
