//
//  FHAutoPair.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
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
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

static const NSTimeInterval kPostDelayAfterPairRequest = 1.5;   // Пауза, чтобы getservercert успел дойти до Sunshine до отправки брони.
static const NSTimeInterval kPairWatchdog = 60;
static const NSTimeInterval kResumeWatchdog = 90;               // Сервер готовит ПК около 30 с, ждём с запасом.
static const NSTimeInterval kResumePollInterval = 3;

@implementation FHMoonlightBridge
+ (instancetype)shared {
    static FHMoonlightBridge *b; static dispatch_once_t once;
    dispatch_once(&once, ^{ b = [FHMoonlightBridge new]; });
    return b;
}
- (BOOL)ready { return self.discover != nil && self.clientCert != nil; }
@end

@interface FHPairProgressViewController : UIViewController <FHGamepadNavigable>
@property (nonatomic, strong) UILabel *titleLabel, *stepsLabel, *messageLabel, *pinLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIStackView *buttonStack;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) id keepAlive;   // Удерживает FHAutoPair в памяти, пока открыт экран.
@property (nonatomic, strong) NSMutableArray<void (^)(void)> *buttonActions;
@property (nonatomic, weak, nullable) UIButton *focusedButton;
@property (nonatomic, weak, nullable) UIButton *backButton;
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
    self.scrollView = scroll;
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
    self.modalInPresentation = YES;   // Запрещаем смахивать экран, пока может идти списание.
    self.navigationController.modalInPresentation = YES;
}

