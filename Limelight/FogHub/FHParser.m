//
//  FHParser.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHParser.h"

static NSRegularExpression *RX(NSString *pattern) {
    NSError *err = nil;
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:NSRegularExpressionDotMatchesLineSeparators
                                                                          error:&err];
    NSCAssert(rx != nil, @"bad regex %@: %@", pattern, err);
    return rx;
}

static NSString *G(NSString *s, NSTextCheckingResult *m, NSUInteger i) {
    if (s == nil || m == nil || i >= m.numberOfRanges) return nil;
    NSRange r = [m rangeAtIndex:i];
    return r.location == NSNotFound ? nil : [s substringWithRange:r];
}

static NSTextCheckingResult *First(NSRegularExpression *rx, NSString *s) {
    if (s.length == 0) return nil;
    return [rx firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
}

static BOOL FHScanHeaderInt(NSString * _Nullable s, NSInteger *outVal) {
    if (s.length == 0) return NO;
    NSString *trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    NSScanner *sc = [NSScanner scannerWithString:trimmed];
    sc.charactersToBeSkipped = nil;
    NSInteger v = 0;
    if ([sc scanInteger:&v] && sc.isAtEnd) {
        if (outVal) *outVal = v;
        return YES;
    }
    return NO;
}

@implementation FHParser

+ (NSString *)unescape:(NSString *)s {
    if (s.length == 0) return @"";
    if ([s rangeOfString:@"&"].location == NSNotFound) return s;
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length];
    NSScanner *sc = [NSScanner scannerWithString:s];
    sc.charactersToBeSkipped = nil;
    NSDictionary *named = @{@"amp": @"&", @"lt": @"<", @"gt": @">", @"quot": @"\"", @"apos": @"'", @"nbsp": @"\u00a0", @"copy": @"\u00a9"};
    while (!sc.isAtEnd) {
        NSString *chunk = nil;
        if ([sc scanUpToString:@"&" intoString:&chunk]) [out appendString:chunk];
        if (sc.isAtEnd) break;
        NSUInteger amp = sc.scanLocation;
        NSRange semi = [s rangeOfString:@";" options:0 range:NSMakeRange(amp, MIN((NSUInteger)10, s.length - amp))];
        if (semi.location == NSNotFound) { [out appendString:@"&"]; sc.scanLocation = amp + 1; continue; }
        NSString *ent = [s substringWithRange:NSMakeRange(amp + 1, semi.location - amp - 1)];
        NSString *rep = nil;
        if ([ent hasPrefix:@"#x"] || [ent hasPrefix:@"#X"]) {
            unsigned int v = 0;
            if ([[NSScanner scannerWithString:[ent substringFromIndex:2]] scanHexInt:&v] && v > 0) {
                rep = [[NSString alloc] initWithBytes:&v length:4 encoding:NSUTF32LittleEndianStringEncoding];
            }
        } else if ([ent hasPrefix:@"#"]) {
            uint32_t v = (uint32_t)[[ent substringFromIndex:1] longLongValue];
            if (v > 0) rep = [[NSString alloc] initWithBytes:&v length:4 encoding:NSUTF32LittleEndianStringEncoding];
        } else {
            rep = named[ent];
        }
        if (rep) { [out appendString:rep]; sc.scanLocation = semi.location + 1; }
        else { [out appendString:@"&"]; sc.scanLocation = amp + 1; }
    }
    return out;
}

