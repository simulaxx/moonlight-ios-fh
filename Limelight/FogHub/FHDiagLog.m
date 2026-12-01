//
//  FHDiagLog.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHDiagLog.h"
#import "FHParser.h"

static NSMutableSet<NSString *> *sSecrets;
static NSObject *sSecretsLock;
// Ключ очереди, чтобы flush/clear не делали dispatch_sync сами на себя (см. writeNowOnIoQueue).
static char kFHDiagLogQueueKey;

static NSString *Replace(NSString *s, NSString *pattern, NSString *tmpl) {
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
    return rx ? [rx stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:tmpl] : s;
}

static BOOL IsSensitiveJSONKey(NSString *key) {
    NSString *lk = key.lowercaseString;
    if ([@[@"authorization", @"token", @"access_token", @"api_token", @"two_factor_token", @"refresh_token",
           @"password", @"new_password", @"current_password", @"code", @"login", @"username", @"email",
           @"_csrf", @"csrf", @"csrf_token", @"pin", @"bearer",
           @"url_moonlight", @"moonlight_url"] containsObject:lk]) {
        return YES;
    }
    return [lk containsString:@"password"] || [lk containsString:@"token"] || [lk containsString:@"secret"]
        || [lk containsString:@"cookie"] || [lk containsString:@"email"] || [lk containsString:@"pin_code"]
        || [lk containsString:@"user_login"] || [lk containsString:@"2fa_code"] || [lk containsString:@"api_key"];
}

static id RedactJSONObject(id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:[(NSDictionary *)obj count]];
        [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
            NSString *ks = [k isKindOfClass:[NSString class]] ? k : [k description];
            if ([ks.lowercaseString isEqualToString:@"pin"]) {
                NSUInteger len = [v isKindOfClass:[NSString class]] ? [(NSString *)v length]
                    : ([v respondsToSelector:@selector(stringValue)] ? [[v stringValue] length] : 0);
                out[k] = len > 0 ? [NSString stringWithFormat:@"<%lu симв.>", (unsigned long)len] : @"***";
            } else if (IsSensitiveJSONKey(ks)) {
                out[k] = @"***";
            } else {
                out[k] = RedactJSONObject(v);
            }
        }];
        return out;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:[(NSArray *)obj count]];
        for (id item in (NSArray *)obj) [out addObject:RedactJSONObject(item)];
        return out;
    }
    return obj;
}

@interface FHDiagLog ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic) NSUInteger capacity;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *items;
@property (nonatomic) BOOL writeScheduled;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
/// Внутренняя запись: вызывать только на ioQueue, без dispatch_sync, иначе самодедлок.
- (void)writeNowOnIoQueue;
@end

@implementation FHDiagLog

+ (void)initialize {
    if (self == [FHDiagLog class]) {
        sSecrets = [NSMutableSet set];
        sSecretsLock = [NSObject new];
    }
}

+ (instancetype)shared {
    static FHDiagLog *log; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *dir = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *fileURL = [dir URLByAppendingPathComponent:@"FogHubDiag.json"];
        [fileURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        log = [[FHDiagLog alloc] initWithPath:fileURL.path capacity:600];
    });
    return log;
}

- (instancetype)initWithPath:(NSString *)path capacity:(NSUInteger)capacity {
    if ((self = [super init])) {
        _path = [path copy];
        _capacity = MAX(capacity, (NSUInteger)1);
        _items = [NSMutableArray array];
        _header = @"";
        _ioQueue = dispatch_queue_create("ru.foghub.moonlight.diaglog.io", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_ioQueue, &kFHDiagLogQueueKey, &kFHDiagLogQueueKey, NULL);
        NSData *d = [NSData dataWithContentsOfFile:path];
        NSArray *saved = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([saved isKindOfClass:[NSArray class]]) {
            for (id e in saved) if ([e isKindOfClass:[NSDictionary class]]) [_items addObject:e];
            while (_items.count > _capacity) [_items removeObjectAtIndex:0];
        }
    }
    return self;
}

- (NSArray *)entries { @synchronized (self) { return [self.items copy]; } }

+ (NSString *)now {
    static NSDateFormatter *f; static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS ZZZZZ";
    });
    @synchronized (f) { return [f stringFromDate:[NSDate date]]; }
}

- (void)add:(NSString *)category text:(NSString *)text {
    NSDictionary *e = @{@"t": [FHDiagLog now], @"cat": category ?: @"", @"text": [FHDiagLog mask:text ?: @""]};
    @synchronized (self) {
        [self.items addObject:e];
        while (self.items.count > self.capacity) [self.items removeObjectAtIndex:0];
        if (self.writeScheduled) return;
        self.writeScheduled = YES;
    }
    __weak FHDiagLog *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), self.ioQueue, ^{
        // Уже на ioQueue: вызываем внутреннюю запись напрямую, без flush (там dispatch_sync).
        FHDiagLog *s = weakSelf;
        if (!s) return;
        [s writeNowOnIoQueue];
    });
}

