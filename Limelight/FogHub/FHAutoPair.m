//
//  FHAutoPair.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHAutoPair.h"
#import "FHBookingFlow.h"
#import "FHBookingConfirmViewController.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "PairManager.h"
#import "HttpManager.h"
#import "HttpRequest.h"
#import "ServerInfoResponse.h"
#import "TemporaryHost.h"
#import "FHDiagLog.h"
#import "FHLogViewController.h"

static const NSTimeInterval kPostDelayAfterPairRequest = 1.5;   // Даём запросу getservercert дойти до Sunshine перед бронью
static const NSTimeInterval kPairWatchdog = 60;                 // Таймаут ожидания сопряжения после брони
static const NSTimeInterval kResumeWatchdog = 90;               // Таймаут при «Продолжить» (сервер обещает ~30 с до доступности ПК)
static const NSTimeInterval kResumePollInterval = 3;

@implementation FHMoonlightBridge
+ (instancetype)shared {
    static FHMoonlightBridge *b; static dispatch_once_t once;
    dispatch_once(&once, ^{ b = [FHMoonlightBridge new]; });
    return b;
}
- (BOOL)ready { return self.discover != nil && self.clientCert != nil; }
@end

#pragma mark - Экран прогресса

@interface FHPairProgressViewController : UIViewController
@property (nonatomic, strong) UILabel *titleLabel, *stepsLabel, *messageLabel, *pinLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIStackView *buttonStack;
@property (nonatomic, strong) id keepAlive;   // Удерживает FHAutoPair на время показа экрана
@property (nonatomic, strong) NSMutableArray<void (^)(void)> *buttonActions;
@end

@implementation FHPairProgressViewController

- (UILabel *)label:(UIFont *)font color:(UIColor *)color {
    UILabel *l = [UILabel new];
    l.font = font; l.textColor = color; l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.hidesBackButton = YES;
    self.buttonActions = [NSMutableArray array];
    self.titleLabel = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleTitle2] color:[UIColor labelColor]];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    [self.spinner startAnimating];
    self.pinLabel = [self label:[UIFont monospacedDigitSystemFontOfSize:28 weight:UIFontWeightSemibold] color:[UIColor secondaryLabelColor]];
    self.stepsLabel = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleBody] color:[UIColor labelColor]];
    self.stepsLabel.textAlignment = NSTextAlignmentLeft;
    self.stepsLabel.hidden = YES;
    self.messageLabel = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote] color:[UIColor secondaryLabelColor]];
    self.buttonStack = [UIStackView new];
    self.buttonStack.axis = UILayoutConstraintAxisVertical;
    self.buttonStack.spacing = 10;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.titleLabel, self.spinner, self.pinLabel, self.stepsLabel, self.messageLabel, self.buttonStack]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:g.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-24],
    ]];
    self.modalInPresentation = YES;   // Не даём смахнуть экран, пока может идти списание
    self.navigationController.modalInPresentation = YES;
}

- (void)showButtons:(NSArray<NSArray *> *)specs {   // Элементы вида @[заголовок, @(стиль), обработчик]
    if (!self.buttonStack) return;
    for (UIView *v in self.buttonStack.arrangedSubviews) { [self.buttonStack removeArrangedSubview:v]; [v removeFromSuperview]; }
    [self.buttonActions removeAllObjects];
    for (NSArray *spec in specs) {
        UIButtonConfiguration *cfg;
        NSInteger style = [spec[1] integerValue];
        if (style == 2) { cfg = [UIButtonConfiguration filledButtonConfiguration]; cfg.baseBackgroundColor = [UIColor systemRedColor]; }
        else if (style == 1) cfg = [UIButtonConfiguration filledButtonConfiguration];
        else cfg = [UIButtonConfiguration grayButtonConfiguration];
        cfg.title = spec[0];
        cfg.buttonSize = UIButtonConfigurationSizeLarge;
        UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
        b.tag = (NSInteger)self.buttonActions.count;
        [self.buttonActions addObject:[spec[2] copy]];
        [b addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.buttonStack addArrangedSubview:b];
    }
}

- (void)setButtonsEnabled:(BOOL)enabled {
    for (UIView *v in self.buttonStack.arrangedSubviews) {
        if ([v isKindOfClass:[UIButton class]]) ((UIButton *)v).enabled = enabled;
    }
}

- (void)tapped:(UIButton *)b {
    if (!b.enabled) return;
    if ((NSUInteger)b.tag < self.buttonActions.count) self.buttonActions[b.tag]();
}

@end

#pragma mark - Управление сценарием

@interface FHAutoPair () <PairCallback>
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong, nullable) NSNumber *gameId;
@property (nonatomic, strong) FHBookingFlow *flow;
@property (nonatomic, strong) FHPlayInfo *initialPlayInfo;
@property (nonatomic, strong) FHPlayInfo *currentPlayInfo;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL insecure;
@property (nonatomic, strong) TemporaryHost *host;
@property (nonatomic, strong) NSOperationQueue *opQueue;
@property (nonatomic, weak) FHPairProgressViewController *ui;
@property (nonatomic, strong) NSMutableArray<NSString *> *log;
@property (nonatomic) BOOL discoveryPaused;
@property (nonatomic) NSUInteger watchdogToken;
@property (nonatomic, copy) void (^completion)(BOOL);
@property (nonatomic) BOOL completionCalled;
@property (nonatomic) BOOL savedHost;
@property (nonatomic) BOOL recheckInProgress;
@property (nonatomic) BOOL endSessionInProgress;
@property (nonatomic, copy, nullable) NSString *actionNote;
@end

