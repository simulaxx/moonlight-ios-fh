// FHPcSorter.m — GPLv3

#import "FHPcSorter.h"
#import "FHImageCache.h"
#include <math.h>

typedef struct {
    const char *token;
    const char *label;
    NSInteger score;
} FHGpuScoreEntry;

// Более специфичные названия (Ti SUPER, Ti, SUPER, XT, XTX) идут раньше базовых.
static const FHGpuScoreEntry kFHGpuTable[] = {
    // NVIDIA RTX 50
    { "5090",           "RTX 5090",         1000 },
    { "5080 super",     "RTX 5080 SUPER",   820 },
    { "5080",           "RTX 5080",         760 },
    { "5070 ti",        "RTX 5070 Ti",      660 },
    { "5070 super",     "RTX 5070 SUPER",   600 },
    { "5070",           "RTX 5070",         550 },
    { "5060 ti",        "RTX 5060 Ti",      440 },
    { "5060",           "RTX 5060",         370 },
    { "5050",           "RTX 5050",         290 },
    // NVIDIA RTX 40
    { "4090",           "RTX 4090",         830 },
    { "4080 super",     "RTX 4080 SUPER",   700 },
    { "4080",           "RTX 4080",         680 },
    { "4070 ti super",  "RTX 4070 Ti SUPER",600 },
    { "4070 ti",        "RTX 4070 Ti",      560 },
    { "4070 super",     "RTX 4070 SUPER",   520 },
    { "4070",           "RTX 4070",         460 },
    { "4060 ti",        "RTX 4060 Ti",      380 },
    { "4060",           "RTX 4060",         320 },
    { "4050",           "RTX 4050",         240 },
    // NVIDIA RTX 30
    { "3090 ti",        "RTX 3090 Ti",      580 },
    { "3090",           "RTX 3090",         540 },
    { "3080 ti",        "RTX 3080 Ti",      520 },
    { "3080",           "RTX 3080",         470 },
    { "3070 ti",        "RTX 3070 Ti",      390 },
    { "3070",           "RTX 3070",         365 },
    { "3060 ti",        "RTX 3060 Ti",      330 },
    { "3060",           "RTX 3060",         265 },
    { "3050",           "RTX 3050",         185 },
    // NVIDIA RTX 20
    { "2080 ti",        "RTX 2080 Ti",      380 },
    { "2080 super",     "RTX 2080 SUPER",   330 },
    { "2080",           "RTX 2080",         310 },
    { "2070 super",     "RTX 2070 SUPER",   290 },
    { "2070",           "RTX 2070",         260 },
    { "2060 super",     "RTX 2060 SUPER",   255 },
    { "2060",           "RTX 2060",         225 },
    // NVIDIA GTX 16 / 10 / 9 / 7 / 6
    { "1660 ti",        "GTX 1660 Ti",      195 },
    { "1660 super",     "GTX 1660 SUPER",   195 },
    { "1660",           "GTX 1660",         175 },
    { "1650 super",     "GTX 1650 SUPER",   150 },
    { "1650",           "GTX 1650",         115 },
    { "1080 ti",        "GTX 1080 Ti",      280 },
    { "1080",           "GTX 1080",         225 },
    { "1070 ti",        "GTX 1070 Ti",      205 },
    { "1070",           "GTX 1070",         190 },
    { "1060",           "GTX 1060",         135 },
    { "1050 ti",        "GTX 1050 Ti",      85 },
    { "1050",           "GTX 1050",         70 },
    { "980 ti",         "GTX 980 Ti",       190 },
    { "980",            "GTX 980",          145 },
    { "970",            "GTX 970",          120 },
    { "960",            "GTX 960",          80 },
    { "780 ti",         "GTX 780 Ti",       115 },
    { "780",            "GTX 780",          95 },
    { "770",            "GTX 770",          75 },
    { "760",            "GTX 760",          65 },
    { "750 ti",         "GTX 750 Ti",       55 },
    { "660",            "GTX 660",          50 },
    // AMD RX 9000 / 7000 / 6000 / 5000 / Vega / 500 / 400
    { "9070 xt",        "RX 9070 XT",       620 },
    { "9070",           "RX 9070",          540 },
    { "9060 xt",        "RX 9060 XT",       390 },
    { "9060",           "RX 9060",          330 },
    { "7900 xtx",       "RX 7900 XTX",      690 },
    { "7900 xt",        "RX 7900 XT",       610 },
    { "7900 gre",       "RX 7900 GRE",      530 },
    { "7800 xt",        "RX 7800 XT",       480 },
    { "7700 xt",        "RX 7700 XT",       410 },
    { "7600 xt",        "RX 7600 XT",       325 },
    { "7600",           "RX 7600",          300 },
    { "6950 xt",        "RX 6950 XT",       550 },
    { "6900 xt",        "RX 6900 XT",       510 },
    { "6800 xt",        "RX 6800 XT",       470 },
    { "6800xt",         "RX 6800 XT",       470 },
    { "6800",           "RX 6800",          415 },
    { "6750 xt",        "RX 6750 XT",       360 },
    { "6700 xt",        "RX 6700 XT",       340 },
    { "6700xt",         "RX 6700 XT",       340 },
    { "6700",           "RX 6700",          290 },
    { "6650 xt",        "RX 6650 XT",       280 },
    { "6600 xt",        "RX 6600 XT",       265 },
    { "6600xt",         "RX 6600 XT",       265 },
    { "6600",           "RX 6600",          230 },
    { "6500 xt",        "RX 6500 XT",       135 },
    { "6400",           "RX 6400",          105 },
    { "5700 xt",        "RX 5700 XT",       270 },
    { "5700xt",         "RX 5700 XT",       270 },
    { "5700",           "RX 5700",          240 },
    { "5600 xt",        "RX 5600 XT",       225 },
    { "5600xt",         "RX 5600 XT",       225 },
    { "5500 xt",        "RX 5500 XT",       145 },
    { "5500xt",         "RX 5500 XT",       145 },
    { "vega 64",        "RX Vega 64",       215 },
    { "vega 56",        "RX Vega 56",       185 },
    { "rx 590",         "RX 590",           145 },
    { "rx 580",         "RX 580",           135 },
    { "rx 570",         "RX 570",           115 },
    { "rx 480",         "RX 480",           125 },
    { "rx 470",         "RX 470",           105 },
    { "r9 390",         "R9 390",           115 },
    { "r9 290",         "R9 290",           105 },
    { "r9 280",         "R9 280",           85 },
    // Intel Arc
    { "b580",           "Arc B580",         345 },
    { "b570",           "Arc B570",         295 },
    { "a770",           "Arc A770",         275 },
    { "a750",           "Arc A750",         255 },
    { "a580",           "Arc A580",         210 },
    { "a380",           "Arc A380",         105 },
};

