//
//  FHSchema.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHEndpoint) {
    FHEndpointNone = 0,
    FHEndpointLogin,
    FHEndpointLogin2FA,
    FHEndpointRegister,
    FHEndpointRestore,
    FHEndpointChangePassword,
    FHEndpointMe,
    FHEndpointUpdate,
    FHEndpointNotifications,
    FHEndpointUpdateNotifications,
    FHEndpointRegenerateApiToken,
    FHEndpointUserMessages,
    FHEndpointGames,
    FHEndpointGameSearch,
    FHEndpointGame,
    FHEndpointSetGameFavorite,
    FHEndpointPcs,
    FHEndpointPc,
    FHEndpointFavoritePcs,
    FHEndpointSetPcFavorite,
    FHEndpointPlayInfo,
    FHEndpointPlay,
    FHEndpointPlaySuccess,
    FHEndpointSessions,
    FHEndpointSession,
    FHEndpointCloseSession,
    FHEndpointSessionReview,
    FHEndpointSaveSessionReview,
    FHEndpointPcBookings,
    FHEndpointPcBook,
    FHEndpointPcBookDelete,
    FHEndpointPlans,
    FHEndpointOperations,
    FHEndpointPay,
};

@interface FHSchema : NSObject

+ (BOOL)endpoint:(FHEndpoint)endpoint acceptsJSON:(nullable NSDictionary *)json;
+ (NSString *)nameForEndpoint:(FHEndpoint)endpoint;

@end

NS_ASSUME_NONNULL_END
