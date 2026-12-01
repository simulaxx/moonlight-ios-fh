//
//  FHViewController.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHViewController.h"
#import "FHPcViewController.h"
#import "FHProfileViewController.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "FHPingService.h"
#import "FHGamesViewController.h"
#import "FHImageCache.h"
#import "FHAutoPair.h"
#import "FHLogViewController.h"
#import "FHSessionsViewController.h"

static NSString * _Nullable FHSessionIncomeText(FHSession *s) {
    return [s formattedIncomeGamer];
}

static NSString *FHSessionPcLabel(FHSession *s) {
    if (s.pcName.length > 0) return s.pcName;
    if (s.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)s.pcId];
    return [NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId];
}

typedef NS_ENUM(NSInteger, FHSection) { FHSectionAccount = 0, FHSectionSession, FHSectionPcs, FHSectionLogout, FHSectionCount };

@interface FHViewController () <UISearchBarDelegate>
@property (nonatomic, strong) UISegmentedControl *modeControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UIButton *gameButton;
@property (nonatomic, strong) UIButton *regionButton;
@property (nonatomic, strong) UIStackView *headerStack;
@property (nonatomic) FHListMode currentMode;
@property (nonatomic, strong, nullable) FHGame *gameFilter;       // Фильтр списка ПК по игре (GET /gamer/pc?gameId=)
@property (nonatomic, strong, nullable) NSNumber *regionFilterId; // Фильтр по региону (GET /gamer/pc?region=)
@property (nonatomic, copy, nullable) NSString *regionFilterName;
@property (nonatomic, strong) NSMutableArray<FHPc *> *pcs;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic, strong) NSArray<FHSession *> *activeSessions;
@property (nonatomic, strong) NSArray<FHSession *> *unreviewedSessions;
@property (nonatomic) NSInteger sessionsTotalCount;
@property (nonatomic, copy, nullable) NSString *sessionsError;
@property (nonatomic) BOOL needsManual2FA;
@property (nonatomic, strong) NSTimer *pingTimer;
@property (nonatomic) NSInteger page;
@property (nonatomic) BOOL hasMore, loading;
@property (nonatomic) NSUInteger listRequestToken;
@property (nonatomic) NSUInteger accountRequestToken;
@property (nonatomic) NSInteger pendingBookPcId;
@property (nonatomic, copy) NSString *pendingBookPin;
@property (nonatomic) BOOL pendingPairActive;
@property (nonatomic) BOOL pendingPairBooked;
@end

@implementation FHViewController

+ (void)presentFrom:(UIViewController *)presenter {
    [self presentFrom:presenter bookPcId:0 pin:nil];
}

+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(NSString *)pin {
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
    self.pcs = [NSMutableArray array];
    self.activeSessions = @[];
    self.unreviewedSessions = @[];
    self.sessionsTotalCount = -1;
    self.totalCount = -1;
    self.page = 1;
    self.currentMode = FHListModeFH;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(reloadAll)];
    refresh.accessibilityLabel = @"Обновить";
    UIBarButtonItem *games = [[UIBarButtonItem alloc] initWithTitle:@"Игры" style:UIBarButtonItemStylePlain target:self action:@selector(pickGame)];
    games.accessibilityLabel = @"Поиск по игре";
    self.navigationItem.rightBarButtonItems = @[refresh, games];

    self.modeControl = [[UISegmentedControl alloc] initWithItems:@[@"FH", @"Все", @"Избранные"]];
    self.modeControl.selectedSegmentIndex = 0;
    [self.modeControl addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];

    self.searchBar = [[UISearchBar alloc] init];
    self.searchBar.placeholder = @"Имя ПК, например 2c2X";
    self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.delegate = self;

    UIButtonConfiguration *gcfg = [UIButtonConfiguration tintedButtonConfiguration];
    gcfg.imagePadding = 8;
    gcfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    self.gameButton = [UIButton buttonWithConfiguration:gcfg primaryAction:nil];
    self.gameButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [self.gameButton addTarget:self action:@selector(gameButtonTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *rcfg = [UIButtonConfiguration tintedButtonConfiguration];
    rcfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    rcfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    self.regionButton = [UIButton buttonWithConfiguration:rcfg primaryAction:nil];
    self.regionButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [self.regionButton addTarget:self action:@selector(regionButtonTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *filterRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.regionButton]];
    filterRow.axis = UILayoutConstraintAxisHorizontal;
    filterRow.spacing = 6;
    filterRow.distribution = UIStackViewDistributionFillEqually;

    [self updateGameButton];
    [self updateFilterRow];

    self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.modeControl, self.searchBar, self.gameButton, filterRow]];
    self.headerStack.axis = UILayoutConstraintAxisVertical;
    self.headerStack.spacing = 6;
    self.headerStack.layoutMargins = UIEdgeInsetsMake(8, 16, 4, 16);
    self.headerStack.layoutMarginsRelativeArrangement = YES;
    self.headerStack.frame = CGRectMake(0, 0, MAX(self.view.bounds.size.width, 320.0), 184);
    self.tableView.tableHeaderView = self.headerStack;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pingUpdated:) name:FHPingUpdatedNotification object:nil];
    [self reloadAll];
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

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_pingTimer invalidate];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self startPingTimer];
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

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.pingTimer invalidate];
    self.pingTimer = nil;
    [[FHPingService shared] cancelPending];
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

