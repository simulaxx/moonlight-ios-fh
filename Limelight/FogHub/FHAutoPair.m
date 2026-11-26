//
//  FHAutoPair.m
//  Moonlight (форк FogHub)
//

#import "FHAutoPair.h"
#import "FHBookingFlow.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "PairManager.h"
#import "HttpManager.h"
#import "HttpRequest.h"
#import "ServerInfoResponse.h"
#import "FHParser.h"
#import "TemporaryHost.h"
#import "FHDiagLog.h"
#import "FHLogViewController.h"

static const NSTimeInterval kPostDelayAfterPairRequest = 1.5;   // Даём запросу getservercert дойти до Sunshine перед бронью
static const NSTimeInterval kPairWatchdog = 60;                 // Таймаут ожидания сопряжения после брони
static const NSTimeInterval kResumeWatchdog = 90;               // Таймаут при «Продолжить» (сайт обещает ~30 с до доступности ПК)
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
    self.buttonActions = [NSMutableArray array];
    self.titleLabel = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleTitle2] color:[UIColor labelColor]];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    [self.spinner startAnimating];
    self.pinLabel = [self label:[UIFont monospacedDigitSystemFontOfSize:28 weight:UIFontWeightSemibold] color:[UIColor secondaryLabelColor]];
    self.stepsLabel = [self label:[UIFont preferredFontForTextStyle:UIFontTextStyleBody] color:[UIColor labelColor]];
    self.stepsLabel.textAlignment = NSTextAlignmentLeft;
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

- (void)tapped:(UIButton *)b {
    if ((NSUInteger)b.tag < self.buttonActions.count) self.buttonActions[b.tag]();
}

@end

#pragma mark - Управление сценарием

@interface FHAutoPair () <PairCallback>
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) FHBookingFlow *flow;
@property (nonatomic, copy) NSString *csrf;
@property (nonatomic, strong) FHPlayForm *form;         // Форма /pc/play, из которой собирается POST брони
@property (nonatomic, strong) FHPlayForm *resumeForm;   // Вариант «Продолжить», если сайт показал его первым
@property (nonatomic) BOOL bonusAsked;
@property (nonatomic) BOOL useBonus;                    // Отправлять Pc[use_bonus]=1 (списать минуты), если сайт дал такой выбор
@property (nonatomic, strong) TemporaryHost *host;
@property (nonatomic, strong) NSOperationQueue *opQueue;
@property (nonatomic, weak) FHPairProgressViewController *ui;
@property (nonatomic, strong) NSMutableArray<NSString *> *log;
@property (nonatomic) BOOL discoveryPaused;
@property (nonatomic) NSUInteger watchdogToken;
@property (nonatomic, copy) void (^completion)(BOOL);
@property (nonatomic) BOOL completionCalled;
@property (nonatomic) BOOL savedHost;
@end

@implementation FHAutoPair

+ (void)confirmAndRunForPcId:(NSInteger)pcId name:(NSString *)name price:(NSInteger)price
                        from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    if (![FHKeychain hasCredentials] && ![FHClient shared].loggedIn) {
        [FHActions presentLoginFrom:vc completion:^(BOOL ok) {
            if (ok) [self confirmAndRunForPcId:pcId name:name price:price from:vc completion:completion];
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
    NSString *priceText = price > 0 ? [NSString stringWithFormat:@"%ld ₽/час", (long)price] : @"по тарифу ПК";
    NSString *msg = [NSString stringWithFormat:@"%@ · %@\n\nПриложение само добавит ПК в Moonlight, начнёт сопряжение и отправит PIN вместе с бронью. "
                     "С момента брони идёт платная сессия (баланс FogHub). Если сопряжение не получится, предложу сразу завершить сессию.",
                     title, priceText];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Забронировать и подключить?" message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Забронировать" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        FHAutoPair *run = [FHAutoPair new];
        run.pcId = pcId;
        run.name = title;
        run.completion = completion;
        [run presentFrom:vc];
    }]];
    [vc presentViewController:a animated:YES completion:nil];
}

- (instancetype)init {
    if ((self = [super init])) {
        _flow = [FHBookingFlow new];
        _opQueue = [NSOperationQueue new];
        _log = [NSMutableArray array];
    }
    return self;
}