@implementation FHAutoPair

+ (void)confirmAndRunForPcId:(NSInteger)pcId name:(NSString *)name price:(NSInteger)price
                        from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    [self confirmAndRunForPcId:pcId name:name gameId:nil priceKopecks:(int64_t)price * 100 from:vc completion:completion];
}

+ (void)confirmAndRunForPcId:(NSInteger)pcId
                        name:(NSString *)name
                      gameId:(NSNumber *)gameId
                priceKopecks:(int64_t)priceKopecks
                        from:(UIViewController *)vc
                  completion:(void (^)(BOOL))completion {
    if (![FHClient shared].hasStoredAuth) {
        [FHActions presentLoginFrom:vc completion:^(BOOL ok) {
            if (ok) [self confirmAndRunForPcId:pcId name:name gameId:gameId priceKopecks:priceKopecks from:vc completion:completion];
            else if (completion) completion(NO);
        }];
        return;
    }
    if (![FHMoonlightBridge shared].ready) {
        [FHActions showError:@"Главный экран Moonlight ещё не готов. Закройте FogHub и попробуйте снова." from:vc];
        if (completion) completion(NO);
        return;
    }

    NSString *title = name.length ? name : [NSString stringWithFormat:@"ПК #%ld", (long)pcId];
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:title
                                                                     message:@"Читаю параметры запуска…"
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [vc presentViewController:loading animated:YES completion:^{
        // Читаем только GET /gamer/pc/play (баланс не списывается, сессия не создаётся).
        [[FHClient shared] fetchPlayInfoForPc:pcId gameId:gameId resume:YES completion:^(FHPlayInfo *info, NSError *err) {
            [loading dismissViewControllerAnimated:YES completion:^{
                if (err || !info) {
                    [FHActions showError:err.localizedDescription ?: @"Не удалось получить параметры запуска" from:vc];
                    if (completion) completion(NO);
                    return;
                }
                FHBookingConfirmViewController *confirmVC = [[FHBookingConfirmViewController alloc] initWithPlayInfo:info
                                                                                                                pcId:pcId
                                                                                                              pcName:title
                                                                                                       manualPinMode:NO
                                                                                                          initialPin:nil];
                confirmVC.onCancel = ^{
                    if (completion) completion(NO);
                };
                confirmVC.onConfirm = ^(BOOL useBonus, BOOL insecure, NSString *pin, UINavigationController *nav) {
                    FHAutoPair *run = [FHAutoPair new];
                    run.pcId = pcId;
                    run.name = info.pc.name.length ? info.pc.name : title;
                    run.gameId = gameId ?: (info.gameId > 0 ? @(info.gameId) : nil);
                    run.initialPlayInfo = info;
                    run.currentPlayInfo = info;
                    run.useBonus = useBonus;
                    run.insecure = insecure;
                    run.completion = completion;
                    [run presentInNavigationController:nav fallbackPresenter:vc];
                };
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:confirmVC];
                nav.modalPresentationStyle = UIModalPresentationFormSheet;
                [vc presentViewController:nav animated:YES completion:nil];
            }];
        }];
    }];
}

- (instancetype)init {
    if ((self = [super init])) {
        _flow = [FHBookingFlow new];
        _opQueue = [NSOperationQueue new];
        _log = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [_opQueue cancelAllOperations];
    if (_discoveryPaused && [FHMoonlightBridge shared].resumeDiscovery) {
        void (^resume)(void) = [FHMoonlightBridge shared].resumeDiscovery;
        dispatch_async(dispatch_get_main_queue(), resume);
    }
}

- (void)presentInNavigationController:(UINavigationController *)nav fallbackPresenter:(UIViewController *)vc {
    [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"=== Бронь+сопряжение (API), ПК %ld «%@»; %@", (long)self.pcId, self.name, [FHLogViewController appVersionLine]]];
    FHPairProgressViewController *p = [FHPairProgressViewController new];
    p.keepAlive = self;
    self.ui = p;
    if (nav) {
        [nav setViewControllers:@[p] animated:YES];
        nav.modalInPresentation = YES;
        [self perform:[self.flow start]];
    } else {
        UINavigationController *newNav = [[UINavigationController alloc] initWithRootViewController:p];
        newNav.modalPresentationStyle = UIModalPresentationFormSheet;
        newNav.modalInPresentation = YES;
        [vc presentViewController:newNav animated:YES completion:^{
            [self perform:[self.flow start]];
        }];
    }
}

#pragma mark - Интерфейс

- (void)step:(NSString *)line {
    [self.log addObject:line];
    [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"ПК %ld: %@", (long)self.pcId, line]];   // PIN скрывается внутри FHDiagLog
    [self render];
}

