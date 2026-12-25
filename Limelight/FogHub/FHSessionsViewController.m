//
//  FHSessionsViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHSessionsViewController.h"
#import "FHGamesViewController.h"
#import "FHPcViewController.h"
#import "FHPcListViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHAutoPair.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import "FHImageCache.h"

static const NSUInteger kFHMaxReviewLength = 2000;
static const NSInteger kFHSessionsPerPage = 24;

static NSString * _Nullable FHFormattedIncome(FHSession *s) {
    return [s formattedIncomeGamer];
}

static NSString *FHSessionDisplayTitle(FHSession *s) {
    if (s.pcName.length > 0) return s.pcName;
    if (s.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)s.pcId];
    return [NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId];
}

static NSString *FHStarsString(NSInteger rating) {
    NSInteger clamped = MAX(0, MIN(5, rating));
    NSMutableString *out = [NSMutableString stringWithCapacity:5];
    for (NSInteger i = 0; i < 5; i++) {
        [out appendString:(i < clamped ? @"★" : @"☆")];
    }
    return out;
}

static NSString *FHRatingDescription(NSInteger rating) {
    switch (rating) {
        case 1: return @"1 из 5: ужасно";
        case 2: return @"2 из 5: плохо";
        case 3: return @"3 из 5: так себе";
        case 4: return @"4 из 5: хорошо";
        case 5: return @"5 из 5: отлично";
        default: return @"Выберите оценку от 1 до 5";
    }
}

@interface FHSessionsViewController () <FHGamepadNavigable>
@property (nonatomic, strong) UISegmentedControl *statusControl;
@property (nonatomic, strong) UIStackView *headerStack;
@property (nonatomic, strong, nullable) NSNumber *filterPcId;
@property (nonatomic, copy, nullable) NSString *filterPcName;
@property (nonatomic, strong, nullable) NSNumber *filterGameId;
@property (nonatomic, copy, nullable) NSString *filterGameName;
@property (nonatomic, copy, nullable) NSString *filterDateStart;
@property (nonatomic, copy, nullable) NSString *filterDateEnd;
@property (nonatomic, strong) NSMutableArray<FHSession *> *sessions;
@property (nonatomic) NSInteger page;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@end

static NSString *FHSessionsFormatDateOffset(NSInteger daysOffset) {
    NSDate *d = [[NSCalendar currentCalendar] dateByAddingUnit:NSCalendarUnitDay value:daysOffset toDate:[NSDate date] options:0] ?: [NSDate date];
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
    df.dateFormat = @"dd.MM.yyyy";
    return [df stringFromDate:d];
}

@implementation FHSessionsViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:style])) {
        _sessions = [NSMutableArray array];
        _page = 1;
        _totalCount = -1;
        self.title = @"Сессии";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Сессии";
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemDone
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(close)];
    }
    [self updateBackGlyphBarItem];
    [self updateRightBarButtons];

    self.statusControl = [[UISegmentedControl alloc] initWithItems:@[@"Все", @"Активные", @"Завершённые"]];
    self.statusControl.selectedSegmentIndex = 0;
    [self.statusControl addTarget:self action:@selector(statusFilterChanged) forControlEvents:UIControlEventValueChanged];

    UIView *segHeader = [FHGamepadGlyphView segmentedHeaderWithControl:self.statusControl];
    self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[segHeader]];
    self.headerStack.axis = UILayoutConstraintAxisVertical;
    self.headerStack.layoutMargins = UIEdgeInsetsMake(8, 16, 4, 16);
    self.headerStack.layoutMarginsRelativeArrangement = YES;
    self.headerStack.frame = CGRectMake(0, 0, MAX(self.view.bounds.size.width, 320.0), 48);
    self.tableView.tableHeaderView = self.headerStack;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTriggered) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(authStateChanged)
                                                 name:FHAuthStateDidChangeNotification
                                               object:nil];

    [self loadReset:YES forceRefresh:NO];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)authStateChanged {
    [self.sessions removeAllObjects];
    self.totalCount = -1;
    self.hasMore = NO;
    [self loadReset:YES forceRefresh:YES];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateBackGlyphBarItem];
}

- (void)updateBackGlyphBarItem {
    if (self.navigationController && self.navigationController.viewControllers.firstObject != self) {
        if ([FHGamepadService shared].isConnected) {
            self.navigationItem.leftItemsSupplementBackButton = YES;
            if (!self.navigationItem.leftBarButtonItem) {
                self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView backGlyphBarButtonItemWithTarget:nil selector:nil];
            }
        } else {
            self.navigationItem.leftBarButtonItem = nil;
        }
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.headerStack) {
        CGFloat w = self.tableView.bounds.size.width;
        if (w > 0) {
            CGSize fit = [self.headerStack systemLayoutSizeFittingSize:CGSizeMake(w, UILayoutFittingCompressedSize.height)
                                         withHorizontalFittingPriority:UILayoutPriorityRequired
                                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
            if (fabs(self.headerStack.frame.size.height - fit.height) > 1.0 || fabs(self.headerStack.frame.size.width - w) > 1.0) {
                CGRect f = self.headerStack.frame;
                f.size = CGSizeMake(w, fit.height);
                self.headerStack.frame = f;
                self.tableView.tableHeaderView = self.headerStack;
            }
        }
    }
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)hasActiveFilters {
    return (self.filterPcId != nil)
        || (self.filterGameId != nil)
        || (self.filterDateStart.length > 0)
        || (self.filterDateEnd.length > 0);
}

- (void)updateRightBarButtons {
    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                gamepadAction:FHGamepadActionRefresh
                                                                       target:self
                                                                     selector:@selector(refreshTriggered)];
    refresh.accessibilityLabel = @"Обновить";
    NSString *filterIcon = [self hasActiveFilters]
        ? @"line.3.horizontal.decrease.circle.fill"
        : @"line.3.horizontal.decrease.circle";
    UIBarButtonItem *filterItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:filterIcon]
                                                                   style:UIBarButtonItemStylePlain
                                                                  target:self
                                                                  action:@selector(filtersTapped:)];
    filterItem.accessibilityLabel = @"Фильтры";
    self.navigationItem.rightBarButtonItems = @[refresh, filterItem];
}

