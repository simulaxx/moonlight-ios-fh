//
//  FHRegisterViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHRegisterViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onRegistered)(FHUser * _Nullable user);
@end

NS_ASSUME_NONNULL_END
