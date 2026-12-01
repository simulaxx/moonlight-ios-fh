//
//  FHGamesViewController.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHGamesViewController.h"
#import "FHClient.h"
#import "FHImageCache.h"
#import "FHActions.h"

static const CGSize kLogo = {92, 35};   // Уменьшенная обложка Steam 231x87
static const NSInteger kGamesPerPage = 24;

static NSString * _Nullable FHThumbnailURLForGame(FHGame *g) {
    NSString *url = [g preferredThumbnailURL];
    if (url.length > 0) return url;
    if (g.urlCapsuleImage.length > 0) return g.urlCapsuleImage;
    if (g.urlImage.length > 0) return g.urlImage;
    if (g.logoURL.length > 0) return g.logoURL;
    return [[FHClient shared] cachedLogoForGameId:g.gameId];
}

static NSString * _Nullable FHHeaderURLForGame(FHGame *g) {
    NSString *url = [g preferredHeaderURL];
    if (url.length > 0) return url;
    if (g.urlImage.length > 0) return g.urlImage;
    if (g.urlCapsuleImage.length > 0) return g.urlCapsuleImage;
    if (g.logoURL.length > 0) return g.logoURL;
    return [[FHClient shared] cachedLogoForGameId:g.gameId];
}

#pragma mark - Каталог и список игр

@interface FHGamesViewController () <UISearchBarDelegate>
@property (nonatomic) BOOL searchMode;
@property (nonatomic, strong) NSArray<FHGame *> *all;       // Полный список для локального фильтра
@property (nonatomic, strong) NSMutableArray<FHGame *> *rows;
@property (nonatomic, strong, nullable) UISegmentedControl *modeControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UIStackView *headerStack;
@property (nonatomic) NSInteger currentMode;
@property (nonatomic) NSInteger page;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) BOOL hasMore, loading;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic, strong, nullable) NSTimer *debounce;
@end

@implementation FHGamesViewController

- (instancetype)initForSearch {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _searchMode = YES;
        _currentMode = FHGameListModeAll;
        _totalCount = -1;
        _rows = [NSMutableArray array];
        self.title = @"Игры";
    }
    return self;
}

- (instancetype)initWithGames:(NSArray<FHGame *> *)games title:(NSString *)title {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _all = [(games ?: @[]) sortedArrayUsingComparator:^NSComparisonResult(FHGame *a, FHGame *b) {
            BOOL aHas = (FHThumbnailURLForGame(a).length > 0);
            BOOL bHas = (FHThumbnailURLForGame(b).length > 0);
            if (aHas != bHas) return aHas ? NSOrderedAscending : NSOrderedDescending;
            return [a.name localizedCaseInsensitiveCompare:b.name];
        }];
        _rows = [_all mutableCopy];
        _totalCount = (NSInteger)_all.count;
        self.title = title;
    }
    return self;
}

- (void)dealloc {
    [_debounce invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64.0;

    self.searchBar = [[UISearchBar alloc] init];
    self.searchBar.placeholder = self.searchMode ? @"Название игры" : @"Фильтр по названию, тегу или лаунчеру";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchBar.delegate = self;

    if (self.searchMode) {
        self.modeControl = [[UISegmentedControl alloc] initWithItems:@[@"Все", @"Популярные", @"Новинки", @"Избранные"]];
        self.modeControl.selectedSegmentIndex = 0;
        self.modeControl.apportionsSegmentWidthsByContent = YES;
        [self.modeControl addTarget:self action:@selector(modeChanged) forControlEvents:UIControlEventValueChanged];
        self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.modeControl, self.searchBar]];

        self.refreshControl = [[UIRefreshControl alloc] init];
        [self.refreshControl addTarget:self action:@selector(pullToRefresh) forControlEvents:UIControlEventValueChanged];
    } else {
        self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.searchBar]];
    }
    self.headerStack.axis = UILayoutConstraintAxisVertical;
    self.headerStack.spacing = 6;
    self.headerStack.layoutMargins = UIEdgeInsetsMake(6, 12, 4, 12);
    self.headerStack.layoutMarginsRelativeArrangement = YES;
    CGFloat w = MAX(self.view.bounds.size.width, 320.0);
    self.headerStack.frame = CGRectMake(0, 0, w, self.searchMode ? 96.0 : 56.0);
    self.tableView.tableHeaderView = self.headerStack;
    [self updateHeaderLayout];

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(close)];
    }
    if (self.searchMode) [self load:YES];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateHeaderLayout];
}

