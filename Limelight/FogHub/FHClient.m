//
//  FHClient.m
//  Moonlight (форк FogHub)
//

#import "FHClient.h"
#import "FHParser.h"
#import "FHKeychain.h"
#import "FHDiagLog.h"

NSString *const FHBaseURL = @"https://foghub.ru";
NSString *const FHAddMoonlightHostNotification = @"FHAddMoonlightHostNotification";
NSString *const FHErrorDomain = @"ru.foghub.moonlight";

static NSString *const kUA = @"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

typedef void (^FHResponseBlock)(NSHTTPURLResponse * _Nullable resp, NSString *body, NSData * _Nullable data, NSError * _Nullable err);

static NSError *FHError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:FHErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: msg}];
}

@implementation FHBookingResult
- (instancetype)init { if ((self = [super init])) { _siteMessages = @[]; } return self; }
- (NSString *)summary {
    NSMutableString *s = [NSMutableString string];
    if (self.httpStatus == 0) [s appendFormat:@"нет ответа сайта (%@ %ld)", self.error.domain ?: @"?", (long)self.error.code];
    else [s appendFormat:@"сайт ответил HTTP %ld", (long)self.httpStatus];
    if (self.location.length) [s appendFormat:@" → %@", self.location];
    switch (self.outcome) {
        case FHBookingOutcomeFormReturned: [s appendString:@", снова показал форму брони"]; break;
        case FHBookingOutcomeNotLoggedIn: [s appendString:@", вход истёк"]; break;
        default: if (self.httpStatus == 200 && self.pageTitle.length) [s appendFormat:@", страница «%@»", self.pageTitle]; break;
    }
    if (self.siteMessages.count) [s appendFormat:@". Сайт: «%@»", [self.siteMessages componentsJoinedByString:@"»; «"]];
    return s;
}
@end

@interface FHClient () <NSURLSessionTaskDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, readwrite) BOOL loggedIn;
@property (nonatomic, copy, readwrite, nullable) NSString *lastBalance;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *moonlight;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *previewMoonlight;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<FHGame *> *> *pcGames;
@property (nonatomic, strong) NSMutableArray *loginWaiters;
@property (nonatomic) BOOL loginRunning;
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
        cfg.HTTPAdditionalHeaders = @{@"User-Agent": kUA, @"Accept-Language": @"ru-RU,ru;q=0.9"};
        cfg.timeoutIntervalForRequest = 15;
        cfg.HTTPShouldSetCookies = YES;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
        _moonlight = [NSMutableDictionary dictionary];
        _previewMoonlight = [NSMutableDictionary dictionary];
        _pcGames = [NSMutableDictionary dictionary];
        _loginWaiters = [NSMutableArray array];
    }
    return self;
}

#pragma mark - NSURLSessionTaskDelegate

// Редиректы не выполняем: Yii2 сообщает об успешном входе и брони через Location в ответе 302.
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ редирект НЕ выполняется: HTTP %ld → %@",
                                          task.taskDescription ?: @"#?", (long)response.statusCode, request.URL.absoluteString ?: @"?"]];
    completionHandler(nil);
}

#pragma mark - Вспомогательные методы HTTP

+ (NSString *)formEncode:(NSString *)s {
    static NSCharacterSet *allowed; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *cs = [NSMutableCharacterSet alphanumericCharacterSet];
        [cs addCharactersInString:@"-._~"];
        allowed = [cs copy];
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
    }
    return c.URL;
}

+ (NSString *)location:(NSHTTPURLResponse *)r {
    NSString *loc = [r valueForHTTPHeaderField:@"Location"];
    return loc ?: @"";
}

+ (BOOL)isRedirect:(NSHTTPURLResponse *)r {
    return r.statusCode == 301 || r.statusCode == 302 || r.statusCode == 303;
}

+ (BOOL)isLoginRedirect:(NSHTTPURLResponse *)r {
    return [self isRedirect:r] && [[self location:r] rangeOfString:@"/site/login"].location != NSNotFound;
}

/// Полное тело пишем в журнал только для страниц аккаунта и брони, а для списков ограничиваемся одной строкой.
+ (BOOL)verbosePath:(NSString *)path {
    for (NSString *p in @[@"/pc/play", @"/session/", @"/site/login", @"/user/"]) {
        if ([path hasPrefix:p]) return YES;
    }
    return NO;
}

