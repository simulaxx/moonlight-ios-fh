//
//  FHBookingFlow.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHBookingFlow.h"

@interface FHBookingFlow ()
@property (nonatomic, readwrite) FHFlowState state;
@property (nonatomic, readwrite, copy) NSString *pin;
@property (nonatomic, readwrite, copy) NSString *address;
@property (nonatomic, readwrite, copy) NSString *message;
@property (nonatomic, readwrite) BOOL booked;
@property (nonatomic, readwrite) NSUInteger bookingPosts;
@property (nonatomic, readwrite) BOOL hostWasAlreadyPaired;
@property (nonatomic, readwrite) BOOL resumeMode;
@property (nonatomic) BOOL fullInfoRequested;
@property (nonatomic) BOOL pairingDone;          // Сопряжение завершилось раньше ответа на POST брони
@property (nonatomic) BOOL pairingFailedEarly;   // Сопряжение упало во время выполнения POST брони
@property (nonatomic, copy, nullable) NSString *pairingFailureMessage;
@property (nonatomic, readwrite) BOOL sessionEnded;
@end

@implementation FHBookingFlow

- (BOOL)shouldOfferEndSession {
    return !self.sessionEnded && ((self.booked && self.state == FHFlowFailedBooked) || self.state == FHFlowOutcomeUnknown);
}

- (FHFlowAction)cancelBeforeBooking {
    if (self.bookingPosts > 0) return FHFlowActionNone;
    if (self.state == FHFlowIdle || self.state == FHFlowResolvingAddress ||
        self.state == FHFlowAddingHost || self.state == FHFlowStartingPairing) {
        return [self failBeforeBooking:@"Отменено пользователем"];
    }
    return FHFlowActionNone;
}

- (void)markSessionEnded {
    self.sessionEnded = YES;
}

- (FHFlowAction)bookingUnverified:(NSString *)message {
    if (self.state != FHFlowBooking) return FHFlowActionNone;
    if (self.pairingDone && !self.hostWasAlreadyPaired) {   // Раз сопряжение с нашим PIN прошло, сервер точно доставил его на ПК
        self.booked = YES;
        self.state = FHFlowDone;
        return FHFlowActionSavePairedHost;
    }
    self.state = FHFlowOutcomeUnknown;
    self.message = message;
    return FHFlowActionNone;
}

- (FHFlowAction)failBeforeBooking:(NSString *)msg {
    self.state = FHFlowFailedNotBooked;
    self.message = msg;
    return FHFlowActionNone;
}

- (FHFlowAction)start {
    if (self.state != FHFlowIdle) return FHFlowActionNone;
    self.state = FHFlowResolvingAddress;
    return FHFlowActionPrepare;
}

- (FHFlowAction)playInfoReadyWithAddress:(NSString *)address error:(NSString *)error {
    if (self.state != FHFlowResolvingAddress) return FHFlowActionNone;
    if (address.length == 0) return [self failBeforeBooking:error ?: @"Нет адреса Moonlight"];
    self.address = address;
    self.state = FHFlowAddingHost;
    return FHFlowActionAddHost;
}

- (FHFlowAction)resumeOffered:(NSString *)address pairedHere:(BOOL)pairedHere {
    if (self.state != FHFlowResolvingAddress) return FHFlowActionNone;
    if (pairedHere && address.length) {
        self.address = address;
        self.resumeMode = YES;
        self.hostWasAlreadyPaired = YES;
        if (self.bookingPosts > 0) return FHFlowActionNone;
        self.bookingPosts += 1;
        self.state = FHFlowBooking;
        return FHFlowActionPostResume;
    }
    if (self.fullInfoRequested) {
        return [self failBeforeBooking:@"Сервер снова предложил «Продолжить» вместо запуска по PIN. Ничего не бронировалось."];
    }
    self.fullInfoRequested = YES;
    return FHFlowActionFetchFullPlayInfo;
}

- (FHFlowAction)hostAdded:(BOOL)ok error:(NSString *)error {
    if (self.state != FHFlowAddingHost) return FHFlowActionNone;
    if (!ok) return [self failBeforeBooking:error ?: @"ПК не отвечает"];
    self.state = FHFlowStartingPairing;
    return FHFlowActionStartPairing;
}

- (FHFlowAction)pinGenerated:(NSString *)pin {
    if (self.state == FHFlowStartingPairing) self.pin = pin;
    return FHFlowActionNone;
}

- (FHFlowAction)book {
    if (self.bookingPosts > 0) return FHFlowActionNone;   // Повторный платный POST запрещён
    self.bookingPosts += 1;
    self.state = FHFlowBooking;
    return FHFlowActionPostBooking;
}