- (void)filtersTapped:(UIBarButtonItem *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Фильтры сессий"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHSessionsViewController *weakSelf = self;
    NSString *gameTitle = self.filterGameId
        ? [NSString stringWithFormat:@"Игра: %@ (изменить)", self.filterGameName.length ? self.filterGameName : [NSString stringWithFormat:@"#%@", self.filterGameId]]
        : @"Выбрать игру…";
    [sheet addAction:[UIAlertAction fh_actionWithTitle:gameTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        FHGamesViewController *g = [[FHGamesViewController alloc] initForSearch];
        g.onPick = ^(FHGame *game) {
            FHSessionsViewController *s2 = weakSelf;
            if (!s2 || !game) return;
            s2.filterGameId = @(game.gameId);
            s2.filterGameName = game.name;
            [s2 updateRightBarButtons];
            [s2 statusFilterChanged];
        };
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:g];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [s presentViewController:nav animated:YES completion:nil];
    }]];

    NSString *pcTitle = self.filterPcId
        ? [NSString stringWithFormat:@"ПК: %@ (изменить)", self.filterPcName.length ? self.filterPcName : [NSString stringWithFormat:@"#%@", self.filterPcId]]
        : @"Фильтр по ID ПК…";
    [sheet addAction:[UIAlertAction fh_actionWithTitle:pcTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf promptPcFilter];
    }]];

    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Период дат…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf promptDateRangeFromSender:sender];
    }]];

    if ([self hasActiveFilters]) {
        [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сбросить все фильтры" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FHSessionsViewController *s = weakSelf; if (!s) return;
            s.filterPcId = nil;
            s.filterPcName = nil;
            s.filterGameId = nil;
            s.filterGameName = nil;
            s.filterDateStart = nil;
            s.filterDateEnd = nil;
            [s updateRightBarButtons];
            [s statusFilterChanged];
        }]];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptPcFilter {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Фильтр по ПК"
                                                                   message:@"Введите числовой ID компьютера или оставьте пустым, чтобы сбросить."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Например, 123";
        tf.text = self.filterPcId ? [self.filterPcId stringValue] : @"";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak FHSessionsViewController *weakSelf = self;
    __weak UIAlertController *wa = alert;
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Применить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        NSString *raw = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSInteger parsed = [raw integerValue];
        if (parsed > 0) {
            s.filterPcId = @(parsed);
            s.filterPcName = nil;
            for (FHSession *ses in s.sessions) {
                if (ses.pcId == parsed && ses.pcName.length > 0) {
                    s.filterPcName = ses.pcName;
                    break;
                }
            }
        } else {
            s.filterPcId = nil;
            s.filterPcName = nil;
        }
        [s updateRightBarButtons];
        [s statusFilterChanged];
    }]];
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)promptDateRangeFromSender:(UIBarButtonItem *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Период дат (МСК)"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHSessionsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сегодня" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        NSString *today = FHSessionsFormatDateOffset(0);
        s.filterDateStart = today;
        s.filterDateEnd = today;
        [s updateRightBarButtons];
        [s statusFilterChanged];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Последние 7 дней" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        s.filterDateStart = FHSessionsFormatDateOffset(-6);
        s.filterDateEnd = FHSessionsFormatDateOffset(0);
        [s updateRightBarButtons];
        [s statusFilterChanged];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Последние 30 дней" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        s.filterDateStart = FHSessionsFormatDateOffset(-29);
        s.filterDateEnd = FHSessionsFormatDateOffset(0);
        [s updateRightBarButtons];
        [s statusFilterChanged];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Указать вручную (ДД.ММ.ГГГГ)…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf promptCustomDateRange];
    }]];
    if (self.filterDateStart.length > 0 || self.filterDateEnd.length > 0) {
        [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сбросить даты" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FHSessionsViewController *s = weakSelf; if (!s) return;
            s.filterDateStart = nil;
            s.filterDateEnd = nil;
            [s updateRightBarButtons];
            [s statusFilterChanged];
        }]];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptCustomDateRange {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Период дат"
                                                                   message:@"Формат ДД.ММ.ГГГГ. Любое поле можно оставить пустым."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"С даты (date_start)";
        tf.text = self.filterDateStart ?: @"";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"По дату (date_end)";
        tf.text = self.filterDateEnd ?: @"";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak FHSessionsViewController *weakSelf = self;
    __weak UIAlertController *wa = alert;
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Применить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHSessionsViewController *s = weakSelf; if (!s) return;
        NSString *dsRaw = wa.textFields.firstObject.text ?: @"";
        NSString *deRaw = (wa.textFields.count > 1) ? (wa.textFields[1].text ?: @"") : @"";
        NSString *ds = [dsRaw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *de = [deRaw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        s.filterDateStart = ds.length > 0 ? ds : nil;
        s.filterDateEnd = de.length > 0 ? de : nil;
        [s updateRightBarButtons];
        [s statusFilterChanged];
    }]];
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (nullable NSNumber *)selectedStatusFilter {
    switch (self.statusControl.selectedSegmentIndex) {
        case 1: return @1;
        case 2: return @2;
        default: return nil;
    }
}

- (void)statusFilterChanged {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    [self.sessions removeAllObjects];
    self.totalCount = -1;
    self.hasMore = NO;
    self.page = 1;
    [self loadReset:YES forceRefresh:NO];
}

- (void)refreshTriggered {
    [self loadReset:YES forceRefresh:YES];
}