- (void)send:(NSURLRequest *)req completion:(FHResponseBlock)completion {
    NSUInteger rid = ++self.requestCounter;
    NSString *tag = [NSString stringWithFormat:@"#%lu", (unsigned long)rid];
    BOOL verbose = [FHClient verbosePath:req.URL.path ?: @""];
    NSMutableString *reqLine = [NSMutableString stringWithFormat:@"%@ → %@ %@", tag, req.HTTPMethod, req.URL.absoluteString];
    if (req.HTTPBody.length) {
        NSString *b = [[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding] ?: @"";
        [reqLine appendFormat:@"\n  форма: %@", [FHDiagLog maskFormBody:b]];
        [reqLine appendFormat:@"\n  Content-Type: %@; Origin: %@; Referer: %@", [req valueForHTTPHeaderField:@"Content-Type"] ?: @"-",
                              [req valueForHTTPHeaderField:@"Origin"] ?: @"-", [req valueForHTTPHeaderField:@"Referer"] ?: @"-"];
    }
    NSHTTPCookieStorage *jar = self.session.configuration.HTTPCookieStorage;
    NSMutableArray *names = [NSMutableArray array];
    for (NSHTTPCookie *c in [jar cookiesForURL:req.URL]) [names addObject:c.name];
    [reqLine appendFormat:@"\n  cookies (имена): %@", names.count ? [names componentsJoinedByString:@", "] : @"нет"];
    if (verbose || req.HTTPBody.length) [[FHDiagLog shared] add:@"http" text:reqLine];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *body = @"";
        if (data.length) {
            body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithData:data encoding:NSWindowsCP1251StringEncoding] ?: @"";
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        long ms = lround((CFAbsoluteTimeGetCurrent() - t0) * 1000);
        NSMutableString *line = [NSMutableString stringWithFormat:@"%@ ← %@ %@: ", tag, req.HTTPMethod, req.URL.path];
        if (http) {
            [line appendFormat:@"HTTP %ld за %ld мс; итоговый URL %@", (long)http.statusCode, ms, http.URL.absoluteString ?: @"?"];
            NSString *loc = [http valueForHTTPHeaderField:@"Location"];
            if (loc) [line appendFormat:@"\n  Location: %@", loc];
            [line appendFormat:@"\n  Content-Type: %@", [http valueForHTTPHeaderField:@"Content-Type"] ?: @"-"];
            NSString *sc = [http valueForHTTPHeaderField:@"Set-Cookie"];
            if (sc) [line appendFormat:@"\n  Set-Cookie (имена): %@", [FHDiagLog maskCookieHeader:sc]];
            [line appendFormat:@"\n  тело: %lu байт", (unsigned long)data.length];
        } else {
            [line appendFormat:@"нет ответа за %ld мс", ms];
        }
        if (error) [line appendFormat:@"\n  NSError %@ %ld: %@", error.domain, (long)error.code, error.localizedDescription];
        BOOL interesting = verbose || req.HTTPBody.length || error || (http && http.statusCode >= 300);
        if (interesting && body.length) {
            NSString *ctype = [http valueForHTTPHeaderField:@"Content-Type"] ?: @"";
            if ([ctype containsString:@"html"]) {
                [line appendFormat:@"\n  выжимка: %@", [FHDiagLog htmlExtract:body]];
            }
            [line appendFormat:@"\n  тело (обрезано): %@", [FHDiagLog bodyExcerpt:body limit:2000]];
        }
        if (interesting) [[FHDiagLog shared] add:@"http" text:line];
        else [[FHDiagLog shared] add:@"http" text:[NSString stringWithFormat:@"%@ %@ %@ → %ld за %ld мс", tag, req.HTTPMethod, req.URL.path, (long)http.statusCode, ms]];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(http, body, data, error); });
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

/// GET для страниц с авторизацией: при редиректе на /site/login один раз входит через Keychain и повторяет запрос.
- (void)authGetPath:(NSString *)path query:(NSDictionary *)query completion:(FHResponseBlock)completion {
    __weak FHClient *weakSelf = self;
    [self getPath:path query:query completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !(resp && ([FHClient isLoginRedirect:resp] || [FHParser isLoginPage:body]))) {
            if (resp && !err) weakSelf.loggedIn = YES;
            completion(resp, body, data, err);
            return;
        }
        weakSelf.loggedIn = NO;
        [weakSelf loginFromKeychain:^(BOOL ok, NSString *msg) {
            if (!ok) {
                completion(resp, body, data, FHError(401, msg ?: @"Нужен вход в FogHub"));
                return;
            }
            [weakSelf getPath:path query:query completion:completion];
        }];
    }];
}