- (void)presentFrom:(UIViewController *)vc {
    [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"=== Бронь+сопряжение, ПК %ld «%@»; %@", (long)self.pcId, self.name, [FHLogViewController appVersionLine]]];
    FHPairProgressViewController *p = [FHPairProgressViewController new];
    p.keepAlive = self;
    p.modalPresentationStyle = UIModalPresentationFormSheet;
    self.ui = p;
    [vc presentViewController:p animated:YES completion:^{
        [self perform:[self.flow start]];
    }];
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
    if (!p) return;
    [p loadViewIfNeeded];
    FHFlowState s = self.flow.state;
    BOOL terminal = (s == FHFlowDone || s == FHFlowFailedNotBooked || s == FHFlowFailedBooked || s == FHFlowOutcomeUnknown);
    p.titleLabel.text = s == FHFlowDone ? [NSString stringWithFormat:@"✅ %@ готов", self.name] : [FHBookingFlow titleForState:s];
    p.spinner.hidden = terminal;
    p.pinLabel.text = (self.flow.pin && !self.flow.hostWasAlreadyPaired && !terminal) ? [NSString stringWithFormat:@"PIN %@", self.flow.pin] : nil;
    p.pinLabel.hidden = p.pinLabel.text == nil;
    p.stepsLabel.text = [self.log componentsJoinedByString:@"\n"];
    NSString *note = nil;
    switch (s) {
        case FHFlowFailedNotBooked:
            note = self.flow.bookingPosts == 0
                ? [NSString stringWithFormat:@"%@\n\nЗапрос брони не отправлялся, оплаты не было.", self.flow.message ?: @""]
                : [NSString stringWithFormat:@"Сайт не создал сессию.\n%@", self.flow.message ?: @""];
            break;
        case FHFlowOutcomeUnknown:
            note = [NSString stringWithFormat:@"%@\n\nНе удалось доказать, началась ли сессия. Проверьте список сессий; если сессия идёт и не нужна - завершите её.", self.flow.message ?: @""];
            break;
        case FHFlowFailedBooked: note = [NSString stringWithFormat:@"%@\n\nСессия на FogHub уже идёт и тратит баланс. Завершите её, если не будете играть.", self.flow.message ?: @""]; break;
        case FHFlowBooking: note = @"Не закрывайте экран: отправлена бронь, жду ответа сайта."; break;
        case FHFlowWaitingForPair: note = self.flow.resumeMode ? @"Не закрывайте экран: идёт платная сессия, жду, пока ПК станет доступен (сайт обещает ~30 с)."
                                                               : @"Не закрывайте экран: идёт платная сессия, жду сопряжения."; break;
        case FHFlowDone: note = @"ПК сохранён в Moonlight как сопряжённый. «Открыть ПК» - сразу список приложений."; break;
        default: note = @"До брони ничего не списывается."; break;
    }
    p.messageLabel.text = note;
    p.modalInPresentation = !terminal;

    __weak FHAutoPair *weakSelf = self;
    __weak FHPairProgressViewController *weakP = p;
    void (^close)(void) = ^{ [weakP dismissViewControllerAnimated:YES completion:nil]; };
    if (s == FHFlowDone) {
        [p showButtons:@[
            @[@"Открыть ПК", @1, ^{
                // Сразу к списку приложений ПК; мост закрывает все модальные экраны FogHub разом.
                TemporaryHost *h = weakSelf.host;
                if (h && [FHMoonlightBridge shared].openHost) [FHMoonlightBridge shared].openHost(h);
                else [weakP dismissViewControllerAnimated:YES completion:nil];
            }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Закрыть", @0, close],
        ]];
    } else if (s == FHFlowFailedBooked) {
        [p showButtons:@[
            @[@"Завершить сессию", @2, ^{ [weakSelf endSession]; }],
            @[@"Открыть сайт FogHub", @0, ^{
                [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"https://foghub.ru/session/list"] options:@{} completionHandler:nil];
            }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Оставить сессию", @0, close],
        ]];
    } else if (s == FHFlowOutcomeUnknown) {
        [p showButtons:@[
            @[@"Проверить ещё раз", @1, ^{ [weakSelf recheckSession]; }],
            @[@"Завершить сессию, если идёт", @2, ^{ [weakSelf endSession]; }],
            @[@"Открыть сессии на сайте", @0, ^{
                [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"https://foghub.ru/session/list"] options:@{} completionHandler:nil];
            }],
            @[@"Журнал", @0, ^{ [weakSelf showJournal]; }],
            @[@"Закрыть", @0, close],
        ]];
    } else if (s == FHFlowFailedNotBooked) {
        [p showButtons:@[ @[@"Журнал", @0, ^{ [weakSelf showJournal]; }], @[@"Закрыть", @0, close] ]];
    } else {
        [p showButtons:@[]];
    }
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

        case FHFlowActionFetchPlayForm: {
            // Пишем только в журнал, не выводим отдельной строкой на экран прогресса
            [[FHDiagLog shared] add:@"pair" text:[NSString stringWithFormat:@"ПК %ld: • Читаю форму игры (без брони)…", (long)self.pcId]];
            [[FHClient shared] fetchPlayFormInfo:self.pcId resumeOff:NO completion:^(FHPlayForm *form, NSError *err) {
                [weakSelf formLoaded:form error:err];
            }];
            break;
        }

        case FHFlowActionFetchFullPlayForm: {
            [self step:@"• Этот ПК ещё не сопряжён с приложением: беру обычную форму с PIN (ссылка сайта «подключите его снова», без брони)…"];
            [[FHClient shared] fetchPlayFormInfo:self.pcId resumeOff:YES completion:^(FHPlayForm *form, NSError *err) {
                [weakSelf formLoaded:form error:err];
            }];
            break;
        }

        case FHFlowActionPostResume: {
            [self step:[NSString stringWithFormat:@"• Нажимаю «Продолжить» на сайте (бронь, %@)…", self.useBonus ? @"списываю бонусные минуты" : @"бонусные минуты накапливаются"]];
            [self postForm:self.form pin:nil];
            break;
        }

        case FHFlowActionAddHost: {
            [self step:@"• Проверяю ПК (serverinfo) и добавляю в Moonlight…"];
            [FHMoonlightBridge shared].discover(self.flow.address, ^(TemporaryHost *host, NSString *error) {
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
            NSOperationQueue *q = self.opQueue;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                if (pause) pause();
                [q addOperation:pMan];
            });
            break;
        }

        case FHFlowActionPostBooking: {
            if (self.form.resume) [self step:[NSString stringWithFormat:@"• Нажимаю «Продолжить» на сайте (бронь, %@)…", self.useBonus ? @"списываю бонусные минуты" : @"бонусные минуты накапливаются"]];
            else [self step:self.flow.hostWasAlreadyPaired ? @"• ПК уже сопряжён. Бронирую…" : [NSString stringWithFormat:@"• Бронирую и передаю PIN %@…", self.flow.pin]];
            [self postForm:self.form pin:(self.form.resume ? nil : self.flow.pin)];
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
                [self step:@"• Сайт обещает доступ к ПК примерно через 30 с - проверяю каждые 3 с…"];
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
    if (self.flow.state == FHFlowFailedNotBooked) [self finishWithBooked:NO];
    // Если хост уже был сопряжён, SavePairedHost не вызывается, но список на главном экране нужно обновить
    if (self.flow.state == FHFlowDone) [self savePairedHostOnce];
}

