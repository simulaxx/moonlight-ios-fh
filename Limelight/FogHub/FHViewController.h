//
//  FHViewController.h
//  Moonlight (форк FogHub)
//
//  Главный экран FogHub: баланс, активные сессии (завершить или оценить) и список ПК со статусом, ценой и пингом.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHViewController : UITableViewController
/// Открывает экран FogHub модально в отдельном UINavigationController.
+ (void)presentFrom:(UIViewController *)presenter;
/// То же самое, но сразу открывает подтверждение брони для pcId с подставленным PIN из Moonlight.
+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(nullable NSString *)pin;
@end

NS_ASSUME_NONNULL_END