#pragma mark - Авторизация

- (void)clearCookies {
    NSHTTPCookieStorage *jar = self.session.configuration.HTTPCookieStorage;
    for (NSHTTPCookie *c in [jar.cookies copy]) [jar deleteCookie:c];
}

- (void)loginWithUsername:(NSString *)username password:(NSString *)password
               completion:(void (^)(BOOL, NSString *))completion {
    [self performLogin:username password:password completion:^(BOOL ok, NSString *msg) {
        if (ok && ![FHKeychain saveUsername:username password:password]) {
            msg = @"Вход выполнен, но Keychain не сохранил данные";
        }
        completion(ok, msg);
    }];
}

- (void)loginFromKeychain:(void (^)(BOOL, NSString *))completion {
    NSString *u = nil, *p = nil;
    if (![FHKeychain loadUsername:&u password:&p]) {
        completion(NO, @"Нужен вход в FogHub");
        return;
    }
    [self performLogin:u password:p completion:completion];
}

- (void)performLogin:(NSString *)username password:(NSString *)password completion:(void (^)(BOOL, NSString *))completion {
    [self.loginWaiters addObject:[completion copy]];
    if (self.loginRunning) return;
    self.loginRunning = YES;
    __weak FHClient *weakSelf = self;
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *msg) {
        FHClient *s = weakSelf; if (!s) return;
        s.loggedIn = ok;
        s.loginRunning = NO;
        NSArray *waiters = [s.loginWaiters copy];
        [s.loginWaiters removeAllObjects];
        for (void (^w)(BOOL, NSString *) in waiters) w(ok, msg);
    };
    [self getPath:@"/site/login" query:nil completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !resp) { finish(NO, err.localizedDescription ?: @"Нет связи с foghub.ru"); return; }
        if ([FHClient isRedirect:resp]) { finish(YES, nil); return; }  // Уже авторизован по cookie _identity
        NSString *csrf = [FHParser csrfToken:body];
        if (!csrf) { finish(NO, @"На странице входа нет CSRF-токена"); return; }
        [weakSelf postPath:@"/site/login" query:nil form:@[
            @[@"_csrf", csrf],
            @[@"LoginForm[username]", username],
            @[@"LoginForm[password]", password],
            @[@"LoginForm[rememberMe]", @"1"],
        ] completion:^(NSHTTPURLResponse *r2, NSString *b2, NSData *d2, NSError *e2) {
            if (e2 || !r2) { finish(NO, e2.localizedDescription ?: @"Нет связи с foghub.ru"); return; }
            BOOL ok = [FHClient isRedirect:r2] && [[FHClient location:r2] rangeOfString:@"login"].location == NSNotFound;
            finish(ok, ok ? nil : @"Неверный логин или пароль");
        }];
    }];
}

- (void)logout {
    [FHKeychain clear];
    [self clearCookies];
    [self.moonlight removeAllObjects];
    self.loggedIn = NO;
    self.lastBalance = nil;
}

#pragma mark - Запросы без списаний

- (void)fetchList:(FHListMode)mode page:(NSInteger)page search:(NSString *)search
       completion:(void (^)(NSArray<FHPc *> *, BOOL, NSError *))completion {
    NSMutableDictionary *q = [@{@"mode": [@(mode) stringValue], @"page": [@(MAX(page, 1)) stringValue], @"per-page": @"24"} mutableCopy];
    if (search.length) q[@"PcSearch[name]"] = search;
    FHResponseBlock done = ^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !resp) { completion(nil, NO, err ?: FHError(0, @"Нет ответа")); return; }
        if (resp.statusCode != 200) { completion(nil, NO, FHError(resp.statusCode, [NSString stringWithFormat:@"HTTP %ld", (long)resp.statusCode])); return; }
        NSString *bal = [FHParser balanceFromPage:body]; if (bal) self.lastBalance = bal;
        completion([FHParser parseCards:body], [FHParser hasNextPage:body currentPage:MAX(page, 1)], nil);
    };
    if (mode == FHListModeFavorites) [self authGetPath:@"/pc/list" query:q completion:done];
    else [self getPath:@"/pc/list" query:q completion:done];
}

