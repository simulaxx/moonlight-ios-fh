//
//  FHBookingFlow.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHFlowState) {
    FHFlowIdle = 0,
    FHFlowResolvingAddress,
    FHFlowAddingHost,
    FHFlowStartingPairing,
    FHFlowBooking,
    FHFlowWaitingForPair,
    FHFlowDone,
    FHFlowFailedNotBooked,
    FHFlowFailedBooked,
    FHFlowOutcomeUnknown,
};

typedef NS_ENUM(NSInteger, FHFlowAction) {
    FHFlowActionNone = 0,
    FHFlowActionPrepare,
    FHFlowActionAddHost,
    FHFlowActionStartPairing,
    FHFlowActionPostBooking,         // Разрешено не более одного раза за сценарий.
    FHFlowActionStartWatchdog,
    FHFlowActionSavePairedHost,
    FHFlowActionFetchFullPlayInfo,   // GET /gamer/pc/play?id=N&resume=0 без брони.
    FHFlowActionPostResume,          // Учитывается как единственный POST брони.
};

@interface FHBookingFlow : NSObject
@property (nonatomic, readonly) FHFlowState state;
@property (nonatomic, readonly, copy, nullable) NSString *pin;
@property (nonatomic, readonly, copy, nullable) NSString *address;
@property (nonatomic, readonly, copy, nullable) NSString *message;
@property (nonatomic, readonly) BOOL booked;
@property (nonatomic, readonly) NSUInteger bookingPosts;
@property (nonatomic, readonly) BOOL hostWasAlreadyPaired;
@property (nonatomic, readonly) BOOL resumeMode;
@property (nonatomic, readonly) BOOL shouldOfferEndSession;
@property (nonatomic, readonly) BOOL sessionEnded;

- (FHFlowAction)start;
- (FHFlowAction)cancelBeforeBooking;
- (void)markSessionEnded;
- (FHFlowAction)playInfoReadyWithAddress:(nullable NSString *)address error:(nullable NSString *)error;
- (FHFlowAction)resumeOffered:(nullable NSString *)address pairedHere:(BOOL)pairedHere;
- (FHFlowAction)hostAdded:(BOOL)ok error:(nullable NSString *)error;
- (FHFlowAction)pinGenerated:(NSString *)pin;
- (FHFlowAction)pairRequestPending;
- (FHFlowAction)hostAlreadyPaired;
- (FHFlowAction)hostAlreadyPairedUseResume;
/// Допустимо вызывать также при повторной проверке из FHFlowOutcomeUnknown.
- (FHFlowAction)bookingFinished:(BOOL)ok error:(nullable NSString *)error;
/// POST ушёл, но итог не подтверждён. Сообщать об отсутствии оплаты нельзя.
- (FHFlowAction)bookingUnverified:(NSString *)message;
- (FHFlowAction)pairingSucceeded;
- (FHFlowAction)pairingFailed:(NSString *)error;
- (FHFlowAction)watchdogFired;
+ (NSString *)titleForState:(FHFlowState)state;
@end

NS_ASSUME_NONNULL_END