#pragma mark - Форма, выбор бонусов и POST брони

- (void)formLoaded:(FHPlayForm *)form error:(NSError *)err {
    if (!form || err) {
        [self perform:[self.flow playFormLoaded:nil error:err.localizedDescription ?: @"Форма брони не пришла"]];
        return;
    }
    self.form = form;
    self.csrf = form.csrf;
    if (form.resume) self.resumeForm = form;
    if (form.resume) [self step:@"• Сайт: «Вы уже играли на этом ПК» - форма «Продолжить» (без PIN)"];
    else if (form.moonlightURL) [self step:[NSString stringWithFormat:@"• Адрес Moonlight: %@", [FHActions plainAddress:form.moonlightURL]]];
    if (form.bonusOffered && !self.bonusAsked) {
        self.bonusAsked = YES;
        [self askBonus:form then:^{ [self continueWithForm:form]; }];
        return;
    }
    if (!form.bonusOffered) {
        self.useBonus = NO;   // Если выбора на странице нет, бонусные минуты всегда накапливаются
        if (!self.bonusAsked) [self step:@"• Бонусные минуты: накапливаются (выбора на сайте нет)"];
        self.bonusAsked = YES;
    }
    [self continueWithForm:form];
}

- (void)askBonus:(FHPlayForm *)form then:(void (^)(void))next {
    FHPairProgressViewController *p = self.ui;
    if (!p) { self.useBonus = NO; next(); return; }
    NSString *spend = form.bonusLabel.length ? [NSString stringWithFormat:@"Списать бонусные минуты (%@)", form.bonusLabel] : @"Списать бонусные минуты";
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Бонусные минуты"
                                                               message:@"Сайт предлагает выбор для этого ПК. По умолчанию минуты накапливаются."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    __weak FHAutoPair *weakSelf = self;
    void (^pick)(BOOL) = ^(BOOL use) {
        FHAutoPair *s = weakSelf; if (!s) return;
        s.useBonus = use;
        [s step:use ? [NSString stringWithFormat:@"• Бонусные минуты: списать (%@)", form.bonusLabel ?: @"use_bonus=1"]
                    : @"• Бонусные минуты: накапливать"];
        next();
    };
    UIAlertAction *keep = [UIAlertAction actionWithTitle:@"Накапливать бонусные минуты" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { pick(NO); }];
    [a addAction:keep];
    [a addAction:[UIAlertAction actionWithTitle:spend style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { pick(YES); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        FHAutoPair *s = weakSelf; if (!s) return;
        [s perform:[s.flow playFormLoaded:nil error:@"Отменено"]];
    }]];
    a.preferredAction = keep;
    [p presentViewController:a animated:YES completion:nil];
}