- (void)showJournal {
    FHPairProgressViewController *p = self.ui;
    if (p) [FHLogViewController presentFrom:p];
}

- (void)render {
    FHPairProgressViewController *p = self.ui;
    if (!p || self.flow.sessionEnded) return;
    [p loadViewIfNeeded];
    FHFlowState s = self.flow.state;
    BOOL terminal = (s == FHFlowDone || s == FHFlowFailedNotBooked || s == FHFlowFailedBooked || s == FHFlowOutcomeUnknown);
    BOOL busyAction = self.recheckInProgress || self.endSessionInProgress;
    p.title = s == FHFlowDone ? self.name : @"Подключение";
    p.titleLabel.text = s == FHFlowDone ? [NSString stringWithFormat:@"✅ %@ готов", self.name] : [FHBookingFlow titleForState:s];
    p.spinner.hidden = terminal && !busyAction;
    if (!p.spinner.hidden) [p.spinner startAnimating];
    p.pinLabel.text = (self.flow.pin && !self.flow.hostWasAlreadyPaired && !terminal) ? [NSString stringWithFormat:@"PIN %@", self.flow.pin] : nil;
    p.pinLabel.hidden = p.pinLabel.text == nil;
    NSString *note = nil;
    switch (s) {
        case FHFlowFailedNotBooked:
            note = self.flow.bookingPosts == 0
                ? [NSString stringWithFormat:@"%@\n\nЗапрос брони не отправлялся, оплаты не было.", self.flow.message ?: @""]
                : [NSString stringWithFormat:@"Сервер не создал сессию.\n%@", self.flow.message ?: @""];
            break;
        case FHFlowOutcomeUnknown:
            note = [NSString stringWithFormat:@"%@\n\nНе удалось доказать, началась ли сессия. Проверьте список сессий; если сессия идёт и не нужна - завершите её.", self.flow.message ?: @""];
            break;
        case FHFlowFailedBooked: note = [NSString stringWithFormat:@"%@\n\nСессия на FogHub уже идёт и тратит баланс. Завершите её, если не будете играть.", self.flow.message ?: @""]; break;
        case FHFlowBooking: note = @"Не закрывайте экран: отправлена бронь, жду ответа сервера."; break;
        case FHFlowWaitingForPair: note = self.flow.resumeMode ? @"Не закрывайте экран: идёт платная сессия, жду, пока ПК станет доступен (~30 с)."
                                                               : @"Не закрывайте экран: идёт платная сессия, жду сопряжения."; break;
        case FHFlowDone: note = @"ПК сохранён в Moonlight как сопряжённый. «Открыть ПК» - сразу список приложений. «Закрыть» не завершает сессию."; break;
        default: note = @"До брони ничего не списывается."; break;
    }
    if (self.actionNote.length > 0) {
        p.messageLabel.text = [NSString stringWithFormat:@"%@\n\n%@", self.actionNote, note ?: @""];
    } else {
        p.messageLabel.text = note;
    }
    p.modalInPresentation = !terminal;
    p.navigationController.modalInPresentation = !terminal;

    __weak FHAutoPair *weakSelf = self;
    __weak FHPairProgressViewController *weakP = p;
    void (^close)(void) = ^{ [weakP dismissViewControllerAnimated:YES completion:nil]; };
    if (s == FHFlowDone) {
        [p showButtons:@[
            @[@"Открыть ПК", @1, ^{
                TemporaryHost *h = weakSelf.host;
                if (h && [FHMoonlightBridge shared].openHost) [FHMoonlightBridge shared].openHost(h);
                else [weakP dismissViewControllerAnimated:YES completion:nil];
            }],
            @[@"Завершить сессию", @2, ^{ [weakSelf endSession]; }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Закрыть", @0, close],
        ]];
    } else if (s == FHFlowFailedBooked) {
        [p showButtons:@[
            @[@"Завершить сессию", @2, ^{ [weakSelf endSession]; }],
            @[@"Открыть сайт FogHub", @0, ^{
                [[UIApplication sharedApplication] openURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/session/list", FHBaseURL]] options:@{} completionHandler:nil];
            }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Оставить сессию", @0, close],
        ]];
    } else if (s == FHFlowOutcomeUnknown) {
        [p showButtons:@[
            @[@"Проверить ещё раз", @1, ^{ [weakSelf recheckSession]; }],
            @[@"Завершить сессию, если идёт", @2, ^{ [weakSelf endSession]; }],
            @[@"Открыть сессии на сайте", @0, ^{
                [[UIApplication sharedApplication] openURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/session/list", FHBaseURL]] options:@{} completionHandler:nil];
            }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Закрыть", @0, close],
        ]];
    } else if (s == FHFlowFailedNotBooked) {
        [p showButtons:@[ @[@"Журнал", @0, ^{ [weakSelf showJournal]; }], @[@"Закрыть", @0, close] ]];
    } else if (self.flow.bookingPosts == 0 && (s == FHFlowResolvingAddress || s == FHFlowAddingHost || s == FHFlowStartingPairing)) {
        [p showButtons:@[ @[@"Отмена", @0, ^{ [weakSelf cancelBeforeBooking]; }] ]];
    } else {
        [p showButtons:@[]];
    }
    [p setButtonsEnabled:!busyAction];
}

- (void)cancelBeforeBooking {
    if (self.flow.bookingPosts > 0 || self.flow.state == FHFlowBooking) return;
    self.watchdogToken++;
    [self.opQueue cancelAllOperations];
    [self resumeDiscoveryIfNeeded];
    [self.flow cancelBeforeBooking];
    [self finishWithBooked:NO];
    [self.ui dismissViewControllerAnimated:YES completion:nil];
}

- (void)finishWithBooked:(BOOL)booked {
    if (self.completionCalled) return;
    self.completionCalled = YES;
    if (self.completion) self.completion(booked);
}

#pragma mark - Действия автомата

- (void)perform:(FHFlowAction)action {
    [self render];
    __weak FHAutoPair *weakSelf = self;
    switch (action) {
        case FHFlowActionNone:
            break;

        case FHFlowActionPrepare: {
            [self prepareAddressAndRoute];
            break;
        }

        case FHFlowActionFetchFullPlayInfo: {
            [self step:@"• Этот ПК ещё не сопряжён с приложением: запрашиваю параметры для входа по PIN (resume=false, без брони)…"];
            [[FHClient shared] fetchPlayInfoForPc:self.pcId gameId:self.gameId resume:NO completion:^(FHPlayInfo *info, NSError *err) {
                FHAutoPair *s = weakSelf;
                if (!s || s.flow.state != FHFlowResolvingAddress) return;
                if (err || !info) {
                    [s perform:[s.flow playInfoReadyWithAddress:nil error:err.localizedDescription ?: @"Не удалось получить параметры запуска с PIN"]];
                    return;
                }
                s.currentPlayInfo = info;
                void (^finishWithAddress)(NSString *, BOOL, NSError *) = ^(NSString *rawAddr, BOOL fromApi, NSError *addrErr) {
                    FHAutoPair *s2 = weakSelf;
                    if (!s2 || s2.flow.state != FHFlowResolvingAddress) return;
                    NSString *addr = [FHAutoPair normalizedPlainAddress:rawAddr];
                    if (addr.length) {
                        [s2 step:[NSString stringWithFormat:(fromApi ? @"• Адрес Moonlight (API): %@" : @"• Адрес Moonlight: %@"), addr]];
                    }
                    if (info.resume && !info.requiresPin) {
                        [s2 perform:[s2.flow resumeOffered:addr pairedHere:NO]];
                        return;
                    }
                    [s2 perform:[s2.flow playInfoReadyWithAddress:addr error:addrErr.localizedDescription]];
                };
                NSString *apiAddr = [FHAutoPair normalizedPlainAddress:info.urlMoonlight];
                if (apiAddr.length) {
                    [[FHClient shared] rememberMoonlightAddress:apiAddr forPc:s.pcId];
                    finishWithAddress(apiAddr, YES, nil);
                } else {
                    [[FHClient shared] resolveMoonlightAddressForPc:s.pcId completion:^(NSString *addr, NSError *addrErr) {
                        finishWithAddress(addr, NO, addrErr);
                    }];
                }
            }];
            break;
        }

        case FHFlowActionPostResume: {
            [self step:[NSString stringWithFormat:@"• Запускаю «Продолжить» (POST /gamer/pc/play, resume=true, %@%@)…",
                        self.useBonus ? @"списание бонусов" : @"бонусы накапливаются",
                        self.insecure ? @", insecure" : @""]];
            [self postPlayWithResume:YES pin:nil];
            break;
        }

        case FHFlowActionAddHost: {
            NSString *addr = self.flow.address ?: @"";
            if (addr.length == 0) {
                [self perform:[self.flow hostAdded:NO error:@"Нет адреса Moonlight"]];
                break;
            }
            [self step:@"• Проверяю ПК (serverinfo) и добавляю в Moonlight…"];
            [FHMoonlightBridge shared].discover(addr, ^(TemporaryHost *host, NSString *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    FHAutoPair *s = weakSelf; if (!s) return;
                    s.host = host;
                    if (host) [s step:[NSString stringWithFormat:@"• ПК «%@» отвечает", host.name ?: @"?"]];
                    [s perform:[s.flow hostAdded:(host != nil) error:(host ? nil : [NSString stringWithFormat:@"ПК не отвечает Moonlight: %@", error ?: @"нет ответа"])]];
                });
            });
            break;
        }

        case FHFlowActionStartPairing: {
            [self step:@"• Запускаю сопряжение Moonlight…"];
            // Опрос хостов во время сопряжения ломает процесс, поэтому сначала останавливаем discovery (блокирующе).
            void (^pause)(void) = [FHMoonlightBridge shared].pauseDiscovery;
            self.discoveryPaused = (pause != nil);
            HttpManager *hMan = [[HttpManager alloc] initWithHost:self.host];
            PairManager *pMan = [[PairManager alloc] initWithManager:hMan clientCert:[FHMoonlightBridge shared].clientCert callback:self];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                if (pause) pause();
                dispatch_async(dispatch_get_main_queue(), ^{
                    FHAutoPair *s = weakSelf;
                    if (!s) {
                        if (pause && [FHMoonlightBridge shared].resumeDiscovery) [FHMoonlightBridge shared].resumeDiscovery();
                        return;
                    }
                    if (s.flow.state != FHFlowStartingPairing) {
                        if (pause) s.discoveryPaused = YES;
                        [s resumeDiscoveryIfNeeded];
                        return;
                    }
                    [s.opQueue addOperation:pMan];
                });
            });
            break;
        }

        case FHFlowActionPostBooking: {
            if (self.flow.resumeMode) {
                [self step:[NSString stringWithFormat:@"• Запускаю «Продолжить» (resume=true, %@%@)…",
                            self.useBonus ? @"списание бонусов" : @"бонусы накапливаются",
                            self.insecure ? @", insecure" : @""]];
                [self postPlayWithResume:YES pin:nil];
            } else {
                [self step:self.flow.hostWasAlreadyPaired
                    ? @"• ПК уже сопряжён. Отправляю бронь…"
                    : [NSString stringWithFormat:@"• Бронирую и передаю PIN %@…", self.flow.pin]];
                [self postPlayWithResume:NO pin:self.flow.pin];
            }
            break;
        }

        case FHFlowActionStartWatchdog: {
            NSUInteger token = ++self.watchdogToken;
            NSTimeInterval wait = self.flow.resumeMode ? kResumeWatchdog : kPairWatchdog;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FHAutoPair *s = weakSelf; if (!s || s.watchdogToken != token) return;
                [s perform:[s.flow watchdogFired]];
            });
            if (self.flow.resumeMode) {
                [self step:@"• Ожидаю готовность ПК (~30 с) - проверяю каждые 3 с…"];
                [self pollHostReady:token];
            }
            break;
        }

        case FHFlowActionSavePairedHost: {
            [self step:self.flow.resumeMode ? @"• ПК снова доступен в Moonlight" : @"• Сопряжение завершено"];
            [self savePairedHostOnce];
            break;
        }
    }
    if (self.flow.state == FHFlowFailedNotBooked) {
        [self.opQueue cancelAllOperations];
        [self resumeDiscoveryIfNeeded];
        [self finishWithBooked:NO];
    } else if (self.flow.state == FHFlowFailedBooked) {
        [self.opQueue cancelAllOperations];
        [self resumeDiscoveryIfNeeded];
    } else if (self.flow.state == FHFlowDone) {
        [self savePairedHostOnce];
    }
}