- (void)updateHeaderLayout {
    if (!self.headerStack) return;
    CGFloat w = self.tableView.bounds.size.width;
    if (w <= 0) return;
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

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)trimmedQuery {
    return [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

- (BOOL)needsAuthForFavoritesWithQuery:(NSString *)q {
    return self.searchMode && q.length < 3 && self.currentMode == FHGameListModeFavorites && ![FHClient shared].hasStoredAuth;
}

- (void)pullToRefresh {
    [self.debounce invalidate];
    [self load:YES];
}

- (void)modeChanged {
    switch (self.modeControl.selectedSegmentIndex) {
        case 1: self.currentMode = FHGameListModePopular; break;
        case 2: self.currentMode = FHGameListModeNew; break;
        case 3: self.currentMode = FHGameListModeFavorites; break;
        default: self.currentMode = FHGameListModeAll; break;
    }
    [self.debounce invalidate];
    if ([self trimmedQuery].length >= 3) {
        self.searchBar.text = @"";
    }
    [self.rows removeAllObjects];
    self.hasMore = NO;
    self.totalCount = -1;
    self.loadError = nil;
    [self load:YES];
}

- (void)load:(BOOL)reset {
    if (!self.searchMode) return;
    if (!reset && self.loading) return;

    NSString *q = [self trimmedQuery];
    if ([self needsAuthForFavoritesWithQuery:q]) {
        ++self.requestToken;
        self.loading = NO;
        self.page = 1;
        [self.rows removeAllObjects];
        self.hasMore = NO;
        self.totalCount = 0;
        self.loadError = nil;
        [self.refreshControl endRefreshing];
        [self.tableView reloadData];
        return;
    }

    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    self.loadError = nil;
    if (reset && self.rows.count == 0) {
        [self.tableView reloadData];
    }

    __weak FHGamesViewController *weakSelf = self;
    if (q.length >= 3) {
        [[FHClient shared] searchGamesQuery:q page:targetPage completion:^(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error) {
            FHGamesViewController *s = weakSelf;
            if (!s || s.requestToken != token) return;
            s.loading = NO;
            [s.refreshControl endRefreshing];
            if (error || !games) {
                NSString *msg = error.localizedDescription ?: @"Не удалось выполнить поиск игр";
                if (reset && s.rows.count == 0) {
                    s.loadError = msg;
                    [s.tableView reloadData];
                } else {
                    [s.tableView reloadData];
                    if (s.view.window) [FHActions showError:msg from:s];
                }
                return;
            }
            NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
            if (reset) {
                [s.rows removeAllObjects];
            } else {
                for (FHGame *existing in s.rows) [seen addObject:@(existing.gameId)];
            }
            NSUInteger added = 0;
            for (FHGame *g in games) {
                if ([seen containsObject:@(g.gameId)]) continue;
                [seen addObject:@(g.gameId)];
                [s.rows addObject:g];
                added++;
            }
            s.page = targetPage;
            s.totalCount = -1;
            s.hasMore = hasMore && (reset ? games.count > 0 : added > 0);
            s.loadError = nil;
            [s.tableView reloadData];
        }];
    } else {
        NSString *nameFilter = q.length > 0 ? q : nil;
        [[FHClient shared] fetchGamesWithMode:self.currentMode name:nameFilter page:targetPage perPage:kGamesPerPage
                                   completion:^(FHGameListPage * _Nullable pageResult, NSError * _Nullable error) {
            FHGamesViewController *s = weakSelf;
            if (!s || s.requestToken != token) return;
            s.loading = NO;
            [s.refreshControl endRefreshing];
            if (error || !pageResult) {
                NSString *msg = error.localizedDescription ?: @"Не удалось загрузить каталог игр";
                if (reset && s.rows.count == 0) {
                    s.loadError = msg;
                    [s.tableView reloadData];
                } else {
                    [s.tableView reloadData];
                    if (s.view.window) [FHActions showError:msg from:s];
                }
                return;
            }
            s.page = targetPage;
            if (reset) [s.rows removeAllObjects];
            [s.rows addObjectsFromArray:pageResult.items];
            s.totalCount = pageResult.totalCount;
            s.hasMore = pageResult.hasMore;
            s.loadError = nil;
            [s.tableView reloadData];
        }];
    }
}

- (void)applyLocalFilter:(NSString *)text {
    NSString *q = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (q.length == 0) {
        self.rows = [self.all mutableCopy];
    } else {
        NSMutableArray<FHGame *> *filtered = [NSMutableArray array];
        for (FHGame *g in self.all) {
            if ([g.name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                (g.nameOriginal.length && [g.nameOriginal rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                (g.launcherType.length && [g.launcherType rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound)) {
                [filtered addObject:g];
                continue;
            }
            for (FHTag *tag in g.tags) {
                if (tag.name.length && [tag.name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    [filtered addObject:g];
                    break;
                }
            }
        }
        self.rows = filtered;
    }
    [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)text {
    if (!self.searchMode) {
        [self applyLocalFilter:text];
        return;
    }
    [self.debounce invalidate];
    __weak FHGamesViewController *weakSelf = self;
    self.debounce = [NSTimer scheduledTimerWithTimeInterval:0.45 repeats:NO block:^(NSTimer *t) {
        FHGamesViewController *s = weakSelf;
        if (!s) return;
        [s load:YES];
    }];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    if (self.searchMode) {
        [self.debounce invalidate];
        [self load:YES];
    }
}

#pragma mark - Таблица

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if ([self needsAuthForFavoritesWithQuery:[self trimmedQuery]]) return 1;
    if (self.rows.count == 0) return 1;
    return (NSInteger)self.rows.count + (self.searchMode && self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (!self.searchMode) {
        return [NSString stringWithFormat:@"%lu из %lu", (unsigned long)self.rows.count, (unsigned long)self.all.count];
    }
    if ([self needsAuthForFavoritesWithQuery:[self trimmedQuery]]) return nil;
    if (self.totalCount >= 0) {
        return [NSString stringWithFormat:@"Игр в каталоге: %ld", (long)self.totalCount];
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSString *q = [self trimmedQuery];
    if ([self needsAuthForFavoritesWithQuery:q]) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.textLabel.text = @"Войдите в FogHub для просмотра избранных игр";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (self.rows.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.searchMode && self.loading) {
            cell.textLabel.text = @"Загрузка…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else if (self.searchMode && self.loadError.length) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка загрузки: %@ (нажмите, чтобы повторить)", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cell.textLabel.text = @"Игры не найдены";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }
    if ((NSUInteger)ip.row >= self.rows.count) {
        UITableViewCell *more = [tableView dequeueReusableCellWithIdentifier:@"more"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        more.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        more.textLabel.textColor = self.view.tintColor;
        more.accessoryType = UITableViewCellAccessoryNone;
        more.selectionStyle = UITableViewCellSelectionStyleDefault;
        return more;
    }

    FHGame *g = self.rows[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"game"];
    cell.textLabel.text = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 1;

    NSMutableArray<NSString *> *bits = [NSMutableArray array];
    if (g.launcherType.length) [bits addObject:g.launcherType];
    if (g.fhPcCount >= 0) [bits addObject:[NSString stringWithFormat:@"FH: %ld ПК", (long)g.fhPcCount]];
    if (g.pcCount >= 0) [bits addObject:[NSString stringWithFormat:@"всего %ld", (long)g.pcCount]];
    if (g.ratingMetacritic && g.ratingMetacritic.integerValue > 0) {
        [bits addObject:[NSString stringWithFormat:@"Metacritic: %ld", (long)g.ratingMetacritic.integerValue]];
    }
    if (g.tags.count > 0) {
        NSMutableArray<NSString *> *tagNames = [NSMutableArray array];
        NSUInteger limit = MIN(g.tags.count, (NSUInteger)3);
        for (NSUInteger i = 0; i < limit; i++) {
            NSString *tn = g.tags[i].name;
            if (tn.length) [tagNames addObject:tn];
        }
        if (tagNames.count > 0) [bits addObject:[tagNames componentsJoinedByString:@", "]];
    }
    cell.detailTextLabel.text = bits.count ? [bits componentsJoinedByString:@" · "] : nil;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = self.onPick ? UITableViewCellAccessoryDetailDisclosureButton : UITableViewCellAccessoryDisclosureIndicator;

    NSString *logoURL = FHThumbnailURLForGame(g);
    UIImage *cached = logoURL.length ? [[FHImageCache shared] cachedImageForURL:logoURL] : nil;
    cell.imageView.image = [FHImageCache thumbnail:cached size:kLogo];
    if (!cached && logoURL.length) {
        NSInteger gid = g.gameId;
        __weak FHGamesViewController *weakSelf = self;
        [[FHImageCache shared] imageForURL:logoURL completion:^(UIImage * _Nullable img) {
            FHGamesViewController *s = weakSelf;
            if (!s || !img) return;
            UITableViewCell *c = [s.tableView cellForRowAtIndexPath:ip];
            if (c && (NSUInteger)ip.row < s.rows.count && s.rows[ip.row].gameId == gid) {
                c.imageView.image = [FHImageCache thumbnail:img size:kLogo];
            }
        }];
    }
    return cell;
}

- (void)finishPickWithGame:(FHGame *)g {
    if (!self.onPick) return;
    void (^pick)(FHGame *) = self.onPick;
    if (self.navigationController.viewControllers.firstObject == self && self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:^{ pick(g); }];
    } else if (self.navigationController) {
        NSArray<UIViewController *> *vcs = self.navigationController.viewControllers;
        NSUInteger idx = [vcs indexOfObject:self];
        if (idx != NSNotFound && idx > 0) {
            [self.navigationController popToViewController:vcs[idx - 1] animated:YES];
        } else {
            [self.navigationController popViewControllerAnimated:YES];
        }
        id<UIViewControllerTransitionCoordinator> tc = self.navigationController.transitionCoordinator;
        if (tc) {
            [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                if (!ctx.isCancelled) pick(g);
            }];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ pick(g); });
        }
    } else if (self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:^{ pick(g); }];
    } else {
        pick(g);
    }
}

- (void)openDetailForGame:(FHGame *)g {
    FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:g];
    if (self.onPick) {
        detail.pickButtonTitle = self.searchMode ? @"Выбрать игру для фильтра ПК" : @"Выбрать эту игру";
        __weak FHGamesViewController *weakSelf = self;
        detail.onPick = ^(FHGame *picked) {
            [weakSelf finishPickWithGame:picked];
        };
    }
    if (self.navigationController) {
        [self.navigationController pushViewController:detail animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:detail];
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)ip {
    if ([self needsAuthForFavoritesWithQuery:[self trimmedQuery]] || self.rows.count == 0) return;
    if ((NSUInteger)ip.row >= self.rows.count) return;
    [self openDetailForGame:self.rows[ip.row]];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if ([self needsAuthForFavoritesWithQuery:[self trimmedQuery]]) return;
    if (self.rows.count == 0) {
        if (self.searchMode && self.loadError.length && !self.loading) {
            [self load:YES];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.rows.count) {
        [self load:NO];
        [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    FHGame *g = self.rows[ip.row];
    if (self.onPick) {
        [self finishPickWithGame:g];
    } else {
        [self openDetailForGame:g];
    }
}

@end

#pragma mark - Детальная карточка игры

typedef NS_ENUM(NSInteger, FHGameDetailSection) {
    FHGameDetailSectionInfo = 0,
    FHGameDetailSectionTags,
    FHGameDetailSectionDescription,
    FHGameDetailSectionAction,
    FHGameDetailSectionCount
};

@interface FHGameDetailViewController ()
@property (nonatomic, strong) FHGame *game;
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIImageView *bannerImageView;
@property (nonatomic, copy, nullable) NSString *loadedBannerURL;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *infoRows;
@property (nonatomic, copy, nullable) NSString *tagsText;
@property (nonatomic, copy, nullable) NSString *descText;
@property (nonatomic) BOOL loading, hasLoadedView;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic) NSUInteger requestToken;
@end

@implementation FHGameDetailViewController

- (instancetype)initWithGame:(FHGame *)game {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _game = game;
        _infoRows = @[];
        self.title = game.name.length ? game.name : [NSString stringWithFormat:@"Игра #%ld", (long)game.gameId];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 48.0;

    UIBarButtonItem *refreshBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refresh)];
    refreshBtn.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refreshBtn;

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(closeTapped)];
    }

    self.headerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(self.view.bounds.size.width, 320.0), 180.0)];
    self.bannerImageView = [[UIImageView alloc] init];
    self.bannerImageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.bannerImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.bannerImageView.clipsToBounds = YES;
    self.bannerImageView.layer.cornerRadius = 12.0;
    self.bannerImageView.backgroundColor = [UIColor tertiarySystemFillColor];
    [self.headerView addSubview:self.bannerImageView];

    NSLayoutConstraint *preferredWidth = [self.bannerImageView.widthAnchor constraintEqualToAnchor:self.headerView.widthAnchor constant:-32.0];
    preferredWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [self.bannerImageView.centerXAnchor constraintEqualToAnchor:self.headerView.centerXAnchor],
        [self.bannerImageView.topAnchor constraintEqualToAnchor:self.headerView.topAnchor constant:12.0],
        [self.bannerImageView.bottomAnchor constraintEqualToAnchor:self.headerView.bottomAnchor constant:-4.0],
        [self.bannerImageView.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.headerView.leadingAnchor constant:16.0],
        [self.bannerImageView.trailingAnchor constraintLessThanOrEqualToAnchor:self.headerView.trailingAnchor constant:-16.0],
        [self.bannerImageView.widthAnchor constraintLessThanOrEqualToConstant:360.0],
        preferredWidth,
        [self.bannerImageView.heightAnchor constraintEqualToAnchor:self.bannerImageView.widthAnchor multiplier:(215.0 / 460.0)],
    ]];

    [self updateHeaderBanner];
    [self rebuild];
    [self refresh];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateHeaderLayout];
}

