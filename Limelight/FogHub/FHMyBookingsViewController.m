//
//  FHMyBookingsViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHMyBookingsViewController.h"
#import "FHClient.h"
#import "FHModels.h"
#import "FHActions.h"
#import "FHBookingSlotViewController.h"
#import "FHPcViewController.h"

static NSTimeZone *FHMyBookingsMskTimeZone(void) {
    static NSTimeZone *tz;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tz = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
    });
    return tz;
}

static NSDateFormatter *FHMyBookingsFormatter(NSString *format) {
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    df.timeZone = FHMyBookingsMskTimeZone();
    df.dateFormat = format;
    return df;
}

static NSString *FHMyBookingsFormatTimeRange(FHPcBooking *b) {
    NSDate *start = [b parsedStartDate];
    NSDate *end = [b parsedEndDate];
    NSInteger len = MAX(b.length, 1);

    static NSDateFormatter *dmyDf, *dmDf, *hmDf;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dmyDf = FHMyBookingsFormatter(@"dd.MM.yyyy");
        dmDf = FHMyBookingsFormatter(@"dd.MM");
        hmDf = FHMyBookingsFormatter(@"HH:mm");
    });

    if (start && end) {
        NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        cal.timeZone = FHMyBookingsMskTimeZone();
        @synchronized (dmyDf) {
            if ([cal isDate:start inSameDayAsDate:end]) {
                return [NSString stringWithFormat:@"%@, %@–%@ (МСК) · %ld ч",
                        [dmyDf stringFromDate:start], [hmDf stringFromDate:start], [hmDf stringFromDate:end], (long)len];
            }
            return [NSString stringWithFormat:@"%@ %@ – %@ %@ (МСК) · %ld ч",
                    [dmDf stringFromDate:start], [hmDf stringFromDate:start],
                    [dmDf stringFromDate:end], [hmDf stringFromDate:end], (long)len];
        }
    }
    if (b.dateStart.length > 0 && b.dateEnd.length > 0) {
        return [NSString stringWithFormat:@"%@ – %@ · %ld ч", b.dateStart, b.dateEnd, (long)len];
    }
    if (b.dateStart.length > 0) {
        return [NSString stringWithFormat:@"%@ · %ld ч", b.dateStart, (long)len];
    }
    return [NSString stringWithFormat:@"%ld ч", (long)len];
}

static NSString *FHMyBookingsPcTitle(FHPcBooking *b, NSDictionary<NSNumber *, FHPc *> * _Nullable pcsById) {
    if (b.pcName.length > 0) return b.pcName;
    FHPc *pc = b.pcId > 0 ? pcsById[@(b.pcId)] : nil;
    if (pc.name.length > 0) return pc.name;
    if (b.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)b.pcId];
    return [NSString stringWithFormat:@"Бронь #%ld", (long)b.bookingId];
}

@interface FHMyBookingsViewController ()
@property (nonatomic, strong) NSArray<FHPcBooking *> *bookings;
@property (nonatomic, strong) NSDictionary<NSNumber *, FHPc *> *pcsById;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *deletingIds;
@end

@implementation FHMyBookingsViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _bookings = @[];
        _pcsById = @{};
        _deletingIds = [NSMutableSet set];
        self.title = @"Мои брони";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Мои брони";

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                             target:self action:@selector(close)];
    }
    UIBarButtonItem *refreshBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                target:self action:@selector(refresh)];
    refreshBtn.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refreshBtn;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];

    [self refresh];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)refresh {
    if (![FHClient shared].hasStoredAuth) {
        [self.refreshControl endRefreshing];
        self.loading = NO;
        self.bookings = @[];
        self.loadError = @"Нужен вход в FogHub";
        [self.tableView reloadData];
        return;
    }

    __weak FHMyBookingsViewController *weakSelf = self;
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    if (self.bookings.count == 0) {
        self.loadError = nil;
    }
    [self.tableView reloadData];

    [[FHClient shared] fetchMyBookingsWithCompletion:^(NSArray<FHPcBooking *> * _Nullable bookings,
                                                       NSDictionary<NSNumber *, FHPc *> * _Nullable pcsById,
                                                       NSError * _Nullable error) {
        FHMyBookingsViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (pcsById) s.pcsById = pcsById;
        if (error || !bookings) {
            NSString *msg = error.localizedDescription ?: @"Не удалось загрузить брони";
            if (s.bookings.count == 0) {
                s.loadError = msg;
            } else if (s.view.window) {
                [FHActions showError:msg from:s];
            }
            [s.tableView reloadData];
            return;
        }
        s.loadError = nil;
        s.bookings = bookings;
        [s.tableView reloadData];
    }];
}

