//
//  FHPcViewController.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//
//  Карточка ПК: характеристики и список игр с обложками (PcGame.url_image / url_capsule_image)
//  из GET /gamer/pc/view?expand=games; страница /pc/preview используется только для признака PS5
//  и адреса Sunshine/Moonlight для живого TCP-пинга.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHPcViewController : UITableViewController
- (instancetype)initWithPc:(FHPc *)pc;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@end

NS_ASSUME_NONNULL_END