- (void)updateHeaderLayout {
    if (!self.tableView.tableHeaderView) return;
    CGFloat w = self.tableView.bounds.size.width;
    if (w <= 0) return;
    CGSize fit = [self.headerView systemLayoutSizeFittingSize:CGSizeMake(w, UILayoutFittingCompressedSize.height)
                                 withHorizontalFittingPriority:UILayoutPriorityRequired
                                       verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(self.headerView.frame.size.height - fit.height) > 1.0 || fabs(self.headerView.frame.size.width - w) > 1.0) {
        CGRect f = self.headerView.frame;
        f.size = CGSizeMake(w, fit.height);
        self.headerView.frame = f;
        self.tableView.tableHeaderView = self.headerView;
    }
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateHeaderBanner {
    NSString *headerURL = FHHeaderURLForGame(self.game);
    if (headerURL.length == 0) {
        self.loadedBannerURL = nil;
        self.bannerImageView.image = nil;
        self.tableView.tableHeaderView = nil;
        return;
    }
    if (self.tableView.tableHeaderView != self.headerView) {
        self.tableView.tableHeaderView = self.headerView;
    }
    [self updateHeaderLayout];

    if ([self.loadedBannerURL isEqualToString:headerURL] && self.bannerImageView.image != nil) {
        return;
    }
    UIImage *cached = [[FHImageCache shared] cachedImageForURL:headerURL];
    if (cached) {
        self.bannerImageView.image = cached;
        self.loadedBannerURL = headerURL;
        return;
    }
    NSString *thumbURL = FHThumbnailURLForGame(self.game);
    if (thumbURL.length && ![thumbURL isEqualToString:headerURL] && !self.bannerImageView.image) {
        UIImage *thumbCached = [[FHImageCache shared] cachedImageForURL:thumbURL];
        if (thumbCached) self.bannerImageView.image = thumbCached;
    }

    NSString *targetURL = [headerURL copy];
    __weak FHGameDetailViewController *weakSelf = self;
    [[FHImageCache shared] imageForURL:targetURL completion:^(UIImage * _Nullable img) {
        FHGameDetailViewController *s = weakSelf;
        if (!s || !img) return;
        NSString *curURL = FHHeaderURLForGame(s.game);
        if ([curURL isEqualToString:targetURL]) {
            s.bannerImageView.image = img;
            s.loadedBannerURL = targetURL;
        }
    }];
}

- (void)refresh {
    if (self.game.gameId <= 0) return;
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    self.loadError = nil;
    [self rebuild];

    __weak FHGameDetailViewController *weakSelf = self;
    [[FHClient shared] fetchGameView:self.game.gameId completion:^(FHGame * _Nullable loaded, NSError * _Nullable err) {
        FHGameDetailViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loading = NO;
        if (err || !loaded) {
            s.loadError = err.localizedDescription ?: @"Не удалось загрузить данные игры";
            [s rebuild];
            return;
        }
        if (!loaded.launcherType.length && s.game.launcherType.length) {
            loaded.launcherType = s.game.launcherType;
        }
        s.game = loaded;
        s.hasLoadedView = YES;
        s.loadError = nil;
        if (loaded.name.length) s.title = loaded.name;
        [s updateHeaderBanner];
        [s rebuild];
    }];
}

- (void)rebuild {
    FHGame *g = self.game;
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    if (g.name.length) [rows addObject:@[@"Название", g.name]];
    if (g.nameOriginal.length && ![g.nameOriginal isEqualToString:g.name]) {
        [rows addObject:@[@"Оригинальное название", g.nameOriginal]];
    }
    if (g.launcherType.length) [rows addObject:@[@"Лаунчер", g.launcherType]];
    if (g.ratingMetacritic && g.ratingMetacritic.integerValue > 0) {
        [rows addObject:@[@"Metacritic", [NSString stringWithFormat:@"%ld / 100", (long)g.ratingMetacritic.integerValue]]];
    }
    if (g.dateRelease.length) [rows addObject:@[@"Дата выхода", g.dateRelease]];
    if (g.fhPcCount >= 0) [rows addObject:@[@"ПК на FogHub", [NSString stringWithFormat:@"%ld", (long)g.fhPcCount]]];
    if (g.pcCount >= 0) [rows addObject:@[@"Всего ПК", [NSString stringWithFormat:@"%ld", (long)g.pcCount]]];
    if (g.favoriteCount > 0 || self.hasLoadedView) {
        [rows addObject:@[@"В избранном", [NSString stringWithFormat:@"%ld", (long)g.favoriteCount]]];
    }
    self.infoRows = rows;

    NSMutableArray<NSString *> *tagNames = [NSMutableArray array];
    for (FHTag *tag in g.tags) {
        if (tag.name.length) [tagNames addObject:tag.name];
    }
    self.tagsText = tagNames.count ? [tagNames componentsJoinedByString:@", "] : nil;

    NSString *desc = [[g.gameDescription stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.descText = desc.length ? desc : nil;

    [self.tableView reloadData];
}

#pragma mark - Таблица карточки игры

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHGameDetailSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHGameDetailSectionInfo:
            return (NSInteger)self.infoRows.count + ((self.loading || self.loadError.length > 0) ? 1 : 0);
        case FHGameDetailSectionTags:
            return self.tagsText.length ? 1 : 0;
        case FHGameDetailSectionDescription:
            return self.descText.length ? 1 : 0;
        case FHGameDetailSectionAction:
            return self.onPick ? 1 : 0;
        default:
            return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHGameDetailSectionTags:
            return self.tagsText.length ? @"Теги" : nil;
        case FHGameDetailSectionDescription:
            return self.descText.length ? @"Описание" : nil;
        default:
            return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHGameDetailSectionInfo) {
        if ((NSUInteger)ip.row >= self.infoRows.count) {
            UITableViewCell *status = [tableView dequeueReusableCellWithIdentifier:@"status"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"status"];
            status.textLabel.numberOfLines = 0;
            if (self.loading) {
                status.textLabel.text = @"Загрузка полных данных…";
                status.textLabel.textColor = [UIColor secondaryLabelColor];
                status.selectionStyle = UITableViewCellSelectionStyleNone;
            } else {
                status.textLabel.text = [NSString stringWithFormat:@"Ошибка загрузки: %@ (нажмите, чтобы повторить)", self.loadError ?: @""];
                status.textLabel.textColor = [UIColor systemRedColor];
                status.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            return status;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
        cell.textLabel.text = self.infoRows[ip.row][0];
        cell.detailTextLabel.text = self.infoRows[ip.row][1];
        cell.detailTextLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (ip.section == FHGameDetailSectionTags || ip.section == FHGameDetailSectionDescription) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"text"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"text"];
        cell.textLabel.text = (ip.section == FHGameDetailSectionTags) ? self.tagsText : self.descText;
        cell.textLabel.textColor = (ip.section == FHGameDetailSectionTags) ? [UIColor secondaryLabelColor] : [UIColor labelColor];
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    UITableViewCell *act = [tableView dequeueReusableCellWithIdentifier:@"act"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"act"];
    act.textLabel.text = self.pickButtonTitle.length ? self.pickButtonTitle : @"Выбрать игру для фильтра ПК";
    act.textLabel.textColor = self.view.tintColor;
    act.textLabel.textAlignment = NSTextAlignmentCenter;
    act.textLabel.numberOfLines = 0;
    act.selectionStyle = UITableViewCellSelectionStyleDefault;
    return act;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHGameDetailSectionInfo && (NSUInteger)ip.row >= self.infoRows.count) {
        if (!self.loading && self.loadError.length) [self refresh];
        return;
    }
    if (ip.section == FHGameDetailSectionAction && self.onPick) {
        void (^pick)(FHGame *) = self.onPick;
        pick(self.game);
    }
}

@end
