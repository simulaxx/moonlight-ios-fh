//
//  FHGamesViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHGamesViewController : UITableViewController
- (instancetype)initForSearch;
- (instancetype)initWithGames:(NSArray<FHGame *> *)games title:(NSString *)title;
@property (nonatomic, copy, nullable) void (^onPick)(FHGame *game);
@end

@interface FHGameDetailViewController : UITableViewController
- (instancetype)initWithGame:(FHGame *)game;
@property (nonatomic, copy, nullable) void (^onPick)(FHGame *game);
@property (nonatomic, copy, nullable) NSString *pickButtonTitle;
@end

NS_ASSUME_NONNULL_END
