// FHPcSorter.h — GPLv3

#import <Foundation/Foundation.h>
#import "FHModels.h"

@class FHSteamGameRequirements;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHListSort) {
    FHListSortDefault = 0,
    FHListSortPriceAsc = 1,
    FHListSortPriceDesc = 2,
    FHListSortPingAsc = 3,
    FHListSortRatingDesc = 4,
    FHListSortHardwareDesc = 5,
};

typedef NS_ENUM(NSInteger, FHPcCompatibilityLevel) {
    FHPcCompatibilityUnknown = 0,
    FHPcCompatibilityRecommended = 1,
    FHPcCompatibilityMinimum = 2,
    FHPcCompatibilityLow = 3,
};

@interface FHPcSorter : NSObject

+ (BOOL)isBookedPc:(nullable FHPc *)pc;
+ (NSInteger)effectivePingForPc:(FHPc *)pc livePingMs:(nullable NSNumber *)livePingMs;

+ (NSInteger)gpuPerformanceScoreForName:(nullable NSString *)gpuName;
+ (NSInteger)vramGbFromGpuString:(nullable NSString *)gpuName;
+ (nullable NSString *)shortGpuLabelFromString:(nullable NSString *)gpuName;

+ (FHPcCompatibilityLevel)compatibilityOfPc:(FHPc *)pc
                           withRequirements:(nullable FHSteamGameRequirements *)reqs
                                     reason:(NSString * _Nullable * _Nullable)outReason;

+ (NSArray<FHPc *> *)sortPcs:(NSArray<FHPc *> *)pcs
                        sort:(FHListSort)sort
              livePingByPcId:(nullable NSDictionary<NSNumber *, NSNumber *> *)livePingByPcId;

+ (NSString *)labelForSort:(FHListSort)sort;
+ (NSString *)shortLabelForSort:(FHListSort)sort;

@end

NS_ASSUME_NONNULL_END
