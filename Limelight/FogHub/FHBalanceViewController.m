//
//  FHBalanceViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

@import SafariServices;

#import "FHBalanceViewController.h"
#import "FHOperationsViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

typedef NS_ENUM(NSInteger, FHBalanceSection) {
    FHBalanceSectionSummary = 0,
    FHBalanceSectionPlans,
    FHBalanceSectionCount,
};

static NSString *FHReceiptEmailKeyForUser(NSInteger userId) {
    return userId > 0 ? [NSString stringWithFormat:@"FHReceiptEmail_%ld", (long)userId] : @"FHReceiptEmail_default";
}

static NSString * _Nullable FHLoadSavedReceiptEmail(NSInteger userId) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:FHReceiptEmailKeyForUser(userId)];
    return s.length > 0 ? s : nil;
}

static void FHSaveReceiptEmail(NSString * _Nullable email, NSInteger userId) {
    NSString *key = FHReceiptEmailKeyForUser(userId);
    if (email.length > 0) [[NSUserDefaults standardUserDefaults] setObject:email forKey:key];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
}

static NSString *FHPlanDisplayTitle(FHPlan *plan) {
    if (plan.name.length > 0) return plan.name;
    if (plan.title.length > 0) return plan.title;
    return [NSString stringWithFormat:@"Тариф #%ld", (long)plan.planId];
}

@interface FHBalanceViewController () <SFSafariViewControllerDelegate, FHGamepadNavigable>
@property (nonatomic, strong, nullable) FHUser *user;
@property (nonatomic, copy) NSArray<FHPlan *> *plans;
@property (nonatomic) BOOL loadingUser;
@property (nonatomic) BOOL loadingPlans;
@property (nonatomic) BOOL creatingPayment;
@property (nonatomic) BOOL awaitingPaymentReturn;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *plansError;
@end

@implementation FHBalanceViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:style])) {
        _plans = @[];
        self.title = @"Баланс";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Баланс";
    self.user = [FHClient shared].currentUser;
    [FHGamepadGlyphView configureBackGlyphForViewController:self];

    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                gamepadAction:FHGamepadActionRefresh
                                                                       target:self
                                                                     selector:@selector(refreshTriggered)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refresh;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTriggered) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationDidBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];

    [self loadAllForceRefresh:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

- (void)refreshTriggered {
    [self loadAllForceRefresh:YES];
}

- (void)loadAllForceRefresh:(BOOL)forceRefresh {
    FHClient *c = [FHClient shared];
    NSUInteger token = ++self.requestToken;
    self.loadingUser = YES;
    self.loadingPlans = YES;
    self.plansError = nil;
    if (self.plans.count == 0) {
        [self.tableView reloadData];
    }

    __weak FHBalanceViewController *weakSelf = self;
    [c fetchMeWithForceRefresh:forceRefresh completion:^(FHUser *user, NSError *err) {
        FHBalanceViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loadingUser = NO;
        if (user) {
            s.user = user;
        } else if (err && s.view.window && !s.plansError) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить баланс" from:s];
        }
        if (!s.loadingPlans) [s.refreshControl endRefreshing];
        [s.tableView reloadData];
    }];

    [c fetchPlansWithForceRefresh:forceRefresh completion:^(NSArray<FHPlan *> *plans, NSError *err) {
        FHBalanceViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loadingPlans = NO;
        if (err || !plans) {
            if (s.plans.count == 0) {
                s.plansError = err.localizedDescription ?: @"Не удалось загрузить тарифы";
            } else {
                s.plansError = nil;
                if (s.view.window) {
                    [FHActions showError:err.localizedDescription ?: @"Не удалось обновить тарифы" from:s];
                }
            }
        } else {
            s.plansError = nil;
            s.plans = plans;
        }
        if (!s.loadingUser) [s.refreshControl endRefreshing];
        [s.tableView reloadData];
    }];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (!self.awaitingPaymentReturn) return;
    [self refreshBalanceAfterPayment];
}

- (void)safariViewControllerDidFinish:(SFSafariViewController *)controller {
    [self handlePaymentReturnIfNeeded];
}

- (void)handlePaymentReturnIfNeeded {
    if (!self.awaitingPaymentReturn) return;
    self.awaitingPaymentReturn = NO;
    [self refreshBalanceAfterPayment];
}

- (void)refreshBalanceAfterPayment {
    __weak FHBalanceViewController *weakSelf = self;
    [[FHClient shared] fetchMeWithForceRefresh:YES completion:^(FHUser *user, NSError *error) {
        FHBalanceViewController *s = weakSelf;
        if (!s) return;
        if (user) {
            s.user = user;
        }
        [s.tableView reloadData];
        if (s.onBalanceChange) {
            s.onBalanceChange();
        }
    }];
}

