//
//  FHGamesViewController.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//
//  Каталог и список игр с обложками из официального API:
//   - режим каталога (GET /gamer/game, /gamer/game/search, /gamer/game/view);
//   - режим списка игр ПК (из GET /gamer/pc/view?expand=games с PcGame.url_image / url_capsule_image);
//   - карточка игры FHGameDetailViewController (GET /gamer/game/view?id=).
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHGamesViewController : UITableViewController
- (instancetype)initForSearch;
- (instancetype)initWithGames:(NSArray<FHGame *> *)games title:(NSString *)title;
/// Вызывается при выборе игры. Если nil, нажатие на строку открывает карточку игры.
@property (nonatomic, copy, nullable) void (^onPick)(FHGame *game);
@end

@interface FHGameDetailViewController : UITableViewController
- (instancetype)initWithGame:(FHGame *)game;
/// Если задан, внизу карточки показывается кнопка выбора игры.
@property (nonatomic, copy, nullable) void (^onPick)(FHGame *game);
/// Заголовок кнопки выбора (по умолчанию "Выбрать игру для фильтра ПК").
@property (nonatomic, copy, nullable) NSString *pickButtonTitle;
@end

NS_ASSUME_NONNULL_END