#pragma mark - Подготовка адреса и отправка POST /gamer/pc/play

+ (nullable NSString *)normalizedPlainAddress:(nullable NSString *)raw {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (trimmed.length == 0) return nil;
    NSString *plain = [FHActions plainAddress:trimmed];
    return plain.length > 0 ? plain : nil;
}

- (void)prepareAddressAndRoute {
    FHPlayInfo *info = self.currentPlayInfo;
    [self step:[NSString stringWithFormat:@"• Параметры API: %@; бонусы %ld мин (%@)%@",
                (info.resume && !info.requiresPin) ? @"доступно «Продолжить»" : @"нужен PIN",
                (long)info.bonusMinutes,
                self.useBonus ? @"списать" : @"накапливать",
                self.insecure ? @"; режим insecure" : @""]];

    NSString *apiAddr = [FHAutoPair normalizedPlainAddress:info.urlMoonlight];
    if (apiAddr.length) {
        [[FHClient shared] rememberMoonlightAddress:apiAddr forPc:self.pcId];
        [self step:[NSString stringWithFormat:@"• Адрес Moonlight (API): %@", apiAddr]];
        [self continuePrepareWithAddress:apiAddr fromApi:YES error:nil];
        return;
    }

    __weak FHAutoPair *weakSelf = self;
    [[FHClient shared] resolveMoonlightAddressForPc:self.pcId completion:^(NSString *rawAddr, NSError *addrErr) {
        FHAutoPair *s = weakSelf;
        if (!s || s.flow.state != FHFlowResolvingAddress) return;
        [s continuePrepareWithAddress:[FHAutoPair normalizedPlainAddress:rawAddr] fromApi:NO error:addrErr];
    }];
}

