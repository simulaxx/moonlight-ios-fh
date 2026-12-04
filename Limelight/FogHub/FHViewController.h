//
//  FHViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHViewController : UITableViewController
+ (void)presentFrom:(UIViewController *)presenter;
+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(nullable NSString *)pin;
@end

NS_ASSUME_NONNULL_END
