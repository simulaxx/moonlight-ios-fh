//
//  FHGamesViewController.h
//  Moonlight (форк FogHub)
//
//  Список игр с обложками. Два режима:
//   - поиск по каталогу /game/list?GameSearch[name]=… (без входа), показывает число ПК с игрой;
//   - локальный фильтр по списку игр выбранного ПК (со страницы /pc/preview).
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHGamesViewController : UITableViewController
- (instancetype)initForSearch;
- (instancetype)initWithGames:(NSArray<FHGame *> *)games title:(NSString *)title;
/// Вызывается при выборе игры. Если nil, строки не нажимаются.
@property (nonatomic, copy, nullable) void (^onPick)(FHGame *game);
@end

NS_ASSUME_NONNULL_END