- (void)continuePrepareWithAddress:(nullable NSString *)addr fromApi:(BOOL)fromApi error:(nullable NSError *)addrErr {
    FHPlayInfo *info = self.currentPlayInfo;
    if (!info.resume || info.requiresPin) {
        if (!fromApi && addr.length) [self step:[NSString stringWithFormat:@"• Адрес Moonlight: %@", addr]];
        [self perform:[self.flow playInfoReadyWithAddress:addr error:addrErr.localizedDescription]];
        return;
    }
    // Режим «Продолжить» (resume=true): проверяем, сопряжён ли этот ПК на текущем устройстве.
    if (!addr.length) {
        [self perform:[self.flow resumeOffered:nil pairedHere:NO]];
        return;
    }
    TemporaryHost *h = [FHMoonlightBridge shared].hostForAddress ? [FHMoonlightBridge shared].hostForAddress(addr) : nil;
    BOOL paired = h != nil && h.pairState == PairStatePaired && h.serverCert != nil;
    [self step:[NSString stringWithFormat:@"• Адрес ПК: %@; в Moonlight %@", addr,
                !h ? @"такого ПК нет" : paired ? @"ПК уже сопряжён" : @"ПК есть, но не сопряжён"]];
    if (paired || h || ![FHMoonlightBridge shared].discover) {
        if (paired) self.host = h;
        [self perform:[self.flow resumeOffered:addr pairedHere:paired]];
        return;
    }
    [self step:@"• Ищу этот ПК среди сопряжённых (serverinfo)…"];
    __weak FHAutoPair *weakSelf = self;
    [FHMoonlightBridge shared].discover(addr ?: @"", ^(TemporaryHost *found, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            FHAutoPair *s2 = weakSelf;
            if (!s2 || s2.flow.state != FHFlowResolvingAddress) return;
            BOOL p2 = found != nil && found.pairState == PairStatePaired && found.serverCert != nil;
            [s2 step:[NSString stringWithFormat:@"• %@", !found ? [NSString stringWithFormat:@"ПК не ответил (%@)", error ?: @"нет ответа"]
                                                     : p2 ? @"ПК уже сопряжён с приложением" : @"ПК не сопряжён с приложением"]];
            if (p2) s2.host = found;
            [s2 perform:[s2.flow resumeOffered:addr pairedHere:p2]];
        });
    });
}

