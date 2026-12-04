//
//  FHLogViewController.h
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHLogViewController : UIViewController
+ (void)presentFrom:(UIViewController *)presenter;
+ (NSString *)appVersionLine;
@end

NS_ASSUME_NONNULL_END
