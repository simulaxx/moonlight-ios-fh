//
//  FHPcListViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHPcListViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onSessionOrBalanceChange)(void);
- (instancetype)initWithInitialGameFilter:(nullable FHGame *)game;
@end

NS_ASSUME_NONNULL_END
