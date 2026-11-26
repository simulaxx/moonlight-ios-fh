//
//  FHViewController.m
//  Moonlight (форк FogHub)
//

#import "FHViewController.h"
#import "FHPcViewController.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "FHPingService.h"
#import "FHGamesViewController.h"
#import "FHImageCache.h"
#import "FHAutoPair.h"
#import "FHLogViewController.h"

typedef NS_ENUM(NSInteger, FHSection) { FHSectionAccount = 0, FHSectionSession, FHSectionPcs, FHSectionLogout, FHSectionCount };

@interface FHViewController () <UISearchBarDelegate>
@property (nonatomic, strong) UISegmentedControl *modeControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) NSMutableArray<FHPc *> *pcs;
@property (nonatomic, strong) NSArray<FHSession *> *activeSessions;
@property (nonatomic, strong) NSArray<FHRateLink *> *rateLinks;
@property (nonatomic, strong) UIButton *gameButton;
@property (nonatomic, strong, nullable) FHGame *gameFilter;   // Фильтр списка ПК по игре (/game/preview)
@property (nonatomic, strong) NSTimer *pingTimer;
@property (nonatomic) NSInteger page;
@property (nonatomic) BOOL hasMore, loading;
@property (nonatomic) NSInteger pendingBookPcId;
@property (nonatomic, copy) NSString *pendingBookPin;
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
    self.page = 1;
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
    [self updateGameButton];
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[self.modeControl, self.searchBar, self.gameButton]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 6;
    header.layoutMargins = UIEdgeInsetsMake(8, 16, 4, 16);
    header.layoutMarginsRelativeArrangement = YES;
    header.frame = CGRectMake(0, 0, self.view.bounds.size.width, 140);
    self.tableView.tableHeaderView = header;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadAll) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pingUpdated:) name:FHPingUpdatedNotification object:nil];
    [self reloadAll];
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
        self.pendingBookPcId = 0;
        __weak FHViewController *weakSelf = self;
        [[FHClient shared] fetchPc:pcId completion:^(FHPc *pc, NSError *err) {
            [FHActions confirmBookPcId:pcId name:pc.name price:pc.priceRubPerHour pin:weakSelf.pendingBookPin from:weakSelf
                            completion:^(BOOL booked, NSString *address) { [weakSelf reloadAccount]; }];
        }];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.pingTimer invalidate];
    self.pingTimer = nil;
    [[FHPingService shared] cancelPending];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (FHListMode)mode {
    switch (self.modeControl.selectedSegmentIndex) {
        case 1: return FHListModeAll;
        case 2: return FHListModeFavorites;
        default: return FHListModeFH;
    }
}

#pragma mark - Загрузка

- (void)reloadAll {
    [self reloadAccount];
    [self reloadPcsReset:YES];
}

- (void)reloadAccount {
    FHClient *c = [FHClient shared];
    if (![FHKeychain hasCredentials] && !c.loggedIn) {
        self.activeSessions = @[]; self.rateLinks = @[];
        [self.tableView reloadData];
        return;
    }
    __weak FHViewController *weakSelf = self;
    [c fetchBalance:^(NSString *balance, NSError *err) {
        [weakSelf.tableView reloadData];
        if (err.code == 401) return;
        [c fetchSessions:^(NSArray<FHSession *> *sessions, NSError *e2) {
            weakSelf.activeSessions = [sessions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"active == YES"]] ?: @[];
            [c fetchRateLinks:^(NSArray<FHRateLink *> *links, NSError *e3) {
                weakSelf.rateLinks = links ?: @[];
                [weakSelf.tableView reloadData];
            }];
        }];
    }];
}

