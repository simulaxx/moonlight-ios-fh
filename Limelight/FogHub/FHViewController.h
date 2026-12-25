// FHViewController.h — GPLv3

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onOpenAllGames)(void);
@property (nonatomic, copy, nullable) void (^onOpenAllPcs)(void);
- (instancetype)initAsRoot;
+ (void)presentFrom:(UIViewController *)presenter;
+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(nullable NSString *)pin;
@end

@interface FHStreamSettingsViewController : UITableViewController
@end

@interface FHOnboardingViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onFinish)(BOOL authenticated);
+ (BOOL)shouldPresentOnLaunch;
+ (void)markCompleted;
@end

@interface FHAboutViewController : UITableViewController
@end

@interface FHRootContainerViewController : UIViewController
- (instancetype)initWithMoonlightRevealController:(UIViewController *)moonlightRevealController;
- (void)showFogHubAnimated:(BOOL)animated;
- (void)showMoonlightAnimated:(BOOL)animated;
- (void)handleQuickActionType:(NSString *)type;
- (void)updateActiveSessionBadgeCount:(NSInteger)count;
- (nullable UIViewController *)fh_activeChildViewController;
@end

NS_ASSUME_NONNULL_END