- (void)fetchPc:(NSInteger)pcId completion:(void (^)(FHPc *, NSError *))completion {
    [self fetchPreview:pcId completion:^(FHPc *pc, NSArray<FHGame *> *games, NSError *error) {
        completion(pc, error);
    }];
}

- (void)fetchPreview:(NSInteger)pcId completion:(void (^)(FHPc *, NSArray<FHGame *> *, NSError *))completion {
    [self getPath:@"/pc/preview" query:@{@"id": [@(pcId) stringValue]} completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !resp) { completion(nil, nil, err ?: FHError(0, @"Нет ответа")); return; }
        FHPc *pc = [FHParser parsePc:body pcId:pcId];
        NSString *addr = [FHParser moonlightAddressFromPreview:body];
        if (addr) self.previewMoonlight[@(pcId)] = addr;
        NSArray<FHGame *> *games = [FHParser parsePcGames:body];
        if (games.count) self.pcGames[@(pcId)] = games;
        completion(pc, games, pc ? nil : FHError(404, @"ПК не найден на странице"));
    }];
}

- (NSString *)previewMoonlightAddress:(NSInteger)pcId { return self.previewMoonlight[@(pcId)]; }

- (NSString *)bestMoonlightAddress:(NSInteger)pcId {
    NSString *a = self.moonlight[@(pcId)];
    if (a) {
        NSRange r = [a rangeOfString:@"://"];
        return r.location == NSNotFound ? a : [a substringFromIndex:NSMaxRange(r)];
    }
    return self.previewMoonlight[@(pcId)];
}

- (NSArray<FHGame *> *)cachedGamesForPc:(NSInteger)pcId { return self.pcGames[@(pcId)]; }

- (void)searchGames:(NSString *)query page:(NSInteger)page completion:(void (^)(NSArray<FHGame *> *, BOOL, NSError *))completion {
    NSMutableDictionary *q = [@{@"page": [@(MAX(page, 1)) stringValue], @"per-page": @"24"} mutableCopy];
    if (query.length) q[@"GameSearch[name]"] = query;
    [self getPath:@"/game/list" query:q completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !resp) { completion(nil, NO, err ?: FHError(0, @"Нет ответа")); return; }
        if (resp.statusCode != 200) { completion(nil, NO, FHError(resp.statusCode, [NSString stringWithFormat:@"HTTP %ld", (long)resp.statusCode])); return; }
        completion([FHParser parseGameCards:body], [FHParser hasNextPage:body currentPage:MAX(page, 1)], nil);
    }];
}

- (void)fetchPcsForGame:(NSInteger)gameId mode:(FHListMode)mode page:(NSInteger)page search:(NSString *)search
             completion:(void (^)(NSArray<FHPc *> *, BOOL, NSError *))completion {
    NSMutableDictionary *q = [@{@"id": [@(gameId) stringValue], @"mode": [@(mode) stringValue],
                                @"page": [@(MAX(page, 1)) stringValue], @"per-page": @"24"} mutableCopy];
    if (search.length) q[@"PcSearch[name]"] = search;
    FHResponseBlock done = ^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err || !resp) { completion(nil, NO, err ?: FHError(0, @"Нет ответа")); return; }
        if (resp.statusCode != 200) { completion(nil, NO, FHError(resp.statusCode, [NSString stringWithFormat:@"HTTP %ld", (long)resp.statusCode])); return; }
        completion([FHParser parseCards:body], [FHParser hasNextPage:body currentPage:MAX(page, 1)], nil);
    };
    if (mode == FHListModeFavorites) [self authGetPath:@"/game/preview" query:q completion:done];
    else [self getPath:@"/game/preview" query:q completion:done];
}

- (void)activeSessionForPc:(NSInteger)pcId completion:(void (^)(FHSession *, NSError *))completion {
    [self fetchSessions:^(NSArray<FHSession *> *sessions, NSError *error) {
        if (error) { completion(nil, error); return; }
        for (FHSession *s in sessions) {
            if (s.active && (pcId == 0 || s.pcId == pcId)) { completion(s, nil); return; }
        }
        completion(nil, nil);
    }];
}