- (FHFlowAction)pairRequestPending {
    if (self.state != FHFlowStartingPairing || self.pin.length == 0) return FHFlowActionNone;
    return [self book];
}

- (FHFlowAction)hostAlreadyPaired {
    if (self.state != FHFlowStartingPairing) return FHFlowActionNone;
    self.hostWasAlreadyPaired = YES;
    self.pairingDone = YES;
    if (self.pin.length == 0) self.pin = @"0000";
    return [self book];
}

- (FHFlowAction)hostAlreadyPairedUseResume {
    if (self.state != FHFlowStartingPairing) return FHFlowActionNone;
    self.hostWasAlreadyPaired = YES;
    self.resumeMode = YES;
    return [self book];
}

- (FHFlowAction)bookingFinished:(BOOL)ok error:(NSString *)error {
    if (self.state != FHFlowBooking && self.state != FHFlowOutcomeUnknown) return FHFlowActionNone;
    if (!ok) return [self failBeforeBooking:error ?: @"Бронь не прошла"];
    self.booked = YES;
    self.message = nil;
    if (self.pairingFailedEarly) {
        self.state = FHFlowFailedBooked;
        if (self.pairingFailureMessage.length) self.message = self.pairingFailureMessage;
        return FHFlowActionNone;
    }
    if (self.pairingDone) {
        self.state = FHFlowDone;
        return self.hostWasAlreadyPaired ? FHFlowActionNone : FHFlowActionSavePairedHost;
    }
    self.state = FHFlowWaitingForPair;
    return FHFlowActionStartWatchdog;
}

- (FHFlowAction)pairingSucceeded {
    switch (self.state) {
        case FHFlowBooking:            // Сопряжение успело завершиться до ответа сервера на бронь
            self.pairingDone = YES;
            return FHFlowActionNone;
        case FHFlowOutcomeUnknown:     // Раз сервер доставил наш PIN на ПК, бронь точно сработала
            self.booked = YES;
            self.state = FHFlowDone;
            self.message = nil;
            return FHFlowActionSavePairedHost;
        case FHFlowWaitingForPair:
        case FHFlowFailedBooked:       // Если сопряжение завершилось после таймаута, всё равно считаем это успехом (если сессия не закрыта)
            if (self.sessionEnded) return FHFlowActionNone;
            self.state = FHFlowDone;
            self.message = nil;
            return FHFlowActionSavePairedHost;
        default:
            return FHFlowActionNone;
    }
}

- (FHFlowAction)pairingFailed:(NSString *)error {
    switch (self.state) {
        case FHFlowAddingHost:
        case FHFlowStartingPairing:
            return [self failBeforeBooking:error];
        case FHFlowBooking:
        case FHFlowOutcomeUnknown:
        case FHFlowWaitingForPair:
            // На этапе FHFlowBooking / FHFlowOutcomeUnknown бронь ещё может подтвердиться, поэтому запоминаем сбой до ответа bookingFinished.
            if (self.state == FHFlowBooking || self.state == FHFlowOutcomeUnknown) {
                self.pairingFailureMessage = error;
                if (self.state == FHFlowBooking) self.message = error;
                self.pairingFailedEarly = YES;
                return FHFlowActionNone;
            }
            self.state = FHFlowFailedBooked;
            self.message = error;
            return FHFlowActionNone;
        default:
            return FHFlowActionNone;
    }
}

- (FHFlowAction)watchdogFired {
    if (self.state != FHFlowWaitingForPair) return FHFlowActionNone;
    self.state = FHFlowFailedBooked;
    self.message = self.resumeMode ? @"ПК не стал доступен в Moonlight за 90 с" : @"Сопряжение не завершилось вовремя";
    return FHFlowActionNone;
}

+ (NSString *)titleForState:(FHFlowState)state {
    switch (state) {
        case FHFlowIdle: return @"";
        case FHFlowResolvingAddress: return @"Получаю адрес ПК…";
        case FHFlowAddingHost: return @"Проверяю ПК и добавляю в Moonlight…";
        case FHFlowStartingPairing: return @"Начинаю сопряжение…";
        case FHFlowBooking: return @"Бронирую…";
        case FHFlowWaitingForPair: return @"Жду, пока ПК станет доступен…";
        case FHFlowDone: return @"Готово";
        case FHFlowFailedNotBooked: return @"Не получилось";
        case FHFlowFailedBooked: return @"Сессия идёт, но сопряжение не удалось";
        case FHFlowOutcomeUnknown: return @"Результат брони неизвестен";
    }
    return @"";
}

@end
