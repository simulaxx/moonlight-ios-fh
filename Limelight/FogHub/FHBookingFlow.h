//
//  FHBookingFlow.h
//  Moonlight (форк FogHub)
//
//  Автомат состояний для сценария «забронировать и подключить» (зависит только от Foundation).
//
//  Порядок работы FogHub и Sunshine:
//    1. GET /pc/play?id=N (без брони) даёт адрес Moonlight. Sunshine на ПК отвечает на /serverinfo ещё до брони
//       (SUNSHINE_SERVER_FREE, PairStatus 0), поэтому хост можно добавить заранее.
//    2. Moonlight запускает сопряжение, генерирует PIN и отправляет getservercert, который ждёт ввода PIN на хосте.
//    3. POST /pc/play?id=N с Pc[pin]=PIN запускает платную сессию и передаёт PIN в Sunshine.
//       Sunshine принимает PIN только при активном getservercert, поэтому POST должен уходить после шага 2.
//    4. Сопряжение завершается, хост сохраняется в Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHFlowState) {
    FHFlowIdle = 0,
    FHFlowResolvingAddress,   // GET /pc/play
    FHFlowAddingHost,         // Проверка serverinfo и добавление хоста
    FHFlowStartingPairing,    // PairManager запущен, PIN готов, но getservercert ещё не отправлен
    FHFlowBooking,            // POST /pc/play с PIN (при успехе начинается платная сессия)
    FHFlowWaitingForPair,     // Бронь прошла, ждём завершения сопряжения
    FHFlowDone,               // Забронировано и сопряжено
    FHFlowFailedNotBooked,    // Ошибка до списания средств
    FHFlowFailedBooked,       // Платная сессия уже идёт, но сопряжение не удалось или вышло время
    FHFlowOutcomeUnknown,     // POST ушёл, но ни его ответ, ни /session/list не подтвердили итог
};

typedef NS_ENUM(NSInteger, FHFlowAction) {
    FHFlowActionNone = 0,
    FHFlowActionFetchPlayForm,
    FHFlowActionAddHost,
    FHFlowActionStartPairing,
    FHFlowActionPostBooking,         // Строго не больше одного раза за сценарий
    FHFlowActionStartWatchdog,
    FHFlowActionSavePairedHost,
    FHFlowActionFetchFullPlayForm,   // GET /pc/play?id=N&resume=0 (обычная форма с PIN, без брони)
    FHFlowActionPostResume,          // POST формы «Продолжить» (Pc[resume]=1, без PIN); считается единственным POST брони
};

@interface FHBookingFlow : NSObject
@property (nonatomic, readonly) FHFlowState state;
@property (nonatomic, readonly, copy, nullable) NSString *pin;
@property (nonatomic, readonly, copy, nullable) NSString *address;
@property (nonatomic, readonly, copy, nullable) NSString *message;   // Последний статус или ошибка для экрана
@property (nonatomic, readonly) BOOL booked;                          // Бронь подтверждена
@property (nonatomic, readonly) NSUInteger bookingPosts;              // Счётчик запросов брони (<= 1)
@property (nonatomic, readonly) BOOL hostWasAlreadyPaired;
/// Бронь через форму «Продолжить»: сопряжение не нужно, ждём ответа уже сопряжённого хоста.
@property (nonatomic, readonly) BOOL resumeMode;
/// Нужно ли предлагать завершить сессию (деньги тратятся или статус неизвестен).
@property (nonatomic, readonly) BOOL shouldOfferEndSession;

- (FHFlowAction)start;
- (FHFlowAction)playFormLoaded:(nullable NSString *)address error:(nullable NSString *)error;
/// GET /pc/play вернул форму «Продолжить» (без moonlight_url и PIN).
/// При pairedHere=YES отправляем форму «Продолжить»; при NO один раз запрашиваем обычную форму с &resume=0.
- (FHFlowAction)resumeOffered:(nullable NSString *)address pairedHere:(BOOL)pairedHere;
- (FHFlowAction)hostAdded:(BOOL)ok error:(nullable NSString *)error;
- (FHFlowAction)pinGenerated:(NSString *)pin;
- (FHFlowAction)pairRequestPending;            // Хост уже ждёт PIN
- (FHFlowAction)hostAlreadyPaired;             // Сопряжение не требуется, но бронь нужна
/// Хост уже сопряжён в Moonlight, и сайт ранее показал «Продолжить»: бронируем без фиктивного PIN и ждём ответа ПК.
- (FHFlowAction)hostAlreadyPairedUseResume;
/// ok=YES означает подтверждённую бронь (редирект 302 или запись в /session/list), ok=NO означает, что активной сессии точно нет.
- (FHFlowAction)bookingFinished:(BOOL)ok error:(nullable NSString *)error;
/// POST отправлен, но проверить итог не удалось. В этом состоянии нельзя сообщать, что деньги не списались.
- (FHFlowAction)bookingUnverified:(NSString *)message;
- (FHFlowAction)pairingSucceeded;
- (FHFlowAction)pairingFailed:(NSString *)error;
- (FHFlowAction)watchdogFired;
+ (NSString *)titleForState:(FHFlowState)state;
@end

NS_ASSUME_NONNULL_END