- (void)loadReset:(BOOL)reset forceRefresh:(BOOL)forceRefresh {
    if (!reset && self.loading) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    if (reset && self.sessions.count == 0) {
        self.loadError = nil;
        [self.tableView reloadData];
    }

    __weak FHSessionsViewController *weakSelf = self;
    [[FHClient shared] fetchSessionsWithStatus:[self selectedStatusFilter]
                                          pcId:self.filterPcId
                                        gameId:self.filterGameId
                                     dateStart:self.filterDateStart
                                       dateEnd:self.filterDateEnd
                                          page:targetPage
                                       perPage:kFHSessionsPerPage
                                  expandReview:YES
                                  forceRefresh:forceRefresh
                                    completion:^(FHSessionListPage *pageResult, NSError *error) {
        FHSessionsViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (error || !pageResult) {
            NSString *msg = error.localizedDescription ?: @"Не удалось загрузить сессии";
            if (s.sessions.count == 0) {
                s.loadError = msg;
                [s.tableView reloadData];
            } else {
                s.loadError = nil;
                [s.tableView reloadData];
                if (s.view.window) [FHActions showError:msg from:s];
            }
            return;
        }
        s.loadError = nil;
        s.page = targetPage;
        if (reset) [s.sessions removeAllObjects];
        [s.sessions addObjectsFromArray:pageResult.items];
        s.totalCount = pageResult.totalCount;
        s.hasMore = pageResult.hasMore;
        [s.tableView reloadData];
        if (reset) [s.tableView fh_animateStaggeredReveal];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.sessions.count == 0) {
        if (self.loading && self.loadError.length == 0) return 5;
        return 1;
    }
    return (NSInteger)self.sessions.count + (self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *base = (self.totalCount >= 0)
        ? [NSString stringWithFormat:@"Сессии (%ld)", (long)self.totalCount]
        : @"Сессии";
    [parts addObject:base];
    if (self.filterPcId) {
        [parts addObject:(self.filterPcName.length ? self.filterPcName : [NSString stringWithFormat:@"ПК #%@", self.filterPcId])];
    }
    if (self.filterGameId) {
        [parts addObject:(self.filterGameName.length ? self.filterGameName : [NSString stringWithFormat:@"Игра #%@", self.filterGameId])];
    }
    if (self.filterDateStart.length && self.filterDateEnd.length) {
        [parts addObject:[NSString stringWithFormat:@"%@..%@", self.filterDateStart, self.filterDateEnd]];
    } else if (self.filterDateStart.length) {
        [parts addObject:[NSString stringWithFormat:@"с %@", self.filterDateStart]];
    } else if (self.filterDateEnd.length) {
        [parts addObject:[NSString stringWithFormat:@"по %@", self.filterDateEnd]];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.sessions.count == 0) {
        if (self.loading && self.loadError.length == 0) {
            return [FHSkeletonTableCell dequeueInTableView:tableView style:FHSkeletonStyleSessionRow];
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            NSInteger idx = self.statusControl.selectedSegmentIndex;
            cell.textLabel.text = idx == 1 ? @"Активных сессий нет" : (idx == 2 ? @"Завершённых сессий нет" : @"Сессий пока нет");
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    if ((NSUInteger)ip.row >= self.sessions.count) {
        UITableViewCell *more = [tableView dequeueReusableCellWithIdentifier:@"more"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        more.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        more.textLabel.textColor = self.view.tintColor;
        more.accessoryType = UITableViewCellAccessoryNone;
        more.selectionStyle = UITableViewCellSelectionStyleDefault;
        return more;
    }

    FHSession *s = self.sessions[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"session"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"session"];
    NSString *pcTitle = FHSessionDisplayTitle(s);
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    UIImageSymbolConfiguration *dotCfg = [UIImageSymbolConfiguration configurationWithPointSize:9.0 weight:UIFontWeightRegular];
    cfg.image = [UIImage systemImageNamed:@"circle.fill" withConfiguration:dotCfg];
    cfg.imageProperties.tintColor = s.active ? [UIColor systemGreenColor] : [UIColor tertiaryLabelColor];
    cfg.text = s.gameName.length
        ? [NSString stringWithFormat:@"%@ · %@", pcTitle, s.gameName]
        : pcTitle;
    cfg.textProperties.color = [UIColor labelColor];
    cfg.textProperties.numberOfLines = 2;

    NSMutableArray<NSString *> *bits = [NSMutableArray array];
    NSString *statusText = s.statusText.length ? s.statusText : (s.active ? @"Активна" : @"Завершена");
    [bits addObject:statusText];
    if (s.dateStart.length) [bits addObject:s.dateStart];
    NSString *income = FHFormattedIncome(s);
    if (income.length) [bits addObject:income];

    NSString *reviewText = nil;
    if (s.hasReview || (s.review != nil && s.review.rating > 0)) {
        if (s.review.rating > 0) {
            reviewText = [NSString stringWithFormat:@"Отзыв оставлен (★ %ld)", (long)s.review.rating];
        } else {
            reviewText = @"Отзыв оставлен";
        }
    } else if (!s.active) {
        reviewText = @"Без отзыва";
    }

    cfg.secondaryText = reviewText.length
        ? [NSString stringWithFormat:@"%@\n%@", [bits componentsJoinedByString:@" · "], reviewText]
        : [bits componentsJoinedByString:@" · "];
    cfg.secondaryTextProperties.numberOfLines = 0;
    cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if (!self.hasMore || self.loading || self.sessions.count == 0) return;
    if (ip.row >= MAX(0, (NSInteger)self.sessions.count - 4)) {
        [self loadReset:NO forceRefresh:NO];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.sessions.count == 0) {
        if (self.loadError.length > 0 && !self.loading) {
            [self loadReset:YES forceRefresh:YES];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.sessions.count) {
        [self loadReset:NO forceRefresh:NO];
        [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    FHSession *ses = self.sessions[ip.row];
    FHSessionDetailViewController *detail = [[FHSessionDetailViewController alloc] initWithSession:ses];
    __weak FHSessionsViewController *weakSelf = self;
    detail.onChange = ^{
        FHSessionsViewController *s = weakSelf;
        if (!s) return;
        [s loadReset:YES forceRefresh:YES];
        if (s.onChange) s.onChange();
    };
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)openPcCardForId:(NSInteger)pcId {
    if (pcId <= 0) return;
    __weak FHSessionsViewController *weakSelf = self;
    [[FHClient shared] fetchPcView:pcId expandGames:YES completion:^(FHPc *pc, NSError *err) {
        FHSessionsViewController *s = weakSelf;
        if (!s) return;
        if (err || !pc) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку ПК" from:s];
            return;
        }
        FHPcViewController *pcVC = [[FHPcViewController alloc] initWithPc:pc];
        pcVC.onChange = ^{
            FHSessionsViewController *s2 = weakSelf;
            if (!s2) return;
            [s2 loadReset:YES forceRefresh:YES];
            if (s2.onChange) s2.onChange();
        };
        [s.navigationController pushViewController:pcVC animated:YES];
    }];
}

- (void)openGameCardForId:(NSInteger)gameId {
    if (gameId <= 0) return;
    __weak FHSessionsViewController *weakSelf = self;
    [[FHClient shared] fetchGameView:gameId completion:^(FHGame *game, NSError *err) {
        FHSessionsViewController *s = weakSelf;
        if (!s) return;
        if (err || !game) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку игры" from:s];
            return;
        }
        FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:game];
        detail.pickButtonTitle = @"Найти ПК с этой игрой";
        detail.onPick = ^(FHGame *picked) {
            FHSessionsViewController *s2 = weakSelf;
            if (!s2 || !picked) return;
            FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:picked];
            listVC.onSessionOrBalanceChange = ^{
                FHSessionsViewController *s3 = weakSelf;
                if (!s3) return;
                [s3 loadReset:YES forceRefresh:YES];
                if (s3.onChange) s3.onChange();
            };
            [s2.navigationController pushViewController:listVC animated:YES];
        };
        [s.navigationController pushViewController:detail animated:YES];
    }];
}

- (nullable UIContextMenuConfiguration *)tableView:(UITableView *)tableView
         contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                             point:(CGPoint)point {
    if (self.sessions.count == 0 || (NSUInteger)indexPath.row >= self.sessions.count) return nil;
    FHSession *ses = self.sessions[indexPath.row];
    BOOL canPc = (ses.pcId > 0);
    BOOL canGame = (ses.gameId && ses.gameId.integerValue > 0);
    if (!canPc && !canGame) return nil;
    __weak FHSessionsViewController *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        if (canPc && !ses.active) {
            NSInteger pcId = ses.pcId;
            NSNumber *gid = (ses.gameId && ses.gameId.integerValue > 0) ? ses.gameId : nil;
            NSString *pcTitle = FHSessionDisplayTitle(ses);
            [actions addObject:[UIAction actionWithTitle:@"Запустить этот ПК снова"
                                                   image:[UIImage systemImageNamed:@"play.fill"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                FHSessionsViewController *s = weakSelf;
                if (!s) return;
                [FHAutoPair confirmAndRunForPcId:pcId name:pcTitle gameId:gid priceKopecks:0 from:(s.navigationController ?: s) completion:^(BOOL booked) {
                    if (booked) {
                        [s loadReset:YES forceRefresh:YES];
                        if (s.onChange) s.onChange();
                    }
                }];
            }]];
        }
        if (canPc) {
            NSInteger pcId = ses.pcId;
            [actions addObject:[UIAction actionWithTitle:@"Карточка компьютера"
                                                   image:[UIImage systemImageNamed:@"desktopcomputer"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [weakSelf openPcCardForId:pcId];
            }]];
        }
        if (canGame) {
            NSInteger gameId = ses.gameId.integerValue;
            [actions addObject:[UIAction actionWithTitle:@"Карточка игры"
                                                   image:[UIImage systemImageNamed:@"gamecontroller"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [weakSelf openGameCardForId:gameId];
            }]];
        }
        return [UIMenu menuWithTitle:@"" children:actions];
    }];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTriggered];
        return YES;
    }
    if (action == FHGamepadActionPrevTab || action == FHGamepadActionNextTab) {
        NSInteger count = self.statusControl.numberOfSegments;
        if (count > 0) {
            NSInteger idx = self.statusControl.selectedSegmentIndex;
            NSInteger next = (action == FHGamepadActionPrevTab)
                ? ((idx + count - 1) % count)
                : ((idx + 1) % count);
            if (next != idx) {
                self.statusControl.selectedSegmentIndex = next;
                [self statusFilterChanged];
            }
        }
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [self updateBackGlyphBarItem];
    [self.view setNeedsLayout];
}

@end

typedef NS_ENUM(NSInteger, FHSessionDetailSection) {
    FHSessionDetailSectionInfo = 0,
    FHSessionDetailSectionReview,
    FHSessionDetailSectionActions,
    FHSessionDetailSectionCount,
};

typedef NS_ENUM(NSInteger, FHSessionDetailAction) {
    FHSessionDetailActionOpenMoonlight = 1,
    FHSessionDetailActionOpenMicrophone = 2,
    FHSessionDetailActionCloseSession = 3,
    FHSessionDetailActionReview = 4,
    FHSessionDetailActionOpenPcCard = 5,
    FHSessionDetailActionOpenGameCard = 6,
    FHSessionDetailActionPlayAgain = 7,
};

@interface FHReviewViewController ()
@property (nonatomic, strong, nullable) FHReview *initialReview;
@end

@interface FHSessionDetailViewController () <FHGamepadNavigable>
@property (nonatomic, strong) FHSession *session;
@property (nonatomic, strong, nullable) FHReview *review;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *infoRows;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *reviewRows;
@property (nonatomic, strong) NSArray<NSNumber *> *actionKinds;
@property (nonatomic) BOOL loadingView;
@property (nonatomic) BOOL loadingReview;
@property (nonatomic) BOOL resolvingAddress;
@property (nonatomic) BOOL loadingEntity;
@property (nonatomic) NSUInteger refreshToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic, copy, nullable) NSString *reviewError;
@property (nonatomic, copy, nullable) NSString *microphoneURL;
@end

