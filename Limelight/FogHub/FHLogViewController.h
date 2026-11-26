//
//  FHLogViewController.h
//  Moonlight (форк FogHub)
//
//  Экран «Журнал»: просмотр, копирование, отправка и очистка FHDiagLog.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHLogViewController : UIViewController
+ (void)presentFrom:(UIViewController *)presenter;
/// Пример: "Moonlight FH 9.0.2 (build N), commit abc1234, iOS 26.1, iPhone17,1"
+ (NSString *)appVersionLine;
@end

NS_ASSUME_NONNULL_END