static NSString *FHNormalizeGpuString(NSString *raw) {
    NSString *low = [raw lowercaseString];
    NSCharacterSet *keep = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789 "];
    NSMutableString *out = [NSMutableString stringWithCapacity:low.length];
    BOOL prevSpace = YES;
    for (NSUInteger i = 0; i < low.length; i++) {
        unichar c = [low characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            if (c == ' ') {
                if (!prevSpace) { [out appendString:@" "]; prevSpace = YES; }
            } else {
                [out appendFormat:@"%C", c];
                prevSpace = NO;
            }
        } else if (!prevSpace) {
            [out appendString:@" "];
            prevSpace = YES;
        }
    }
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

static BOOL FHContainsWordToken(NSString *haystack, NSString *needle) {
    NSRange r = [haystack rangeOfString:needle];
    while (r.location != NSNotFound) {
        BOOL leftOk = (r.location == 0) || ([haystack characterAtIndex:r.location - 1] == ' ');
        NSUInteger end = NSMaxRange(r);
        BOOL rightOk = (end == haystack.length) || ([haystack characterAtIndex:end] == ' ');
        if (leftOk && rightOk) return YES;
        if (end >= haystack.length) break;
        r = [haystack rangeOfString:needle options:0 range:NSMakeRange(r.location + 1, haystack.length - r.location - 1)];
    }
    return NO;
}

static NSInteger FHAvailabilityRank(FHPc *pc) {
    if (pc.bookable) return 0;
    if (!pc.busy) return 1;
    return 2;
}

static NSComparisonResult FHCompareDoubleDesc(double a, double b) {
    if (fabs(a - b) < 0.001) return NSOrderedSame;
    return a > b ? NSOrderedAscending : NSOrderedDescending;
}

static NSComparisonResult FHComparePriceAsc(FHPc *a, FHPc *b) {
    BOOL aHas = (a.priceKopecks > 0);
    BOOL bHas = (b.priceKopecks > 0);
    if (aHas != bHas) return aHas ? NSOrderedAscending : NSOrderedDescending;
    if (!aHas) return NSOrderedSame;
    if (a.priceKopecks != b.priceKopecks) {
        return a.priceKopecks < b.priceKopecks ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

static NSComparisonResult FHCompareTieBreaker(FHPc *a, FHPc *b) {
    NSComparisonResult r = FHCompareDoubleDesc(a.ratingTotal, b.ratingTotal);
    if (r != NSOrderedSame) return r;
    r = FHCompareDoubleDesc(a.ratingHardware, b.ratingHardware);
    if (r != NSOrderedSame) return r;
    r = FHComparePriceAsc(a, b);
    if (r != NSOrderedSame) return r;
    if (a.pcId != b.pcId) return a.pcId < b.pcId ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}

static NSInteger FHLivePingTier(NSNumber * _Nullable livePingMs) {
    if (livePingMs == nil) return 1;
    return (livePingMs.integerValue > 0) ? 0 : 2;
}

@implementation FHPcSorter

+ (BOOL)isBookedPc:(nullable FHPc *)pc {
    return pc.busy;
}

+ (NSInteger)effectivePingForPc:(FHPc *)pc livePingMs:(nullable NSNumber *)livePingMs {
    if (livePingMs != nil) {
        NSInteger ms = livePingMs.integerValue;
        return ms > 0 ? ms : NSIntegerMax;
    }
    if (pc && pc.siteLatencyMs > 0) return pc.siteLatencyMs;
    return NSIntegerMax;
}

+ (NSInteger)gpuPerformanceScoreForName:(nullable NSString *)gpuName {
    if (gpuName.length == 0) return 0;
    NSString *norm = FHNormalizeGpuString(gpuName);
    if (norm.length == 0) return 0;

    NSInteger score = 0;
    size_t count = sizeof(kFHGpuTable) / sizeof(kFHGpuTable[0]);
    for (size_t i = 0; i < count; i++) {
        NSString *tok = [NSString stringWithUTF8String:kFHGpuTable[i].token];
        if (FHContainsWordToken(norm, tok)) {
            score = kFHGpuTable[i].score;
            break;
        }
    }
    if (score > 0 && ([norm containsString:@"laptop"] || [norm containsString:@"mobile"] ||
                      [norm containsString:@"max q"] || [norm containsString:@"notebook"])) {
        score = (NSInteger)llround((double)score * 0.78);
    }
    return score;
}

+ (nullable NSString *)shortGpuLabelFromString:(nullable NSString *)gpuName {
    if (gpuName.length == 0) return nil;
    NSString *norm = FHNormalizeGpuString(gpuName);
    if (norm.length == 0) return nil;
    size_t count = sizeof(kFHGpuTable) / sizeof(kFHGpuTable[0]);
    for (size_t i = 0; i < count; i++) {
        NSString *tok = [NSString stringWithUTF8String:kFHGpuTable[i].token];
        if (FHContainsWordToken(norm, tok)) {
            return [NSString stringWithUTF8String:kFHGpuTable[i].label];
        }
    }
    return nil;
}

+ (NSInteger)vramGbFromGpuString:(nullable NSString *)gpuName {
    if (gpuName.length == 0) return 0;
    static NSRegularExpression *rx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rx = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,2})\\s*(?:gb|g\\b)"
                                                       options:NSRegularExpressionCaseInsensitive
                                                         error:nil];
    });
    NSTextCheckingResult *m = [rx firstMatchInString:gpuName options:0 range:NSMakeRange(0, gpuName.length)];
    if (!m || m.numberOfRanges < 2) return 0;
    NSInteger gb = [[gpuName substringWithRange:[m rangeAtIndex:1]] integerValue];
    return (gb >= 1 && gb <= 48) ? gb : 0;
}

