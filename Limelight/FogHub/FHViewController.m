//
//  FHViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHViewController.h"
#import "FHPcListViewController.h"
#import "FHProfileViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamesViewController.h"
#import "FHAutoPair.h"
#import "FHLogViewController.h"
#import "FHSessionsViewController.h"
#import "FHMyBookingsViewController.h"
#import "FHBalanceViewController.h"

static NSString * _Nullable FHSessionIncomeText(FHSession *s) {
    return [s formattedIncomeGamer];
}

static NSString *FHSessionPcLabel(FHSession *s) {
    if (s.pcName.length > 0) return s.pcName;
    if (s.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)s.pcId];
    return [NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId];
}

typedef NS_ENUM(NSInteger, FHSection) {
    FHSectionActions = 0,
    FHSectionAccount,
    FHSectionSession,
    FHSectionLogout,
    FHSectionCount,
};

@interface FHViewController ()
@property (nonatomic, strong) NSArray<FHSession *> *activeSessions;
@property (nonatomic, strong) NSArray<FHSession *> *unreviewedSessions;
@property (nonatomic) NSInteger sessionsTotalCount;
@property (nonatomic, copy, nullable) NSString *sessionsError;
@property (nonatomic) BOOL needsManual2FA;
@property (nonatomic) NSUInteger accountRequestToken;
@property (nonatomic) NSInteger pendingBookPcId;
@property (nonatomic, copy, nullable) NSString *pendingBookPin;
@property (nonatomic) BOOL pendingPairActive;
@property (nonatomic) BOOL pendingPairBooked;
@end

@implementation FHViewController

+ (void)presentFrom:(UIViewController *)presenter {
    [self presentFrom:presenter bookPcId:0 pin:nil];
}

+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(nullable NSString *)pin {
    FHViewController *vc = [[FHViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    vc.pendingBookPcId = pcId;
    vc.pendingBookPin = pin;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    // Открываем как pageSheet, чтобы главный экран Moonlight оставался активным под ним.
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"FogHub";
    self.activeSessions = @[];
    self.unreviewedSessions = @[];
    self.sessionsTotalCount = -1;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                         target:self
                                                                                         action:@selector(close)];
    [self updateRightBarButtons];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];

    [self reloadAll];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateRightBarButtons];
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.pendingBookPcId > 0) {
        // Пришли из диалога сопряжения Moonlight: PIN уже на экране, сразу предлагаем бронь с ним.
        NSInteger pcId = self.pendingBookPcId;
        NSString *pin = [self.pendingBookPin copy];
        self.pendingBookPcId = 0;
        self.pendingPairActive = YES;
        self.pendingPairBooked = NO;
        __weak FHViewController *weakSelf = self;
        [[FHClient shared] fetchPc:pcId completion:^(FHPc *pc, NSError *err) {
            FHViewController *s = weakSelf;
            if (!s) return;
            if (err || !pc) {
                s.pendingPairActive = NO;
                if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
                if (s.view.window) {
                    [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку ПК для брони" from:s];
                }
                return;
            }
            if (!s.view.window) {
                s.pendingPairActive = NO;
                if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
                return;
            }
            [FHActions confirmBookPcId:pcId name:pc.name priceKopecks:pc.priceKopecks pin:pin from:s
                            completion:^(BOOL booked, NSString *address) {
                FHViewController *s2 = weakSelf;
                if (!s2) return;
                s2.pendingPairBooked = booked;
                s2.pendingPairActive = NO;
                if (!booked && [FHMoonlightBridge shared].cancelPendingPair) {
                    [FHMoonlightBridge shared].cancelPendingPair();
                }
                [s2 reloadAccount];
            }];
        }];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.pendingPairActive && !self.pendingPairBooked &&
        self.navigationController.presentingViewController == nil && self.presentingViewController == nil) {
        self.pendingPairActive = NO;
        if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
    }
}

- (void)close {
    if (self.pendingPairActive && !self.pendingPairBooked) {
        self.pendingPairActive = NO;
        if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateRightBarButtons {
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                             target:self
                                                                             action:@selector(reloadAll)];
    refresh.accessibilityLabel = @"Обновить";
    if (![FHClient shared].hasStoredAuth) {
        UIBarButtonItem *logItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"doc.text"]
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self
                                                                   action:@selector(openLogs)];
        logItem.accessibilityLabel = @"Журнал диагностики";
        self.navigationItem.rightBarButtonItems = @[refresh, logItem];
    } else {
        self.navigationItem.rightBarButtonItems = @[refresh];
    }
}

