//
//  FH2FAViewController.h
//  Moonlight (форк FogHub)
//
//  Экран ввода одноразового кода 2FA из Telegram или VK:
//  таймер срока действия (5 минут), счётчик попыток и обработка HTTP 429.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FH2FAViewController : UIViewController

- (instancetype)initWithTwoFactorToken:(NSString *)twoFactorToken
                             expiresIn:(NSInteger)expiresIn
                               message:(nullable NSString *)message;

@property (nonatomic, copy, nullable) void (^onSuccess)(FHUser * _Nullable user);
@property (nonatomic, copy, nullable) void (^onRestartLogin)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

@end

NS_ASSUME_NONNULL_END