- (void)continueWithForm:(FHPlayForm *)form {
    if (!form.resume) {
        [self perform:[self.flow playFormLoaded:[FHActions plainAddress:form.moonlightURL] error:nil]];
        return;
    }
    // В форме «Продолжить» нет адреса ПК: берём адрес с /pc/preview (веб-порт минус 1) и проверяем,
    // сопряжён ли ПК в этом приложении. Если да, нажимаем «Продолжить»; если нет, берём форму с PIN (&resume=0).
    __weak FHAutoPair *weakSelf = self;
    void (^decide)(void) = ^{
        FHAutoPair *s = weakSelf; if (!s) return;
        NSString *addr = [[FHClient shared] bestMoonlightAddress:s.pcId];
        TemporaryHost *h = (addr && [FHMoonlightBridge shared].hostForAddress) ? [FHMoonlightBridge shared].hostForAddress(addr) : nil;
        BOOL paired = h != nil && h.pairState == PairStatePaired && h.serverCert != nil;
        [s step:[NSString stringWithFormat:@"• Адрес по странице ПК: %@; в Moonlight %@", addr ?: @"не найден",
                 !h ? @"такого ПК нет" : paired ? @"ПК уже сопряжён" : @"ПК есть, но не сопряжён"]];
        if (paired || !addr || h || ![FHMoonlightBridge shared].discover) {
            if (paired) s.host = h;
            [s perform:[s.flow resumeOffered:addr pairedHere:paired]];
            return;
        }
        // Если адрес не совпал (например, сменился порт), опрашиваем ПК через serverinfo.
        [s step:@"• Ищу этот ПК среди сопряжённых (serverinfo)…"];
        [FHMoonlightBridge shared].discover(addr, ^(TemporaryHost *found, NSString *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                FHAutoPair *s2 = weakSelf; if (!s2) return;
                BOOL p2 = found != nil && found.pairState == PairStatePaired && found.serverCert != nil;
                [s2 step:[NSString stringWithFormat:@"• %@", !found ? [NSString stringWithFormat:@"ПК не ответил (%@)", error ?: @"нет ответа"]
                                                         : p2 ? @"ПК уже сопряжён с приложением" : @"ПК не сопряжён с приложением"]];
                if (p2) s2.host = found;
                [s2 perform:[s2.flow resumeOffered:addr pairedHere:p2]];
            });
        });
    };
    if ([[FHClient shared] previewMoonlightAddress:self.pcId] || [[FHClient shared] bestMoonlightAddress:self.pcId]) { decide(); return; }
    [[FHClient shared] fetchPreview:self.pcId completion:^(FHPc *pc, NSArray *games, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), decide);
    }];
}

