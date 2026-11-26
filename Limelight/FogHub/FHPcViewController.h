//
//  FHPcViewController.h
//  Moonlight (форк FogHub)
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHPcViewController : UITableViewController
- (instancetype)initWithPc:(FHPc *)pc;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@end

NS_ASSUME_NONNULL_END
