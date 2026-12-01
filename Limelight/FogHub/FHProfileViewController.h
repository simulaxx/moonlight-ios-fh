//
//  FHProfileViewController.h
//  Moonlight (форк FogHub)
//
//  Экран профиля, настроек аккаунта (/gamer/user/me, /update), уведомлений (/notifications),
//  перевыпуска токена (/regenerate-api-token), а также выбора региона.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHRegionPickerViewController : UITableViewController
- (instancetype)initWithSelectedRegionId:(nullable NSNumber *)regionId;
@property (nonatomic, copy, nullable) NSString *clearOptionTitle;   // По умолчанию "Не выбран (сбросить)"
@property (nonatomic) BOOL hideManualEntry;
@property (nonatomic, copy, nullable) void (^onSelect)(NSNumber * _Nullable regionId, NSString * _Nullable regionName);
@end

@interface FHProfileViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onUpdate)(void);
@end

NS_ASSUME_NONNULL_END
