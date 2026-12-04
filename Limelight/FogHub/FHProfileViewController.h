//
//  FHProfileViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHRegionPickerViewController : UITableViewController
- (instancetype)initWithSelectedRegionId:(nullable NSNumber *)regionId;
@property (nonatomic, copy, nullable) NSString *clearOptionTitle;
@property (nonatomic) BOOL hideManualEntry;
@property (nonatomic, copy, nullable) void (^onSelect)(NSNumber * _Nullable regionId, NSString * _Nullable regionName);
@end

@interface FHProfileViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onUpdate)(void);
@end

NS_ASSUME_NONNULL_END
