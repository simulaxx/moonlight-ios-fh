//
//  FHOperationsViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHOperationsViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHImageCache.h"
#import "FHSessionsViewController.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

static const NSInteger kFHOperationsPerPage = 24;

@interface FHOpDatePickerSheet : UIViewController
@property (nonatomic, strong) UIDatePicker *picker;
@property (nonatomic, copy, nullable) void (^onApply)(NSString * _Nullable formattedDate);
- (instancetype)initWithInitialDate:(nullable NSDate *)initialDate;
@end

@implementation FHOpDatePickerSheet

- (instancetype)initWithInitialDate:(nullable NSDate *)initialDate {
    if ((self = [super init])) {
        self.title = @"Выберите дату";
        _picker = [UIDatePicker new];
        _picker.datePickerMode = UIDatePickerModeDate;
        _picker.preferredDatePickerStyle = UIDatePickerStyleInline;
        _picker.locale = [NSLocale localeWithLocaleIdentifier:@"ru_RU"];
        _picker.timeZone = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
        _picker.maximumDate = [NSDate date];
        if (initialDate) _picker.date = initialDate;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Сбросить"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(clearTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Применить"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(applyTapped)];
    self.picker.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.picker];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.picker.topAnchor constraintEqualToAnchor:g.topAnchor constant:8.0],
        [self.picker.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12.0],
        [self.picker.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12.0],
    ]];
}

- (void)clearTapped {
    void (^cb)(NSString * _Nullable) = self.onApply;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(nil); }];
}

- (void)applyTapped {
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = self.picker.timeZone;
    df.dateFormat = @"dd.MM.yyyy";
    NSString *formatted = [df stringFromDate:self.picker.date];
    void (^cb)(NSString * _Nullable) = self.onApply;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(formatted); }];
}

@end

@interface FHOperationsViewController () <FHGamepadNavigable>
@property (nonatomic, strong) UISegmentedControl *typeControl;
@property (nonatomic, strong) UIStackView *headerStack;
@property (nonatomic, copy, nullable) NSString *selectedDateIn;
@property (nonatomic, strong) NSMutableArray<FHOperation *> *operations;
@property (nonatomic) NSInteger page;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@end

static NSString *FHOperationsFormatDateOffset(NSInteger daysOffset) {
    NSDate *d = [[NSCalendar currentCalendar] dateByAddingUnit:NSCalendarUnitDay value:daysOffset toDate:[NSDate date] options:0] ?: [NSDate date];
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
    df.dateFormat = @"dd.MM.yyyy";
    return [df stringFromDate:d];
}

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

    [FHGamepadGlyphView configureBackGlyphForViewController:self];

    [self updateRightBarButtons];

    self.typeControl = [[UISegmentedControl alloc] initWithItems:@[@"Все", @"Пополнения", @"Списания"]];
    self.typeControl.selectedSegmentIndex = 0;
    [self.typeControl addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];

    UIView *segHeader = [FHGamepadGlyphView segmentedHeaderWithControl:self.typeControl];
    self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[segHeader]];
    self.headerStack.axis = UILayoutConstraintAxisVertical;
    self.headerStack.layoutMargins = UIEdgeInsetsMake(8, 16, 4, 16);
    self.headerStack.layoutMarginsRelativeArrangement = YES;
    CGFloat initWidth = self.view.bounds.size.width;
    if (initWidth < 320.0) initWidth = 320.0;
    self.headerStack.frame = CGRectMake(0, 0, initWidth, 48);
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
    [self.operations removeAllObjects];
    [self loadReset:YES forceRefresh:YES];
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

- (void)updateRightBarButtons {
    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                gamepadAction:FHGamepadActionRefresh
                                                                       target:self
                                                                     selector:@selector(refreshTriggered)];
    refresh.accessibilityLabel = @"Обновить";
    NSString *calIcon = self.selectedDateIn.length > 0 ? @"calendar.circle.fill" : @"calendar";
    UIBarButtonItem *dateItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:calIcon]
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(dateFilterTapped:)];
    dateItem.accessibilityLabel = @"Фильтр по дате";
    self.navigationItem.rightBarButtonItems = @[refresh, dateItem];
}

- (nullable NSNumber *)selectedTypeFilter {
    switch (self.typeControl.selectedSegmentIndex) {
        case 1: return @1;
        case 2: return @2;
        default: return nil;
    }
}

- (void)filterChanged {
    [self.operations removeAllObjects];
    self.totalCount = -1;
    self.hasMore = NO;
    self.page = 1;
    [self loadReset:YES forceRefresh:NO];
}