- (void)fetchBalance:(void (^)(NSString *, NSError *))completion {
    [self authGetPath:@"/user/balance" query:nil completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, err); return; }
        NSString *b = [FHParser balanceFromJSON:data] ?: [FHParser balanceFromPage:body];
        if (b) self.lastBalance = b;
        completion(b, b ? nil : FHError(0, @"Баланс не найден"));
    }];
}

- (void)fetchSessions:(void (^)(NSArray<FHSession *> *, NSError *))completion {
    [self authGetPath:@"/session/list" query:nil completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, err); return; }
        NSString *bal = [FHParser balanceFromPage:body]; if (bal) self.lastBalance = bal;
        if (![FHParser isSessionListPage:body]) {   // Нераспознанную страницу нельзя считать пустым списком сессий
            completion(nil, FHError(502, [NSString stringWithFormat:@"Список сессий не распознан (HTTP %ld, «%@»)",
                                          (long)resp.statusCode, [FHParser pageTitle:body] ?: @"без заголовка"]));
            return;
        }
        completion([FHParser parseSessions:body], nil);
    }];
}

- (void)fetchRateLinks:(void (^)(NSArray<FHRateLink *> *, NSError *))completion {
    [self authGetPath:@"/" query:nil completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, err); return; }
        completion([FHParser rateLinks:body], nil);
    }];
}

- (void)fetchPlayForm:(NSInteger)pcId completion:(void (^)(NSString *address, NSString *csrf, NSError *err))completion {
    [self authGetPath:@"/pc/play" query:@{@"id": [@(pcId) stringValue]} completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, nil, err); return; }
        NSString *addr = [FHParser moonlightURL:body];
        NSString *csrf = [FHParser csrfToken:body];
        if (addr) self.moonlight[@(pcId)] = addr;
        if (!addr || !csrf) { completion(addr, csrf, FHError(409, [FHClient playFormProblem:resp body:body])); return; }
        completion(addr, csrf, nil);
    }];
}

/// Объясняет, почему GET /pc/play не вернул форму брони.
+ (NSString *)playFormProblem:(NSHTTPURLResponse *)resp body:(NSString *)body {
    NSMutableString *s = [NSMutableString stringWithString:@"Форма брони не пришла: "];
    NSString *loc = [FHClient location:resp];
    if ([FHClient isRedirect:resp]) {
        [s appendFormat:@"сайт перенаправил (HTTP %ld) на %@", (long)resp.statusCode, loc.length ? loc : @"?"];
        if ([FHParser playSucceeded:loc]) [s appendString:@". Похоже, на этом ПК уже идёт ваша сессия"];
        else if ([loc containsString:@"/pc/preview"] || [loc containsString:@"/pc/list"]) [s appendString:@". Обычно так бывает, если ПК занят или FH на нём недоступен"];
    } else {
        [s appendFormat:@"HTTP %ld, страница «%@»", (long)resp.statusCode, [FHParser pageTitle:body] ?: @"без заголовка"];
        FHPlayForm *f = [FHParser parsePlayForm:body ?: @""];
        if (f.resume) [s appendString:@". Это вариант «Продолжить» (вы уже играли на этом ПК): в нём нет адреса и PIN"];
    }
    NSArray *msgs = [FHParser siteMessages:body];
    if (msgs.count) [s appendFormat:@". Сайт: «%@»", [msgs componentsJoinedByString:@"»; «"]];
    return s;
}

- (void)fetchMoonlightAddress:(NSInteger)pcId completion:(void (^)(NSString *, NSError *))completion {
    [self fetchPlayForm:pcId completion:^(NSString *address, NSString *csrf, NSError *err) {
        completion(address, address ? nil : err);
    }];
}

- (NSString *)cachedMoonlightAddress:(NSInteger)pcId {
    return self.moonlight[@(pcId)];
}

#pragma mark - Платные действия и сессии

