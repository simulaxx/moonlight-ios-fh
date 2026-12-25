//
//  FHGamepadGlyphView.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHGamepadService.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHGamepadGlyphView : UIView

@property (nonatomic) FHGamepadAction action;
@property (nonatomic) CGFloat pointSize;
@property (nonatomic, strong, readonly) UIImageView *imageView;

- (instancetype)initWithAction:(FHGamepadAction)action;
- (instancetype)initWithAction:(FHGamepadAction)action pointSize:(CGFloat)pointSize;

+ (UIBarButtonItem *)barButtonItemWithSystemItem:(UIBarButtonSystemItem)systemItem
                                   gamepadAction:(FHGamepadAction)gamepadAction
                                          target:(nullable id)target
                                        selector:(nullable SEL)sel;

+ (UIBarButtonItem *)barButtonItemWithTitle:(nullable NSString *)title
                                systemImage:(nullable NSString *)systemImage
                              gamepadAction:(FHGamepadAction)gamepadAction
                                     target:(nullable id)target
                                   selector:(nullable SEL)sel;

+ (nullable UIBarButtonItem *)backGlyphBarButtonItemWithTarget:(nullable id)target
                                                      selector:(nullable SEL)sel;

+ (void)configureBackGlyphForViewController:(UIViewController *)vc;

+ (void)attachGlyph:(FHGamepadAction)action toButton:(UIButton *)button;

+ (UIView *)segmentedHeaderWithControl:(UISegmentedControl *)segmented;

@end

NS_ASSUME_NONNULL_END