+ (FHPcCompatibilityLevel)compatibilityOfPc:(FHPc *)pc
                           withRequirements:(nullable FHSteamGameRequirements *)reqs
                                     reason:(NSString * _Nullable * _Nullable)outReason {
    if (outReason) *outReason = nil;
    if (!pc || !reqs || (!reqs.hasUsableRecommended && !reqs.hasUsableMinimum)) {
        return FHPcCompatibilityUnknown;
    }

    NSInteger pcGpu = [self gpuPerformanceScoreForName:pc.gpu];
    NSInteger pcVram = [self vramGbFromGpuString:pc.gpu];
    NSInteger pcRam = pc.ramGb;

    BOOL hasMinCheck = NO;
    BOOL failsMin = NO;
    NSString *minReason = nil;
    if (reqs.hasUsableMinimum) {
        if (reqs.minRamGb > 0 && pcRam > 0) {
            hasMinCheck = YES;
            if (pcRam < reqs.minRamGb) {
                failsMin = YES;
                minReason = [NSString stringWithFormat:@"ОЗУ %ld/%ld ГБ", (long)pcRam, (long)reqs.minRamGb];
            }
        }
        if (!failsMin && reqs.minGpuScore > 0 && pcGpu > 0) {
            hasMinCheck = YES;
            if ((double)pcGpu < (double)reqs.minGpuScore * 0.88) {
                failsMin = YES;
                minReason = reqs.minGpuLabel.length ? [NSString stringWithFormat:@"нужна %@", reqs.minGpuLabel] : @"слабый GPU";
            }
        }
        if (!failsMin && reqs.minVramGb > 0 && pcVram > 0) {
            hasMinCheck = YES;
            if (pcVram < reqs.minVramGb) {
                failsMin = YES;
                minReason = [NSString stringWithFormat:@"VRAM %ld/%ld ГБ", (long)pcVram, (long)reqs.minVramGb];
            }
        }
    }
    if (failsMin) {
        if (outReason) *outReason = minReason;
        return FHPcCompatibilityLow;
    }

    if (reqs.hasUsableRecommended) {
        BOOL hasRecCheck = NO;
        BOOL failsRec = NO;
        NSString *recReason = nil;

        if (reqs.recRamGb > 0 && pcRam > 0) {
            hasRecCheck = YES;
            if (pcRam < reqs.recRamGb) {
                failsRec = YES;
                recReason = [NSString stringWithFormat:@"ОЗУ %ld/%ld ГБ", (long)pcRam, (long)reqs.recRamGb];
            }
        }
        if (!failsRec && reqs.recGpuScore > 0 && pcGpu > 0) {
            hasRecCheck = YES;
            if ((double)pcGpu < (double)reqs.recGpuScore * 0.90) {
                failsRec = YES;
                recReason = reqs.recGpuLabel.length ? [NSString stringWithFormat:@"ниже %@", reqs.recGpuLabel] : @"GPU на минималках";
            }
        }
        if (!failsRec && reqs.recVramGb > 0 && pcVram > 0) {
            hasRecCheck = YES;
            if (pcVram < reqs.recVramGb) {
                failsRec = YES;
                recReason = [NSString stringWithFormat:@"VRAM %ld/%ld ГБ", (long)pcVram, (long)reqs.recVramGb];
            }
        }
        if (hasRecCheck) {
            if (failsRec) {
                if (outReason) *outReason = recReason;
                return FHPcCompatibilityMinimum;
            }
            return FHPcCompatibilityRecommended;
        }
    }

    if (hasMinCheck) {
        BOOL bigMargin = YES;
        if (reqs.minGpuScore > 0 && pcGpu > 0 && (double)pcGpu < (double)reqs.minGpuScore * 1.3) bigMargin = NO;
        if (reqs.minVramGb > 0 && pcVram > 0 && pcVram < reqs.minVramGb * 2) bigMargin = NO;
        return bigMargin ? FHPcCompatibilityRecommended : FHPcCompatibilityMinimum;
    }
    return FHPcCompatibilityUnknown;
}

