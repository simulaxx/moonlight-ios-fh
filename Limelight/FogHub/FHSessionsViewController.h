//
//  FHSessionsViewController.h
//  Moonlight (форк FogHub)
//
//  История сессий (GET /gamer/session), детали сессии (GET /gamer/session/view)
//  и форма отзыва (GET/POST /gamer/session/review).
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>
#import "FHModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface FHSessionsViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onChange)(void);
@end

@interface FHSessionDetailViewController : UITableViewController
- (instancetype)initWithSession:(FHSession *)session;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@end

@interface FHReviewViewController : UITableViewController
- (instancetype)initWithSessionId:(NSInteger)sessionId title:(nullable NSString *)title;
@property (nonatomic, copy, nullable) void (^onSaved)(FHReview *review);
@property (nonatomic, copy, nullable) void (^onCancel)(void);
@end

NS_ASSUME_NONNULL_END
