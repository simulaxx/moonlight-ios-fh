//
//  FHParser.m
//  Moonlight (форк FogHub)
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
    if (m == nil || i >= m.numberOfRanges) return nil;
    NSRange r = [m rangeAtIndex:i];
    return r.location == NSNotFound ? nil : [s substringWithRange:r];
}

static NSTextCheckingResult *First(NSRegularExpression *rx, NSString *s) {
    return [rx firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
}

@implementation FHParser

+ (NSString *)unescape:(NSString *)s {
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
    static NSRegularExpression *tag; static dispatch_once_t once;
    dispatch_once(&once, ^{ tag = RX(@"<[^>]+>"); });
    NSString *t = [tag stringByReplacingMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@""];
    t = [[self unescape:t] stringByReplacingOccurrencesOfString:@"\u00a0" withString:@" "];
    return [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

+ (NSInteger)priceFromLabel:(NSString *)label {
    NSTextCheckingResult *m = First(RX(@"(\\d+)\\s*₽"), label ?: @"");
    return m ? [G(label, m, 1) integerValue] : 0;
}

+ (NSArray<FHPc *> *)parseCards:(NSString *)page {
    static NSRegularExpression *cardStart, *statusBadge, *fhPlay, *fhBlock, *specs, *latency, *city;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cardStart = RX(@"<a class=\"btn btn-gold-glossy\" href=\"/pc/preview\\?id=(\\d+)[^\"]*\"[^>]*>([^<]+)</a>");
        statusBadge = RX(@"<div class='mb-2 g-0'><span class=\"badge (bg-[a-z]+)[^\"]*\">([^<]+)</span>");
        fhPlay = RX(@"href=\"/pc/play\\?id=(\\d+)[^\"]*\"[^>]*>([^<]*)</a>");   // Может содержать &amp;gameId=G
        fhBlock = RX(@"<div class='g-0 row border-top border-2 pt-1'>\\s*<div class='col-6 text-truncate'>(.*?)</div>");
        specs = RX(@"alt=\"ПК\"> <small class='text-secondary text-truncate'>([^<]*)</small>");
        latency = RX(@"latency-content'><span[^>]*>~?\\s*(\\d+)\\s*</span>");
        city = RX(@"location\\.png\"[^>]*>\\s*([^<]+)</small>");
    });
    NSArray<NSTextCheckingResult *> *starts = [cardStart matchesInString:page options:0 range:NSMakeRange(0, page.length)];
    NSMutableArray<FHPc *> *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < starts.count; i++) {
        NSTextCheckingResult *m = starts[i];
        NSUInteger end = (i + 1 < starts.count) ? starts[i + 1].range.location : page.length;
        NSString *chunk = [page substringWithRange:NSMakeRange(m.range.location, end - m.range.location)];
        FHPc *pc = [FHPc new];
        pc.pcId = [G(page, m, 1) integerValue];
        pc.name = [self htmlText:G(page, m, 2)];
        NSTextCheckingResult *sb = First(statusBadge, chunk);
        pc.status = sb ? [self htmlText:G(chunk, sb, 2)] : @"?";
        NSTextCheckingResult *fb = First(fhBlock, chunk);
        NSString *fhHtml = fb ? G(chunk, fb, 1) : @"";
        pc.fhLabel = [self htmlText:fhHtml];
        NSTextCheckingResult *play = First(fhPlay, fhHtml);
        if (play && [G(fhHtml, play, 1) integerValue] == pc.pcId) {
            pc.playPath = [NSString stringWithFormat:@"/pc/play?id=%ld", (long)pc.pcId];
        }
        pc.priceRubPerHour = [self priceFromLabel:pc.fhLabel];
        NSTextCheckingResult *sp = First(specs, chunk);
        if (sp) pc.specs = [self htmlText:G(chunk, sp, 1)];
        NSTextCheckingResult *lt = First(latency, chunk);
        if (lt) pc.siteLatencyMs = [G(chunk, lt, 1) integerValue];
        NSTextCheckingResult *ct = First(city, chunk);
        if (ct) pc.city = [self htmlText:G(chunk, ct, 1)];
        [out addObject:pc];
    }
    return out;
}

+ (FHPc *)parsePc:(NSString *)page pcId:(NSInteger)pcId {
    for (FHPc *pc in [self parseCards:page]) {
        if (pc.pcId == pcId) {
            pc.playStation = [self hasPlayStation:page];
            return pc;
        }
    }
    return nil;
}