@implementation FHSessionDetailViewController

- (instancetype)initWithSession:(FHSession *)session {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _session = session;
        _review = session.review;
        _microphoneURL = [[FHClient shared] cachedMicrophoneURLForSession:session.sessionId]
            ?: [[FHClient shared] cachedMicrophoneURLForPc:session.pcId];
        self.title = [NSString stringWithFormat:@"Сессия #%ld", (long)session.sessionId];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    [self updateBackGlyphBarItem];
    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                gamepadAction:FHGamepadActionRefresh
                                                                       target:self
                                                                     selector:@selector(refresh)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refresh;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];

    [self rebuild];
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateBackGlyphBarItem];
}

- (void)updateBackGlyphBarItem {
    if (self.navigationController && self.navigationController.viewControllers.firstObject != self) {
        if ([FHGamepadService shared].isConnected) {
            self.navigationItem.leftItemsSupplementBackButton = YES;
            if (!self.navigationItem.leftBarButtonItem) {
                self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView backGlyphBarButtonItemWithTarget:nil selector:nil];
            }
        } else {
            self.navigationItem.leftBarButtonItem = nil;
        }
    }
}

- (void)openPcCard {
    if (self.loadingEntity || self.session.pcId <= 0) return;
    self.loadingEntity = YES;
    __weak FHSessionDetailViewController *weakSelf = self;
    [[FHClient shared] fetchPcView:self.session.pcId expandGames:YES completion:^(FHPc *pc, NSError *err) {
        FHSessionDetailViewController *s = weakSelf;
        if (!s) return;
        s.loadingEntity = NO;
        if (err || !pc) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку ПК" from:s];
            return;
        }
        FHPcViewController *pcVC = [[FHPcViewController alloc] initWithPc:pc];
        pcVC.onChange = ^{
            FHSessionDetailViewController *s2 = weakSelf;
            if (!s2) return;
            [s2 refresh];
            if (s2.onChange) s2.onChange();
        };
        [s.navigationController pushViewController:pcVC animated:YES];
    }];
}

- (void)openGameCard {
    if (self.loadingEntity || !self.session.gameId || self.session.gameId.integerValue <= 0) return;
    self.loadingEntity = YES;
    __weak FHSessionDetailViewController *weakSelf = self;
    [[FHClient shared] fetchGameView:self.session.gameId.integerValue completion:^(FHGame *game, NSError *err) {
        FHSessionDetailViewController *s = weakSelf;
        if (!s) return;
        s.loadingEntity = NO;
        if (err || !game) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку игры" from:s];
            return;
        }
        FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:game];
        detail.pickButtonTitle = @"Найти ПК с этой игрой";
        detail.onPick = ^(FHGame *picked) {
            FHSessionDetailViewController *s2 = weakSelf;
            if (!s2 || !picked) return;
            FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:picked];
            listVC.onSessionOrBalanceChange = ^{
                FHSessionDetailViewController *s3 = weakSelf;
                if (!s3) return;
                [s3 refresh];
                if (s3.onChange) s3.onChange();
            };
            [s2.navigationController pushViewController:listVC animated:YES];
        };
        [s.navigationController pushViewController:detail animated:YES];
    }];
}

- (void)refresh {
    NSUInteger token = ++self.refreshToken;
    self.loadingView = YES;
    self.loadingReview = NO;
    self.loadError = nil;
    self.reviewError = nil;
    [self rebuild];

    __weak FHSessionDetailViewController *weakSelf = self;
    [[FHClient shared] fetchSessionView:self.session.sessionId expandReview:YES
                             completion:^(FHSession *updated, NSError *err) {
        FHSessionDetailViewController *s = weakSelf;
        if (!s || s.refreshToken != token) return;
        s.loadingView = NO;
        if (updated) {
            s.session = updated;
            s.title = [NSString stringWithFormat:@"Сессия #%ld", (long)updated.sessionId];
            if (updated.review) s.review = updated.review;
            s.loadError = nil;
        } else if (err) {
            s.loadError = err.localizedDescription ?: @"Не удалось загрузить детали сессии";
        }

        if (s.session.active && s.session.pcId > 0) {
            [[FHClient shared] fetchPlaySuccessForPc:s.session.pcId withResume:NO completion:^(FHPlaySuccess *ps, NSInteger st, NSError *psErr) {
                FHSessionDetailViewController *sMic = weakSelf;
                if (!sMic || sMic.refreshToken != token) return;
                if (ps && [FHActions isValidMicrophoneURLString:ps.urlMicrophone]) {
                    sMic.microphoneURL = ps.urlMicrophone;
                    [sMic rebuild];
                }
            }];
        } else {
            s.microphoneURL = nil;
        }

        if (!err && (s.session.hasReview || s.review != nil)) {
            s.loadingReview = YES;
            [s rebuild];
            [[FHClient shared] fetchReviewForSession:s.session.sessionId completion:^(FHReview *rev, NSError *revErr) {
                FHSessionDetailViewController *s2 = weakSelf;
                if (!s2 || s2.refreshToken != token) return;
                s2.loadingReview = NO;
                [s2.refreshControl endRefreshing];
                if (rev) {
                    s2.review = rev;
                    s2.session.review = rev;
                    if (rev.rating > 0) s2.session.hasReview = YES;
                    s2.reviewError = nil;
                } else if (revErr) {
                    s2.reviewError = revErr.localizedDescription ?: @"Не удалось загрузить отзыв";
                }
                [s2 rebuild];
            }];
            return;
        }

        [s.refreshControl endRefreshing];
        [s rebuild];
    }];
}

