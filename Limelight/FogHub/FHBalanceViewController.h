//
//  FHBalanceViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHBalanceViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onBalanceChange)(void);
@end

NS_ASSUME_NONNULL_END