+ (BOOL)hasPlayStation:(NSString *)previewPage {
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
    NSTextCheckingResult *m = First(RX(@"<meta name=\"csrf-token\" content=\"([^\"]+)\""), page);
    if (!m) m = First(RX(@"name=\"_csrf\" value=\"([^\"]+)\""), page);
    return m ? [self unescape:G(page, m, 1)] : nil;
}

+ (BOOL)isLoginPage:(NSString *)page {
    return [page rangeOfString:@"id=\"login-form\""].location != NSNotFound;
}

+ (NSInteger)pcIdFromText:(NSString *)text {
    NSTextCheckingResult *m = First(RX(@"foghub\\.ru/pc/(?:preview|play)\\?(?:[^#\\s]*&)?id=(\\d+)"), text);
    if (m) return [G(text, m, 1) integerValue];
    NSString *t = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length > 0 && [t rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) {
        return [t integerValue];
    }
    return 0;
}

+ (NSArray<FHRateLink *> *)rateLinks:(NSString *)page {
    NSRegularExpression *rx = RX(@"href=\"(/session/review\\?id=(\\d+)[^\"]*)\"[^>]*>\\s*([^<]*)");
    NSMutableArray *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [rx matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        FHRateLink *l = [FHRateLink new];
        l.path = [self unescape:G(page, m, 1)];
        l.sessionId = [G(page, m, 2) integerValue];
        l.text = [self htmlText:G(page, m, 3)];
        [out addObject:l];
    }
    return out;
}

+ (NSArray<FHSession *> *)parseSessions:(NSString *)page {
    NSRegularExpression *rowRx = RX(@"<tr data-key=\"(\\d+)\">(.*?)</tr>");
    NSRegularExpression *pcRx = RX(@"href=\"/pc/preview\\?id=(\\d+)\"[^>]*>([^<]*)</a>");
    NSRegularExpression *closeRx = RX(@"href=\"(/session/close\\?id=\\d+)\"");
    NSRegularExpression *reviewRx = RX(@"href=\"(/session/review\\?id=\\d+)\"");
    NSRegularExpression *ratingRx = RX(@"Оценка:\\s*(\\d)");
    NSMutableArray *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [rowRx matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        NSString *row = G(page, m, 2);
        FHSession *s = [FHSession new];
        s.sessionId = [G(page, m, 1) integerValue];
        NSTextCheckingResult *pc = First(pcRx, row);
        if (pc) { s.pcId = [G(row, pc, 1) integerValue]; s.pcName = [self htmlText:G(row, pc, 2)]; }
        s.active = [row rangeOfString:@"Активна"].location != NSNotFound;
        NSTextCheckingResult *c = First(closeRx, row); if (c) s.closePath = G(row, c, 1);
        NSTextCheckingResult *r = First(reviewRx, row); if (r) s.reviewPath = G(row, r, 1);
        NSString *text = [self htmlText:row];
        NSTextCheckingResult *rt = First(ratingRx, text); if (rt) s.rating = G(text, rt, 1);
        [out addObject:s];
    }
    return out;
}

+ (NSString *)moonlightURL:(NSString *)playForm {
    NSTextCheckingResult *m = First(RX(@"name=\"moonlight_url\" value=\"([^\"]*)\""), playForm);
    if (!m) return nil;
    NSString *v = [self unescape:G(playForm, m, 1)];
    return v.length ? v : nil;
}

+ (BOOL)playSucceeded:(NSString *)location {
    return [location rangeOfString:@"/pc/play-success"].location != NSNotFound;
}

+ (NSString *)balanceFromJSON:(NSData *)data {
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    id b = obj[@"balance"];
    if ([b isKindOfClass:[NSString class]]) return b;
    if ([b isKindOfClass:[NSNumber class]]) return [b stringValue];
    return nil;
}

+ (NSString *)balanceFromPage:(NSString *)page {
    NSTextCheckingResult *m = First(RX(@"id=\"user-balance\"[^>]*>\\s*Баланс:\\s*([0-9.,]+)"), page);
    return m ? G(page, m, 1) : nil;
}

+ (BOOL)hasNextListPage:(NSString *)page currentPage:(NSInteger)page1 {
    NSString *pat = [NSString stringWithFormat:@"href=\"/pc/list\\?(?:[^\"]*;)?page=%ld(?:&|\")", (long)(page1 + 1)];
    return First(RX(pat), page) != nil;
}

+ (BOOL)hasNextPage:(NSString *)page currentPage:(NSInteger)page1 {
    NSString *pat = [NSString stringWithFormat:@"class=\"page-link\" href=\"[^\"]*[?;]page=%ld(?:&|\")", (long)(page1 + 1)];
    return First(RX(pat), page) != nil;
}