- (void)rebuild {
    FHSession *ses = self.session;
    FHReview *rev = self.review ?: ses.review;

    NSMutableArray<NSArray<NSString *> *> *info = [NSMutableArray array];
    [info addObject:@[@"ID сессии", [NSString stringWithFormat:@"%ld", (long)ses.sessionId]]];
    NSString *pcText = ses.pcName.length
        ? (ses.pcId > 0 ? [NSString stringWithFormat:@"%@ (#%ld)", ses.pcName, (long)ses.pcId] : ses.pcName)
        : (ses.pcId > 0 ? [NSString stringWithFormat:@"ПК #%ld", (long)ses.pcId] : @"-");
    [info addObject:@[@"Компьютер", pcText]];
    NSString *gameText = ses.gameName.length
        ? ses.gameName
        : (ses.gameId && ses.gameId.integerValue > 0 ? [NSString stringWithFormat:@"Игра #%@", ses.gameId] : @"-");
    [info addObject:@[@"Игра", gameText]];
    NSString *statusLabel = ses.statusText.length ? ses.statusText : (ses.active ? @"Активна" : @"Завершена");
    [info addObject:@[@"Статус", statusLabel]];
    [info addObject:@[@"Начало", ses.dateStart.length ? ses.dateStart : @"-"]];
    [info addObject:@[@"Окончание", ses.dateEnd.length ? ses.dateEnd : (ses.active ? @"идёт сейчас" : @"-")]];
    [info addObject:@[@"Длительность", ses.duration ? [NSString stringWithFormat:@"%ld", (long)ses.duration.integerValue] : @"-"]];
    [info addObject:@[@"Стоимость", FHFormattedIncome(ses) ?: @"-"]];
    [info addObject:@[@"Бонусные минуты", ses.useBonus ? @"списание включено" : @"нет"]];
    [info addObject:@[@"Режим", ses.insecure ? @"insecure" : @"обычный"]];
    self.infoRows = info;

    NSMutableArray<NSDictionary<NSString *, id> *> *revRows = [NSMutableArray array];
    BOOL hasReview = ses.hasReview || (rev != nil && (rev.rating > 0 || rev.message.length > 0 || rev.answer.length > 0));
    [revRows addObject:@{@"title": @"Статус отзыва", @"value": hasReview ? @"Отзыв оставлен" : @"Отзыв не оставлен", @"multiline": @NO}];
    if (rev && rev.rating > 0) {
        [revRows addObject:@{
            @"title": @"Оценка",
            @"value": [NSString stringWithFormat:@"%@ (%ld из 5)", FHStarsString(rev.rating), (long)rev.rating],
            @"multiline": @NO,
        }];
    }
    if (rev && rev.message.length > 0) {
        [revRows addObject:@{@"title": @"Текст отзыва", @"value": rev.message, @"multiline": @YES}];
    }
    if (rev && rev.answer.length > 0) {
        [revRows addObject:@{@"title": @"Ответ мерчанта", @"value": rev.answer, @"multiline": @YES}];
    }
    if (rev && rev.dateStart.length > 0) {
        [revRows addObject:@{@"title": @"Дата отзыва", @"value": rev.dateStart, @"multiline": @NO}];
    }
    if (self.loadingReview && !rev) {
        [revRows addObject:@{@"title": @"Загрузка", @"value": @"Получаю отзыв…", @"multiline": @NO}];
    } else if (self.reviewError.length > 0 && !rev) {
        [revRows addObject:@{@"title": @"Ошибка", @"value": self.reviewError, @"multiline": @YES}];
    }
    self.reviewRows = revRows;

    NSMutableArray<NSNumber *> *actions = [NSMutableArray array];
    if (!ses.active && ses.pcId > 0) [actions addObject:@(FHSessionDetailActionPlayAgain)];
    if (ses.pcId > 0) [actions addObject:@(FHSessionDetailActionOpenPcCard)];
    if (ses.gameId && ses.gameId.integerValue > 0) [actions addObject:@(FHSessionDetailActionOpenGameCard)];
    if (ses.active) {
        if (ses.pcId > 0) [actions addObject:@(FHSessionDetailActionOpenMoonlight)];
        if ([FHActions isValidMicrophoneURLString:self.microphoneURL]) {
            [actions addObject:@(FHSessionDetailActionOpenMicrophone)];
        }
        [actions addObject:@(FHSessionDetailActionCloseSession)];
    }
    if (!ses.active || hasReview) {
        [actions addObject:@(FHSessionDetailActionReview)];
    }
    self.actionKinds = actions;

    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHSessionDetailSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHSessionDetailSectionInfo: return (NSInteger)self.infoRows.count;
        case FHSessionDetailSectionReview: return (NSInteger)self.reviewRows.count;
        case FHSessionDetailSectionActions: return (NSInteger)self.actionKinds.count;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHSessionDetailSectionInfo: return @"Параметры сессии";
        case FHSessionDetailSectionReview: return @"Отзыв";
        case FHSessionDetailSectionActions: return self.actionKinds.count > 0 ? @"Действия" : nil;
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == FHSessionDetailSectionInfo) {
        if (self.loadError.length > 0) {
            return [NSString stringWithFormat:@"Ошибка обновления: %@", self.loadError];
        }
        if (self.loadingView) {
            return @"Обновление данных сессии…";
        }
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHSessionDetailSectionInfo) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
        cell.textLabel.text = self.infoRows[ip.row][0];
        cell.detailTextLabel.text = self.infoRows[ip.row][1];
        cell.detailTextLabel.numberOfLines = 2;
        BOOL canTapPc = (ip.row == 1 && self.session.pcId > 0);
        BOOL canTapGame = (ip.row == 2 && self.session.gameId && self.session.gameId.integerValue > 0);
        if (canTapPc || canTapGame) {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.detailTextLabel.textColor = self.view.tintColor;
        } else {
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        return cell;
    }

    if (ip.section == FHSessionDetailSectionReview) {
        NSDictionary<NSString *, id> *row = self.reviewRows[ip.row];
        BOOL multiline = [row[@"multiline"] boolValue];
        if (multiline) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"revMulti"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"revMulti"];
            cell.textLabel.text = row[@"title"];
            cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.detailTextLabel.text = row[@"value"];
            cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            cell.detailTextLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.numberOfLines = 0;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"revVal"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"revVal"];
        cell.textLabel.text = row[@"title"];
        cell.detailTextLabel.text = row[@"value"];
        cell.detailTextLabel.numberOfLines = 2;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"act"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"act"];
    FHSessionDetailAction act = (FHSessionDetailAction)self.actionKinds[ip.row].integerValue;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryNone;
    switch (act) {
        case FHSessionDetailActionPlayAgain:
            cell.textLabel.text = @"Запустить этот ПК снова";
            cell.textLabel.textColor = [UIColor systemGreenColor];
            break;
        case FHSessionDetailActionOpenPcCard:
            cell.textLabel.text = @"Карточка компьютера";
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        case FHSessionDetailActionOpenGameCard:
            cell.textLabel.text = @"Карточка игры";
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        case FHSessionDetailActionOpenMoonlight:
            cell.textLabel.text = self.resolvingAddress ? @"Поиск адреса ПК…" : @"Подключиться к ПК";
            cell.textLabel.textColor = self.resolvingAddress ? [UIColor secondaryLabelColor] : self.view.tintColor;
            break;
        case FHSessionDetailActionOpenMicrophone:
            cell.textLabel.text = @"Подключить микрофон";
            cell.textLabel.textColor = self.view.tintColor;
            break;
        case FHSessionDetailActionCloseSession:
            cell.textLabel.text = @"Завершить сессию…";
            cell.textLabel.textColor = [UIColor systemRedColor];
            break;
        case FHSessionDetailActionReview: {
            FHReview *rev = self.review ?: self.session.review;
            BOOL hasRev = self.session.hasReview || (rev != nil && (rev.rating > 0 || rev.message.length > 0));
            cell.textLabel.text = hasRev ? @"Изменить отзыв…" : @"Оставить отзыв…";
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        default:
            break;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHSessionDetailSectionInfo) {
        if (ip.row == 1 && self.session.pcId > 0) {
            [self openPcCard];
        } else if (ip.row == 2 && self.session.gameId && self.session.gameId.integerValue > 0) {
            [self openGameCard];
        }
        return;
    }
    if (ip.section != FHSessionDetailSectionActions || (NSUInteger)ip.row >= self.actionKinds.count) return;
    FHSessionDetailAction act = (FHSessionDetailAction)self.actionKinds[ip.row].integerValue;
    __weak FHSessionDetailViewController *weakSelf = self;

    switch (act) {
        case FHSessionDetailActionPlayAgain: {
            if (self.session.pcId <= 0) return;
            NSNumber *gid = (self.session.gameId && self.session.gameId.integerValue > 0) ? self.session.gameId : nil;
            NSString *pcTitle = FHSessionDisplayTitle(self.session);
            [FHAutoPair confirmAndRunForPcId:self.session.pcId name:pcTitle gameId:gid priceKopecks:0 from:(self.navigationController ?: self) completion:^(BOOL booked) {
                FHSessionDetailViewController *s = weakSelf;
                if (!s || !booked) return;
                [s refresh];
                if (s.onChange) s.onChange();
            }];
            break;
        }
        case FHSessionDetailActionOpenPcCard: {
            [self openPcCard];
            break;
        }
        case FHSessionDetailActionOpenGameCard: {
            [self openGameCard];
            break;
        }
        case FHSessionDetailActionOpenMoonlight: {
            if (self.resolvingAddress || self.session.pcId <= 0) return;
            self.resolvingAddress = YES;
            [self.tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
            [FHActions openPcInMoonlight:self.session.pcId from:self completion:^(BOOL ok) {
                FHSessionDetailViewController *s = weakSelf;
                if (!s) return;
                s.resolvingAddress = NO;
                [s rebuild];
            }];
            break;
        }
        case FHSessionDetailActionOpenMicrophone: {
            [FHActions openMicrophoneURLString:self.microphoneURL from:self];
            break;
        }
        case FHSessionDetailActionCloseSession: {
            [FHActions confirmCloseSession:self.session from:self completion:^(BOOL ok) {
                FHSessionDetailViewController *s = weakSelf;
                if (!s || !ok) return;
                [s refresh];
                if (s.onChange) s.onChange();
            }];
            break;
        }
        case FHSessionDetailActionReview: {
            NSString *title = self.session.pcName.length ? self.session.pcName : self.title;
            FHReviewViewController *revVC = [[FHReviewViewController alloc] initWithSessionId:self.session.sessionId title:title];
            revVC.initialReview = self.review ?: self.session.review;
            revVC.onSaved = ^(FHReview *saved) {
                FHSessionDetailViewController *s = weakSelf;
                if (!s) return;
                s.review = saved;
                s.session.review = saved;
                s.session.hasReview = YES;
                [s rebuild];
                [s refresh];
                if (s.onChange) s.onChange();
            };
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:revVC];
            nav.modalPresentationStyle = UIModalPresentationFormSheet;
            [self presentViewController:nav animated:YES completion:nil];
            break;
        }
        default:
            break;
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refresh];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [self updateBackGlyphBarItem];
}