- (void)postPlayWithResume:(BOOL)useResume pin:(NSString *)pin {
    __weak FHAutoPair *weakSelf = self;
    [[FHClient shared] playPc:self.pcId
                       gameId:self.gameId
                       resume:useResume
                          pin:pin
                     useBonus:self.useBonus
                     insecure:self.insecure
                   completion:^(FHPlaySuccess *ps, NSInteger httpStatus, NSError *err) {
        FHAutoPair *s = weakSelf; if (!s) return;
        if (ps) {
            // Запрашиваем GET /gamer/pc/play-success?id= для актуального объекта Session.
            [[FHClient shared] fetchPlaySuccessForPc:s.pcId withResume:useResume completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                FHAutoPair *s2 = weakSelf; if (!s2) return;
                FHPlaySuccess *finalPs = confirmed ?: ps;
                FHSession *ses = finalPs.session;
                NSMutableArray *details = [NSMutableArray array];
                if (ses.sessionId > 0) [details addObject:[NSString stringWithFormat:@"сессия #%ld", (long)ses.sessionId]];
                if (ses.statusText.length) [details addObject:ses.statusText];
                if (ses.gameName.length) [details addObject:ses.gameName];
                if (ses.dateStart.length) [details addObject:[NSString stringWithFormat:@"старт %@", ses.dateStart]];
                NSString *income = [ses formattedIncomeGamer];
                if (income.length) [details addObject:[NSString stringWithFormat:@"стоимость %@", income]];
                if (ses.useBonus) [details addObject:@"бонус списан"];
                if (ses.insecure) [details addObject:@"insecure"];
                NSString *infoStr = details.count ? [details componentsJoinedByString:@", "] : @"успех";
                [s2 step:[NSString stringWithFormat:@"• Бронь принята (%@)", infoStr]];
                if (finalPs.message.length) {
                    [s2 step:[NSString stringWithFormat:@"• Сервер: %@", finalPs.message]];
                }
                [s2 finishWithBooked:YES];
                [s2 perform:[s2.flow bookingFinished:YES error:nil]];
            }];
            return;
        }

        if (httpStatus == 400 || httpStatus == 401 || httpStatus == 403 || httpStatus == 404 || httpStatus == 422 || httpStatus == 429) {
            NSString *msg = err.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus];
            [s step:[NSString stringWithFormat:@"• Сервер отклонил запуск: %@", msg]];
            [s perform:[s.flow bookingFinished:NO error:msg]];
            [s finishWithBooked:NO];
            return;
        }

        // При сетевом сбое или 5xx проверяем статус сессии через GET /gamer/pc/play-success (и /gamer/session).
        NSString *errDesc = err.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus];
        [s step:[NSString stringWithFormat:@"• Ответ неясен (%@). Проверяю статус сессии…", errDesc]];
        [[FHClient shared] checkSessionForPc:s.pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            if (note.length) [s2 step:[NSString stringWithFormat:@"• %@", note]];
            NSString *why = [NSString stringWithFormat:@"%@\n%@", errDesc, note ?: @""];
            if (check == FHSessionCheckActive) {
                [s2 finishWithBooked:YES];
                [s2 perform:[s2.flow bookingFinished:YES error:nil]];
            } else if (check == FHSessionCheckNone) {
                [s2 perform:[s2.flow bookingFinished:NO error:why]];
                [s2 finishWithBooked:NO];
            } else {
                [s2 perform:[s2.flow bookingUnverified:why]];
                [s2 finishWithBooked:s2.flow.booked];
            }
        }];
    }];
}