- (void)bookPc:(NSInteger)pcId pin:(NSString *)pin completion:(void (^)(BOOL, NSString *))completion {
    __weak FHClient *weakSelf = self;
    // Сначала читаем свежие _csrf и moonlight_url без брони, затем отправляем один POST.
    // Если сайт открыл «Продолжить» (без поля PIN), запрашиваем обычную форму по ссылке "&resume=0".
    void (^post)(FHPlayForm *) = ^(FHPlayForm *form) {
        [weakSelf submitPlayForm:form pcId:pcId pin:pin useBonus:NO completion:^(FHBookingResult *r) {
            NSString *address = form.moonlightURL ?: @"";
            if (r.outcome == FHBookingOutcomeBooked) { completion(YES, address); return; }
            [weakSelf checkSessionForPc:pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
                if (check == FHSessionCheckActive) { completion(YES, address); return; }
                completion(NO, [NSString stringWithFormat:@"%@\n%@", [r summary], note]);
            }];
        }];
    };
    [self fetchPlayFormInfo:pcId resumeOff:NO completion:^(FHPlayForm *form, NSError *err) {
        if (form.hasPin && form.csrf) { post(form); return; }
        if (!form.resume) { completion(NO, err.localizedDescription ?: @"Форма игры недоступна"); return; }
        [weakSelf fetchPlayFormInfo:pcId resumeOff:YES completion:^(FHPlayForm *f2, NSError *e2) {
            if (f2.hasPin && f2.csrf) { post(f2); return; }
            completion(NO, e2.localizedDescription ?: @"Сайт не дал форму с PIN");
        }];
    }];
}

- (void)fetchPlayFormInfo:(NSInteger)pcId resumeOff:(BOOL)resumeOff completion:(void (^)(FHPlayForm *, NSError *))completion {
    NSMutableDictionary *q = [@{@"id": [@(pcId) stringValue]} mutableCopy];
    if (resumeOff) q[@"resume"] = @"0";
    [self authGetPath:@"/pc/play" query:q completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(nil, err); return; }
        FHPlayForm *form = [FHParser parsePlayForm:body ?: @""];
        if (form.moonlightURL) self.moonlight[@(pcId)] = form.moonlightURL;
        NSString *variant = !form ? @"формы нет" : form.resume ? @"форма «Продолжить» (Pc[resume]=1, без PIN)"
                          : form.hasPin ? @"обычная форма (moonlight_url + PIN)" : @"неизвестный вариант формы";
        NSString *bonus = form.bonusOffered ? [NSString stringWithFormat:@"бонус: сайт предлагает «%@»", form.bonusLabel ?: @"использовать"] : @"бонус: выбора нет";
        [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"GET /pc/play?id=%ld%@: %@; поля: %@; %@%@", (long)pcId,
                                              resumeOff ? @"&resume=0" : @"", variant,
                                              [form.fieldNames componentsJoinedByString:@", "] ?: @"-", bonus,
                                              form.resumeOffPath ? @"; есть ссылка «подключите его снова» (&resume=0)" : @""]];
        if (!form || !form.csrf || (!form.resume && !form.hasPin) || (form.hasPin && !form.moonlightURL)) {
            completion(form, FHError(409, [FHClient playFormProblem:resp body:body]));
            return;
        }
        completion(form, nil);
    }];
}

- (void)submitPlayForm:(FHPlayForm *)form pcId:(NSInteger)pcId pin:(NSString *)pin useBonus:(BOOL)useBonus
            completion:(void (^)(FHBookingResult *))completion {
    NSString *pin4 = pin.length > 4 ? [pin substringToIndex:4] : (pin ?: @"");
    if (pin4.length) [FHDiagLog addSecret:pin4];
    if (form.csrf.length) [FHDiagLog addSecret:form.csrf];
    // Используем action формы, только если он ведёт на /pc/play этого же ПК; иначе идём на /pc/play?id=N.
    NSString *path = @"/pc/play";
    NSMutableDictionary *q = [@{@"id": [@(pcId) stringValue]} mutableCopy];
    NSURLComponents *c = [NSURLComponents componentsWithString:form.action ?: @""];
    if ([c.path isEqualToString:@"/pc/play"]) {
        NSMutableDictionary *aq = [NSMutableDictionary dictionary];
        for (NSURLQueryItem *it in c.queryItems) if (it.value) aq[it.name] = it.value;
        if ([aq[@"id"] integerValue] == pcId) q = aq;
    }
    NSArray *fields = [form postFieldsWithPin:(form.hasPin ? pin4 : nil) useBonus:useBonus];
    NSString *sentBonus = @"0";
    for (NSArray *kv in fields) if ([kv[0] isEqualToString:@"Pc[use_bonus]"]) sentBonus = kv[1];
    [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"POST %@ (%@): поля %@; PIN %@; Pc[use_bonus]=%@ (%@)",
                                          form.action ?: @"/pc/play", form.resume ? @"«Продолжить»" : @"обычная форма",
                                          [[FHPlayForm namesOf:fields] componentsJoinedByString:@", "],
                                          form.hasPin ? [NSString stringWithFormat:@"%lu симв.", (unsigned long)pin4.length] : @"не нужен",
                                          sentBonus, [sentBonus isEqualToString:@"1"] ? @"списать бонусные минуты" : @"накапливать"]];
    __weak FHClient *weakSelf = self;
    [self postPath:path query:q form:fields completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *e2) {
        FHBookingResult *r = [FHClient bookingResult:resp body:body error:e2];
        if (r.outcome == FHBookingOutcomeNotLoggedIn) weakSelf.loggedIn = NO;
        [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"итог POST: outcome=%ld; %@", (long)r.outcome, [r summary]]];
        completion(r);
    }];
}