+ (NSInteger)totalCount:(NSString *)page {
    NSTextCheckingResult *m = First(RX(@"class=\"summary\">[^<]*?из\\s*(?:<b>)?\\s*([0-9\\s]+)"), page);
    if (!m) return -1;
    NSString *digits = [[G(page, m, 1) componentsSeparatedByCharactersInSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]] componentsJoinedByString:@""];
    return digits.length ? digits.integerValue : -1;
}

+ (NSString *)previewProbeAddress:(NSString *)previewPage {
    NSTextCheckingResult *m = First(RX(@"measureAverage\\(\"https?://([^\"/:]+):(\\d+)[^\"]*\"\\)"), previewPage);
    if (!m) return nil;
    return [NSString stringWithFormat:@"%@:%@", G(previewPage, m, 1), G(previewPage, m, 2)];
}

+ (NSString *)moonlightAddressFromPreview:(NSString *)previewPage {
    NSTextCheckingResult *m = First(RX(@"measureAverage\\(\"https?://([^\"/:]+):(\\d+)[^\"]*\"\\)"), previewPage);
    if (!m) return nil;
    NSInteger port = [G(previewPage, m, 2) integerValue];
    if (port <= 1 || port > 65535) return nil;
    return [NSString stringWithFormat:@"%@:%ld", G(previewPage, m, 1), (long)(port - 1)];
}

/// Делит сетку Yii2 на отдельные блоки карточек: "<div class='col-12 col-md-6 col-lg-3 item ...'>".
+ (NSArray<NSString *> *)itemChunks:(NSString *)page {
    NSArray<NSTextCheckingResult *> *starts = [RX(@"<div class='col-12 col-md-6 col-lg-3 item[^']*'>") matchesInString:page options:0 range:NSMakeRange(0, page.length)];
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < starts.count; i++) {
        NSUInteger a = starts[i].range.location;
        NSUInteger b = (i + 1 < starts.count) ? starts[i + 1].range.location : page.length;
        [out addObject:[page substringWithRange:NSMakeRange(a, b - a)]];
    }
    return out;
}

+ (NSArray<FHGame *> *)parsePcGames:(NSString *)previewPage {
    // Логотипы берём с карточек первой страницы игр этого ПК.
    NSMutableDictionary<NSNumber *, NSString *> *logos = [NSMutableDictionary dictionary];
    NSRegularExpression *img = RX(@"<img class=\"w-100 h-100\" src=\"([^\"]+)\"");
    NSRegularExpression *gid = RX(@"gameId=(\\d+)");
    for (NSString *chunk in [self itemChunks:previewPage]) {
        NSTextCheckingResult *i = First(img, chunk), *g = First(gid, chunk);
        if (i && g) logos[@([G(chunk, g, 1) integerValue])] = [self unescape:G(chunk, i, 1)];
    }
    // Полный список названий лежит в выпадающем списке фильтра.
    NSMutableArray<FHGame *> *out = [NSMutableArray array];
    NSRange selStart = [previewPage rangeOfString:@"id=\"pcgamesearch-game_id\""];
    if (selStart.location == NSNotFound) return out;
    NSRange selEnd = [previewPage rangeOfString:@"</select>" options:0 range:NSMakeRange(selStart.location, previewPage.length - selStart.location)];
    if (selEnd.location == NSNotFound) return out;
    NSString *sel = [previewPage substringWithRange:NSMakeRange(selStart.location, selEnd.location - selStart.location)];
    NSRegularExpression *opt = RX(@"<option value=\"(\\d+)\">([^<]*)</option>");
    for (NSTextCheckingResult *m in [opt matchesInString:sel options:0 range:NSMakeRange(0, sel.length)]) {
        FHGame *g = [FHGame new];
        g.gameId = [G(sel, m, 1) integerValue];
        g.name = [self htmlText:G(sel, m, 2)];
        g.logoURL = logos[@(g.gameId)];
        [out addObject:g];
    }
    return out;
}

