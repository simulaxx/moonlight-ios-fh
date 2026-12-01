//
//  FHLowBalanceWarningView.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHLowBalanceWarningView : UIView

@property (nonatomic, readonly, getter=isShowing) BOOL showing;

+ (CGSize)preferredSizeForMaxWidth:(CGFloat)maxWidth;

- (void)showWithRemainingMinutes:(NSInteger)minutes holdDuration:(NSTimeInterval)holdDuration;
- (void)showWithRemainingMinutes:(NSInteger)minutes;
- (void)hideAnimated;
- (void)dismissImmediately;

@end

NS_ASSUME_NONNULL_END