- (void)openLogs {
    [FHLogViewController presentFrom:self];
}

- (void)pickGameTapped {
    FHGamesViewController *g = [[FHGamesViewController alloc] initForSearch];
    __weak FHViewController *weakSelf = self;
    g.onPick = ^(FHGame *game) {
        FHViewController *s = weakSelf;
        if (!s || !game) return;
        FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:game];
        listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccount]; };
        [s.navigationController pushViewController:listVC animated:YES];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:g];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)pickPcTapped {
    FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:nil];
    __weak FHViewController *weakSelf = self;
    listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccount]; };
    [self.navigationController pushViewController:listVC animated:YES];
}

- (void)reloadAll {
    [self reloadAccount];
}

- (void)reloadAccount {
    FHClient *c = [FHClient shared];
    NSUInteger token = ++self.accountRequestToken;
    [self updateRightBarButtons];
    if (!c.hasStoredAuth) {
        self.activeSessions = @[];
        self.unreviewedSessions = @[];
        self.sessionsTotalCount = -1;
        self.sessionsError = nil;
        self.needsManual2FA = NO;
        [self.refreshControl endRefreshing];
        [self.tableView reloadData];
        return;
    }
    __weak FHViewController *weakSelf = self;
    [c fetchMe:^(FHUser *user, NSError *err) {
        FHViewController *s = weakSelf;
        if (!s || s.accountRequestToken != token) return;
        s.needsManual2FA = (err && [err.userInfo[FHRequires2FAErrorKey] boolValue] && c.pendingTwoFactorToken.length > 0);
        [s updateRightBarButtons];
        [s.tableView reloadData];
        if (err.code == 401 || s.needsManual2FA) {
            [s.refreshControl endRefreshing];
            return;
        }

        __block FHSessionListPage *activePage = nil;
        __block NSError *activeErr = nil;
        __block BOOL activeDone = NO;
        __block FHSessionListPage *finishedPage = nil;
        __block NSError *finishedErr = nil;
        __block BOOL finishedDone = NO;

        void (^applyResults)(void) = ^{
            FHViewController *s2 = weakSelf;
            if (!s2 || s2.accountRequestToken != token) return;
            if (activeDone && activePage) {
                s2.activeSessions = activePage.items ?: @[];
            }
            if (finishedDone && finishedPage) {
                NSMutableArray<FHSession *> *unreviewed = [NSMutableArray array];
                for (FHSession *ses in finishedPage.items) {
                    if (!ses.active && !ses.hasReview && ses.review == nil) {
                        [unreviewed addObject:ses];
                        if (unreviewed.count >= 3) break;
                    }
                }
                s2.unreviewedSessions = unreviewed;
            }
            if (activePage && finishedPage && activePage.totalCount >= 0 && finishedPage.totalCount >= 0) {
                s2.sessionsTotalCount = activePage.totalCount + finishedPage.totalCount;
            }
            if (activePage && finishedPage) {
                s2.sessionsError = nil;
            } else if (activeErr || finishedErr) {
                s2.sessionsError = (activeErr ?: finishedErr).localizedDescription ?: @"Не удалось загрузить сессии";
            }
            if (activeDone && finishedDone) {
                [s2.refreshControl endRefreshing];
            }
            [s2.tableView reloadData];
        };

        void (^onMain)(dispatch_block_t) = ^(dispatch_block_t blk) {
            if ([NSThread isMainThread]) blk();
            else dispatch_async(dispatch_get_main_queue(), blk);
        };

        [c fetchSessionsWithStatus:@1 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:20 expandReview:YES
                        completion:^(FHSessionListPage *pageResult, NSError *e1) {
            onMain(^{
                activeDone = YES;
                activePage = pageResult;
                activeErr = e1 ?: (pageResult ? nil : [NSError errorWithDomain:FHErrorDomain code:500 userInfo:@{NSLocalizedDescriptionKey: @"Пустой ответ сессий"}]);
                applyResults();
            });
        }];

        [c fetchSessionsWithStatus:@2 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:10 expandReview:YES
                        completion:^(FHSessionListPage *pageResult, NSError *e2) {
            onMain(^{
                finishedDone = YES;
                finishedPage = pageResult;
                finishedErr = e2 ?: (pageResult ? nil : [NSError errorWithDomain:FHErrorDomain code:500 userInfo:@{NSLocalizedDescriptionKey: @"Пустой ответ сессий"}]);
                applyResults();
            });
        }];
    }];
}