+ (NSString *)labelForMode:(FHListMode)mode {
    switch (mode) {
        case FHListModeAll: return @"Все FH";
        case FHListModePowerful: return @"Мощные";
        case FHListModeValue: return @"Выгодные";
        case FHListModePopular: return @"Популярные";
        case FHListModeFavorites: return @"Избранные";
        case FHListModeFH: return @"FH";
        case FHListModePowerfulFH: return @"Мощные FH";
    }
    return @"FH";
}

- (void)selectMode:(FHListMode)mode {
    self.currentMode = mode;
    switch (mode) {
        case FHListModeFH: self.modeControl.selectedSegmentIndex = 0; break;
        case FHListModeAll: self.modeControl.selectedSegmentIndex = 1; break;
        case FHListModeFavorites: self.modeControl.selectedSegmentIndex = 2; break;
        default: self.modeControl.selectedSegmentIndex = UISegmentedControlNoSegment; break;
    }
    [self updateFilterRow];
    [self reloadPcsReset:YES];
}

- (void)updateFilterRow {
    UIButtonConfiguration *rcfg = self.regionButton.configuration;
    rcfg.title = self.regionFilterName.length
        ? [NSString stringWithFormat:@"Регион: %@", self.regionFilterName]
        : (self.regionFilterId ? [NSString stringWithFormat:@"Регион: ID %@", self.regionFilterId] : @"Регион: все");
    rcfg.image = [UIImage systemImageNamed:@"mappin.and.ellipse"];
    rcfg.imagePadding = 5;
    self.regionButton.configuration = rcfg;
}

#pragma mark - Загрузка

- (void)reloadAll {
    [self reloadAccount];
    [self reloadPcsReset:YES];
}

