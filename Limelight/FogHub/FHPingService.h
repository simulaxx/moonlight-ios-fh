//
//  FHPingService.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const FHPingUpdatedNotification;   // В userInfo передаётся pcId.

@interface FHPingResult : NSObject
@property (nonatomic) NSInteger ms;            // -1 при отсутствии ответа.
@property (nonatomic, strong) NSDate *at;
@property (nonatomic, copy) NSString *target;
@end

@interface FHPingService : NSObject
+ (instancetype)shared;
@property (nonatomic) NSTimeInterval minInterval;
- (nullable FHPingResult *)resultForPc:(NSInteger)pcId;
- (BOOL)isMeasuring:(NSInteger)pcId;
- (NSInteger)measuredCountForPcIds:(NSArray<NSNumber *> *)pcIds;
- (BOOL)hasPendingForPcIds:(NSArray<NSNumber *> *)pcIds;
- (void)requestPcs:(NSArray<NSNumber *> *)pcIds force:(BOOL)force;
- (void)cancelPending;
+ (NSString *)ageText:(NSDate *)date;
+ (NSString *)shortText:(nullable FHPingResult *)r measuring:(BOOL)measuring;
@end

NS_ASSUME_NONNULL_END