+ (FHBookingResult *)bookingResult:(NSHTTPURLResponse *)resp body:(NSString *)body error:(NSError *)e2 {
    FHBookingResult *r = [FHBookingResult new];
    r.error = e2;
    r.httpStatus = resp.statusCode;
    r.location = resp ? [FHClient location:resp] : nil;
    if (r.location.length == 0) r.location = nil;
    r.finalURL = resp.URL.absoluteString;
    r.pageTitle = [FHParser pageTitle:body ?: @""];
    r.siteMessages = [FHParser siteMessages:body ?: @""];
    r.outcome = resp ? [FHParser bookingOutcomeForStatus:resp.statusCode location:r.location body:body] : FHBookingOutcomeUnknown;
    return r;
}

- (void)postBookingPc:(NSInteger)pcId address:(NSString *)address csrf:(NSString *)csrf pin:(NSString *)pin
           completion:(void (^)(FHBookingResult *))completion {
    NSString *pin4 = pin.length > 4 ? [pin substringToIndex:4] : (pin ?: @"");
    [FHDiagLog addSecret:pin4];
    __weak FHClient *weakSelf = self;
    [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"POST /pc/play?id=%ld: moonlight_url=%@, PIN %lu симв.",
                                          (long)pcId, address, (unsigned long)pin4.length]];
    [self postPath:@"/pc/play" query:@{@"id": [@(pcId) stringValue]} form:@[
        @[@"_csrf", csrf],
        @[@"moonlight_url", address],
        @[@"Pc[pin]", pin4],
        @[@"Pc[use_bonus]", @"0"],
    ] completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *e2) {
        FHBookingResult *r = [FHBookingResult new];
        r.error = e2;
        r.httpStatus = resp.statusCode;
        r.location = resp ? [FHClient location:resp] : nil;
        if (r.location.length == 0) r.location = nil;
        r.finalURL = resp.URL.absoluteString;
        r.pageTitle = [FHParser pageTitle:body ?: @""];
        r.siteMessages = [FHParser siteMessages:body ?: @""];
        r.outcome = resp ? [FHParser bookingOutcomeForStatus:resp.statusCode location:r.location body:body] : FHBookingOutcomeUnknown;
        if (r.outcome == FHBookingOutcomeNotLoggedIn) weakSelf.loggedIn = NO;
        [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"итог POST: outcome=%ld; %@", (long)r.outcome, [r summary]]];
        completion(r);
    }];
}

