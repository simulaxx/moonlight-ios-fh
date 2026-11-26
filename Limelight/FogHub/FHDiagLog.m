//
//  FHDiagLog.m
//  Moonlight (форк FogHub)
//

#import "FHDiagLog.h"
#import "FHParser.h"

static NSMutableSet<NSString *> *sSecrets;
static NSObject *sSecretsLock;

static NSString *Replace(NSString *s, NSString *pattern, NSString *tmpl) {
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
    return rx ? [rx stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:tmpl] : s;
}

@interface FHDiagLog ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic) NSUInteger capacity;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *items;
@property (nonatomic) BOOL writeScheduled;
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
        log = [[FHDiagLog alloc] initWithPath:[dir URLByAppendingPathComponent:@"FogHubDiag.json"].path capacity:600];
    });
    return log;
}

- (instancetype)initWithPath:(NSString *)path capacity:(NSUInteger)capacity {
    if ((self = [super init])) {
        _path = [path copy];
        _capacity = MAX(capacity, (NSUInteger)1);
        _items = [NSMutableArray array];
        _header = @"";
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weakSelf flush];
    });
}

- (void)flush {
    NSArray *copy;
    @synchronized (self) { copy = [self.items copy]; self.writeScheduled = NO; }
    NSData *d = [NSJSONSerialization dataWithJSONObject:copy options:0 error:nil];
    [d writeToFile:self.path options:NSDataWritingAtomic error:nil];
}

- (void)clear {
    @synchronized (self) { [self.items removeAllObjects]; }
    [self flush];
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
    // Токены и данные входа в HTML, JS, заголовках и параметрах запроса
    s = Replace(s, @"(name=\"_csrf\"\\s+value=\")[^\"]*", @"$1***");
    s = Replace(s, @"(<meta name=\"csrf-token\" content=\")[^\"]*", @"$1***");
    s = Replace(s, @"(['\"]?X-CSRF-Token['\"]?\\s*[:=]\\s*['\"]?)[^'\",}\\s]+", @"$1***");
    s = Replace(s, @"\\b(_csrf|_identity|PHPSESSID|csrf-token)=([^&;\\s,\"]+)", @"$1=***");
    s = Replace(s, @"(LoginForm\\[(?:username|password)\\]=)[^&\\s]*", @"$1***");
    s = Replace(s, @"(name=\"LoginForm\\[(?:username|password)\\]\"[^>]*value=\")[^\"]*", @"$1***");
    // Идентификаторы пользователя на страницах сайта
    s = Replace(s, @"(Выход\\s*\\()[^)]*\\)", @"$1***)");
    s = Replace(s, @"[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}", @"***@***");
    s = Replace(s, @"(/users/)[^/\\s\"]+", @"$1***");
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
        if ([lk containsString:@"csrf"] || [lk containsString:@"password"] || [lk containsString:@"username"] || [lk containsString:@"identity"]) {
            v = @"***";
        } else if ([lk containsString:@"pin"]) {
            v = [NSString stringWithFormat:@"<%lu симв.>", (unsigned long)v.length];
        }
        [parts addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
    }
    return [self mask:[parts componentsJoinedByString:@"&"]];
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
    if ([FHParser isPlayForm:html]) [bits addObject:@"это форма /pc/play"];
    else if ([FHParser parsePlayForm:html].resume) [bits addObject:@"это форма /pc/play «Продолжить» (уже играли на ПК; без адреса и PIN)"];
    if ([FHParser isLoginPage:html]) [bits addObject:@"это страница входа"];
    if ([FHParser isSessionListPage:html]) [bits addObject:[NSString stringWithFormat:@"список сессий: %lu строк", (unsigned long)[FHParser parseSessions:html].count]];
    return [self mask:[bits componentsJoinedByString:@"; "]];
}

+ (NSString *)bodyExcerpt:(NSString *)body limit:(NSUInteger)limit {
    NSString *s = body ?: @"";
    NSRange main = [s rangeOfString:@"<main"];
    if (main.location != NSNotFound) s = [s substringFromIndex:main.location];
    s = Replace(s, @"<script.*?</script>|<style.*?</style>|<svg.*?</svg>", @"");
    s = [self mask:s];   // Маскируем до сжатия пробелов, чтобы шаблоны продолжали совпадать
    s = Replace(s, @"\\s+", @" ");
    if (s.length > limit) s = [[s substringToIndex:limit] stringByAppendingString:@" …[обрезано]"];
    return s;
}

@end