/// Для сценария «Продолжить» (ПК уже сопряжён) опрашиваем HTTPS serverinfo, пока ПК снова не ответит со статусом сопряжения.
- (void)pollHostReady:(NSUInteger)token {
    __weak FHAutoPair *weakSelf = self;
    TemporaryHost *host = self.host;
    if (!host) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        HttpManager *hMan = host.activeAddress ? [[HttpManager alloc] initWithHost:host]
                                               : [[HttpManager alloc] initWithAddress:host.address httpsPort:host.httpsPort serverCert:host.serverCert];
        ServerInfoResponse *resp = [[ServerInfoResponse alloc] init];
        [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resp withUrlRequest:[hMan newServerInfoRequest:false]
                                                            fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
        NSInteger pair = -1;
        BOOL ok = [resp isStatusOk] && [resp getIntTag:TAG_PAIR_STATUS value:&pair] && pair == 1;
        dispatch_async(dispatch_get_main_queue(), ^{
            FHAutoPair *s = weakSelf; if (!s || s.watchdogToken != token || s.flow.state != FHFlowWaitingForPair) return;
            if (ok) {
                s.watchdogToken++;
                [s perform:[s.flow pairingSucceeded]];
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kResumePollInterval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf pollHostReady:token];
            });
        });
    });
}

- (void)savePairedHostOnce {
    if (self.savedHost || !self.host) return;
    if (!self.host.serverCert) {
        [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"ПК %ld: не сохраняю PairStatePaired без serverCert", (long)self.pcId]];
        return;
    }
    self.savedHost = YES;
    self.host.pairState = PairStatePaired;
    if ([FHMoonlightBridge shared].hostPaired) [FHMoonlightBridge shared].hostPaired(self.host);
}

- (void)recheckSession {
    if (self.recheckInProgress || self.endSessionInProgress || self.flow.state != FHFlowOutcomeUnknown) return;
    self.recheckInProgress = YES;
    self.actionNote = nil;
    __weak FHAutoPair *weakSelf = self;
    [self step:@"• Проверяю статус сессии…"];
    [[FHClient shared] checkSessionForPc:self.pcId attempts:1 interval:0 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
        FHAutoPair *s = weakSelf; if (!s) return;
        s.recheckInProgress = NO;
        if (note.length) [s step:[NSString stringWithFormat:@"• %@", note]];
        if (s.flow.state != FHFlowOutcomeUnknown) {
            [s render];
            return;
        }
        if (check == FHSessionCheckActive) {
            NSMutableArray *details = [NSMutableArray array];
            if (session.sessionId > 0) [details addObject:[NSString stringWithFormat:@"сессия #%ld", (long)session.sessionId]];
            if (session.statusText.length) [details addObject:session.statusText];
            if (session.gameName.length) [details addObject:session.gameName];
            NSString *income = [session formattedIncomeGamer];
            if (income.length) [details addObject:[NSString stringWithFormat:@"стоимость %@", income]];
            if (details.count) {
                [s step:[NSString stringWithFormat:@"• Активная сессия подтверждена (%@)", [details componentsJoinedByString:@", "]]];
            }
            [s finishWithBooked:YES];
            [s perform:[s.flow bookingFinished:YES error:nil]];
        } else if (check == FHSessionCheckNone) {
            NSString *why = note.length ? note : @"Активной сессии на этом ПК нет.";
            [s step:@"• Активная сессия не обнаружена"];
            [s finishWithBooked:NO];
            [s perform:[s.flow bookingFinished:NO error:why]];
        } else {
            if (note.length) s.actionNote = note;
            else s.actionNote = @"Не удалось проверить статус сессии";
            [s render];
        }
    }];
}

- (void)endSession {
    if (self.endSessionInProgress || self.recheckInProgress || self.flow.sessionEnded) return;
    self.endSessionInProgress = YES;
    self.actionNote = nil;
    __weak FHAutoPair *weakSelf = self;
    [self step:@"• Ищу активную сессию…"];
    [[FHClient shared] activeSessionForPc:self.pcId completion:^(FHSession *session, NSError *error) {
        FHAutoPair *s = weakSelf; if (!s) return;
        if (!session) {
            s.endSessionInProgress = NO;
            NSString *note = [NSString stringWithFormat:@"Сессия не найдена (%@). Проверьте в разделе «Сессии» на экране FogHub.", error.localizedDescription ?: @"нет активной"];
            s.actionNote = note;
            [s step:[NSString stringWithFormat:@"• %@", note]];
            return;
        }
        if (!s.ui || !s.ui.view.window || s.flow.sessionEnded) {
            s.endSessionInProgress = NO;
            [s render];
            return;
        }
        NSMutableArray *parts = [NSMutableArray array];
        if (s.name.length) [parts addObject:s.name];
        if (session.sessionId > 0) [parts addObject:[NSString stringWithFormat:@"сессия #%ld", (long)session.sessionId]];
        if (session.gameName.length) [parts addObject:session.gameName];
        NSString *income = [session formattedIncomeGamer];
        if (income.length) [parts addObject:[NSString stringWithFormat:@"стоимость %@", income]];
        UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Завершить сессию?"
                                                                         message:[parts componentsJoinedByString:@" · "]
                                                                  preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            s2.endSessionInProgress = NO;
            [s2 render];
        }]];
        [confirm addAction:[UIAlertAction actionWithTitle:@"Завершить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            [s2 performCloseSession:session];
        }]];
        [s.ui presentViewController:confirm animated:YES completion:nil];
    }];
}