- (void)checkSessionForPc:(NSInteger)pcId attempts:(NSInteger)attempts interval:(NSTimeInterval)interval
               completion:(void (^)(FHSessionCheck, FHSession *, NSString *))completion {
    __weak FHClient *weakSelf = self;
    __block NSInteger tries = 0, readOK = 0;
    __block NSString *lastError = nil;
    __block void (^attempt)(void);
    void (^attemptBlock)(void) = ^{
        tries += 1;
        [weakSelf fetchSessions:^(NSArray<FHSession *> *sessions, NSError *error) {
            if (error) {
                lastError = error.localizedDescription;
            } else {
                readOK += 1;
                for (FHSession *s in sessions) {
                    if (s.active && s.pcId == pcId) {
                        NSString *n = [NSString stringWithFormat:@"В /session/list есть активная сессия %ld на этом ПК.", (long)s.sessionId];
                        [[FHDiagLog shared] add:@"book" text:n];
                        attempt = nil;
                        completion(FHSessionCheckActive, s, n);
                        return;
                    }
                }
                NSUInteger active = [[sessions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"active == YES"]] count];
                [[FHDiagLog shared] add:@"book" text:[NSString stringWithFormat:@"проверка %ld/%ld: строк %lu, активных %lu, на ПК %ld нет",
                                                      (long)tries, (long)attempts, (unsigned long)sessions.count, (unsigned long)active, (long)pcId]];
            }
            if (tries < attempts) {
                void (^next)(void) = attempt;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (next) next(); });
                return;
            }
            attempt = nil;
            if (readOK == tries) {
                completion(FHSessionCheckNone, nil, [NSString stringWithFormat:@"Список сессий прочитан %ld раз за ~%.0f с: активной сессии на этом ПК нет.",
                                                     (long)tries, interval * (tries - 1)]);
            } else if (readOK > 0) {
                completion(FHSessionCheckFailed, nil, [NSString stringWithFormat:@"Список сессий прочитан %ld из %ld раз (сессии нет), но не каждый раз: %@",
                                                       (long)readOK, (long)tries, lastError ?: @"ошибка"]);
            } else {
                completion(FHSessionCheckFailed, nil, [NSString stringWithFormat:@"Список сессий проверить не удалось: %@", lastError ?: @"ошибка"]);
            }
        }];
    };
    attempt = attemptBlock;
    attempt();
}

- (void)closeSession:(NSInteger)sessionId completion:(void (^)(BOOL, NSString *))completion {
    __weak FHClient *weakSelf = self;
    [self authGetPath:@"/session/close" query:@{@"id": [@(sessionId) stringValue]} completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(NO, err.localizedDescription); return; }
        [weakSelf fetchSessions:^(NSArray<FHSession *> *sessions, NSError *e2) {
            if (e2) { completion(NO, e2.localizedDescription); return; }
            for (FHSession *s in sessions) {
                if (s.sessionId == sessionId && s.active) { completion(NO, @"Сессия всё ещё активна"); return; }
            }
            completion(YES, nil);
        }];
    }];
}

- (void)rateSession:(NSInteger)sessionId stars:(NSInteger)stars message:(NSString *)message
         completion:(void (^)(BOOL, NSString *))completion {
    NSDictionary *q = @{@"id": [@(sessionId) stringValue]};
    __weak FHClient *weakSelf = self;
    [self authGetPath:@"/session/review" query:q completion:^(NSHTTPURLResponse *resp, NSString *body, NSData *data, NSError *err) {
        if (err) { completion(NO, err.localizedDescription); return; }
        NSString *csrf = [FHParser csrfToken:body];
        if (!csrf) { completion(NO, @"Форма оценки недоступна"); return; }
        NSInteger s = MAX(1, MIN(5, stars));
        [weakSelf postPath:@"/session/review" query:q form:@[
            @[@"_csrf", csrf],
            @[@"Review[rating]", [@(s) stringValue]],
            @[@"Review[message]", message ?: @""],
        ] completion:^(NSHTTPURLResponse *r2, NSString *b2, NSData *d2, NSError *e2) {
            BOOL ok = !e2 && r2 && [FHClient isRedirect:r2];
            completion(ok, ok ? nil : (e2.localizedDescription ?: @"Оценка не сохранилась"));
        }];
    }];
}

#pragma mark - Связь с Moonlight

- (NSInteger)pcIdForMoonlightAddress:(NSString *)address {
    if (address.length == 0) return 0;
    // Ищем строго по host:port: у одного владельца на одном IP часто висят несколько ПК на разных портах.
    __block NSInteger found = 0;
    void (^scan)(NSNumber *, NSString *, BOOL *) = ^(NSNumber *pcId, NSString *addr, BOOL *stop) {
        NSString *a = [addr stringByReplacingOccurrencesOfString:@"foghub://" withString:@""];
        if ([a isEqualToString:address]) {
            found = pcId.integerValue; *stop = YES;
        }
    };
    [self.moonlight enumerateKeysAndObjectsUsingBlock:scan];
    if (found == 0) [self.previewMoonlight enumerateKeysAndObjectsUsingBlock:scan];
    return found;
}

@end