- (void)reloadPcsReset:(BOOL)reset {
    if (self.loading) return;
    if (reset) { self.page = 1; }
    if ([self mode] == FHListModeFavorites && ![FHKeychain hasCredentials] && ![FHClient shared].loggedIn) {
        [self.pcs removeAllObjects]; self.hasMore = NO;
        [self.tableView reloadData];
        [self.refreshControl endRefreshing];
        return;
    }
    self.loading = YES;
    __weak FHViewController *weakSelf = self;
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    void (^done)(NSArray<FHPc *> *, BOOL, NSError *) = ^(NSArray<FHPc *> *pcs, BOOL hasMore, NSError *err) {
        FHViewController *s = weakSelf; if (!s) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (err) { [FHActions showError:err.localizedDescription from:s]; return; }
        if (reset) [s.pcs removeAllObjects];
        [s.pcs addObjectsFromArray:pcs];
        s.hasMore = hasMore;
        [s.tableView reloadData];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf pingVisible:NO]; });
    };
    if (self.gameFilter) {
        [[FHClient shared] fetchPcsForGame:self.gameFilter.gameId mode:[self mode] page:self.page search:q completion:done];
    } else {
        [[FHClient shared] fetchList:[self mode] page:self.page search:q completion:done];
    }
}

- (void)modeChanged { [self reloadPcsReset:YES]; }

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self reloadPcsReset:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @"";
    [searchBar resignFirstResponder];
    [self reloadPcsReset:YES];
}

#pragma mark - Фильтр по играм

- (void)updateGameButton {
    UIButtonConfiguration *cfg = self.gameButton.configuration;
    cfg.title = self.gameFilter ? [NSString stringWithFormat:@"Игра: %@", self.gameFilter.name] : @"Игра: любая - выбрать…";
    cfg.subtitle = self.gameFilter ? @"Показаны ПК с этой игрой · нажмите, чтобы сменить или сбросить" : nil;
    UIImage *logo = self.gameFilter.logoURL ? [[FHImageCache shared] cachedImageForURL:self.gameFilter.logoURL] : nil;
    cfg.image = logo ? [FHImageCache thumbnail:logo size:CGSizeMake(53, 20)] : [UIImage systemImageNamed:@"gamecontroller"];
    self.gameButton.configuration = cfg;
    self.gameButton.accessibilityLabel = cfg.title;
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
    switch (section) {
        case FHSectionAccount: return 2;
        case FHSectionLogout: return ([FHKeychain hasCredentials] || [FHClient shared].loggedIn) ? 1 : 0;
        case FHSectionSession: return (NSInteger)(self.activeSessions.count + self.rateLinks.count);
        case FHSectionPcs: return (NSInteger)self.pcs.count + (self.hasMore ? 1 : 0);
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHSectionAccount: return @"Аккаунт";
        case FHSectionSession: return (self.activeSessions.count + self.rateLinks.count) ? @"Сессия" : nil;
        case FHSectionPcs: return @"Компьютеры";
    }
    return nil;
}