- (void)reloadAccount {
    FHClient *c = [FHClient shared];
    NSUInteger token = ++self.accountRequestToken;
    if (!c.hasStoredAuth) {
        self.activeSessions = @[];
        self.unreviewedSessions = @[];
        self.sessionsTotalCount = -1;
        self.sessionsError = nil;
        self.needsManual2FA = NO;
        [self.tableView reloadData];
        return;
    }
    __weak FHViewController *weakSelf = self;
    [c fetchMe:^(FHUser *user, NSError *err) {
        FHViewController *s = weakSelf;
        if (!s || s.accountRequestToken != token) return;
        s.needsManual2FA = (err && [err.userInfo[FHRequires2FAErrorKey] boolValue] && c.pendingTwoFactorToken.length > 0);
        [s.tableView reloadData];
        if (err.code == 401 || s.needsManual2FA) return;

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

- (void)reloadPcsReset:(BOOL)reset {
    if (!reset && self.loading) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.listRequestToken;
    if (self.currentMode == FHListModeFavorites && ![FHClient shared].hasStoredAuth) {
        self.loading = NO;
        self.page = 1;
        [self.pcs removeAllObjects];
        self.totalCount = 0;
        self.hasMore = NO;
        [self.tableView reloadData];
        [self.refreshControl endRefreshing];
        return;
    }
    self.loading = YES;
    __weak FHViewController *weakSelf = self;
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSNumber *gid = self.gameFilter ? @(self.gameFilter.gameId) : nil;
    [[FHClient shared] fetchList:self.currentMode page:targetPage search:q regionId:self.regionFilterId gameId:gid expandGames:NO
                      completion:^(FHPcListPage *pageResult, NSError *err) {
        FHViewController *s = weakSelf;
        if (!s || s.listRequestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (err || !pageResult) {
            [s.tableView reloadData];
            [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить список ПК" from:s];
            return;
        }
        s.page = targetPage;
        if (reset) [s.pcs removeAllObjects];
        [s.pcs addObjectsFromArray:pageResult.items];
        s.totalCount = pageResult.totalCount;
        s.hasMore = pageResult.hasMore;
        [s.tableView reloadData];
        dispatch_async(dispatch_get_main_queue(), ^{
            FHViewController *s2 = weakSelf;
            if (s2 && s2.listRequestToken == token) [s2 pingVisible:NO];
        });
    }];
}

- (void)modeChanged {
    switch (self.modeControl.selectedSegmentIndex) {
        case 1: [self selectMode:FHListModeAll]; break;
        case 2: [self selectMode:FHListModeFavorites]; break;
        default: [self selectMode:FHListModeFH]; break;
    }
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self reloadPcsReset:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @"";
    [searchBar resignFirstResponder];
    [self reloadPcsReset:YES];
}

#pragma mark - Фильтры по игре и региону

- (void)updateGameButton {
    UIButtonConfiguration *cfg = self.gameButton.configuration;
    cfg.title = self.gameFilter ? [NSString stringWithFormat:@"Каталог игр: %@", self.gameFilter.name] : @"Каталог игр";
    cfg.subtitle = self.gameFilter ? @"Показаны ПК с этой игрой · нажмите, чтобы сменить или сбросить" : nil;
    UIImage *logo = self.gameFilter.logoURL ? [[FHImageCache shared] cachedImageForURL:self.gameFilter.logoURL] : nil;
    cfg.image = logo ? [FHImageCache thumbnail:logo size:CGSizeMake(53, 20)] : [UIImage systemImageNamed:@"gamecontroller"];
    self.gameButton.configuration = cfg;
    self.gameButton.accessibilityLabel = cfg.title;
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

- (void)gameButtonTapped {
    if (!self.gameFilter) { [self pickGame]; return; }
    UIAlertController *a = [UIAlertController alertControllerWithTitle:self.gameFilter.name message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHViewController *weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:@"Выбрать другую игру" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [weakSelf pickGame]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Сбросить фильтр" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) { [weakSelf setGame:nil]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = self.gameButton;
    a.popoverPresentationController.sourceRect = self.gameButton.bounds;
    [self presentViewController:a animated:YES completion:nil];
}

- (void)pickGame {
    FHGamesViewController *g = [[FHGamesViewController alloc] initForSearch];
    __weak FHViewController *weakSelf = self;
    g.onPick = ^(FHGame *game) { [weakSelf setGame:game]; };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:g];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)setGame:(FHGame *)game {
    self.gameFilter = game;
    [self updateGameButton];
    if (game.logoURL) {
        __weak FHViewController *weakSelf = self;
        [[FHImageCache shared] imageForURL:game.logoURL completion:^(UIImage *img) { [weakSelf updateGameButton]; }];
    }
    [self reloadPcsReset:YES];
}

- (void)regionButtonTapped {
    FHRegionPickerViewController *picker = [[FHRegionPickerViewController alloc] initWithSelectedRegionId:self.regionFilterId];
    picker.clearOptionTitle = @"Все регионы (сбросить)";
    __weak FHViewController *weakSelf = self;
    picker.onSelect = ^(NSNumber *regionId, NSString *regionName) {
        weakSelf.regionFilterId = regionId;
        weakSelf.regionFilterName = regionName;
        [weakSelf updateFilterRow];
        [weakSelf reloadPcsReset:YES];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Живой пинг с устройства

/// Замеряется время TCP-подключения от телефона к порту Moonlight на ПК (см. FHPingService.h).
- (void)startPingTimer {
    [self.pingTimer invalidate];
    __weak FHViewController *weakSelf = self;
    self.pingTimer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *t) {
        FHViewController *s = weakSelf; if (!s) { [t invalidate]; return; }
        [s pingVisible:NO];
        [s refreshVisiblePcRows];   // Обновляем подписи давности («N с назад»)
    }];
    [self pingVisible:NO];
}

- (NSArray<NSIndexPath *> *)visiblePcRows {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSIndexPath *ip in self.tableView.indexPathsForVisibleRows) {
        if (ip.section == FHSectionPcs && (NSUInteger)ip.row < self.pcs.count) [rows addObject:ip];
    }
    return rows;
}

- (void)pingVisible:(BOOL)force {
    if (!self.view.window) return;
    NSMutableArray *ids = [NSMutableArray array];
    for (NSIndexPath *ip in [self visiblePcRows]) [ids addObject:@(self.pcs[ip.row].pcId)];
    [[FHPingService shared] requestPcs:ids force:force];
}

- (void)refreshVisiblePcRows {
    for (NSIndexPath *ip in [self visiblePcRows]) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:ip];
        if (cell) [self configurePcCell:cell pc:self.pcs[ip.row]];
    }
}

- (void)pingUpdated:(NSNotification *)n {
    [self refreshVisiblePcRows];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView { [self pingVisible:NO]; }
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate { if (!decelerate) [self pingVisible:NO]; }

#pragma mark - Таблица

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return FHSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    FHClient *c = [FHClient shared];
    switch (section) {
        case FHSectionAccount:
            if (!c.hasStoredAuth) return 4;
            return self.needsManual2FA ? 2 : 3;
        case FHSectionLogout: return c.hasStoredAuth ? 1 : 0;
        case FHSectionSession: {
            if (!c.hasStoredAuth || self.needsManual2FA) return 0;
            return (NSInteger)self.activeSessions.count
                 + (NSInteger)self.unreviewedSessions.count
                 + (self.sessionsError.length > 0 ? 1 : 0)
                 + 1;
        }
        case FHSectionPcs: return (NSInteger)self.pcs.count + (self.hasMore ? 1 : 0);
        default: break;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHSectionAccount: return @"Аккаунт";
        case FHSectionSession: {
            FHClient *c = [FHClient shared];
            return (c.hasStoredAuth && !self.needsManual2FA) ? @"Сессии" : nil;
        }
        case FHSectionPcs:
            return self.totalCount >= 0
                ? [NSString stringWithFormat:@"Компьютеры (%ld)", (long)self.totalCount]
                : @"Компьютеры";
        default: break;
    }
    return nil;
}

- (UITableViewCell *)cellWithId:(NSString *)rid style:(UITableViewCellStyle)style {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:rid];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:rid];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 1;
    cell.imageView.image = nil;
    cell.detailTextLabel.text = nil;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 1;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

+ (NSString *)dotFor:(FHPc *)pc {
    if (pc.bookable) return @"🟢";
    if (pc.busy) return @"🔴";
    return @"⚪️";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    FHClient *c = [FHClient shared];
    if (ip.section == FHSectionAccount) {
        UITableViewCell *cell = [self cellWithId:@"acc" style:UITableViewCellStyleValue1];
        NSInteger lastRow = [self tableView:tableView numberOfRowsInSection:FHSectionAccount] - 1;
        if (ip.row == lastRow) {
            cell.textLabel.text = @"Журнал диагностики";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (!c.hasStoredAuth) {
            if (ip.row == 0) cell.textLabel.text = @"Войти в FogHub";
            else if (ip.row == 1) cell.textLabel.text = @"Регистрация";
            else cell.textLabel.text = @"Восстановить пароль";
            cell.textLabel.textColor = self.view.tintColor;
            return cell;
        }
        if (self.needsManual2FA) {
            cell.textLabel.text = @"Подтвердить код 2FA";
            cell.textLabel.textColor = self.view.tintColor;
            cell.detailTextLabel.text = @"Telegram/VK";
            return cell;
        }
        if (ip.row == 0) {
            cell.textLabel.text = @"Баланс";
            cell.detailTextLabel.text = c.lastBalance ? [NSString stringWithFormat:@"%@ ₽", c.lastBalance] : @"…";
            return cell;
        }
        cell.textLabel.text = @"Профиль и настройки";
        FHUser *u = c.currentUser;
        if (u.login.length) {
            cell.detailTextLabel.text = u.regionName.length ? [NSString stringWithFormat:@"%@ · %@", u.login, u.regionName] : u.login;
        } else {
            cell.detailTextLabel.text = @"…";
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (ip.section == FHSectionLogout) {
        UITableViewCell *cell = [self cellWithId:@"acc" style:UITableViewCellStyleValue1];
        cell.textLabel.text = @"Выйти и удалить пароль и токен";
        cell.textLabel.textColor = [UIColor systemRedColor];
        return cell;
    }
    if (ip.section == FHSectionSession) {
        NSInteger activeCount = (NSInteger)self.activeSessions.count;
        NSInteger unrevCount = (NSInteger)self.unreviewedSessions.count;
        BOOL hasErr = self.sessionsError.length > 0;
        NSInteger errIndex = activeCount + unrevCount;

        if (ip.row < activeCount) {
            UITableViewCell *cell = [self cellWithId:@"ses" style:UITableViewCellStyleSubtitle];
            FHSession *s = self.activeSessions[ip.row];
            NSString *pc = FHSessionPcLabel(s);
            cell.textLabel.text = s.gameName.length
                ? [NSString stringWithFormat:@"▶️ %@ · %@", pc, s.gameName]
                : [NSString stringWithFormat:@"▶️ %@", pc];
            cell.textLabel.numberOfLines = 2;
            NSMutableArray<NSString *> *bits = [NSMutableArray array];
            [bits addObject:(s.statusText.length ? s.statusText : @"Активна")];
            if (s.dateStart.length) [bits addObject:[NSString stringWithFormat:@"с %@", s.dateStart]];
            NSString *income = FHSessionIncomeText(s);
            if (income.length) [bits addObject:income];
            cell.detailTextLabel.text = [bits componentsJoinedByString:@" · "];
            cell.detailTextLabel.numberOfLines = 2;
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
            UITableViewCell *cell = [self cellWithId:@"ses" style:UITableViewCellStyleSubtitle];
            FHSession *s = self.unreviewedSessions[ip.row - activeCount];
            NSString *pc = FHSessionPcLabel(s);
            cell.textLabel.text = [NSString stringWithFormat:@"⭐️ Оценить: %@", pc];
            cell.textLabel.numberOfLines = 2;
            NSMutableArray<NSString *> *bits = [NSMutableArray array];
            if (s.gameName.length) [bits addObject:s.gameName];
            if (s.dateStart.length) [bits addObject:s.dateStart];
            NSString *income = FHSessionIncomeText(s);
            if (income.length) [bits addObject:income];
            if (bits.count == 0) [bits addObject:[NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId]];
            cell.detailTextLabel.text = [bits componentsJoinedByString:@" · "];
            cell.detailTextLabel.numberOfLines = 2;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (hasErr && ip.row == errIndex) {
            UITableViewCell *cell = [self cellWithId:@"ses" style:UITableViewCellStyleSubtitle];
            cell.textLabel.text = @"Не удалось обновить сессии";
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · Нажмите, чтобы повторить", self.sessionsError];
            cell.detailTextLabel.numberOfLines = 2;
            return cell;
        }
        UITableViewCell *cell = [self cellWithId:@"sesAll" style:UITableViewCellStyleDefault];
        cell.textLabel.text = self.sessionsTotalCount >= 0
            ? [NSString stringWithFormat:@"История сессий (%ld)…", (long)self.sessionsTotalCount]
            : @"Все сессии…";
        cell.textLabel.textColor = self.view.tintColor;
        cell.imageView.image = [UIImage systemImageNamed:@"clock.arrow.circlepath"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if ((NSUInteger)ip.row >= self.pcs.count) {
        UITableViewCell *cell = [self cellWithId:@"more" style:UITableViewCellStyleDefault];
        cell.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        cell.textLabel.textColor = self.view.tintColor;
        return cell;
    }
    FHPc *pc = self.pcs[ip.row];
    UITableViewCell *cell = [self cellWithId:@"pc" style:UITableViewCellStyleSubtitle];
    [self configurePcCell:cell pc:pc];
    return cell;
}

- (void)configurePcCell:(UITableViewCell *)cell pc:(FHPc *)pc {
    NSString *price = pc.priceKopecks > 0 ? [NSString stringWithFormat:@" · %@", [pc formattedPricePerHour]] : @"";
    NSString *rating = pc.ratingTotal > 0 ? [NSString stringWithFormat:@" · ★ %.1f", pc.ratingTotal] : @"";
    cell.textLabel.text = [NSString stringWithFormat:@"%@ %@%@%@", [FHViewController dotFor:pc], pc.name, price, rating];

    NSMutableArray *bits = [NSMutableArray array];
    [bits addObject:pc.bookable ? @"свободен" : (pc.status.length ? pc.status.lowercaseString : @"?")];
    if (pc.specs.length) [bits addObject:pc.specs];
    if (pc.city.length) [bits addObject:pc.city];
    if (pc.gameCount > 0) [bits addObject:[NSString stringWithFormat:@"%ld игр", (long)pc.gameCount]];
    if (pc.dlss5) [bits addObject:@"DLSS"];

    FHPingService *ps = [FHPingService shared];
    NSString *ping = [FHPingService shortText:[ps resultForPc:pc.pcId] measuring:[ps isMeasuring:pc.pcId]];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@\n%@", [bits componentsJoinedByString:@" · "], ping];
    cell.detailTextLabel.numberOfLines = 3;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHViewController *weakSelf = self;
    FHClient *c = [FHClient shared];
    if (ip.section == FHSectionAccount) {
        NSInteger lastRow = [self tableView:tableView numberOfRowsInSection:FHSectionAccount] - 1;
        if (ip.row == lastRow) {
            [FHLogViewController presentFrom:self];
        } else if (!c.hasStoredAuth) {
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
            [self reloadAccount];
        } else {
            FHProfileViewController *prof = [FHProfileViewController new];
            prof.onUpdate = ^{ [weakSelf reloadAll]; };
            [self.navigationController pushViewController:prof animated:YES];
        }
        return;
    }
    if (ip.section == FHSectionLogout) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Выйти из аккаунта?" message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Выйти" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHViewController *s = weakSelf; if (!s) return;
            s.accountRequestToken++;
            [[FHClient shared] logout];
            s.activeSessions = @[];
            s.unreviewedSessions = @[];
            s.sessionsTotalCount = -1;
            s.sessionsError = nil;
            s.needsManual2FA = NO;
            if (s.currentMode == FHListModeFavorites) {
                [s.pcs removeAllObjects];
                s.totalCount = 0;
                s.hasMore = NO;
            }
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
        } else {
            FHSessionsViewController *listVC = [FHSessionsViewController new];
            listVC.onChange = ^{ [weakSelf reloadAccount]; };
            [self.navigationController pushViewController:listVC animated:YES];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.pcs.count) {
        [self reloadPcsReset:NO];
        [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    FHPcViewController *detail = [[FHPcViewController alloc] initWithPc:self.pcs[ip.row]];
    detail.onChange = ^{
        [weakSelf reloadAccount];
        if (weakSelf.currentMode == FHListModeFavorites) [weakSelf reloadPcsReset:YES];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

@end
