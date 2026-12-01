//
//  FHBookingFlow.h
//  Moonlight (форк FogHub)
//
//  Автомат состояний для сценария «забронировать и подключить» (зависит только от Foundation).
//
//  Порядок работы FogHub (официальный API) и Sunshine:
//    1. GET /gamer/pc/play?id=N (без брони) возвращает параметры запуска (resume, requires_pin,
//       price, balance, bonus_minutes, allow_insecure, insecure, url_moonlight). Адрес Moonlight
//       берётся из url_moonlight, а HTML-парсер (/pc/preview или /pc/play) используется только
//       как резервный вариант при пустом url_moonlight.
//    2. Если resume=true и ПК уже сопряжён на этом устройстве, POST /gamer/pc/play уходит с resume=true (без PIN),
//       затем GET /gamer/pc/play-success?id=N (и при сбое GET /gamer/session?status=1&pc_id=N) подтверждает Session
//       и клиент ждёт доступности хоста.
//    3. Иначе Moonlight добавляет хост, запускает PairManager (getservercert ждёт PIN),
//       затем POST /gamer/pc/play с resume=false и PIN запускает платную сессию и передаёт PIN в Sunshine,
//       а GET /gamer/pc/play-success?id=N читает объект Session.
//    4. Сопряжение завершается, хост сохраняется в Moonlight. Закрытие сессии на сбое идёт через POST /gamer/session/close.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FHFlowState) {
    FHFlowIdle = 0,
    FHFlowResolvingAddress,   // Получение адреса Moonlight и проверка resume
    FHFlowAddingHost,         // Проверка serverinfo и добавление хоста
    FHFlowStartingPairing,    // PairManager запущен, PIN готов, но getservercert ещё не отправлен
    FHFlowBooking,            // POST /gamer/pc/play (при успехе начинается платная сессия)
    FHFlowWaitingForPair,     // Бронь прошла, ждём завершения сопряжения / готовности хоста
    FHFlowDone,               // Забронировано и сопряжено
    FHFlowFailedNotBooked,    // Ошибка до списания средств
    FHFlowFailedBooked,       // Платная сессия уже идёт, но сопряжение не удалось или вышло время
    FHFlowOutcomeUnknown,     // POST ушёл, но проверка через play-success и /gamer/session не подтвердила итог
};

typedef NS_ENUM(NSInteger, FHFlowAction) {
    FHFlowActionNone = 0,
    FHFlowActionPrepare,             // Проверить resume / получить адрес Moonlight
    FHFlowActionAddHost,
    FHFlowActionStartPairing,
    FHFlowActionPostBooking,         // Строго не больше одного раза за сценарий
    FHFlowActionStartWatchdog,
    FHFlowActionSavePairedHost,
    FHFlowActionFetchFullPlayInfo,   // GET /gamer/pc/play?id=N&resume=0 (параметры для входа с PIN, без брони)
    FHFlowActionPostResume,          // POST /gamer/pc/play с resume=true (без PIN); считается единственным POST брони
};

@interface FHBookingFlow : NSObject
@property (nonatomic, readonly) FHFlowState state;
@property (nonatomic, readonly, copy, nullable) NSString *pin;
@property (nonatomic, readonly, copy, nullable) NSString *address;
@property (nonatomic, readonly, copy, nullable) NSString *message;   // Последний статус или ошибка для экрана
@property (nonatomic, readonly) BOOL booked;                          // Бронь подтверждена
@property (nonatomic, readonly) NSUInteger bookingPosts;              // Счётчик запросов брони (<= 1)
@property (nonatomic, readonly) BOOL hostWasAlreadyPaired;
/// Бронь с resume=true: сопряжение не нужно, ждём ответа уже сопряжённого хоста.
@property (nonatomic, readonly) BOOL resumeMode;
/// Нужно ли предлагать завершить сессию (деньги тратятся или статус неизвестен).
@property (nonatomic, readonly) BOOL shouldOfferEndSession;
@property (nonatomic, readonly) BOOL sessionEnded;

- (FHFlowAction)start;
- (FHFlowAction)cancelBeforeBooking;
- (void)markSessionEnded;
- (FHFlowAction)playInfoReadyWithAddress:(nullable NSString *)address error:(nullable NSString *)error;
/// GET /gamer/pc/play вернул resume=true (без PIN).
/// При pairedHere=YES отправляем POST с resume=true; при NO один раз запрашиваем GET /gamer/pc/play?resume=0.
- (FHFlowAction)resumeOffered:(nullable NSString *)address pairedHere:(BOOL)pairedHere;
- (FHFlowAction)hostAdded:(BOOL)ok error:(nullable NSString *)error;
- (FHFlowAction)pinGenerated:(NSString *)pin;
- (FHFlowAction)pairRequestPending;            // Хост уже ждёт PIN
- (FHFlowAction)hostAlreadyPaired;             // Сопряжение не требуется, но бронь нужна
/// Хост уже сопряжён в Moonlight, и API разрешил resume=true: бронируем без PIN и ждём ответа ПК.
- (FHFlowAction)hostAlreadyPairedUseResume;
/// ok=YES: бронь подтверждена (200 POST/play-success или активная сессия из /gamer/session), ok=NO: активной сессии точно нет.
/// Допустимо вызывать и при повторной проверке из FHFlowOutcomeUnknown.
- (FHFlowAction)bookingFinished:(BOOL)ok error:(nullable NSString *)error;
/// POST отправлен, но проверить итог не удалось. В этом состоянии нельзя сообщать, что деньги не списались.
- (FHFlowAction)bookingUnverified:(NSString *)message;
- (FHFlowAction)pairingSucceeded;
- (FHFlowAction)pairingFailed:(NSString *)error;
- (FHFlowAction)watchdogFired;
+ (NSString *)titleForState:(FHFlowState)state;
@end

NS_ASSUME_NONNULL_END