+ (NSArray<FHPc *> *)sortPcs:(NSArray<FHPc *> *)pcs
                        sort:(FHListSort)sort
              livePingByPcId:(nullable NSDictionary<NSNumber *, NSNumber *> *)livePingByPcId {
    if (pcs.count <= 1) return [pcs copy] ?: @[];

    NSMutableDictionary<NSNumber *, NSNumber *> *gpuScoreCache = nil;
    NSMutableDictionary<NSNumber *, NSNumber *> *vramCache = nil;
    if (sort == FHListSortHardwareDesc) {
        gpuScoreCache = [NSMutableDictionary dictionaryWithCapacity:pcs.count];
        vramCache = [NSMutableDictionary dictionaryWithCapacity:pcs.count];
        for (FHPc *pc in pcs) {
            NSNumber *key = @(pc.pcId);
            gpuScoreCache[key] = @([self gpuPerformanceScoreForName:pc.gpu]);
            vramCache[key] = @([self vramGbFromGpuString:pc.gpu]);
        }
    }

    return [pcs sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(FHPc *a, FHPc *b) {
        NSInteger ra = FHAvailabilityRank(a);
        NSInteger rb = FHAvailabilityRank(b);
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;

        if (sort == FHListSortDefault) return NSOrderedSame;

        if (sort == FHListSortPriceAsc) {
            NSComparisonResult p = FHComparePriceAsc(a, b);
            return p != NSOrderedSame ? p : FHCompareTieBreaker(a, b);
        }
        if (sort == FHListSortPriceDesc) {
            BOOL aHas = (a.priceKopecks > 0);
            BOOL bHas = (b.priceKopecks > 0);
            if (aHas != bHas) return aHas ? NSOrderedAscending : NSOrderedDescending;
            if (aHas && a.priceKopecks != b.priceKopecks) {
                return a.priceKopecks > b.priceKopecks ? NSOrderedAscending : NSOrderedDescending;
            }
            return FHCompareTieBreaker(a, b);
        }
        if (sort == FHListSortRatingDesc) {
            NSComparisonResult r = FHCompareDoubleDesc(a.ratingTotal, b.ratingTotal);
            if (r != NSOrderedSame) return r;
            r = FHCompareDoubleDesc(a.ratingHardware, b.ratingHardware);
            if (r != NSOrderedSame) return r;
            return FHCompareTieBreaker(a, b);
        }
        if (sort == FHListSortHardwareDesc) {
            NSComparisonResult r = FHCompareDoubleDesc(a.ratingHardware, b.ratingHardware);
            if (r != NSOrderedSame) return r;
            NSInteger ga = gpuScoreCache[@(a.pcId)].integerValue;
            NSInteger gb = gpuScoreCache[@(b.pcId)].integerValue;
            if (ga != gb) return ga > gb ? NSOrderedAscending : NSOrderedDescending;
            NSInteger va = vramCache[@(a.pcId)].integerValue;
            NSInteger vb = vramCache[@(b.pcId)].integerValue;
            if (va != vb) return va > vb ? NSOrderedAscending : NSOrderedDescending;
            if (a.ramGb != b.ramGb) return a.ramGb > b.ramGb ? NSOrderedAscending : NSOrderedDescending;
            return FHCompareTieBreaker(a, b);
        }
        if (sort == FHListSortPingAsc) {
            NSNumber *liveA = livePingByPcId[@(a.pcId)];
            NSNumber *liveB = livePingByPcId[@(b.pcId)];
            NSInteger tierA = FHLivePingTier(liveA);
            NSInteger tierB = FHLivePingTier(liveB);
            if (tierA != tierB) return tierA < tierB ? NSOrderedAscending : NSOrderedDescending;
            if (tierA == 0) {
                NSInteger msA = liveA.integerValue;
                NSInteger msB = liveB.integerValue;
                if (msA != msB) return msA < msB ? NSOrderedAscending : NSOrderedDescending;
            } else if (tierA == 1) {
                NSInteger sa = a.siteLatencyMs > 0 ? a.siteLatencyMs : NSIntegerMax;
                NSInteger sb = b.siteLatencyMs > 0 ? b.siteLatencyMs : NSIntegerMax;
                if (sa != sb) return sa < sb ? NSOrderedAscending : NSOrderedDescending;
            }
            return FHCompareTieBreaker(a, b);
        }
        return NSOrderedSame;
    }];
}

+ (NSString *)labelForSort:(FHListSort)sort {
    switch (sort) {
        case FHListSortDefault: return @"По умолчанию";
        case FHListSortPingAsc: return @"Сначала с низким пингом";
        case FHListSortPriceAsc: return @"Сначала дешёвые";
        case FHListSortPriceDesc: return @"Сначала дорогие";
        case FHListSortRatingDesc: return @"По рейтингу";
        case FHListSortHardwareDesc: return @"По мощности железа";
    }
    return @"По умолчанию";
}

+ (NSString *)shortLabelForSort:(FHListSort)sort {
    switch (sort) {
        case FHListSortDefault: return @"Сортировка";
        case FHListSortPingAsc: return @"По пингу";
        case FHListSortPriceAsc: return @"Дешевле";
        case FHListSortPriceDesc: return @"Дороже";
        case FHListSortRatingDesc: return @"По рейтингу";
        case FHListSortHardwareDesc: return @"По железу";
    }
    return @"Сортировка";
}

@end