- (void)openEditBooking:(FHPcBooking *)b {
    FHPc *pc = b.pcId > 0 ? self.pcsById[@(b.pcId)] : nil;
    FHBookingSlotViewController *vc = [[FHBookingSlotViewController alloc] initForEditBooking:b pc:pc];
    __weak FHMyBookingsViewController *weakSelf = self;
    vc.onSuccess = ^(FHPcBooking *updated) {
        FHMyBookingsViewController *s = weakSelf;
        if (!s) return;
        [s refresh];
        if (s.onChange) s.onChange();
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openPcForBooking:(FHPcBooking *)b {
    if (b.pcId <= 0) return;
    FHPc *pc = self.pcsById[@(b.pcId)];
    if (!pc) {
        pc = [FHPc new];
        pc.pcId = b.pcId;
        pc.name = FHMyBookingsPcTitle(b, self.pcsById);
    }
    FHPcViewController *vc = [[FHPcViewController alloc] initWithPc:pc];
    __weak FHMyBookingsViewController *weakSelf = self;
    vc.onChange = ^{
        FHMyBookingsViewController *s = weakSelf;
        if (!s) return;
        [s refresh];
        if (s.onChange) s.onChange();
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)confirmCancelBooking:(FHPcBooking *)b {
    if ([self.deletingIds containsObject:@(b.bookingId)]) return;

    NSString *pcTitle = FHMyBookingsPcTitle(b, self.pcsById);
    NSString *timeText = FHMyBookingsFormatTimeRange(b);
    NSMutableString *msg = [NSMutableString stringWithFormat:@"%@\n%@", pcTitle, timeText];
    if (b.penalty > 0) {
        [msg appendFormat:@"\nШтраф за пропуск по тарифу: %ld ₽", (long)b.penalty];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Отменить бронь?"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Оставить" style:UIAlertActionStyleCancel handler:nil]];
    __weak FHMyBookingsViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Отменить бронь" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        FHMyBookingsViewController *s = weakSelf;
        if (!s) return;
        [s performDeleteBooking:b];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performDeleteBooking:(FHPcBooking *)b {
    if ([self.deletingIds containsObject:@(b.bookingId)]) return;
    [self.deletingIds addObject:@(b.bookingId)];
    [self.tableView reloadData];

    __weak FHMyBookingsViewController *weakSelf = self;
    NSInteger bookingId = b.bookingId;
    [[FHClient shared] deleteBooking:bookingId completion:^(NSString * _Nullable message, NSError * _Nullable error) {
        FHMyBookingsViewController *s = weakSelf;
        if (!s) return;
        [s.deletingIds removeObject:@(bookingId)];
        if (error) {
            [s.tableView reloadData];
            [FHActions showError:(error.localizedDescription ?: @"Не удалось отменить бронь") from:s];
            return;
        }
        NSMutableArray<FHPcBooking *> *remaining = [NSMutableArray arrayWithCapacity:s.bookings.count];
        for (FHPcBooking *item in s.bookings) {
            if (item.bookingId != bookingId) [remaining addObject:item];
        }
        s.bookings = remaining;
        [s.tableView reloadData];
        [s refresh];
        if (s.onChange) s.onChange();
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.bookings.count > 0) {
        return [NSString stringWithFormat:@"Активные брони (%lu)", (unsigned long)self.bookings.count];
    }
    return @"Бронирования";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)self.bookings.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.bookings.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if (self.loading) {
            cell.textLabel.text = @"Загрузка броней…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = @"Активных броней нет";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    FHPcBooking *b = self.bookings[(NSUInteger)ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"booking"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"booking"];
    BOOL deleting = [self.deletingIds containsObject:@(b.bookingId)];

    cell.textLabel.text = FHMyBookingsPcTitle(b, self.pcsById);
    cell.textLabel.textColor = deleting ? [UIColor tertiaryLabelColor] : [UIColor labelColor];

    NSMutableArray<NSString *> *details = [NSMutableArray array];
    [details addObject:FHMyBookingsFormatTimeRange(b)];
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (b.statusText.length > 0) [meta addObject:b.statusText];
    if (b.penalty > 0) [meta addObject:[NSString stringWithFormat:@"штраф за пропуск: %ld ₽", (long)b.penalty]];
    if (deleting) [meta addObject:@"отмена…"];
    if (meta.count > 0) [details addObject:[meta componentsJoinedByString:@" · "]];

    cell.detailTextLabel.text = [details componentsJoinedByString:@"\n"];
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = deleting ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.bookings.count == 0) {
        if (!self.loading && self.loadError.length > 0) {
            if (![FHClient shared].hasStoredAuth) {
                __weak FHMyBookingsViewController *weakSelf = self;
                [FHActions presentLoginFrom:self completion:^(BOOL ok) {
                    FHMyBookingsViewController *s = weakSelf;
                    if (ok && s) [s refresh];
                }];
            } else {
                [self refresh];
            }
        }
        return;
    }

    FHPcBooking *b = self.bookings[(NSUInteger)ip.row];
    if ([self.deletingIds containsObject:@(b.bookingId)]) return;

    NSString *pcTitle = FHMyBookingsPcTitle(b, self.pcsById);
    NSString *timeText = FHMyBookingsFormatTimeRange(b);
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:pcTitle
                                                                   message:timeText
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHMyBookingsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Изменить время…" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        FHMyBookingsViewController *s = weakSelf;
        if (s) [s openEditBooking:b];
    }]];
    if (b.pcId > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Открыть ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            FHMyBookingsViewController *s = weakSelf;
            if (s) [s openPcForBooking:b];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Отменить бронь…" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        FHMyBookingsViewController *s = weakSelf;
        if (s) [s confirmCancelBooking:b];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Закрыть" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        pop.sourceView = tableView;
        pop.sourceRect = [tableView rectForRowAtIndexPath:ip];
        pop.permittedArrowDirections = UIPopoverArrowDirectionAny;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.bookings.count == 0 || (NSUInteger)ip.row >= self.bookings.count) return nil;
    FHPcBooking *b = self.bookings[(NSUInteger)ip.row];
    if ([self.deletingIds containsObject:@(b.bookingId)]) return nil;

    __weak FHMyBookingsViewController *weakSelf = self;
    UIContextualAction *cancelAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:@"Отменить"
                                                                             handler:^(UIContextualAction * _Nonnull action,
                                                                                       __kindof UIView * _Nonnull sourceView,
                                                                                       void (^ _Nonnull completionHandler)(BOOL)) {
        completionHandler(NO);
        FHMyBookingsViewController *s = weakSelf;
        if (s) [s confirmCancelBooking:b];
    }];
    UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:@[cancelAction]];
    cfg.performsFirstActionWithFullSwipe = NO;
    return cfg;
}

@end