@end

typedef NS_ENUM(NSInteger, FHReviewSection) {
    FHReviewSectionContext = 0,
    FHReviewSectionRating,
    FHReviewSectionMessage,
    FHReviewSectionAnswer,
    FHReviewSectionSubmit,
    FHReviewSectionCount,
};

@interface FHReviewViewController () <UITextViewDelegate, UIAdaptivePresentationControllerDelegate, FHGamepadNavigable>
@property (nonatomic) NSInteger sessionId;
@property (nonatomic, copy, nullable) NSString *sessionTitle;
@property (nonatomic, strong, nullable) FHReview *loadedReview;
@property (nonatomic) NSInteger selectedRating;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL submitting;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL userEdited;
@property (nonatomic) NSUInteger loadToken;
@property (nonatomic, copy, nullable) NSString *loadError;

@property (nonatomic, strong) NSArray<UIButton *> *starButtons;
@property (nonatomic, strong) UILabel *ratingLabel;
@property (nonatomic, strong) UITextView *commentTextView;
@property (nonatomic, strong) UILabel *commentPlaceholderLabel;
@property (nonatomic, strong) UILabel *commentCountLabel;
@property (nonatomic, strong) UIBarButtonItem *saveBarItem;
@property (nonatomic, strong) UIBarButtonItem *spinnerBarItem;
@end

@implementation FHReviewViewController

- (instancetype)initWithSessionId:(NSInteger)sessionId title:(NSString *)title {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _sessionId = sessionId;
        _sessionTitle = [title copy];
        _selectedRating = 0;
        self.title = @"Отзыв о сессии";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Отзыв о сессии";
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(cancelTapped)];
    } else {
        [FHGamepadGlyphView configureBackGlyphForViewController:self];
    }

    self.saveBarItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemSave
                                                         gamepadAction:FHGamepadActionRefresh
                                                                target:self
                                                              selector:@selector(submitTapped)];
    UIActivityIndicatorView *barSpin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [barSpin startAnimating];
    self.spinnerBarItem = [[UIBarButtonItem alloc] initWithCustomView:barSpin];
    self.navigationItem.rightBarButtonItem = self.saveBarItem;

    [self buildControls];
    if (self.initialReview) {
        self.loadedReview = self.initialReview;
        if (self.initialReview.rating >= 1 && self.initialReview.rating <= 5) {
            self.selectedRating = self.initialReview.rating;
        }
        if (self.initialReview.message.length > 0) {
            self.commentTextView.text = [self clampedComment:self.initialReview.message];
        }
    }
    [self updateFormState];
    [self loadReview];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationController.presentationController.delegate = self;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!self.finished && self.isMovingFromParentViewController) {
        self.finished = YES;
        void (^cb)(void) = self.onCancel;
        self.onCancel = nil;
        self.onSaved = nil;
        if (cb) cb();
    }
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(void) = self.onCancel;
    self.onCancel = nil;
    self.onSaved = nil;
    if (cb) cb();
}