+ (NSArray<FHGame *> *)parseGameCards:(NSString *)page {
    NSRegularExpression *img = RX(@"<img class=\"w-100 h-100\" src=\"([^\"]+)\" alt=\"([^\"]*)\"");
    NSRegularExpression *title = RX(@"<h5[^>]*>([^<]*)</h5>");
    NSRegularExpression *fh = RX(@"href=\"/game/preview\\?id=(\\d+)&amp;mode=5\"[^>]*>.*?alt=\"ПК\">\\s*(\\d+)\\s*</a>");
    NSRegularExpression *all = RX(@"href=\"/game/preview\\?id=(\\d+)\"[^>]*>.*?alt=\"ПК\">\\s*(\\d+)\\s*</a>");
    NSMutableArray<FHGame *> *out = [NSMutableArray array];
    for (NSString *chunk in [self itemChunks:page]) {
        NSTextCheckingResult *f = First(fh, chunk), *a = First(all, chunk);
        if (!f && !a) continue;
        FHGame *g = [FHGame new];
        g.gameId = [G(chunk, f ?: a, 1) integerValue];
        if (f) g.fhPcCount = [G(chunk, f, 2) integerValue];
        if (a) g.pcCount = [G(chunk, a, 2) integerValue];
        NSTextCheckingResult *i = First(img, chunk);
        if (i) { g.logoURL = [self unescape:G(chunk, i, 1)]; g.name = [self htmlText:G(chunk, i, 2)]; }
        else { NSTextCheckingResult *t = First(title, chunk); if (t) g.name = [self htmlText:G(chunk, t, 1)]; }
        [out addObject:g];
    }
    return out;
}

#pragma mark - Распознавание страниц, сообщения и итог брони

+ (NSString *)pageTitle:(NSString *)page {
    NSTextCheckingResult *m = First(RX(@"<title>(.*?)</title>"), page ?: @"");
    NSString *t = m ? [self htmlText:G(page, m, 1)] : nil;
    return t.length ? t : nil;
}

+ (BOOL)isSessionListPage:(NSString *)page {
    return [page rangeOfString:@"SessionSearch["].location != NSNotFound
        && [page rangeOfString:@"/session/list"].location != NSNotFound;
}

static NSString *FHAttr(NSString *tag, NSString *name) {
    NSRegularExpression *rx = RX([NSString stringWithFormat:@"\\s%@\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", name]);
    NSTextCheckingResult *m = First(rx, tag);
    if (!m) return nil;
    NSString *v = G(tag, m, 1);
    if (v == nil) v = G(tag, m, 2);
    return [FHParser unescape:v ?: @""];
}

+ (FHPlayForm *)parsePlayForm:(NSString *)page {
    if (page.length == 0) return nil;
    NSRegularExpression *formRx = RX(@"<form\\b([^>]*)>(.*?)</form>");
    for (NSTextCheckingResult *fm in [formRx matchesInString:page options:0 range:NSMakeRange(0, page.length)]) {
        NSString *open = [NSString stringWithFormat:@"<form %@>", G(page, fm, 1)];
        NSString *action = FHAttr(open, @"action");
        if (![action hasPrefix:@"/pc/play"] || [action hasPrefix:@"/pc/play-"]) continue;
        NSString *inner = G(page, fm, 2) ?: @"";
        NSMutableArray *fields = [NSMutableArray array];
        BOOL bonusOffered = NO;
        NSString *bonusLabel = nil;
        NSRegularExpression *ctl = RX(@"<input\\b[^>]*>|<select\\b([^>]*)>(.*?)</select>|<textarea\\b([^>]*)>(.*?)</textarea>");
        for (NSTextCheckingResult *c in [ctl matchesInString:inner options:0 range:NSMakeRange(0, inner.length)]) {
            NSString *whole = [inner substringWithRange:c.range];
            if ([whole hasPrefix:@"<input"]) {
                NSString *name = FHAttr(whole, @"name");
                NSString *type = [FHAttr(whole, @"type") ?: @"text" lowercaseString];
                if (name.length == 0 || [type isEqualToString:@"submit"] || [type isEqualToString:@"button"]
                    || [type isEqualToString:@"file"] || [type isEqualToString:@"image"] || [type isEqualToString:@"reset"]) continue;
                if (([type isEqualToString:@"checkbox"] || [type isEqualToString:@"radio"])
                    && [whole rangeOfString:@" checked"].location == NSNotFound) continue;
                [fields addObject:@[name, FHAttr(whole, @"value") ?: @""]];
            } else if ([whole hasPrefix:@"<select"]) {
                NSString *selOpen = [NSString stringWithFormat:@"<select %@>", G(inner, c, 1)];
                NSString *name = FHAttr(selOpen, @"name");
                if (name.length == 0) continue;
                NSString *body = G(inner, c, 2) ?: @"";
                NSString *value = nil, *first = nil;
                for (NSTextCheckingResult *o in [RX(@"<option\\b([^>]*)>(.*?)</option>") matchesInString:body options:0 range:NSMakeRange(0, body.length)]) {
                    NSString *ot = [NSString stringWithFormat:@"<option %@>", G(body, o, 1)];
                    NSString *ov = FHAttr(ot, @"value") ?: @"";
                    if (!first) first = ov;
                    if (!value && [ot rangeOfString:@" selected"].location != NSNotFound) value = ov;
                    if ([name isEqualToString:@"Pc[use_bonus]"] && [ov isEqualToString:@"1"]) {
                        bonusOffered = YES;
                        bonusLabel = [self htmlText:G(body, o, 2) ?: @""];
                    }
                }
                [fields addObject:@[name, value ?: first ?: @""]];
            } else {
                NSString *taOpen = [NSString stringWithFormat:@"<textarea %@>", G(inner, c, 3)];
                NSString *name = FHAttr(taOpen, @"name");
                if (name.length) [fields addObject:@[name, [self unescape:G(inner, c, 4) ?: @""]]];
            }
        }
        FHPlayForm *f = [FHPlayForm new];
        f.action = action;
        f.fields = fields;
        f.bonusOffered = bonusOffered;
        f.bonusLabel = bonusLabel.length ? bonusLabel : nil;
        BOOL resumeOn = NO;
        for (NSArray *kv in fields) {
            if ([kv[0] isEqualToString:@"moonlight_url"] && [kv[1] length]) f.moonlightURL = kv[1];
            if ([kv[0] isEqualToString:@"_csrf"] && [kv[1] length]) f.csrf = kv[1];
            if ([kv[0] isEqualToString:@"Pc[pin]"]) f.hasPin = YES;
            if ([kv[0] isEqualToString:@"Pc[resume]"] && [kv[1] isEqualToString:@"1"]) resumeOn = YES;
        }
        f.resume = resumeOn && !f.hasPin;
        if (!f.csrf) f.csrf = [self csrfToken:page];
        NSTextCheckingResult *off = First(RX(@"href=\"(/pc/play\\?id=\\d+(?:&amp;|&)resume=0)\""), page);
        if (off) f.resumeOffPath = [self unescape:G(page, off, 1)];
        return f;
    }
    return nil;
}