- (void)confirmTopUpForPlan:(FHPlan *)plan {
    if (self.creatingPayment) return;

    NSString *planTitle = FHPlanDisplayTitle(plan);
    NSMutableString *msg = [NSMutableString stringWithFormat:@"Сумма: %ld ₽", (long)plan.priceRub];
    if (plan.bonusRub > 0) {
        [msg appendFormat:@"\nБонус: +%ld ₽", (long)plan.bonusRub];
    }
    if (plan.length > 0) {
        [msg appendFormat:@"\nСрок действия: %ld дн.", (long)plan.length];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:planTitle
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    NSString *savedEmail = FHLoadSavedReceiptEmail(self.user.userId);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeEmailAddress;
        tf.textContentType = UITextContentTypeEmailAddress;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.placeholder = @"Email для чека (для Юкассы)";
        if (savedEmail.length > 0) {
            tf.text = savedEmail;
        }
    }];

    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];

    __weak FHBalanceViewController *weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Перейти к оплате"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        FHBalanceViewController *s0 = weakSelf;
        if (!s0 || s0.creatingPayment) return;

        NSString *rawEmail = weakAlert.textFields.firstObject.text ?: @"";
        NSString *email = [rawEmail stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        FHSaveReceiptEmail(email.length > 0 ? email : nil, s0.user.userId);

        s0.creatingPayment = YES;
        [s0.tableView reloadData];

        [[FHClient shared] createPaymentForPlan:plan.planId
                                          email:(email.length > 0 ? email : nil)
                                     completion:^(FHPayResult *payResult, NSError *error) {
            FHBalanceViewController *s = weakSelf;
            if (!s) return;
            s.creatingPayment = NO;
            [s.tableView reloadData];

            if (error || !payResult) {
                [FHActions showError:error.localizedDescription ?: @"Не удалось создать платёж" from:s];
                return;
            }

            NSString *urlString = [payResult checkoutURLString];
            NSURL *url = urlString.length > 0 ? [NSURL URLWithString:urlString] : nil;
            NSString *scheme = url.scheme.lowercaseString;
            BOOL validScheme = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
            if (!url || !validScheme || url.host.length == 0) {
                [FHActions showError:@"Сервер вернул некорректную ссылку на оплату" from:s];
                return;
            }

            s.awaitingPaymentReturn = YES;
            SFSafariViewController *safari = [[SFSafariViewController alloc] initWithURL:url];
            safari.delegate = s;
            [s presentViewController:safari animated:YES completion:nil];
        }];
    }]];

    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)showsPointsRow {
    return self.user != nil && self.user.points > 0;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHBalanceSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == FHBalanceSectionSummary) {
        return [self showsPointsRow] ? 3 : 2;
    }
    return MAX((NSInteger)self.plans.count, 1);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHBalanceSectionSummary: return @"Баланс";
        case FHBalanceSectionPlans: return @"Пополнить баланс";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHBalanceSectionSummary) {
        if (ip.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"balance"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"balance"];
            NSString *bal = self.user ? [self.user formattedBalanceRub] : [FHClient shared].lastBalance;
            cell.textLabel.text = @"Текущий баланс";
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = bal.length > 0
                ? [NSString stringWithFormat:@"%@ ₽", bal]
                : (self.loadingUser ? @"Загрузка…" : @"-");
            cell.accessoryView = nil;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if ([self showsPointsRow] && ip.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"balance"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"balance"];
            cell.textLabel.text = @"Бонусные очки";
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)self.user.points];
            cell.accessoryView = nil;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"history"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"history"];
        cell.textLabel.text = @"История операций…";
        cell.textLabel.textColor = self.view.tintColor;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    if (self.plans.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"planState"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"planState"];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.plansError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.plansError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if (self.loadingPlans) {
            cell.textLabel.text = @"Загрузка тарифов…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = @"Тарифы пополнения недоступны";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    FHPlan *plan = self.plans[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"plan"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"plan"];
    cell.accessoryView = nil;
    cell.textLabel.text = FHPlanDisplayTitle(plan);
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 2;

    NSMutableString *detail = [NSMutableString stringWithFormat:@"%ld ₽", (long)plan.priceRub];
    if (plan.bonusRub > 0) {
        [detail appendFormat:@" · +%ld ₽ бонус", (long)plan.bonusRub];
    }
    if (plan.length > 0) {
        [detail appendFormat:@" · %ld дн.", (long)plan.length];
    }
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.accessoryType = self.creatingPayment ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = self.creatingPayment ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHBalanceSectionSummary) {
        NSInteger historyRow = [self showsPointsRow] ? 2 : 1;
        if (ip.row == historyRow) {
            FHOperationsViewController *ops = [FHOperationsViewController new];
            [self.navigationController pushViewController:ops animated:YES];
        }
        return;
    }

    if (self.plans.count == 0) {
        if (self.plansError.length > 0 && !self.loadingPlans) {
            [self refreshTriggered];
        }
        return;
    }

    if ((NSUInteger)ip.row >= self.plans.count) return;
    [self confirmTopUpForPlan:self.plans[ip.row]];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTriggered];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

@end