- (void)closeSessionAccessoryTapped:(UIButton *)sender {
    NSInteger tag = sender.tag;
    if (tag < 0 || (NSUInteger)tag >= self.activeSessions.count) return;
    FHSession *session = self.activeSessions[tag];
    __weak FHViewController *weakSelf = self;
    [FHActions confirmCloseSession:session from:self completion:^(BOOL ok) {
        FHViewController *s = weakSelf;
        if (ok && s) [s reloadAccount];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    FHClient *c = [FHClient shared];
    switch (section) {
        case FHSectionActions:
            return 1;
        case FHSectionAccount:
            if (!c.hasStoredAuth) return 3;
            return self.needsManual2FA ? 1 : 2;
        case FHSectionSession: {
            if (!c.hasStoredAuth || self.needsManual2FA) return 0;
            return (NSInteger)self.activeSessions.count
                 + (NSInteger)self.unreviewedSessions.count
                 + (self.sessionsError.length > 0 ? 1 : 0)
                 + 2;
        }
        case FHSectionLogout:
            return c.hasStoredAuth ? 1 : 0;
        default:
            return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHSectionAccount: return @"Аккаунт";
        case FHSectionSession: {
            FHClient *c = [FHClient shared];
            return (c.hasStoredAuth && !self.needsManual2FA) ? @"Сессии" : nil;
        }
        default: return nil;
    }
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section != FHSectionActions;
}

- (UIButton *)primaryActionButtonWithConfig:(UIButtonConfiguration *)cfg
                                      title:(NSString *)title
                                   subtitle:(NSString *)subtitle
                                 symbolName:(NSString *)symbolName
                                     action:(SEL)action {
    cfg.buttonSize = UIButtonConfigurationSizeLarge;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    cfg.title = title;
    cfg.subtitle = subtitle;
    cfg.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    cfg.image = [UIImage systemImageNamed:symbolName];
    cfg.imagePadding = 10;
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UITableViewCell *)actionsCellForTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"actions"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"actions"];
        cell.backgroundColor = [UIColor clearColor];
        cell.contentView.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UIButton *gameBtn = [self primaryActionButtonWithConfig:[UIButtonConfiguration filledButtonConfiguration]
                                                          title:@"Выбрать игру"
                                                       subtitle:@"Найти ПК с установленной игрой"
                                                     symbolName:@"gamecontroller.fill"
                                                         action:@selector(pickGameTapped)];
        UIButton *pcBtn = [self primaryActionButtonWithConfig:[UIButtonConfiguration tintedButtonConfiguration]
                                                        title:@"Выбрать компьютер"
                                                     subtitle:@"Найти ПК с нужными характеристиками"
                                                   symbolName:@"desktopcomputer"
                                                       action:@selector(pickPcTapped)];

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[gameBtn, pcBtn]];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 10;
        stack.distribution = UIStackViewDistributionFill;
        [cell.contentView addSubview:stack];

        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
        ]];
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    FHClient *c = [FHClient shared];
    if (ip.section == FHSectionActions) {
        return [self actionsCellForTableView:tableView];
    }

    if (ip.section == FHSectionAccount) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"acc"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"acc"];
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;

        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        if (!c.hasStoredAuth) {
            if (ip.row == 0) {
                cfg.text = @"Войти в FogHub";
                cfg.image = [UIImage systemImageNamed:@"person.crop.circle.badge.checkmark"];
            } else if (ip.row == 1) {
                cfg.text = @"Регистрация";
                cfg.image = [UIImage systemImageNamed:@"person.badge.plus"];
            } else {
                cfg.text = @"Восстановить пароль";
                cfg.image = [UIImage systemImageNamed:@"key"];
            }
            cfg.textProperties.color = self.view.tintColor;
            cfg.imageProperties.tintColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryNone;
        } else if (self.needsManual2FA) {
            cfg.text = @"Подтвердить код 2FA";
            cfg.secondaryText = @"Telegram/VK";
            cfg.image = [UIImage systemImageNamed:@"lock.shield"];
            cfg.textProperties.color = self.view.tintColor;
            cfg.imageProperties.tintColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (ip.row == 0) {
            FHUser *u = c.currentUser;
            cfg.text = u.login.length ? u.login : @"Профиль";
            cfg.secondaryText = u.regionName.length ? u.regionName : nil;
            cfg.image = [UIImage systemImageNamed:@"person.crop.circle"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cfg.text = @"Баланс";
            cfg.secondaryText = c.lastBalance ? [NSString stringWithFormat:@"%@ ₽", c.lastBalance] : @"…";
            cfg.image = [UIImage systemImageNamed:@"rublesign.circle"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        cell.contentConfiguration = cfg;
        return cell;
    }

    if (ip.section == FHSectionLogout) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"logout"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"logout"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        cfg.text = @"Выйти из аккаунта";
        cfg.textProperties.color = [UIColor systemRedColor];
        cfg.image = [UIImage systemImageNamed:@"rectangle.portrait.and.arrow.right"];
        cfg.imageProperties.tintColor = [UIColor systemRedColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }

    NSInteger activeCount = (NSInteger)self.activeSessions.count;
    NSInteger unrevCount = (NSInteger)self.unreviewedSessions.count;
    BOOL hasErr = self.sessionsError.length > 0;
    NSInteger errIndex = activeCount + unrevCount;
    NSInteger bookingsIndex = errIndex + (hasErr ? 1 : 0);

    if (ip.row < activeCount) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesActive"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesActive"];
        FHSession *s = self.activeSessions[ip.row];
        NSString *pc = FHSessionPcLabel(s);
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"play.circle.fill"];
        cfg.imageProperties.tintColor = [UIColor systemGreenColor];
        cfg.text = s.gameName.length ? [NSString stringWithFormat:@"%@ · %@", pc, s.gameName] : pc;
        cfg.textProperties.numberOfLines = 2;

        NSMutableArray<NSString *> *bits = [NSMutableArray array];
        [bits addObject:(s.statusText.length ? s.statusText : @"Активна")];
        if (s.dateStart.length) [bits addObject:[NSString stringWithFormat:@"с %@", s.dateStart]];
        NSString *income = FHSessionIncomeText(s);
        if (income.length) [bits addObject:income];
        cfg.secondaryText = [bits componentsJoinedByString:@" · "];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 2;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;

        UIButtonConfiguration *bcfg = [UIButtonConfiguration filledButtonConfiguration];
        bcfg.baseBackgroundColor = [UIColor systemRedColor];
        bcfg.title = @"Завершить";
        bcfg.buttonSize = UIButtonConfigurationSizeSmall;
        UIButton *btn = [UIButton buttonWithConfiguration:bcfg primaryAction:nil];
        [btn sizeToFit];
        btn.tag = ip.row;
        [btn addTarget:self action:@selector(closeSessionAccessoryTapped:) forControlEvents:UIControlEventTouchUpInside];
        cell.accessoryView = btn;
        return cell;
    }

    if (ip.row < errIndex) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesReview"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesReview"];
        FHSession *s = self.unreviewedSessions[ip.row - activeCount];
        NSString *pc = FHSessionPcLabel(s);
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"star.fill"];
        cfg.imageProperties.tintColor = [UIColor systemOrangeColor];
        cfg.text = [NSString stringWithFormat:@"Оценить: %@", pc];
        cfg.textProperties.numberOfLines = 2;

        NSMutableArray<NSString *> *bits = [NSMutableArray array];
        if (s.gameName.length) [bits addObject:s.gameName];
        if (s.dateStart.length) [bits addObject:s.dateStart];
        NSString *income = FHSessionIncomeText(s);
        if (income.length) [bits addObject:income];
        if (bits.count == 0) [bits addObject:[NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId]];
        cfg.secondaryText = [bits componentsJoinedByString:@" · "];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 2;
        cell.contentConfiguration = cfg;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (hasErr && ip.row == errIndex) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesErr"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesErr"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.text = @"Не удалось обновить сессии";
        cfg.textProperties.color = [UIColor systemRedColor];
        cfg.secondaryText = [NSString stringWithFormat:@"%@ · Нажмите, чтобы повторить", self.sessionsError];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 2;
        cell.contentConfiguration = cfg;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesNav"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesNav"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
    if (ip.row == bookingsIndex) {
        cfg.text = @"Мои брони…";
        cfg.image = [UIImage systemImageNamed:@"calendar.badge.clock"];
    } else {
        cfg.text = self.sessionsTotalCount >= 0
            ? [NSString stringWithFormat:@"История сессий (%ld)…", (long)self.sessionsTotalCount]
            : @"История сессий…";
        cfg.image = [UIImage systemImageNamed:@"clock.arrow.circlepath"];
    }
    cfg.textProperties.color = self.view.tintColor;
    cfg.imageProperties.tintColor = self.view.tintColor;
    cell.contentConfiguration = cfg;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHSectionActions) return;

    __weak FHViewController *weakSelf = self;
    FHClient *c = [FHClient shared];
    if (ip.section == FHSectionAccount) {
        if (!c.hasStoredAuth) {
            if (ip.row == 0) {
                [FHActions presentLoginFrom:self completion:^(BOOL ok) { if (ok) [weakSelf reloadAll]; }];
            } else if (ip.row == 1) {
                [FHActions presentRegistrationFrom:self completion:^(BOOL registered) { if (registered) [weakSelf reloadAll]; }];
            } else {
                [FHActions presentPasswordRestoreFrom:self initialLogin:nil completion:nil];
            }
        } else if (self.needsManual2FA) {
            [FHActions present2FAFrom:self token:(c.pendingTwoFactorToken ?: @"") expiresIn:300
                              message:c.pendingTwoFactorMessage completion:^(BOOL ok) {
                if (ok) [weakSelf reloadAll];
            }];
        } else if (ip.row == 0) {
            FHProfileViewController *prof = [FHProfileViewController new];
            prof.onUpdate = ^{ [weakSelf reloadAccount]; };
            [self.navigationController pushViewController:prof animated:YES];
        } else {
            FHBalanceViewController *bal = [FHBalanceViewController new];
            bal.onBalanceChange = ^{ [weakSelf reloadAccount]; };
            [self.navigationController pushViewController:bal animated:YES];
        }
        return;
    }

    if (ip.section == FHSectionLogout) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Выйти из аккаунта?"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Выйти" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHViewController *s = weakSelf;
            if (!s) return;
            s.accountRequestToken++;
            [[FHClient shared] logout];
            s.activeSessions = @[];
            s.unreviewedSessions = @[];
            s.sessionsTotalCount = -1;
            s.sessionsError = nil;
            s.needsManual2FA = NO;
            [s updateRightBarButtons];
            [s.tableView reloadData];
        }]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    if (ip.section == FHSectionSession) {
        NSInteger activeCount = (NSInteger)self.activeSessions.count;
        NSInteger unrevCount = (NSInteger)self.unreviewedSessions.count;
        BOOL hasErr = self.sessionsError.length > 0;
        NSInteger errIndex = activeCount + unrevCount;
        NSInteger bookingsIndex = errIndex + (hasErr ? 1 : 0);

        if (ip.row < activeCount) {
            FHSession *s = self.activeSessions[ip.row];
            NSString *pc = FHSessionPcLabel(s);
            NSString *sheetMsg = s.gameName.length
                ? [NSString stringWithFormat:@"%@ · сессия #%ld", s.gameName, (long)s.sessionId]
                : [NSString stringWithFormat:@"Активная сессия #%ld", (long)s.sessionId];
            UIAlertController *a = [UIAlertController alertControllerWithTitle:pc message:sheetMsg preferredStyle:UIAlertControllerStyleActionSheet];
            if (s.pcId > 0) {
                [a addAction:[UIAlertAction actionWithTitle:@"Открыть ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                    FHViewController *vc = weakSelf;
                    if (vc) [FHActions openPcInMoonlight:s.pcId from:vc completion:nil];
                }]];
            }
            [a addAction:[UIAlertAction actionWithTitle:@"Детали сессии…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                FHViewController *vc = weakSelf;
                if (!vc) return;
                FHSessionDetailViewController *detail = [[FHSessionDetailViewController alloc] initWithSession:s];
                detail.onChange = ^{ [weakSelf reloadAccount]; };
                [vc.navigationController pushViewController:detail animated:YES];
            }]];
            [a addAction:[UIAlertAction actionWithTitle:@"Завершить сессию…" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
                FHViewController *vc = weakSelf;
                if (!vc) return;
                [FHActions confirmCloseSession:s from:vc completion:^(BOOL ok) {
                    if (ok) [weakSelf reloadAccount];
                }];
            }]];
            [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
            a.popoverPresentationController.sourceView = cell ?: self.view;
            a.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
            [self presentViewController:a animated:YES completion:nil];
        } else if (ip.row < errIndex) {
            FHSession *s = self.unreviewedSessions[ip.row - activeCount];
            [FHActions askRateSession:s.sessionId title:FHSessionPcLabel(s) from:self completion:^(BOOL ok) {
                if (ok) [weakSelf reloadAccount];
            }];
        } else if (hasErr && ip.row == errIndex) {
            [self reloadAccount];
        } else if (ip.row == bookingsIndex) {
            FHMyBookingsViewController *bookingsVC = [FHMyBookingsViewController new];
            bookingsVC.onChange = ^{ [weakSelf reloadAccount]; };
            [self.navigationController pushViewController:bookingsVC animated:YES];
        } else {
            FHSessionsViewController *listVC = [FHSessionsViewController new];
            listVC.onChange = ^{ [weakSelf reloadAccount]; };
            [self.navigationController pushViewController:listVC animated:YES];
        }
    }
}

@end
