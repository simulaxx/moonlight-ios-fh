//
//  FHOperationsViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHOperationsViewController.h"
#import "FHClient.h"
#import "FHActions.h"

static const NSInteger kFHOperationsPerPage = 24;

@interface FHOperationsViewController ()
@property (nonatomic, strong) NSMutableArray<FHOperation *> *operations;
@property (nonatomic) NSInteger page;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@end

@implementation FHOperationsViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:style])) {
        _operations = [NSMutableArray array];
        _page = 1;
        _totalCount = -1;
        self.title = @"История операций";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"История операций";

    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                             target:self action:@selector(refreshTriggered)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refresh;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTriggered) forControlEvents:UIControlEventValueChanged];

    [self loadReset:YES];
}

- (void)refreshTriggered {
    [self loadReset:YES];
}

- (void)loadReset:(BOOL)reset {
    if (!reset && self.loading) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    if (reset && self.operations.count == 0) {
        self.loadError = nil;
    }
    [self.tableView reloadData];

    __weak FHOperationsViewController *weakSelf = self;
    [[FHClient shared] fetchOperationsWithType:nil
                                        dateIn:nil
                                          page:targetPage
                                       perPage:kFHOperationsPerPage
                                    completion:^(FHOperationListPage *pageResult, NSError *error) {
        FHOperationsViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (error || !pageResult) {
            NSString *msg = error.localizedDescription ?: @"Не удалось загрузить историю операций";
            if (s.operations.count == 0) {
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
        if (reset) [s.operations removeAllObjects];
        [s.operations addObjectsFromArray:pageResult.items];
        s.totalCount = pageResult.totalCount;
        s.hasMore = pageResult.hasMore;
        [s.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.operations.count == 0) return 1;
    return (NSInteger)self.operations.count + (self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.totalCount >= 0) {
        return [NSString stringWithFormat:@"Операции (%ld)", (long)self.totalCount];
    }
    return @"Операции";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.operations.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if (self.loading) {
            cell.textLabel.text = @"Загрузка операций…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = @"Операций пока нет";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    if ((NSUInteger)ip.row >= self.operations.count) {
        UITableViewCell *more = [tableView dequeueReusableCellWithIdentifier:@"more"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        more.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        more.textLabel.textColor = self.view.tintColor;
        more.accessoryView = nil;
        more.accessoryType = UITableViewCellAccessoryNone;
        more.selectionStyle = UITableViewCellSelectionStyleDefault;
        return more;
    }

    FHOperation *op = self.operations[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"op"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"op"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;

    NSString *desc = [op.operationDescription stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *title = op.typeText.length > 0 ? op.typeText : (desc.length > 0 ? desc : @"Операция");
    cell.textLabel.text = title;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 2;

    UILabel *amountLabel = [cell.accessoryView isKindOfClass:[UILabel class]] ? (UILabel *)cell.accessoryView : [UILabel new];
    amountLabel.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightSemibold];
    amountLabel.textAlignment = NSTextAlignmentRight;
    amountLabel.text = [op formattedValue];
    if (op.valueKopecks > 0) {
        amountLabel.textColor = [UIColor systemGreenColor];
    } else if (op.valueKopecks < 0) {
        amountLabel.textColor = [UIColor labelColor];
    } else {
        amountLabel.textColor = [UIColor secondaryLabelColor];
    }
    [amountLabel sizeToFit];
    cell.accessoryView = amountLabel;

    NSMutableArray<NSString *> *bits = [NSMutableArray array];
    if (op.dateIn.length > 0) {
        [bits addObject:op.dateIn];
    }
    if (desc.length > 0 && ![desc isEqualToString:title]) {
        [bits addObject:desc];
    }
    if (op.sessionId && op.sessionId.integerValue > 0) {
        [bits addObject:[NSString stringWithFormat:@"Сессия #%ld", (long)op.sessionId.integerValue]];
    }
    cell.detailTextLabel.text = bits.count > 0 ? [bits componentsJoinedByString:@" · "] : nil;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 0;

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.operations.count == 0) {
        if (self.loadError.length > 0 && !self.loading) {
            [self loadReset:YES];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.operations.count) {
        [self loadReset:NO];
    }
}

@end