- (void)buildControls {
    NSMutableArray<UIButton *> *stars = [NSMutableArray arrayWithCapacity:5];
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightSemibold];
    for (NSInteger i = 1; i <= 5; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = i;
        [btn setImage:[UIImage systemImageNamed:@"star" withConfiguration:symCfg] forState:UIControlStateNormal];
        btn.accessibilityLabel = [NSString stringWithFormat:@"%ld из 5", (long)i];
        [btn addTarget:self action:@selector(starTapped:) forControlEvents:UIControlEventTouchUpInside];
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        [btn.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [stars addObject:btn];
    }
    self.starButtons = stars;

    self.ratingLabel = [UILabel new];
    self.ratingLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    self.ratingLabel.textAlignment = NSTextAlignmentCenter;
    self.ratingLabel.numberOfLines = 0;

    self.commentTextView = [UITextView new];
    self.commentTextView.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.commentTextView.backgroundColor = [UIColor clearColor];
    self.commentTextView.textContainerInset = UIEdgeInsetsMake(4, 0, 4, 0);
    self.commentTextView.textContainer.lineFragmentPadding = 0;
    self.commentTextView.delegate = self;
    self.commentTextView.translatesAutoresizingMaskIntoConstraints = NO;

    UIToolbar *kbToolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    [kbToolbar sizeToFit];
    kbToolbar.items = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
        [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:self action:@selector(dismissKeyboard)],
    ];
    self.commentTextView.inputAccessoryView = kbToolbar;

    self.commentPlaceholderLabel = [UILabel new];
    self.commentPlaceholderLabel.text = @"Комментарий о ПК и качестве стрима (необязательно)";
    self.commentPlaceholderLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.commentPlaceholderLabel.textColor = [UIColor tertiaryLabelColor];
    self.commentPlaceholderLabel.numberOfLines = 0;
    self.commentPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.commentTextView addSubview:self.commentPlaceholderLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.commentPlaceholderLabel.topAnchor constraintEqualToAnchor:self.commentTextView.topAnchor constant:4],
        [self.commentPlaceholderLabel.leadingAnchor constraintEqualToAnchor:self.commentTextView.leadingAnchor],
        [self.commentPlaceholderLabel.widthAnchor constraintLessThanOrEqualToAnchor:self.commentTextView.widthAnchor],
    ]];

    self.commentCountLabel = [UILabel new];
    self.commentCountLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.commentCountLabel.textColor = [UIColor secondaryLabelColor];
    self.commentCountLabel.textAlignment = NSTextAlignmentRight;
    self.commentCountLabel.translatesAutoresizingMaskIntoConstraints = NO;
}

- (NSString *)clampedComment:(NSString *)raw {
    if (raw.length <= kFHMaxReviewLength) return raw;
    NSRange r = [raw rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, kFHMaxReviewLength)];
    return [raw substringWithRange:r];
}

- (void)loadReview {
    NSUInteger token = ++self.loadToken;
    self.loading = YES;
    self.loadError = nil;
    [self reloadContextAndAnswerSections];

    __weak FHReviewViewController *weakSelf = self;
    [[FHClient shared] fetchReviewForSession:self.sessionId completion:^(FHReview *review, NSError *error) {
        FHReviewViewController *s = weakSelf;
        if (!s || s.loadToken != token) return;
        s.loading = NO;
        if (error || !review) {
            s.loadError = error.localizedDescription ?: @"Не удалось загрузить текущий отзыв";
            [s reloadContextAndAnswerSections];
            return;
        }
        s.loadError = nil;
        s.loadedReview = review;
        if (!s.userEdited) {
            if (review.rating >= 1 && review.rating <= 5) {
                s.selectedRating = review.rating;
            }
            if (review.message.length > 0) {
                s.commentTextView.text = [s clampedComment:review.message];
            }
        }
        [s updateFormState];
        [s reloadContextAndAnswerSections];
    }];
}

- (void)reloadContextAndAnswerSections {
    if (self.commentTextView.isFirstResponder) {
        NSIndexSet *sections = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(FHReviewSectionContext, 1)];
        NSMutableIndexSet *toReload = [sections mutableCopy];
        [toReload addIndex:FHReviewSectionAnswer];
        [self.tableView reloadSections:toReload withRowAnimation:UITableViewRowAnimationNone];
    } else {
        [self.tableView reloadData];
    }
}

- (void)updateFormState {
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightSemibold];
    for (UIButton *btn in self.starButtons) {
        BOOL filled = (btn.tag <= self.selectedRating);
        [btn setImage:[UIImage systemImageNamed:(filled ? @"star.fill" : @"star") withConfiguration:symCfg] forState:UIControlStateNormal];
        btn.tintColor = filled ? [UIColor systemOrangeColor] : [UIColor tertiaryLabelColor];
        btn.enabled = !self.submitting;
    }
    self.ratingLabel.text = FHRatingDescription(self.selectedRating);
    self.ratingLabel.textColor = (self.selectedRating > 0) ? [UIColor labelColor] : [UIColor secondaryLabelColor];

    NSUInteger len = self.commentTextView.text.length;
    self.commentPlaceholderLabel.hidden = (len > 0);
    self.commentCountLabel.text = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)len, (unsigned long)kFHMaxReviewLength];
    self.commentCountLabel.textColor = (len >= kFHMaxReviewLength) ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    self.commentTextView.editable = !self.submitting;

    self.modalInPresentation = self.submitting;
    self.navigationController.modalInPresentation = self.submitting;
    self.navigationItem.leftBarButtonItem.enabled = !self.submitting;
    if ([self.navigationItem.leftBarButtonItem.customView isKindOfClass:[UIControl class]]) {
        ((UIControl *)self.navigationItem.leftBarButtonItem.customView).enabled = !self.submitting;
    }
    self.navigationItem.rightBarButtonItem = self.submitting ? self.spinnerBarItem : self.saveBarItem;
    self.saveBarItem.enabled = !self.submitting;
    if ([self.saveBarItem.customView isKindOfClass:[UIControl class]]) {
        ((UIControl *)self.saveBarItem.customView).enabled = !self.submitting;
    }
}

- (void)dismissKeyboard {
    [self.commentTextView resignFirstResponder];
}

- (void)starTapped:(UIButton *)sender {
    if (self.submitting || self.finished) return;
    self.userEdited = YES;
    self.selectedRating = sender.tag;
    [self updateFormState];
}

- (void)cancelTapped {
    if (self.submitting || self.finished) return;
    self.finished = YES;
    [self.view endEditing:YES];
    void (^cb)(void) = self.onCancel;
    self.onCancel = nil;
    self.onSaved = nil;
    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        [self dismissViewControllerAnimated:YES completion:^{
            if (cb) cb();
        }];
    } else {
        [self.navigationController popViewControllerAnimated:YES];
        if (cb) cb();
    }
}