- (void)postForm:(FHPlayForm *)form pin:(NSString *)pin {
    __weak FHAutoPair *weakSelf = self;
    [[FHClient shared] submitPlayForm:form pcId:self.pcId pin:pin useBonus:self.useBonus completion:^(FHBookingResult *r) {
        FHAutoPair *s = weakSelf; if (!s) return;
        if (r.outcome == FHBookingOutcomeBooked) {
            [s step:[NSString stringWithFormat:@"• Бронь принята (%@), сессия началась", r.location ?: r.pageTitle ?: @"успех"]];
            [s finishWithBooked:YES];
            [s perform:[s.flow bookingFinished:YES error:nil]];
            return;
        }
        // Если ответ POST неоднозначный, показываем сообщение сайта и перепроверяем /session/list.
        [s step:[NSString stringWithFormat:@"• %@", [r summary]]];
        [s step:@"• Проверяю список сессий (3 раза)…"];
        [[FHClient shared] checkSessionForPc:s.pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            [s2 step:[NSString stringWithFormat:@"• %@", note]];
            NSString *why = [NSString stringWithFormat:@"%@.\n%@", [r summary], note];
            if (check == FHSessionCheckActive) {
                [s2 finishWithBooked:YES];
                [s2 perform:[s2.flow bookingFinished:YES error:nil]];
            } else if (check == FHSessionCheckNone) {
                [s2 perform:[s2.flow bookingFinished:NO error:why]];
                [s2 finishWithBooked:NO];
            } else {
                [s2 perform:[s2.flow bookingUnverified:why]];
                [s2 finishWithBooked:NO];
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
    self.savedHost = YES;
    self.host.pairState = PairStatePaired;
    if ([FHMoonlightBridge shared].hostPaired) [FHMoonlightBridge shared].hostPaired(self.host);
}

- (void)recheckSession {
    __weak FHAutoPair *weakSelf = self;
    [self step:@"• Проверяю список сессий…"];
    [[FHClient shared] checkSessionForPc:self.pcId attempts:1 interval:0 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
        [weakSelf step:[NSString stringWithFormat:@"• %@", note]];
    }];
}

- (void)endSession {
    __weak FHAutoPair *weakSelf = self;
    [self step:@"• Ищу активную сессию…"];
    [[FHClient shared] activeSessionForPc:self.pcId completion:^(FHSession *session, NSError *error) {
        FHAutoPair *s = weakSelf; if (!s) return;
        if (!session) {
            [s step:[NSString stringWithFormat:@"• Сессия не найдена (%@). Проверьте на сайте.", error.localizedDescription ?: @"нет активной"]];
            return;
        }
        [[FHClient shared] closeSession:session.sessionId completion:^(BOOL ok, NSString *message) {
            FHAutoPair *s2 = weakSelf; if (!s2) return;
            if (ok) {
                [s2 step:[NSString stringWithFormat:@"• Сессия %ld завершена", (long)session.sessionId]];
                [s2.ui showButtons:@[ @[@"Закрыть", @0, ^{ [weakSelf.ui dismissViewControllerAnimated:YES completion:nil]; }] ]];
                s2.ui.messageLabel.text = @"Сессия завершена. Оценить её можно на вкладке «Сессии».";
                s2.ui.titleLabel.text = @"Сессия завершена";
            } else {
                [s2 step:[NSString stringWithFormat:@"• Не удалось завершить: %@", message ?: @"ошибка"]];
            }
        }];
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPostDelayAfterPairRequest * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self step:@"• ПК ждёт PIN"];
        [self perform:[self.flow pairRequestPending]];
    });
}

- (void)alreadyPaired {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self step:@"• Moonlight: ПК уже сопряжён с этим устройством"];
        [self resumeDiscoveryIfNeeded];
        if (self.resumeForm) {   // Если сайт ранее показал «Продолжить», используем эту форму вместо фиктивного PIN
            [self step:@"• Использую «Продолжить» (без PIN)"];
            self.form = self.resumeForm;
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
        [self step:[NSString stringWithFormat:@"• Сопряжение: %@", message ?: @"ошибка"]];
        [self perform:[self.flow pairingFailed:message ?: @"Сопряжение не удалось"]];
    });
}

@end