- (UITableViewCell *)cellWithId:(NSString *)rid style:(UITableViewCellStyle)style {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:rid];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:rid];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.accessoryType = UITableViewCellAccessoryNone;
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
        if (ip.row == [self tableView:tableView numberOfRowsInSection:FHSectionAccount] - 1) {
            cell.textLabel.text = @"Журнал диагностики";
            cell.detailTextLabel.text = nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if ([FHKeychain hasCredentials] || c.loggedIn) {
            cell.textLabel.text = @"Баланс";
            cell.detailTextLabel.text = c.lastBalance ? [NSString stringWithFormat:@"%@ ₽", c.lastBalance] : @"…";
        } else {
            cell.textLabel.text = @"Войти в FogHub";
            cell.textLabel.textColor = self.view.tintColor;
            cell.detailTextLabel.text = nil;
        }
        return cell;
    }
    if (ip.section == FHSectionLogout) {
        UITableViewCell *cell = [self cellWithId:@"acc" style:UITableViewCellStyleValue1];
        cell.textLabel.text = @"Выйти и удалить пароль";
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.detailTextLabel.text = nil;
        return cell;
    }
    if (ip.section == FHSectionSession) {
        UITableViewCell *cell = [self cellWithId:@"ses" style:UITableViewCellStyleSubtitle];
        if ((NSUInteger)ip.row < self.activeSessions.count) {
            FHSession *s = self.activeSessions[ip.row];
            cell.textLabel.text = [NSString stringWithFormat:@"▶️ %@ - активна", s.pcName];
            cell.detailTextLabel.text = @"Нажмите, чтобы завершить или открыть в Moonlight";
        } else {
            FHRateLink *l = self.rateLinks[ip.row - self.activeSessions.count];
            cell.textLabel.text = [NSString stringWithFormat:@"⭐️ %@", l.text.length ? l.text : @"Оценить сессию"];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Сессия %ld", (long)l.sessionId];
        }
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
    NSString *price = pc.priceRubPerHour > 0 ? [NSString stringWithFormat:@" · %ld ₽/ч", (long)pc.priceRubPerHour] : @"";
    cell.textLabel.text = [NSString stringWithFormat:@"%@ %@%@", [FHViewController dotFor:pc], pc.name, price];
    NSMutableArray *bits = [NSMutableArray array];
    [bits addObject:pc.bookable ? @"свободен" : (pc.status.length ? pc.status.lowercaseString : @"?")];
    if (pc.specs.length) [bits addObject:pc.specs];
    if (pc.city.length) [bits addObject:pc.city];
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
    if (ip.section == FHSectionAccount) {
        BOOL hasAcc = [FHKeychain hasCredentials] || [FHClient shared].loggedIn;
        if (ip.row == [self tableView:tableView numberOfRowsInSection:FHSectionAccount] - 1) {
            [FHLogViewController presentFrom:self];
        } else if (ip.row == 0 && !hasAcc) {
            [FHActions presentLoginFrom:self completion:^(BOOL ok) { if (ok) [weakSelf reloadAll]; }];
        } else {
            [self reloadAccount];
        }
        return;
    }
    if (ip.section == FHSectionLogout) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Выйти из аккаунта?" message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Выйти" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHViewController *s = weakSelf; if (!s) return;
            [[FHClient shared] logout];
            s.activeSessions = @[]; s.rateLinks = @[];
            [s.tableView reloadData];
        }]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    if (ip.section == FHSectionSession) {
        if ((NSUInteger)ip.row < self.activeSessions.count) {
            FHSession *s = self.activeSessions[ip.row];
            UIAlertController *a = [UIAlertController alertControllerWithTitle:s.pcName message:@"Активная сессия" preferredStyle:UIAlertControllerStyleActionSheet];
            if (s.pcId > 0) {
                [a addAction:[UIAlertAction actionWithTitle:@"Открыть ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                    void (^go)(NSString *) = ^(NSString *address) {
                        NSString *plain = [FHActions plainAddress:address];
                        FHMoonlightBridge *b = [FHMoonlightBridge shared];
                        TemporaryHost *h = b.hostForAddress ? b.hostForAddress(plain) : nil;
                        if (h && b.openHost) b.openHost(h);            // Хост уже добавлен в Moonlight: сразу открываем список приложений
                        else [FHActions addToMoonlight:plain pcId:s.pcId];
                    };
                    NSString *known = [[FHClient shared] bestMoonlightAddress:s.pcId];
                    if (known) { go(known); return; }
                    [[FHClient shared] fetchPreview:s.pcId completion:^(FHPc *pc, NSArray *games, NSError *err) {
                        NSString *addr = [[FHClient shared] bestMoonlightAddress:s.pcId];
                        if (addr) go(addr);
                        else [FHActions showError:err.localizedDescription ?: @"Адрес Moonlight не найден" from:weakSelf];
                    }];
                }]];
            }
            [a addAction:[UIAlertAction actionWithTitle:@"Завершить сессию…" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
                [FHActions confirmCloseSession:s from:weakSelf completion:^(BOOL ok) { [weakSelf reloadAccount]; }];
            }]];
            [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
            a.popoverPresentationController.sourceView = cell ?: self.view;
            a.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
            [self presentViewController:a animated:YES completion:nil];
        } else {
            FHRateLink *l = self.rateLinks[ip.row - self.activeSessions.count];
            [FHActions askRateSession:l.sessionId title:l.text from:self completion:^(BOOL ok) { [weakSelf reloadAccount]; }];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.pcs.count) {
        self.page += 1;
        [self reloadPcsReset:NO];
        return;
    }
    FHPcViewController *detail = [[FHPcViewController alloc] initWithPc:self.pcs[ip.row]];
    detail.onChange = ^{ [weakSelf reloadAccount]; };
    [self.navigationController pushViewController:detail animated:YES];
}

@end