+ (BOOL)isPlayForm:(NSString *)page {
    return [page rangeOfString:@"name=\"moonlight_url\""].location != NSNotFound
        && [page rangeOfString:@"name=\"Pc[pin]\""].location != NSNotFound;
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
    NSMutableArray *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [RX(@"<form[^>]*\\baction=\"([^\"]*)\"") matchesInString:page ?: @"" options:0 range:NSMakeRange(0, page.length)]) {
        [out addObject:[self unescape:G(page, m, 1)]];
    }
    return out;
}

+ (FHBookingOutcome)bookingOutcomeForStatus:(NSInteger)status location:(NSString *)location body:(NSString *)body {
    NSString *loc = location ?: @"";
    if (status >= 300 && status < 400) {
        if ([self playSucceeded:loc]) return FHBookingOutcomeBooked;
        if ([loc rangeOfString:@"/site/login"].location != NSNotFound) return FHBookingOutcomeNotLoggedIn;
        return FHBookingOutcomeUnknown;
    }
    if (status == 200) {
        if ([[self pageTitle:body ?: @""] hasPrefix:@"Вы успешно подключились"]) return FHBookingOutcomeBooked;
        if ([self isPlayForm:body ?: @""] || [self parsePlayForm:body ?: @""]) return FHBookingOutcomeFormReturned;
        return FHBookingOutcomeUnknown;
    }
    if (status >= 400 && status < 500) return FHBookingOutcomeRejected;
    return FHBookingOutcomeUnknown;
}

@end

@implementation FHPlayForm
+ (NSArray<NSString *> *)namesOf:(NSArray<NSArray<NSString *> *> *)fields {
    NSMutableArray *names = [NSMutableArray array];
    for (NSArray<NSString *> *kv in fields) if (kv.count) [names addObject:kv[0]];
    return names;
}
- (NSArray<NSString *> *)fieldNames { return [FHPlayForm namesOf:self.fields]; }
- (NSArray<NSArray<NSString *> *> *)postFieldsWithPin:(NSString *)pin useBonus:(BOOL)useBonus {
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray<NSString *> *kv in self.fields) {
        if ([kv[0] isEqualToString:@"Pc[pin]"]) [out addObject:@[kv[0], pin ?: @""]];
        else if ([kv[0] isEqualToString:@"Pc[use_bonus]"]) [out addObject:@[kv[0], (useBonus && self.bonusOffered) ? @"1" : @"0"]];
        else [out addObject:kv];
    }
    return out;
}
@end