+ (NSString *)htmlText:(NSString *)html {
    if (html.length == 0) return @"";
    static NSRegularExpression *tag; static dispatch_once_t once;
    dispatch_once(&once, ^{ tag = RX(@"<[^>]+>"); });
    NSString *t = [tag stringByReplacingMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@""];
    t = [[self unescape:t] stringByReplacingOccurrencesOfString:@"\u00a0" withString:@" "];
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

+ (BOOL)hasPlayStation:(NSString *)previewPage {
    if (previewPage.length == 0) return NO;
    NSRegularExpression *opt = RX(@"<option value=\"\\d+\">([^<]*)</option>");
    for (NSTextCheckingResult *m in [opt matchesInString:previewPage options:0 range:NSMakeRange(0, previewPage.length)]) {
        NSString *o = [[self unescape:G(previewPage, m, 1)] lowercaseString];
        for (NSString *k in @[@"ps 5", @"playstation", @"ps5"]) {
            if ([o rangeOfString:k].location != NSNotFound) return YES;
        }
    }
    return NO;
}

+ (NSString *)csrfToken:(NSString *)page {
    if (page.length == 0) return nil;
    NSTextCheckingResult *m = First(RX(@"<meta name=\"csrf-token\" content=\"([^\"]+)\""), page);
    if (!m) m = First(RX(@"name=\"_csrf\" value=\"([^\"]+)\""), page);
    return m ? [self unescape:G(page, m, 1)] : nil;
}

+ (BOOL)isLoginPage:(NSString *)page {
    if (page.length == 0) return NO;
    return [page rangeOfString:@"id=\"login-form\""].location != NSNotFound;
}

+ (NSInteger)pcIdFromText:(NSString *)text {
    if (text.length == 0) return 0;
    NSTextCheckingResult *m = First(RX(@"foghub\\.ru/pc/(?:preview|play)\\?(?:[^#\\s]*&)?id=(\\d+)"), text);
    if (m) return [G(text, m, 1) integerValue];
    NSString *t = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length > 0 && [t rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) {
        return [t integerValue];
    }
    return 0;
}

+ (NSString *)moonlightURL:(NSString *)playForm {
    if (playForm.length == 0) return nil;
    NSTextCheckingResult *m = First(RX(@"name=\"moonlight_url\" value=\"([^\"]*)\""), playForm);
    if (!m) return nil;
    NSString *v = [self unescape:G(playForm, m, 1)];
    return v.length ? v : nil;
}

+ (NSString *)previewProbeAddress:(NSString *)previewPage {
    if (previewPage.length == 0) return nil;
    NSTextCheckingResult *m = First(RX(@"measureAverage\\(\"https?://([^\"/:]+):(\\d+)[^\"]*\"\\)"), previewPage);
    if (!m) return nil;
    return [NSString stringWithFormat:@"%@:%@", G(previewPage, m, 1), G(previewPage, m, 2)];
}

+ (NSString *)moonlightAddressFromPreview:(NSString *)previewPage {
    if (previewPage.length == 0) return nil;
    NSTextCheckingResult *m = First(RX(@"measureAverage\\(\"https?://([^\"/:]+):(\\d+)[^\"]*\"\\)"), previewPage);
    if (!m) return nil;
    NSInteger port = [G(previewPage, m, 2) integerValue];
    if (port <= 1 || port > 65535) return nil;
    return [NSString stringWithFormat:@"%@:%ld", G(previewPage, m, 1), (long)(port - 1)];
}

+ (NSArray<FHRegion *> *)parseRegions:(NSString *)page {
    NSMutableArray<FHRegion *> *out = [NSMutableArray array];
    if (page.length == 0) return out;
    NSRange selStart = [page rangeOfString:@"id=\"pcsearch-region\""];
    if (selStart.location == NSNotFound) return out;
    NSRange selEnd = [page rangeOfString:@"</select>" options:0 range:NSMakeRange(selStart.location, page.length - selStart.location)];
    if (selEnd.location == NSNotFound) return out;
    NSString *sel = [page substringWithRange:NSMakeRange(selStart.location, selEnd.location - selStart.location)];
    NSRegularExpression *opt = RX(@"<option\\b[^>]*value=\"(\\d+)\"[^>]*>([^<]*)</option>");
    for (NSTextCheckingResult *m in [opt matchesInString:sel options:0 range:NSMakeRange(0, sel.length)]) {
        FHRegion *r = [FHRegion new];
        r.regionId = [G(sel, m, 1) integerValue];
        r.name = [self htmlText:G(sel, m, 2)];
        if (r.regionId > 0 && r.name.length > 0) [out addObject:r];
    }
    return out;
}

#pragma mark - Распознавание страниц и сообщения

+ (NSString *)pageTitle:(NSString *)page {
    if (page.length == 0) return nil;
    NSTextCheckingResult *m = First(RX(@"<title>(.*?)</title>"), page);
    NSString *t = m ? [self htmlText:G(page, m, 1)] : nil;
    return t.length ? t : nil;
}

+ (NSArray<NSString *> *)siteMessages:(NSString *)page {
    if (page.length == 0) return @[];
    NSMutableArray *out = [NSMutableArray array];
    void (^add)(NSString *) = ^(NSString *html) {
        NSString *t = [self htmlText:html];
        t = [t stringByReplacingOccurrencesOfString:@"\u00d7" withString:@""];
        t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length && ![out containsObject:t]) [out addObject:t];
    };
    // Уведомления Yii (.alert), кроме баннера о cookie
    for (NSTextCheckingResult *m in [RX(@"<div[^>]*class=\"[^\"]*\\balert\\b[^\"]*\"[^>]*>(.*?)</div>") matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        NSString *inner = G(page, m, 1);
        inner = [RX(@"<button.*?</button>") stringByReplacingMatchesInString:inner options:0 range:NSMakeRange(0, inner.length) withTemplate:@""];
        if ([inner rangeOfString:@"cookie"].location != NSNotFound) continue;
        add(inner);
    }
    for (NSTextCheckingResult *m in [RX(@"<div class=\"(?:help-block|invalid-feedback)[^\"]*\">(.*?)</div>") matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        add(G(page, m, 1));
    }
    return out;
}

+ (NSArray<NSString *> *)formActions:(NSString *)page {
    if (page.length == 0) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [RX(@"<form[^>]*\\baction=\"([^\"]*)\"") matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        [out addObject:[self unescape:G(page, m, 1)]];
    }
    return out;
}

#pragma mark - Разбор ответов API

+ (NSString *)headerValue:(NSString *)name inHeaders:(NSDictionary *)headers {
    if (!headers) return nil;
    for (id k in headers) {
        if ([k isKindOfClass:[NSString class]] && [(NSString *)k caseInsensitiveCompare:name] == NSOrderedSame) {
            id v = headers[k];
            return [v isKindOfClass:[NSString class]] ? v : [v description];
        }
    }
    return nil;
}

+ (FHRateLimitInfo *)rateLimitFromHeaders:(NSDictionary *)headers {
    NSString *lim = [self headerValue:@"X-Rate-Limit-Limit" inHeaders:headers];
    NSString *rem = [self headerValue:@"X-Rate-Limit-Remaining" inHeaders:headers];
    NSString *rst = [self headerValue:@"X-Rate-Limit-Reset" inHeaders:headers];
    NSInteger limVal = -1, remVal = -1, rstVal = -1;
    BOOL hasLim = FHScanHeaderInt(lim, &limVal);
    BOOL hasRem = FHScanHeaderInt(rem, &remVal);
    BOOL hasRst = FHScanHeaderInt(rst, &rstVal);
    if (!hasLim && !hasRem && !hasRst) return nil;
    FHRateLimitInfo *info = [FHRateLimitInfo new];
    info.limit = limVal;
    info.remaining = remVal;
    info.resetSeconds = rstVal;
    info.updatedAt = [NSDate date];
    return info;
}

+ (void)parsePaginationHeaders:(NSDictionary *)headers
                    totalCount:(NSInteger *)totalCount
                     pageCount:(NSInteger *)pageCount
                   currentPage:(NSInteger *)currentPage
                       perPage:(NSInteger *)perPage {
    NSInteger val = 0;
    if (totalCount && FHScanHeaderInt([self headerValue:@"X-Pagination-Total-Count" inHeaders:headers], &val)) *totalCount = val;
    if (pageCount && FHScanHeaderInt([self headerValue:@"X-Pagination-Page-Count" inHeaders:headers], &val)) *pageCount = val;
    if (currentPage && FHScanHeaderInt([self headerValue:@"X-Pagination-Current-Page" inHeaders:headers], &val)) *currentPage = val;
    if (perPage && FHScanHeaderInt([self headerValue:@"X-Pagination-Per-Page" inHeaders:headers], &val)) *perPage = val;
}

+ (NSError *)apiErrorFromStatus:(NSInteger)status data:(NSData *)data headers:(NSDictionary *)headers domain:(NSString *)domain {
    NSString *msg = nil;
    if (data.length) {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([obj isKindOfClass:[NSArray class]]) {
            // Массив ошибок валидации 422: [{"field":"...","message":"..."}]
            NSMutableArray<NSString *> *msgs = [NSMutableArray array];
            for (id item in (NSArray *)obj) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                id m = item[@"message"];
                if ([m isKindOfClass:[NSString class]] && [(NSString *)m length]) {
                    if (![msgs containsObject:m]) [msgs addObject:m];
                }
            }
            if (msgs.count) msg = [msgs componentsJoinedByString:@"\n"];
        } else if ([obj isKindOfClass:[NSDictionary class]]) {
            // Стандартный формат ошибок Yii: {"name":"...", "message":"...", "code":0, "status":...}
            NSMutableArray<NSString *> *msgs = [NSMutableArray array];
            id errs = obj[@"errors"];
            if ([errs isKindOfClass:[NSDictionary class]]) {
                [(NSDictionary *)errs enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                    if ([v isKindOfClass:[NSArray class]]) {
                        for (id s in (NSArray *)v) {
                            if ([s isKindOfClass:[NSString class]] && [(NSString *)s length] && ![msgs containsObject:s]) [msgs addObject:s];
                        }
                    } else if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] && ![msgs containsObject:v]) {
                        [msgs addObject:v];
                    }
                }];
            } else if ([errs isKindOfClass:[NSArray class]]) {
                for (id item in (NSArray *)errs) {
                    if ([item isKindOfClass:[NSDictionary class]] && [item[@"message"] isKindOfClass:[NSString class]] && [item[@"message"] length]) {
                        if (![msgs containsObject:item[@"message"]]) [msgs addObject:item[@"message"]];
                    } else if ([item isKindOfClass:[NSString class]] && [(NSString *)item length]) {
                        if (![msgs containsObject:item]) [msgs addObject:item];
                    }
                }
            }
            id m = obj[@"message"];
            if (msgs.count) {
                msg = [msgs componentsJoinedByString:@"\n"];
            } else if ([m isKindOfClass:[NSString class]] && [(NSString *)m length]) {
                msg = m;
            }
            if (!msg.length && [obj[@"name"] isKindOfClass:[NSString class]]) msg = obj[@"name"];
        }
    }
    if (status == 429) {
        FHRateLimitInfo *rl = [self rateLimitFromHeaders:headers];
        NSString *retry = [self headerValue:@"Retry-After" inHeaders:headers];
        NSInteger retrySec = 0;
        FHScanHeaderInt(retry, &retrySec);
        NSInteger waitSec = (rl && rl.resetSeconds > 0) ? rl.resetSeconds : MAX(retrySec, 0);
        if (!msg.length) msg = @"Превышен лимит запросов";
        if (waitSec > 0) msg = [NSString stringWithFormat:@"%@ (повторите через %ld с)", msg, (long)waitSec];
    }
    if (!msg.length) {
        switch (status) {
            case 400: msg = @"Некорректный запрос или не переданы обязательные параметры"; break;
            case 401: msg = @"Требуется авторизация или неверные данные входа"; break;
            case 403: msg = @"Доступ запрещён или действие сейчас недоступно"; break;
            case 404: msg = @"Объект не найден"; break;
            case 422: msg = @"Ошибка проверки данных"; break;
            case 429: msg = @"Превышен лимит запросов"; break;
            case 500: msg = @"Внутренняя ошибка сервера FogHub"; break;
            default: msg = [NSString stringWithFormat:@"Ошибка API (HTTP %ld)", (long)status]; break;
        }
    }
    return [NSError errorWithDomain:domain code:status userInfo:@{NSLocalizedDescriptionKey: msg}];
}

@end
