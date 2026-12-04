//
//  FHPcSorter.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHListSort) {
    FHListSortDefault = 0,
    FHListSortPriceAsc = 1,
    FHListSortPriceDesc = 2,
    FHListSortPingAsc = 3,
};

@interface FHPcSorter : NSObject

/// Живой замер (> 0) приоритетнее пинга с сайта. Неизвестные и нулевые значения дают NSIntegerMax, чтобы попадать в конец списка.
+ (NSInteger)effectivePingForPc:(FHPc *)pc livePingMs:(nullable NSNumber *)livePingMs;

+ (NSArray<FHPc *> *)sortPcs:(NSArray<FHPc *> *)pcs
                        sort:(FHListSort)sort
              livePingByPcId:(nullable NSDictionary<NSNumber *, NSNumber *> *)livePingByPcId;

+ (NSString *)labelForSort:(FHListSort)sort;

@end

NS_ASSUME_NONNULL_END
