//
//  FHPcViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHPcViewController : UITableViewController
- (instancetype)initWithPc:(FHPc *)pc;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@end

NS_ASSUME_NONNULL_END
