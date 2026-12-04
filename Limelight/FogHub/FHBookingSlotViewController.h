//
//  FHBookingSlotViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHBookingSlotViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onSuccess)(FHPcBooking *booking);
- (instancetype)initForCreateWithPc:(FHPc *)pc;
- (instancetype)initForEditBooking:(FHPcBooking *)booking pc:(nullable FHPc *)pc;
@end

NS_ASSUME_NONNULL_END
