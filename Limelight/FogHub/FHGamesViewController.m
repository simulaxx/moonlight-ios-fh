//
//  FHGamesViewController.m
//  Moonlight (форк FogHub)
//

#import "FHGamesViewController.h"
#import "FHClient.h"
#import "FHImageCache.h"
#import "FHActions.h"

static const CGSize kLogo = {92, 35};   // Уменьшенная обложка Steam 231x87

@interface FHGamesViewController () <UISearchBarDelegate>
@property (nonatomic) BOOL searchMode;
@property (nonatomic, strong) NSArray<FHGame *> *all;       // Полный список для локального фильтра
@property (nonatomic, strong) NSMutableArray<FHGame *> *rows;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic) NSInteger page;
@property (nonatomic) BOOL hasMore, loading;
@property (nonatomic, strong) NSTimer *debounce;
@end

@implementation FHGamesViewController

- (instancetype)initForSearch {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _searchMode = YES;
        _rows = [NSMutableArray array];
        self.title = @"Игры";
    }
    return self;
}

- (instancetype)initWithGames:(NSArray<FHGame *> *)games title:(NSString *)title {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _all = [games sortedArrayUsingComparator:^NSComparisonResult(FHGame *a, FHGame *b) {
            // Сначала игры с логотипами, затем по алфавиту
            if ((a.logoURL != nil) != (b.logoURL != nil)) return a.logoURL ? NSOrderedAscending : NSOrderedDescending;
            return [a.name localizedCaseInsensitiveCompare:b.name];
        }];
        _rows = [_all mutableCopy];
        self.title = title;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];
    self.searchBar.placeholder = self.searchMode ? @"Название игры" : @"Фильтр по названию";
    self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchBar.delegate = self;
    self.tableView.tableHeaderView = self.searchBar;
    self.tableView.rowHeight = 56;
    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(close)];
    }
    if (self.searchMode) [self load:YES];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.searchMode && self.rows.count == 0) [self.searchBar becomeFirstResponder];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)load:(BOOL)reset {
    if (self.loading) return;
    if (reset) { self.page = 1; }
    self.loading = YES;
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    __weak FHGamesViewController *weakSelf = self;
    [[FHClient shared] searchGames:q page:self.page completion:^(NSArray<FHGame *> *games, BOOL hasMore, NSError *error) {
        FHGamesViewController *s = weakSelf; if (!s) return;
        s.loading = NO;
        if (error) { [FHActions showError:error.localizedDescription from:s]; return; }
        if (reset) [s.rows removeAllObjects];
        [s.rows addObjectsFromArray:games];
        s.hasMore = hasMore;
        [s.tableView reloadData];
    }];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)text {
    if (!self.searchMode) {
        NSString *q = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        self.rows = q.length ? [[self.all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name CONTAINS[cd] %@", q]] mutableCopy] : [self.all mutableCopy];
        [self.tableView reloadData];
        return;
    }
    [self.debounce invalidate];
    __weak FHGamesViewController *weakSelf = self;
    self.debounce = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) { [weakSelf load:YES]; }];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    if (self.searchMode) { [self.debounce invalidate]; [self load:YES]; }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.rows.count + (self.searchMode && self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.searchMode) return nil;
    return [NSString stringWithFormat:@"%lu из %lu", (unsigned long)self.rows.count, (unsigned long)self.all.count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if ((NSUInteger)ip.row >= self.rows.count) {
        UITableViewCell *more = [tableView dequeueReusableCellWithIdentifier:@"more"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        more.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        more.textLabel.textColor = self.view.tintColor;
        return more;
    }
    FHGame *g = self.rows[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"game"];
    cell.textLabel.text = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
    NSMutableArray *bits = [NSMutableArray array];
    if (g.fhPcCount >= 0) [bits addObject:[NSString stringWithFormat:@"FH: %ld ПК", (long)g.fhPcCount]];
    if (g.pcCount >= 0) [bits addObject:[NSString stringWithFormat:@"всего %ld", (long)g.pcCount]];
    cell.detailTextLabel.text = [bits componentsJoinedByString:@" · "];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.selectionStyle = self.onPick ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.accessoryType = self.onPick ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    UIImage *cached = [[FHImageCache shared] cachedImageForURL:g.logoURL ?: @""];
    cell.imageView.image = [FHImageCache thumbnail:cached size:kLogo];
    if (!cached && g.logoURL) {
        NSInteger gid = g.gameId;
        [[FHImageCache shared] imageForURL:g.logoURL completion:^(UIImage *img) {
            UITableViewCell *c = [tableView cellForRowAtIndexPath:ip];
            if (img && c && (NSUInteger)ip.row < self.rows.count && self.rows[ip.row].gameId == gid) {
                c.imageView.image = [FHImageCache thumbnail:img size:kLogo];
            }
        }];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if ((NSUInteger)ip.row >= self.rows.count) { self.page += 1; [self load:NO]; return; }
    if (!self.onPick) return;
    FHGame *g = self.rows[ip.row];
    void (^pick)(FHGame *) = self.onPick;
    if (self.navigationController.viewControllers.firstObject == self && self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:^{ pick(g); }];
    } else {
        [self.navigationController popViewControllerAnimated:YES];
        pick(g);
    }
}

@end