- (void)showButtons:(NSArray<NSArray *> *)specs {   // Формат элемента: @[заголовок, @(стиль), обработчик].
    if (!self.buttonStack) return;
    NSString *prevTitle = self.focusedButton.configuration.title;
    if (self.focusedButton) {
        [FHGamepadService applyFocusHighlight:NO toView:self.focusedButton cornerRadius:0.0];
        self.focusedButton = nil;
    }
    self.backButton = nil;
    for (UIView *v in self.buttonStack.arrangedSubviews) { [self.buttonStack removeArrangedSubview:v]; [v removeFromSuperview]; }
    [self.buttonActions removeAllObjects];
    UIButton *restoredFocus = nil;
    for (NSArray *spec in specs) {
        UIButtonConfiguration *cfg;
        NSInteger style = [spec[1] integerValue];
        if (style == 2) { cfg = [UIButtonConfiguration filledButtonConfiguration]; cfg.baseBackgroundColor = [UIColor systemRedColor]; }
        else if (style == 1) cfg = [UIButtonConfiguration filledButtonConfiguration];
        else cfg = [UIButtonConfiguration grayButtonConfiguration];
        NSString *title = spec[0];
        cfg.title = title;
        cfg.buttonSize = UIButtonConfigurationSizeLarge;
        UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
        b.tag = (NSInteger)self.buttonActions.count;
        [self.buttonActions addObject:[spec[2] copy]];
        [b addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
        if (style == 1) {
            [FHGamepadGlyphView attachGlyph:FHGamepadActionConfirm toButton:b];
        } else if ([title isEqualToString:@"Отмена"] || [title isEqualToString:@"Закрыть"] || [title isEqualToString:@"Оставить сессию"]) {
            [FHGamepadGlyphView attachGlyph:FHGamepadActionBack toButton:b];
            self.backButton = b;
        }
        [self.buttonStack addArrangedSubview:b];
        if (prevTitle.length > 0 && [title isEqualToString:prevTitle]) {
            restoredFocus = b;
        }
    }
    self.focusedButton = restoredFocus;
    [self syncGamepadFocusHighlight];
}

- (void)setButtonsEnabled:(BOOL)enabled {
    for (UIView *v in self.buttonStack.arrangedSubviews) {
        if ([v isKindOfClass:[UIButton class]]) ((UIButton *)v).enabled = enabled;
    }
    [self syncGamepadFocusHighlight];
}

- (void)tapped:(UIButton *)b {
    if (!b.enabled) return;
    if ((NSUInteger)b.tag < self.buttonActions.count) self.buttonActions[b.tag]();
}

- (NSArray<UIButton *> *)visibleFocusableButtons {
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (UIView *v in self.buttonStack.arrangedSubviews) {
        if ([v isKindOfClass:[UIButton class]]) {
            UIButton *b = (UIButton *)v;
            if (!b.hidden && b.alpha > 0.01 && b.enabled) {
                [buttons addObject:b];
            }
        }
    }
    return buttons;
}

- (void)applyGamepadFocusToButton:(nullable UIButton *)button {
    if (self.focusedButton && self.focusedButton != button) {
        [FHGamepadService applyFocusHighlight:NO toView:self.focusedButton cornerRadius:0.0];
    }
    self.focusedButton = button;
    if (button != nil && [FHGamepadService shared].isConnected) {
        [FHGamepadService applyFocusHighlight:YES toView:button cornerRadius:10.0];
        if (self.scrollView) {
            CGRect rect = [self.scrollView convertRect:button.bounds fromView:button];
            [self.scrollView scrollRectToVisible:CGRectInset(rect, 0, -12) animated:YES];
        }
    }
}

- (void)syncGamepadFocusHighlight {
    if (![FHGamepadService shared].isConnected) {
        if (self.focusedButton) {
            [FHGamepadService applyFocusHighlight:NO toView:self.focusedButton cornerRadius:0.0];
        }
        return;
    }
    NSArray<UIButton *> *buttons = [self visibleFocusableButtons];
    if (buttons.count == 0) {
        if (self.focusedButton) {
            [FHGamepadService applyFocusHighlight:NO toView:self.focusedButton cornerRadius:0.0];
            self.focusedButton = nil;
        }
        return;
    }
    UIButton *target = (self.focusedButton && [buttons containsObject:self.focusedButton]) ? self.focusedButton : buttons.firstObject;
    [self applyGamepadFocusToButton:target];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    if (direction != FHGamepadDirectionUp && direction != FHGamepadDirectionDown) {
        return NO;
    }
    NSArray<UIButton *> *buttons = [self visibleFocusableButtons];
    if (buttons.count == 0) return YES;

    NSUInteger idx = self.focusedButton ? [buttons indexOfObject:self.focusedButton] : NSNotFound;
    NSUInteger nextIdx = 0;
    if (idx == NSNotFound) {
        nextIdx = 0;
    } else if (direction == FHGamepadDirectionDown) {
        nextIdx = MIN(buttons.count - 1, idx + 1);
    } else {
        nextIdx = (idx > 0) ? (idx - 1) : 0;
    }
    [self applyGamepadFocusToButton:buttons[nextIdx]];
    return YES;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionConfirm) {
        NSArray<UIButton *> *buttons = [self visibleFocusableButtons];
        UIButton *target = (self.focusedButton && [buttons containsObject:self.focusedButton]) ? self.focusedButton : buttons.firstObject;
        if (target) {
            [self tapped:target];
        }
        return YES;
    }
    if (action == FHGamepadActionBack) {
        if (self.backButton && self.backButton.enabled && !self.backButton.hidden) {
            [self tapped:self.backButton];
        }
        // Не отдаём Back дальше, чтобы экран прогресса не закрывался во время брони.
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [self syncGamepadFocusHighlight];
}

@end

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
@property (nonatomic) BOOL autoOpenScheduled;
@property (nonatomic) BOOL autoOpenCancelled;
@property (nonatomic, copy, nullable) NSString *actionNote;
@property (nonatomic, copy, nullable) NSString *microphoneURL;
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
        [FHActions showError:@"Модуль стрима ещё не готов. Повторите попытку через пару секунд." from:vc];
        if (completion) completion(NO);
        return;
    }

    NSString *title = name.length ? name : [NSString stringWithFormat:@"ПК #%ld", (long)pcId];
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:title
                                                                     message:@"Читаю параметры запуска…"
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [vc presentViewController:loading animated:YES completion:^{
        // Только GET /gamer/pc/play: баланс не списывается, сессия не создаётся.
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

- (void)step:(NSString *)line {
    [self.log addObject:line];
    [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"ПК %ld: %@", (long)self.pcId, line]];   // PIN маскируется внутри FHDiagLog.
    [self render];
}

- (void)showJournal {
    FHPairProgressViewController *p = self.ui;
    if (p) [FHLogViewController presentFrom:p];
}

- (NSString *)checklistTextForState:(FHFlowState)s {
    NSString *s1 = (s == FHFlowResolvingAddress || s == FHFlowAddingHost) ? @"•" : ((s == FHFlowFailedNotBooked && self.flow.bookingPosts == 0) ? @"×" : @"✓");
    NSString *s2 = @"○";
    if (s == FHFlowStartingPairing || s == FHFlowBooking || s == FHFlowWaitingForPair) s2 = @"•";
    else if (s == FHFlowDone) s2 = @"✓";
    else if (s == FHFlowFailedBooked || s == FHFlowOutcomeUnknown || (s == FHFlowFailedNotBooked && self.flow.bookingPosts > 0)) s2 = @"×";
    NSString *s3 = (s == FHFlowDone) ? @"✓" : @"○";
    return [NSString stringWithFormat:@"%@  Проверка ПК и адреса\n%@  Бронь и сопряжение\n%@  Готовность к запуску", s1, s2, s3];
}

- (void)render {
    FHPairProgressViewController *p = self.ui;
    if (!p || self.flow.sessionEnded) return;
    [p loadViewIfNeeded];
    FHFlowState s = self.flow.state;
    BOOL terminal = (s == FHFlowDone || s == FHFlowFailedNotBooked || s == FHFlowFailedBooked || s == FHFlowOutcomeUnknown);
    BOOL busyAction = self.recheckInProgress || self.endSessionInProgress;
    p.title = s == FHFlowDone ? self.name : @"Подключение";
    p.titleLabel.text = s == FHFlowDone ? [NSString stringWithFormat:@"%@ готов", self.name] : [FHBookingFlow titleForState:s];
    p.spinner.hidden = terminal && !busyAction;
    if (!p.spinner.hidden) [p.spinner startAnimating];
    p.pinLabel.text = (self.flow.pin && !self.flow.hostWasAlreadyPaired && !terminal) ? [NSString stringWithFormat:@"PIN %@", self.flow.pin] : nil;
    p.pinLabel.hidden = p.pinLabel.text == nil;
    p.stepsLabel.text = [self checklistTextForState:s];
    p.stepsLabel.hidden = NO;
    NSString *note = nil;
    switch (s) {
        case FHFlowFailedNotBooked:
            note = self.flow.bookingPosts == 0
                ? [NSString stringWithFormat:@"%@\n\nЗапрос брони не отправлялся, оплаты не было.", self.flow.message ?: @""]
                : [NSString stringWithFormat:@"Сервер не создал сессию.\n%@", self.flow.message ?: @""];
            break;
        case FHFlowOutcomeUnknown:
            note = [NSString stringWithFormat:@"%@\n\nНе удалось подтвердить, началась ли сессия. Проверьте раздел «Сессии» и завершите её, если она активна.", self.flow.message ?: @""];
            break;
        case FHFlowFailedBooked: note = [NSString stringWithFormat:@"%@\n\nСессия на FogHub уже идёт и тратит баланс. Завершите её, если не будете играть.", self.flow.message ?: @""]; break;
        case FHFlowBooking: note = @"Не закрывайте экран: отправлена бронь, жду ответа сервера."; break;
        case FHFlowWaitingForPair: note = self.flow.resumeMode ? @"Не закрывайте экран: идёт платная сессия, жду готовность ПК (~30 с)."
                                                               : @"Не закрывайте экран: идёт платная сессия, жду сопряжения."; break;
        case FHFlowDone: note = @"ПК готов к игре. Закрытие этого экрана не останавливает платную сессию."; break;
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
    void (^close)(void) = ^{
        weakSelf.autoOpenCancelled = YES;
        [weakP dismissViewControllerAnimated:YES completion:nil];
    };
    if (s == FHFlowDone) {
        if (!self.autoOpenScheduled) {
            self.autoOpenScheduled = YES;
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FHAutoPair *s2 = weakSelf;
                if (!s2 || s2.autoOpenCancelled || s2.flow.sessionEnded || s2.flow.state != FHFlowDone) return;
                if (!s2.ui || !s2.ui.view.window) return;
                TemporaryHost *h = s2.host;
                if (h && [FHMoonlightBridge shared].openHost) {
                    [FHMoonlightBridge shared].openHost(h);
                }
            });
        }
        NSMutableArray<NSArray *> *buttons = [NSMutableArray arrayWithObject:@[@"Открыть ПК", @1, ^{
            weakSelf.autoOpenCancelled = YES;
            TemporaryHost *h = weakSelf.host;
            if (h && [FHMoonlightBridge shared].openHost) [FHMoonlightBridge shared].openHost(h);
            else [weakP dismissViewControllerAnimated:YES completion:nil];
        }]];
        NSString *micURL = self.microphoneURL;
        if ([FHActions isValidMicrophoneURLString:micURL]) {
            [buttons addObject:@[@"Подключить микрофон", @0, ^{
                weakSelf.autoOpenCancelled = YES;
                FHPairProgressViewController *vc = weakP;
                if (vc) [FHActions openMicrophoneURLString:micURL from:vc];
            }]];
        }
        [buttons addObjectsFromArray:@[
            @[@"Завершить сессию", @2, ^{ weakSelf.autoOpenCancelled = YES; [weakSelf endSession]; }],
            @[@"Закрыть", @0, close],
        ]];
        [p showButtons:buttons];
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
                        [s2 step:[NSString stringWithFormat:(fromApi ? @"• Адрес ПК (API): %@" : @"• Адрес ПК: %@"), addr]];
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
                [self perform:[self.flow hostAdded:NO error:@"Нет адреса игрового ПК"]];
                break;
            }
            [self step:@"• Проверяю доступность ПК…"];
            [FHMoonlightBridge shared].discover(addr, ^(TemporaryHost *host, NSString *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    FHAutoPair *s = weakSelf; if (!s) return;
                    s.host = host;
                    if (host) [s step:[NSString stringWithFormat:@"• ПК «%@» отвечает", host.name ?: @"?"]];
                    [s perform:[s.flow hostAdded:(host != nil) error:(host ? nil : [NSString stringWithFormat:@"ПК не отвечает: %@", error ?: @"нет ответа"])]];
                });
            });
            break;
        }

        case FHFlowActionStartPairing: {
            [self step:@"• Запускаю сопряжение с ПК…"];
            // Фоновый опрос хостов ломает сопряжение, поэтому сначала останавливаем его.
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
                [self step:@"• Ожидаю готовность ПК (~30 с), проверяю каждые 3 с…"];
                [self pollHostReady:token];
            }
            break;
        }

        case FHFlowActionSavePairedHost: {
            [self step:self.flow.resumeMode ? @"• ПК снова доступен для подключения" : @"• Сопряжение завершено"];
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
        [self step:[NSString stringWithFormat:@"• Адрес ПК (API): %@", apiAddr]];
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
        if (!fromApi && addr.length) [self step:[NSString stringWithFormat:@"• Адрес ПК: %@", addr]];
        [self perform:[self.flow playInfoReadyWithAddress:addr error:addrErr.localizedDescription]];
        return;
    }
    // Для resume=true без PIN устройство уже должно быть сопряжено с этим ПК.
    if (!addr.length) {
        [self perform:[self.flow resumeOffered:nil pairedHere:NO]];
        return;
    }
    TemporaryHost *h = [FHMoonlightBridge shared].hostForAddress ? [FHMoonlightBridge shared].hostForAddress(addr) : nil;
    BOOL paired = h != nil && h.pairState == PairStatePaired && h.serverCert != nil;
    [self step:[NSString stringWithFormat:@"• Адрес ПК: %@; на устройстве %@", addr,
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
            // Дочитываем актуальный объект Session после ответа POST.
            [[FHClient shared] fetchPlaySuccessForPc:s.pcId withResume:useResume completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                FHAutoPair *s2 = weakSelf; if (!s2) return;
                FHPlaySuccess *finalPs = confirmed ?: ps;
                NSString *micURL = finalPs.urlMicrophone.length > 0 ? finalPs.urlMicrophone : ps.urlMicrophone;
                if ([FHActions isValidMicrophoneURLString:micURL]) {
                    s2.microphoneURL = micURL;
                }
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

        // При сбое сети или 5xx проверяем статус сессии через GET, повторный POST запрещён.
        NSString *errDesc = err.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus];
        [s step:[NSString stringWithFormat:@"• Ответ неясен (%@). Проверяю статус сессии…", errDesc]];
        [[FHClient shared] checkSessionForPc:s.pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            if (note.length) [s2 step:[NSString stringWithFormat:@"• %@", note]];
            NSString *why = [NSString stringWithFormat:@"%@\n%@", errDesc, note ?: @""];
            if (check == FHSessionCheckActive) {
                NSString *cachedMic = [[FHClient shared] cachedMicrophoneURLForSession:session.sessionId]
                    ?: [[FHClient shared] cachedMicrophoneURLForPc:s2.pcId];
                if ([FHActions isValidMicrophoneURLString:cachedMic]) {
                    s2.microphoneURL = cachedMic;
                }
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
        [confirm addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            s2.endSessionInProgress = NO;
            [s2 render];
        }]];
        [confirm addAction:[UIAlertAction fh_actionWithTitle:@"Завершить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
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

- (void)startPairing:(NSString *)PIN {
    [FHDiagLog addSecret:PIN];   // Регистрируем PIN как секрет до первой записи в журнал.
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
            [self step:@"• Отсутствует сертификат этого ПК: требуется пересопряжение"];
            [self resumeDiscoveryIfNeeded];
            [self perform:[self.flow pairingFailed:@"Не удалось проверить сертификат ПК. Повторите подключение через несколько секунд."]];
            return;
        }
        [self step:@"• ПК уже сопряжён с этим устройством"];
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