- (void)writeSnapshot:(NSArray *)snapshot {
    NSData *d = [NSJSONSerialization dataWithJSONObject:snapshot ?: @[] options:0 error:nil];
    if (!d || self.path.length == 0) return;
    [d writeToFile:self.path options:(NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication) error:nil];
    NSURL *u = [NSURL fileURLWithPath:self.path];
    [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
}

/// Копирует элементы и пишет снимок. Вызывать только уже будучи на ioQueue.
- (void)writeNowOnIoQueue {
    NSArray *copy;
    @synchronized (self) { copy = [self.items copy]; self.writeScheduled = NO; }
    [self writeSnapshot:copy];
}

- (void)flush {
    // Безопасно с любого потока: если уже на ioQueue, пишем напрямую, иначе sync-семантика
    // (нужна, например, экспорту) через dispatch_sync с другого потока.
    if (dispatch_get_specific(&kFHDiagLogQueueKey)) {
        [self writeNowOnIoQueue];
        return;
    }
    __weak FHDiagLog *weakSelf = self;
    dispatch_sync(self.ioQueue, ^{
        FHDiagLog *s = weakSelf;
        if (!s) return;
        [s writeNowOnIoQueue];
    });
}

- (void)clear {
    @synchronized (self) { [self.items removeAllObjects]; self.writeScheduled = NO; }
    if (dispatch_get_specific(&kFHDiagLogQueueKey)) {
        [self writeSnapshot:@[]];
        return;
    }
    __weak FHDiagLog *weakSelf = self;
    dispatch_async(self.ioQueue, ^{
        FHDiagLog *s = weakSelf;
        if (!s) return;
        [s writeSnapshot:@[]];
    });
}

- (NSString *)exportText {
    NSMutableString *out = [NSMutableString string];
    if (self.header.length) [out appendFormat:@"%@\n\n", self.header];
    for (NSDictionary *e in self.entries) {
        [out appendFormat:@"[%@] %@: %@\n", e[@"t"], e[@"cat"], [FHDiagLog mask:e[@"text"] ?: @""]];
    }
    return out;
}

#pragma mark - Маскирование

+ (void)addSecret:(NSString *)secret {
    if (secret.length == 0) return;
    @synchronized (sSecretsLock) { [sSecrets addObject:secret]; }
}

+ (NSString *)mask:(NSString *)text {
    NSString *s = text ?: @"";
    // Заголовки и Bearer-токены API
    s = Replace(s, @"(Authorization\\s*:\\s*Bearer\\s+)[^\\s\"'\\n,;]+", @"$1***");
    s = Replace(s, @"(Authorization\\s*:\\s*)[^\\s\"'\\n,;]+", @"$1***");
    s = Replace(s, @"\\b(Bearer\\s+)[A-Za-z0-9._\\-+=:/]+", @"$1***");
    // Поля JSON (token, two_factor_token, password, secret, code, pin, login, username, email, authorization, url_moonlight)
    s = Replace(s, @"(\"[^\"]*(?:authorization|token|password|secret|email|api_key)[^\"]*\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\"", @"$1\"***\"");
    s = Replace(s, @"(\"(?:code|pin|login|username|user_login|pin_code|2fa_code|url_moonlight|moonlight_url)\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\"", @"$1\"***\"");
    s = Replace(s, @"(\"(?:code|pin|two_factor_token|token|password)\"\\s*:\\s*)\\d+", @"$1\"***\"");
    // Query-параметры с секретами
    s = Replace(s, @"([?&](?:token|access_token|refresh_token|two_factor_token|secret|password|code|pin|login|username|email)=)[^&\\s\"']+", @"$1***");
    // Токены и данные входа в HTML, JS, заголовках и параметрах форм
    s = Replace(s, @"(name=\"_csrf\"\\s+value=\")[^\"]*", @"$1***");
    s = Replace(s, @"(<meta name=\"csrf-token\" content=\")[^\"]*", @"$1***");
    s = Replace(s, @"(name=\"moonlight_url\"[^>]*value=\")[^\"]*", @"$1***");
    s = Replace(s, @"(foghub://)[^\\s\"'<>&]+", @"$1***");
    s = Replace(s, @"(['\"]?X-CSRF-Token['\"]?\\s*[:=]\\s*['\"]?)[^'\",}\\s]+", @"$1***");
    s = Replace(s, @"\\b(_csrf|_identity|PHPSESSID|csrf-token)=([^&;\\s,\"]+)", @"$1=***");
    s = Replace(s, @"(LoginForm\\[(?:username|password)\\]=)[^&\\s]*", @"$1***");
    s = Replace(s, @"(name=\"LoginForm\\[(?:username|password)\\]\"[^>]*value=\")[^\"]*", @"$1***");
    // Идентификаторы пользователя на страницах сайта
    s = Replace(s, @"(Выход\\s*\\()[^)]*\\)", @"$1***)");
    s = Replace(s, @"[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}", @"***@***");
    s = Replace(s, @"(/users/)[^/\\s\"]+", @"$1***");
    s = Replace(s, @"\\b(?:\\d{1,3}\\.){3}\\d{1,3}(?::(\\d{1,5}))?\\b", @"<ip>:$1");
    s = Replace(s, @"<ip>:(?=[^0-9]|$)", @"<ip>");
    NSArray *secrets;
    @synchronized (sSecretsLock) { secrets = [sSecrets allObjects]; }
    for (NSString *sec in secrets) {
        NSString *p = [NSString stringWithFormat:@"(?<![0-9A-Za-z])%@(?![0-9A-Za-z])", [NSRegularExpression escapedPatternForString:sec]];
        s = Replace(s, p, [NSString stringWithFormat:@"<%lu симв.>", (unsigned long)sec.length]);
    }
    return s;
}

+ (NSString *)maskFormBody:(NSString *)body {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *pair in [body componentsSeparatedByString:@"&"]) {
        if (pair.length == 0) continue;
        NSRange eq = [pair rangeOfString:@"="];
        NSString *k = eq.location == NSNotFound ? pair : [pair substringToIndex:eq.location];
        NSString *v = eq.location == NSNotFound ? @"" : [pair substringFromIndex:NSMaxRange(eq)];
        k = [[k stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding] ?: k;
        v = [[v stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding] ?: v;
        NSString *lk = k.lowercaseString;
        if ([lk containsString:@"csrf"] || [lk containsString:@"password"] || [lk containsString:@"username"]
            || [lk isEqualToString:@"login"] || [lk containsString:@"email"]
            || [lk containsString:@"identity"] || [lk containsString:@"token"] || [lk isEqualToString:@"code"]) {
            v = @"***";
        } else if ([lk containsString:@"pin"]) {
            v = [NSString stringWithFormat:@"<%lu симв.>", (unsigned long)v.length];
        }
        [parts addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
    }
    return [self mask:[parts componentsJoinedByString:@"&"]];
}

+ (NSString *)maskJSONBody:(NSString *)body {
    if (body.length == 0) return @"";
    NSData *d = [body dataUsingEncoding:NSUTF8StringEncoding];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (obj) {
        id redacted = RedactJSONObject(obj);
        NSData *out = [NSJSONSerialization dataWithJSONObject:redacted options:0 error:nil];
        NSString *s = out ? [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] : nil;
        if (s) return [self mask:s];
    }
    return [self mask:body];
}

+ (NSString *)maskCookieHeader:(NSString *)setCookie {
    NSMutableArray *names = [NSMutableArray array];
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:@"(?:^|,)\\s*([A-Za-z0-9_\\-\\.]+)=" options:0 error:nil];
    for (NSTextCheckingResult *m in [rx matchesInString:setCookie ?: @"" options:0 range:NSMakeRange(0, setCookie.length)]) {
        NSString *n = [setCookie substringWithRange:[m rangeAtIndex:1]];
        NSString *ln = n.lowercaseString;
        if ([@[@"path", @"expires", @"max-age", @"domain", @"samesite"] containsObject:ln]) continue;
        if (![names containsObject:n]) [names addObject:n];
    }
    return [names componentsJoinedByString:@", "];
}

+ (NSString *)htmlExtract:(NSString *)html {
    if (html.length == 0) return @"(пустое тело)";
    NSMutableArray *bits = [NSMutableArray array];
    NSString *title = [FHParser pageTitle:html];
    if (title) [bits addObject:[NSString stringWithFormat:@"title=«%@»", title]];
    NSRegularExpression *h1 = [NSRegularExpression regularExpressionWithPattern:@"<h1[^>]*>(.*?)</h1>" options:NSRegularExpressionDotMatchesLineSeparators error:nil];
    NSTextCheckingResult *m = [h1 firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
    if (m) [bits addObject:[NSString stringWithFormat:@"h1=«%@»", [FHParser htmlText:[html substringWithRange:[m rangeAtIndex:1]]]]];
    NSArray *msgs = [FHParser siteMessages:html];
    [bits addObject:msgs.count ? [NSString stringWithFormat:@"сообщения сайта: %@", [msgs componentsJoinedByString:@" | "]] : @"сообщений сайта нет"];
    NSArray *forms = [FHParser formActions:html];
    if (forms.count) [bits addObject:[NSString stringWithFormat:@"формы: %@", [forms componentsJoinedByString:@", "]]];
    if ([html rangeOfString:@"name=\"moonlight_url\""].location != NSNotFound) [bits addObject:@"есть поле moonlight_url"];
    if ([FHParser isLoginPage:html]) [bits addObject:@"это страница входа"];
    return [self mask:[bits componentsJoinedByString:@"; "]];
}

+ (NSString *)bodyExcerpt:(NSString *)body limit:(NSUInteger)limit {
    NSString *s = body ?: @"";
    NSRange main = [s rangeOfString:@"<main"];
    if (main.location != NSNotFound) s = [s substringFromIndex:main.location];
    s = Replace(s, @"<script.*?</script>|<style.*?</style>|<svg.*?</svg>", @"");
    s = [self mask:s];   // Маскируем до сжатия пробелов и снятия тегов, чтобы шаблоны продолжали совпадать
    s = Replace(s, @"<[^>]+>", @" ");
    s = Replace(s, @"\\s+", @" ");
    if (s.length > limit) s = [[s substringToIndex:limit] stringByAppendingString:@" …[обрезано]"];
    return s;
}

@end