- (void)dateFilterTapped:(UIBarButtonItem *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Дата операций"
                                                                   message:(self.selectedDateIn.length ? [NSString stringWithFormat:@"Выбрано: %@", self.selectedDateIn] : @"Часовой пояс сервера: МСК")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHOperationsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сегодня" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHOperationsViewController *s = weakSelf; if (!s) return;
        s.selectedDateIn = FHOperationsFormatDateOffset(0);
        [s updateRightBarButtons];
        [s filterChanged];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Вчера" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FHOperationsViewController *s = weakSelf; if (!s) return;
        s.selectedDateIn = FHOperationsFormatDateOffset(-1);
        [s updateRightBarButtons];
        [s filterChanged];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Выбрать в календаре…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf promptCustomDate];
    }]];
    if (self.selectedDateIn.length > 0) {
        [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сбросить дату" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FHOperationsViewController *s = weakSelf; if (!s) return;
            s.selectedDateIn = nil;
            [s updateRightBarButtons];
            [s filterChanged];
        }]];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptCustomDate {
    NSDate *initial = nil;
    if (self.selectedDateIn.length > 0) {
        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
        df.dateFormat = @"dd.MM.yyyy";
        initial = [df dateFromString:self.selectedDateIn];
    }
    FHOpDatePickerSheet *pickerVC = [[FHOpDatePickerSheet alloc] initWithInitialDate:initial];
    __weak FHOperationsViewController *weakSelf = self;
    pickerVC.onApply = ^(NSString * _Nullable formattedDate) {
        FHOperationsViewController *s = weakSelf; if (!s) return;
        s.selectedDateIn = formattedDate.length > 0 ? formattedDate : nil;
        [s updateRightBarButtons];
        [s filterChanged];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:pickerVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        if (sheet) {
            sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
            sheet.prefersGrabberVisible = YES;
        }
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)refreshTriggered {
    [self loadReset:YES forceRefresh:YES];
}

- (void)loadReset:(BOOL)reset forceRefresh:(BOOL)forceRefresh {
    if (!reset && self.loading) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    if (reset && self.operations.count == 0) {
        self.loadError = nil;
    }
    [self.tableView reloadData];

    __weak FHOperationsViewController *weakSelf = self;
    [[FHClient shared] fetchOperationsWithType:[self selectedTypeFilter]
                                        dateIn:self.selectedDateIn
                                          page:targetPage
                                       perPage:kFHOperationsPerPage
                                  forceRefresh:forceRefresh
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
    if (self.operations.count == 0) {
        return (self.loading && self.loadError.length == 0) ? 5 : 1;
    }
    return (NSInteger)self.operations.count + (self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSString *base = (self.totalCount >= 0)
        ? [NSString stringWithFormat:@"Операции (%ld)", (long)self.totalCount]
        : @"Операции";
    if (self.selectedDateIn.length > 0) {
        return [NSString stringWithFormat:@"%@ · Дата: %@", base, self.selectedDateIn];
    }
    return base;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.operations.count == 0) {
        if (self.loading && self.loadError.length == 0) {
            return [FHSkeletonTableCell dequeueInTableView:tableView style:FHSkeletonStyleDetailRow];
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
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
    BOOL hasSession = (op.sessionId && op.sessionId.integerValue > 0);
    cell.selectionStyle = hasSession ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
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

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if (self.hasMore && !self.loading && self.operations.count > 0 &&
        (NSUInteger)ip.row + 4 >= self.operations.count) {
        [self loadReset:NO forceRefresh:NO];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.operations.count == 0) {
        if (self.loadError.length > 0 && !self.loading) {
            [self loadReset:YES forceRefresh:YES];
        }
        return;
    }
    if ((NSUInteger)ip.row >= self.operations.count) {
        [self loadReset:NO forceRefresh:NO];
        return;
    }
    FHOperation *op = self.operations[(NSUInteger)ip.row];
    if (op.sessionId && op.sessionId.integerValue > 0) {
        FHSession *stub = [FHSession new];
        stub.sessionId = op.sessionId.integerValue;
        FHSessionDetailViewController *detail = [[FHSessionDetailViewController alloc] initWithSession:stub];
        [self.navigationController pushViewController:detail animated:YES];
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTriggered];
        return YES;
    }
    if (action == FHGamepadActionPrevTab || action == FHGamepadActionNextTab) {
        NSInteger count = self.typeControl.numberOfSegments;
        if (count > 0) {
            NSInteger idx = self.typeControl.selectedSegmentIndex;
            NSInteger next = (action == FHGamepadActionPrevTab)
                ? ((idx + count - 1) % count)
                : ((idx + 1) % count);
            if (next != idx) {
                self.typeControl.selectedSegmentIndex = next;
                [self filterChanged];
            }
        }
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [self.view setNeedsLayout];
}

@end
