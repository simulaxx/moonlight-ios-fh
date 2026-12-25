//
//  FHGamepadService.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHGamepadStyle) {
    FHGamepadStyleNone = 0,
    FHGamepadStyleXbox,
    FHGamepadStylePlayStation,
    FHGamepadStyleNintendo,
    FHGamepadStyleGeneric
};

typedef NS_ENUM(NSInteger, FHGamepadAction) {
    FHGamepadActionConfirm = 0,
    FHGamepadActionBack,
    FHGamepadActionSecondary,
    FHGamepadActionRefresh,
    FHGamepadActionPrevTab,
    FHGamepadActionNextTab,
    FHGamepadActionMenu
};

typedef NS_ENUM(NSInteger, FHGamepadDirection) {
    FHGamepadDirectionUp = 0,
    FHGamepadDirectionDown,
    FHGamepadDirectionLeft,
    FHGamepadDirectionRight
};

extern NSString *const FHGamepadServiceStateDidChangeNotification;

@protocol FHGamepadNavigable <NSObject>
@optional
- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction;
- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action;
- (void)fh_gamepadStateDidChange;
@end

@interface FHGamepadService : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL isConnected;
@property (nonatomic, readonly) FHGamepadStyle style;
@property (nonatomic) BOOL streamActive;
@property (nonatomic, strong, readonly, nullable) GCController *activeController;

+ (nullable UIImage *)imageForAction:(FHGamepadAction)action pointSize:(CGFloat)pointSize;
- (UIColor *)tintColorForAction:(FHGamepadAction)action;
+ (UIColor *)tintColorForAction:(FHGamepadAction)action;

+ (void)applyFocusHighlight:(BOOL)focused toView:(UIView *)view cornerRadius:(CGFloat)radius;

@end

@interface UIAlertAction (FHGamepad)
+ (UIAlertAction *)fh_actionWithTitle:(nullable NSString *)title
                                style:(UIAlertActionStyle)style
                              handler:(void (^ _Nullable)(UIAlertAction *action))handler;
@end

@interface UIAlertController (FHGamepad)
- (UIAlertAction *)fh_addActionWithTitle:(nullable NSString *)title
                                   style:(UIAlertActionStyle)style
                                 handler:(void (^ _Nullable)(UIAlertAction *action))handler;
@end

NS_ASSUME_NONNULL_END
