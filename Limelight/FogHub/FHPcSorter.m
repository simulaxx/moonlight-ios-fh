//
//  FHPcSorter.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHPcSorter.h"

@implementation FHPcSorter

+ (NSInteger)effectivePingForPc:(FHPc *)pc livePingMs:(nullable NSNumber *)livePingMs {
    if (livePingMs != nil) {
        NSInteger ms = livePingMs.integerValue;
        return ms > 0 ? ms : NSIntegerMax;
    }
    if (pc && pc.siteLatencyMs > 0) {
        return pc.siteLatencyMs;
    }
    return NSIntegerMax;
}

+ (NSArray<FHPc *> *)sortPcs:(NSArray<FHPc *> *)pcs
                        sort:(FHListSort)sort
              livePingByPcId:(nullable NSDictionary<NSNumber *, NSNumber *> *)livePingByPcId {
    if (pcs.count <= 1 || sort == FHListSortDefault) {
        return [pcs copy] ?: @[];
    }
    return [pcs sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(FHPc *a, FHPc *b) {
        if (sort == FHListSortPriceAsc || sort == FHListSortPriceDesc) {
            BOOL aHas = (a.priceKopecks > 0);
            BOOL bHas = (b.priceKopecks > 0);
            if (aHas != bHas) {
                return aHas ? NSOrderedAscending : NSOrderedDescending;
            }
            if (!aHas && !bHas) {
                return NSOrderedSame;
            }
            if (a.priceKopecks != b.priceKopecks) {
                if (sort == FHListSortPriceAsc) {
                    return a.priceKopecks < b.priceKopecks ? NSOrderedAscending : NSOrderedDescending;
                }
                return a.priceKopecks > b.priceKopecks ? NSOrderedAscending : NSOrderedDescending;
            }
            return NSOrderedSame;
        }
        if (sort == FHListSortPingAsc) {
            NSNumber *liveA = livePingByPcId[@(a.pcId)];
            NSNumber *liveB = livePingByPcId[@(b.pcId)];
            NSInteger pa = [self effectivePingForPc:a livePingMs:liveA];
            NSInteger pb = [self effectivePingForPc:b livePingMs:liveB];
            if (pa != pb) {
                return pa < pb ? NSOrderedAscending : NSOrderedDescending;
            }
            return NSOrderedSame;
        }
        return NSOrderedSame;
    }];
}

+ (NSString *)labelForSort:(FHListSort)sort {
    switch (sort) {
        case FHListSortDefault: return @"По умолчанию";
        case FHListSortPriceAsc: return @"Сначала дешёвые";
        case FHListSortPriceDesc: return @"Сначала дорогие";
        case FHListSortPingAsc: return @"Сначала с низким пингом";
    }
    return @"По умолчанию";
}

@end
