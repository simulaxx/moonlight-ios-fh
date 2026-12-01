//
//  FHBookingConfirmViewController.h
//  Moonlight (форк FogHub)
//
//  Экран подтверждения запуска сессии по данным GET /gamer/pc/play:
//  показывает тариф (в т. ч. price_insecure), адрес Moonlight из url_moonlight, баланс, число bonus_minutes,
//  переключатель списания бонусов (по умолчанию выключен: копить) и переключатель insecure (при allow_insecure).
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHBookingConfirmViewController : UITableViewController

- (instancetype)initWithPlayInfo:(FHPlayInfo *)playInfo
                            pcId:(NSInteger)pcId
                          pcName:(nullable NSString *)pcName
                   manualPinMode:(BOOL)manualPinMode
                      initialPin:(nullable NSString *)initialPin;

@property (nonatomic, copy, nullable) void (^onConfirm)(BOOL useBonus, BOOL insecure, NSString * _Nullable pin, UINavigationController * _Nullable nav);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

@end

NS_ASSUME_NONNULL_END