- (void)performCloseSession:(FHSession *)session {
    __weak FHAutoPair *weakSelf = self;
    [self step:[NSString stringWithFormat:@"• Завершаю сессию #%ld…", (long)session.sessionId]];
    [[FHClient shared] closeSession:session.sessionId completion:^(BOOL ok, NSString *message) {
        FHAutoPair *s2 = weakSelf; if (!s2) return;
        s2.endSessionInProgress = NO;
        if (ok) {
            [s2.flow markSessionEnded];
            s2.watchdogToken++;
            [s2.opQueue cancelAllOperations];
            [s2 resumeDiscoveryIfNeeded];
            [s2 step:[NSString stringWithFormat:@"• Сессия %ld завершена", (long)session.sessionId]];
            FHPairProgressViewController *ui = s2.ui;
            if (ui) {
                ui.spinner.hidden = YES;
                ui.modalInPresentation = NO;
                ui.navigationController.modalInPresentation = NO;
                ui.titleLabel.text = @"Сессия завершена";
                ui.messageLabel.text = @"Сессия завершена. Оценить её можно сейчас или позже в разделе «Сессии» на экране FogHub.";
                __weak FHPairProgressViewController *weakUi = ui;
                NSString *rateTitle = s2.name;
                [ui showButtons:@[
                    @[@"Оценить сессию", @1, ^{
                        FHPairProgressViewController *u = weakUi;
                        if (u) [FHActions askRateSession:session.sessionId title:rateTitle from:u completion:nil];
                    }],
                    @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
                    @[@"Закрыть", @0, ^{ [weakUi dismissViewControllerAnimated:YES completion:nil]; }],
                ]];
                [ui setButtonsEnabled:YES];
            }
        } else {
            NSString *note = [NSString stringWithFormat:@"Не удалось завершить: %@", message ?: @"ошибка"];
            s2.actionNote = note;
            [s2 step:[NSString stringWithFormat:@"• %@", note]];
        }
    }];
}

- (void)resumeDiscoveryIfNeeded {
    if (self.discoveryPaused && [FHMoonlightBridge shared].resumeDiscovery) [FHMoonlightBridge shared].resumeDiscovery();
    self.discoveryPaused = NO;
}

#pragma mark - PairCallback (вызывается из потока PairManager)

- (void)startPairing:(NSString *)PIN {
    [FHDiagLog addSecret:PIN];   // Регистрируем секрет до первой записи в журнал
    dispatch_async(dispatch_get_main_queue(), ^{
        [self step:[NSString stringWithFormat:@"• PIN сгенерирован: %@", PIN]];
        [self perform:[self.flow pinGenerated:PIN]];
    });
}

- (void)pairRequestWillSend {
    [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"ПК %ld: Moonlight отправляет getservercert (ПК начнёт ждать PIN); бронь через %.1f с", (long)self.pcId, kPostDelayAfterPairRequest]];
    __weak FHAutoPair *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPostDelayAfterPairRequest * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        FHAutoPair *s = weakSelf;
        if (!s || s.flow.state != FHFlowStartingPairing) return;
        [s step:@"• ПК ждёт PIN"];
        [s perform:[s.flow pairRequestPending]];
    });
}

- (void)alreadyPaired {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.flow.state != FHFlowStartingPairing) return;
        if (!self.host.serverCert) {
            [self step:@"• В Moonlight отсутствует сертификат этого ПК: требуется пересопряжение"];
            [self resumeDiscoveryIfNeeded];
            [self perform:[self.flow pairingFailed:@"У сохранённого ПК в Moonlight отсутствует сертификат. Удалите ПК из списка Moonlight и повторите бронь."]];
            return;
        }
        [self step:@"• Moonlight: ПК уже сопряжён с этим устройством"];
        [self resumeDiscoveryIfNeeded];
        FHPlayInfo *info = self.currentPlayInfo ?: self.initialPlayInfo;
        if (info.resume && !info.requiresPin) {
            [self step:@"• Использую «Продолжить» (resume=true, без PIN)"];
            [self perform:[self.flow hostAlreadyPairedUseResume]];
            return;
        }
        [self perform:[self.flow hostAlreadyPaired]];
    });
}

- (void)pairSuccessful:(NSData *)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.host.serverCert = serverCert;
        [self resumeDiscoveryIfNeeded];
        self.watchdogToken++;
        [self perform:[self.flow pairingSucceeded]];
    });
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self resumeDiscoveryIfNeeded];
        FHFlowState st = self.flow.state;
        if (self.flow.sessionEnded || st == FHFlowDone || st == FHFlowFailedNotBooked || st == FHFlowFailedBooked) {
            return;
        }
        [self step:[NSString stringWithFormat:@"• Сопряжение: %@", message ?: @"ошибка"]];
        [self perform:[self.flow pairingFailed:message ?: @"Сопряжение не удалось"]];
    });
}

@end