- (void)submitTapped {
    if (self.submitting || self.finished) return;
    if (self.selectedRating < 1 || self.selectedRating > 5) {
        [FHActions showError:@"Выберите оценку от 1 до 5 звёзд." from:self];
        return;
    }
    [self.view endEditing:YES];
    NSString *trimmed = [self.commentTextView.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (trimmed.length > kFHMaxReviewLength) {
        trimmed = [self clampedComment:trimmed];
    }

    self.submitting = YES;
    [self updateFormState];
    NSIndexPath *submitIP = [NSIndexPath indexPathForRow:0 inSection:FHReviewSectionSubmit];
    if ([self.tableView cellForRowAtIndexPath:submitIP]) {
        [self.tableView reloadRowsAtIndexPaths:@[submitIP] withRowAnimation:UITableViewRowAnimationNone];
    }

    NSString *msgToSend = nil;
    if (trimmed.length > 0) {
        msgToSend = trimmed;
    } else if (self.loadedReview.message.length > 0) {
        msgToSend = @"";
    }

    __weak FHReviewViewController *weakSelf = self;
    [[FHClient shared] submitReviewForSession:self.sessionId
                                       rating:self.selectedRating
                                      message:msgToSend
                                   completion:^(FHReview *review, NSError *error) {
        FHReviewViewController *s = weakSelf;
        if (!s) return;
        if (error || !review) {
            s.submitting = NO;
            [s updateFormState];
            NSIndexPath *subIP = [NSIndexPath indexPathForRow:0 inSection:FHReviewSectionSubmit];
            if ([s.tableView cellForRowAtIndexPath:subIP]) {
                [s.tableView reloadRowsAtIndexPaths:@[subIP] withRowAnimation:UITableViewRowAnimationNone];
            }
            if (s.view.window) {
                [FHActions showError:error.localizedDescription ?: @"Не удалось сохранить отзыв" from:s];
            }
            return;
        }
        s.finished = YES;
        void (^cb)(FHReview *) = s.onSaved;
        s.onSaved = nil;
        s.onCancel = nil;
        if (s.presentingViewController && s.navigationController.viewControllers.firstObject == s) {
            [s dismissViewControllerAnimated:YES completion:^{
                if (cb) cb(review);
            }];
        } else {
            [s.navigationController popViewControllerAnimated:YES];
            id<UIViewControllerTransitionCoordinator> tc = s.navigationController.transitionCoordinator;
            if (tc) {
                [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                    if (!ctx.isCancelled && cb) cb(review);
                }];
            } else {
                if (cb) cb(review);
            }
        }
    }];
}

- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)text {
    if (self.submitting || self.finished) return NO;
    NSString *cur = textView.text ?: @"";
    if (range.location + range.length > cur.length) return NO;
    NSString *next = [cur stringByReplacingCharactersInRange:range withString:text ?: @""];
    if (next.length <= kFHMaxReviewLength) return YES;

    NSInteger remaining = (NSInteger)kFHMaxReviewLength - ((NSInteger)cur.length - (NSInteger)range.length);
    if (remaining <= 0) return NO;
    NSString *ins = text ?: @"";
    NSRange safeRange = [ins rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, MIN(ins.length, (NSUInteger)remaining))];
    if (safeRange.length == 0) return NO;
    NSString *clipped = [ins substringWithRange:safeRange];
    textView.text = [cur stringByReplacingCharactersInRange:range withString:clipped];
    [self textViewDidChange:textView];
    return NO;
}

- (void)textViewDidChange:(UITextView *)textView {
    self.userEdited = YES;
    if (textView.text.length > kFHMaxReviewLength) {
        textView.text = [self clampedComment:textView.text];
    }
    [self updateFormState];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHReviewSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHReviewSectionContext: return (self.loading || self.loadError.length > 0) ? 2 : 1;
        case FHReviewSectionRating: return 1;
        case FHReviewSectionMessage: return 1;
        case FHReviewSectionAnswer: return self.loadedReview.answer.length > 0 ? 1 : 0;
        case FHReviewSectionSubmit: return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHReviewSectionContext: return @"Сессия";
        case FHReviewSectionRating: return @"Оценка";
        case FHReviewSectionMessage: return @"Комментарий (до 2000 символов)";
        case FHReviewSectionAnswer: return self.loadedReview.answer.length > 0 ? @"Ответ мерчанта" : nil;
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHReviewSectionContext) {
        if (ip.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ctx"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ctx"];
            cell.textLabel.text = self.sessionTitle.length ? self.sessionTitle : @"Сессия";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"#%ld", (long)self.sessionId];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ctxState"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ctxState"];
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Не удалось загрузить текущий отзыв: %@ (нажмите для повтора)", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cell.textLabel.text = @"Загружаю данные отзыва…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    if (ip.section == FHReviewSectionRating) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"rating"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"rating"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;

            UIStackView *starsRow = [[UIStackView alloc] initWithArrangedSubviews:self.starButtons];
            starsRow.axis = UILayoutConstraintAxisHorizontal;
            starsRow.distribution = UIStackViewDistributionFillEqually;
            starsRow.spacing = 6;

            UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[starsRow, self.ratingLabel]];
            col.axis = UILayoutConstraintAxisVertical;
            col.spacing = 8;
            col.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:col];
            UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
            [NSLayoutConstraint activateConstraints:@[
                [col.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
                [col.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
                [col.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
                [col.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            ]];
        }
        return cell;
    }

    if (ip.section == FHReviewSectionMessage) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"msg"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"msg"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            [cell.contentView addSubview:self.commentTextView];
            [cell.contentView addSubview:self.commentCountLabel];
            UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
            [NSLayoutConstraint activateConstraints:@[
                [self.commentTextView.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
                [self.commentTextView.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
                [self.commentTextView.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
                [self.commentTextView.heightAnchor constraintEqualToConstant:120],
                [self.commentCountLabel.topAnchor constraintEqualToAnchor:self.commentTextView.bottomAnchor constant:4],
                [self.commentCountLabel.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
                [self.commentCountLabel.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
                [self.commentCountLabel.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
            ]];
        }
        return cell;
    }

    if (ip.section == FHReviewSectionAnswer) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ans"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ans"];
        cell.textLabel.text = self.loadedReview.answer;
        cell.textLabel.numberOfLines = 0;
        cell.detailTextLabel.text = self.loadedReview.dateStart.length ? self.loadedReview.dateStart : nil;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sub"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sub"];
    cell.textLabel.text = self.submitting ? @"Сохранение отзыва…" : @"Сохранить отзыв";
    cell.textLabel.textColor = self.submitting ? [UIColor secondaryLabelColor] : self.view.tintColor;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.selectionStyle = self.submitting ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHReviewSectionContext && ip.row == 1 && self.loadError.length > 0 && !self.loading) {
        [self loadReview];
        return;
    }
    if (ip.section == FHReviewSectionSubmit) {
        [self submitTapped];
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    if (direction != FHGamepadDirectionLeft && direction != FHGamepadDirectionRight) {
        return NO;
    }
    for (NSUInteger i = 0; i < self.starButtons.count; i++) {
        if (self.starButtons[i].layer.borderWidth > 1.0) {
            NSInteger curIdx = (NSInteger)i;
            NSInteger nextIdx = (direction == FHGamepadDirectionLeft)
                ? MAX(0, curIdx - 1)
                : MIN((NSInteger)self.starButtons.count - 1, curIdx + 1);
            self.userEdited = YES;
            self.selectedRating = nextIdx + 1;
            [self updateFormState];
            return NO;
        }
    }
    UITableViewCell *ratingCell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:FHReviewSectionRating]];
    if (ratingCell && ratingCell.layer.borderWidth > 1.0) {
        NSInteger cur = self.selectedRating;
        NSInteger next = (direction == FHGamepadDirectionLeft)
            ? MAX(1, (cur > 1 ? cur - 1 : 1))
            : MIN(5, (cur > 0 ? cur + 1 : 1));
        self.userEdited = YES;
        self.selectedRating = next;
        [self updateFormState];
        return YES;
    }
    return NO;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self submitTapped];
        return YES;
    }
    if (action == FHGamepadActionBack) {
        if (self.commentTextView.isFirstResponder) {
            return NO;
        }
        if (!self.submitting) {
            [self cancelTapped];
        }
        return YES;
    }
    return NO;
}

@end
