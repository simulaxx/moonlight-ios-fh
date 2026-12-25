//
//  FHBookingSlotViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHBookingSlotViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import <UserNotifications/UserNotifications.h>

typedef NS_ENUM(NSInteger, FHBookingSection) {
    FHBookingSectionSummary = 0,
    FHBookingSectionParameters,
    FHBookingSectionSubmit,
    FHBookingSectionBusySlots,
    FHBookingSectionCount
};

static NSTimeZone *FHMskTimeZone(void) {
    static NSTimeZone *tz;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tz = [NSTimeZone timeZoneWithName:@"Europe/Moscow"] ?: [NSTimeZone timeZoneForSecondsFromGMT:3 * 3600];
    });
    return tz;
}

static NSCalendar *FHMskCalendar(void) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = FHMskTimeZone();
    cal.locale = [NSLocale localeWithLocaleIdentifier:@"ru_RU"];
    return cal;
}

static NSDateFormatter *FHMakeMskFormatter(NSString *format) {
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    df.timeZone = FHMskTimeZone();
    df.dateFormat = format;
    return df;
}

static NSString *FHMskApiDateString(NSDate *date) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ df = FHMakeMskFormatter(@"dd.MM.yyyy"); });
    @synchronized (df) {
        return [df stringFromDate:date] ?: @"";
    }
}

static NSString *FHMskShortDayMonthString(NSDate *date) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ df = FHMakeMskFormatter(@"dd.MM"); });
    @synchronized (df) {
        return [df stringFromDate:date] ?: @"";
    }
}

static NSString *FHMskTimeString(NSDate *date) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ df = FHMakeMskFormatter(@"HH:mm"); });
    @synchronized (df) {
        return [df stringFromDate:date] ?: @"";
    }
}

static BOOL FHDeviceDiffersFromMsk(NSDate *date) {
    return [[NSTimeZone localTimeZone] secondsFromGMTForDate:date] != [FHMskTimeZone() secondsFromGMTForDate:date];
}

static NSString *FHLocalTimeString(NSDate *date) {
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"ru_RU"];
    df.timeZone = [NSTimeZone localTimeZone];
    df.dateFormat = @"HH:mm";
    return [df stringFromDate:date] ?: @"";
}

static NSString *FHLocalShortDateTimeString(NSDate *date) {
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"ru_RU"];
    df.timeZone = [NSTimeZone localTimeZone];
    df.dateFormat = @"dd.MM HH:mm";
    return [df stringFromDate:date] ?: @"";
}

static void FHScheduleBookingReminder(FHPcBooking *booking, NSString *pcName) {
    if (!booking || booking.bookingId <= 0) return;
    NSDate *start = [booking parsedStartDate];
    if (!start) return;
    NSDate *fireDate = [start dateByAddingTimeInterval:-15.0 * 60.0];
    if ([fireDate timeIntervalSinceNow] <= 10.0) return;

    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    NSString *reqId = [NSString stringWithFormat:@"fh.booking.%ld", (long)booking.bookingId];
    [center removePendingNotificationRequestsWithIdentifiers:@[reqId]];
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError * _Nullable error) {
        if (!granted) return;
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        content.title = @"Через 15 минут начнётся бронь";
        content.body = pcName.length > 0
            ? [NSString stringWithFormat:@"ПК «%@» будет ждать вас. Не пропустите слот, чтобы бронь не сгорела.", pcName]
            : @"Ваш забронированный ПК скоро освободится. Не пропустите слот.";
        content.sound = [UNNotificationSound defaultSound];
        NSDateComponents *comps = [[NSCalendar currentCalendar] components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond)
                                                                  fromDate:fireDate];
        UNCalendarNotificationTrigger *trigger = [UNCalendarNotificationTrigger triggerWithDateMatchingComponents:comps repeats:NO];
        UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:reqId content:content trigger:trigger];
        [center addNotificationRequest:req withCompletionHandler:nil];
    }];
}

static NSString *FHFormatBookingRange(FHPcBooking *b) {
    NSDate *start = [b parsedStartDate];
    NSDate *end = [b parsedEndDate];
    NSInteger len = MAX(b.length, 1);
    if (start && end) {
        NSCalendar *cal = FHMskCalendar();
        if ([cal isDate:start inSameDayAsDate:end]) {
            return [NSString stringWithFormat:@"%@, %@–%@ · %ld ч",
                    FHMskApiDateString(start), FHMskTimeString(start), FHMskTimeString(end), (long)len];
        }
        return [NSString stringWithFormat:@"%@ %@ – %@ %@ · %ld ч",
                FHMskShortDayMonthString(start), FHMskTimeString(start),
                FHMskShortDayMonthString(end), FHMskTimeString(end), (long)len];
    }
    if (b.dateStart.length > 0 && b.dateEnd.length > 0) {
        return [NSString stringWithFormat:@"%@ – %@ · %ld ч", b.dateStart, b.dateEnd, (long)len];
    }
    if (b.dateStart.length > 0) {
        return [NSString stringWithFormat:@"%@ · %ld ч", b.dateStart, (long)len];
    }
    return [NSString stringWithFormat:@"%ld ч", (long)len];
}

@interface FHBookingSlotViewController () <FHGamepadNavigable>
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic) NSInteger pcId;
@property (nonatomic, strong, nullable) FHPcBooking *editingBooking;
@property (nonatomic, strong) NSArray<FHPcBooking *> *bookings;

@property (nonatomic, strong) NSArray<NSDate *> *dateOptions;
@property (nonatomic, strong) NSDate *selectedDate;
@property (nonatomic) NSInteger selectedHour;
@property (nonatomic) NSInteger selectedLength;
@property (nonatomic) BOOL userEditedSelection;

@property (nonatomic) BOOL datePickerExpanded;
@property (nonatomic) BOOL timePickerExpanded;
@property (nonatomic, strong) UIStepper *lengthStepper;

@property (nonatomic) BOOL loadingBookings;
@property (nonatomic) BOOL loadingPcView;
@property (nonatomic) BOOL submitting;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, copy, nullable) NSString *loadError;
@end

@implementation FHBookingSlotViewController

- (instancetype)initForCreateWithPc:(FHPc *)pc {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pc = pc;
        _pcId = pc.pcId;
        _bookings = @[];
        _selectedHour = -1;
        _selectedLength = 1;
        self.title = @"Бронь на время";
    }
    return self;
}

- (instancetype)initForEditBooking:(FHPcBooking *)booking pc:(nullable FHPc *)pc {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _editingBooking = booking;
        _pc = pc;
        _pcId = (pc && pc.pcId > 0) ? pc.pcId : booking.pcId;
        _bookings = @[];
        _selectedHour = -1;
        _selectedLength = MAX(booking.length, 1);
        self.title = @"Изменить бронь";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(closeModal)];
    } else {
        [FHGamepadGlyphView configureBackGlyphForViewController:self];
    }

    UIBarButtonItem *refreshBtn = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                   gamepadAction:FHGamepadActionRefresh
                                                                          target:self
                                                                        selector:@selector(refreshTriggered)];
    refreshBtn.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refreshBtn;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTriggered) forControlEvents:UIControlEventValueChanged];

    self.lengthStepper = [[UIStepper alloc] init];
    self.lengthStepper.minimumValue = 1;
    self.lengthStepper.maximumValue = (double)[self effectiveMaxLength];
    self.lengthStepper.stepValue = 1;
    [self.lengthStepper addTarget:self action:@selector(lengthStepperChanged:) forControlEvents:UIControlEventValueChanged];

    [self rebuildDateOptionsAndEnsureSelection];
    [self syncStepper];
    [self loadDataForceRefresh:NO];
}

- (void)closeModal {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)refreshTriggered {
    [self loadDataForceRefresh:YES];
}

- (void)loadDataForceRefresh:(BOOL)forceRefresh {
    if (self.pcId <= 0) {
        [self.refreshControl endRefreshing];
        self.loadError = @"Не указан компьютер";
        [self.tableView reloadData];
        return;
    }

    __weak FHBookingSlotViewController *weakSelf = self;
    NSUInteger token = ++self.requestToken;
    self.loadingBookings = YES;
    self.loadError = nil;

    BOOL needPcView = forceRefresh || (!self.pc || !self.pc.booking);
    if (needPcView) {
        self.loadingPcView = YES;
        [[FHClient shared] fetchPcView:self.pcId expandGames:NO forceRefresh:forceRefresh completion:^(FHPc * _Nullable fetchedPc, NSError * _Nullable err) {
            FHBookingSlotViewController *s = weakSelf;
            if (!s || s.requestToken != token) return;
            s.loadingPcView = NO;
            if (fetchedPc) {
                s.pc = fetchedPc;
                [s rebuildDateOptionsAndEnsureSelection];
                [s syncStepper];
            }
            [s.tableView reloadData];
        }];
    }

    [[FHClient shared] fetchAllBookingsForPc:self.pcId completion:^(NSArray<FHPcBooking *> * _Nullable list, NSError * _Nullable error) {
        FHBookingSlotViewController *s = weakSelf;
        if (!s || s.requestToken != token) return;
        s.loadingBookings = NO;
        [s.refreshControl endRefreshing];
        if (error || !list) {
            NSString *msg = error.localizedDescription ?: @"Не удалось загрузить занятые слоты";
            if (s.bookings.count == 0) {
                s.loadError = msg;
            } else if (s.view.window) {
                [FHActions showError:msg from:s];
            }
            [s.tableView reloadData];
            return;
        }
        s.loadError = nil;
        s.bookings = [list sortedArrayUsingComparator:^NSComparisonResult(FHPcBooking *a, FHPcBooking *b) {
            NSDate *da = [a parsedStartDate];
            NSDate *db = [b parsedStartDate];
            if (da && db) {
                NSComparisonResult c = [da compare:db];
                if (c != NSOrderedSame) return c;
            } else if (da || db) {
                return da ? NSOrderedAscending : NSOrderedDescending;
            }
            return a.bookingId < b.bookingId ? NSOrderedAscending : (a.bookingId > b.bookingId ? NSOrderedDescending : NSOrderedSame);
        }];
        [s adjustDefaultSlotAfterBookingsLoad];
        [s.tableView reloadData];
    }];

    [self.tableView reloadData];
}

- (NSInteger)effectiveMaxLength {
    NSInteger m = self.pc.booking.maxLength;
    if (m > 0) return m;
    return MAX(12, self.editingBooking.length);
}

- (NSString *)pcDisplayName {
    if (self.pc.name.length > 0) return self.pc.name;
    if (self.editingBooking.pcName.length > 0) return self.editingBooking.pcName;
    if (self.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)self.pcId];
    return @"ПК";
}

- (NSDate *)dateForDay:(NSDate *)dayStart hour:(NSInteger)hour {
    NSCalendar *cal = FHMskCalendar();
    NSDateComponents *dc = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:dayStart];
    dc.hour = hour;
    dc.minute = 0;
    dc.second = 0;
    return [cal dateFromComponents:dc] ?: dayStart;
}

- (BOOL)isPastSlotAtDay:(NSDate *)dayStart hour:(NSInteger)hour {
    NSDate *slotStart = [self dateForDay:dayStart hour:hour];
    return [slotStart compare:[NSDate date]] != NSOrderedDescending;
}

- (nullable FHPcBooking *)overlappingBookingForStart:(NSDate *)start length:(NSInteger)hours {
    NSDate *end = [start dateByAddingTimeInterval:(NSTimeInterval)MAX(hours, 1) * 3600.0];
    for (FHPcBooking *b in self.bookings) {
        if (self.editingBooking && b.bookingId == self.editingBooking.bookingId) continue;
        NSDate *bStart = [b parsedStartDate];
        NSDate *bEnd = [b parsedEndDate];
        if (!bStart || !bEnd || [bEnd compare:bStart] != NSOrderedDescending) continue;
        if ([start compare:bEnd] == NSOrderedAscending && [bStart compare:end] == NSOrderedAscending) {
            return b;
        }
    }
    return nil;
}

- (BOOL)isBusySlotAtDay:(NSDate *)dayStart hour:(NSInteger)hour {
    NSDate *slotStart = [self dateForDay:dayStart hour:hour];
    return [self overlappingBookingForStart:slotStart length:1] != nil;
}

- (nullable FHPcBooking *)selectedIntervalConflict {
    if (!self.selectedDate || self.selectedHour < 0) return nil;
    NSDate *start = [self dateForDay:self.selectedDate hour:self.selectedHour];
    return [self overlappingBookingForStart:start length:self.selectedLength];
}

- (BOOL)isSelectedStartPast {
    if (!self.selectedDate || self.selectedHour < 0) return YES;
    return [self isPastSlotAtDay:self.selectedDate hour:self.selectedHour];
}

- (NSArray<NSNumber *> *)visibleHoursForSelectedDay {
    if (!self.selectedDate) return @[];
    NSMutableArray<NSNumber *> *hours = [NSMutableArray array];
    for (NSInteger h = 0; h < 24; h++) {
        if (![self isPastSlotAtDay:self.selectedDate hour:h]) {
            [hours addObject:@(h)];
        }
    }
    return hours;
}

- (NSInteger)firstPreferredHourForDay:(NSDate *)dayStart {
    NSInteger fallbackNonPast = -1;
    for (NSInteger h = 0; h < 24; h++) {
        if ([self isPastSlotAtDay:dayStart hour:h]) continue;
        if (fallbackNonPast < 0) fallbackNonPast = h;
        if (![self isBusySlotAtDay:dayStart hour:h]) return h;
    }
    return fallbackNonPast >= 0 ? fallbackNonPast : 0;
}

- (void)rebuildDateOptionsAndEnsureSelection {
    NSCalendar *cal = FHMskCalendar();
    NSDate *todayStart = [cal startOfDayForDate:[NSDate date]];
    NSInteger horizonDays = self.pc.booking ? MAX(self.pc.booking.days, 1) : 1;
    horizonDays = MIN(horizonDays, 365);

    NSMutableArray<NSDate *> *days = [NSMutableArray arrayWithCapacity:(NSUInteger)(horizonDays + 1)];
    for (NSInteger offset = 0; offset <= horizonDays; offset++) {
        NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:offset toDate:todayStart options:0];
        if (d) [days addObject:d];
    }

    NSDate *editStart = [self.editingBooking parsedStartDate];
    if (editStart) {
        NSDate *editDay = [cal startOfDayForDate:editStart];
        NSString *editApi = FHMskApiDateString(editDay);
        BOOL found = NO;
        for (NSDate *d in days) {
            if ([FHMskApiDateString(d) isEqualToString:editApi]) {
                found = YES;
                break;
            }
        }
        if (!found) {
            [days addObject:editDay];
            [days sortUsingSelector:@selector(compare:)];
        }
    }

    self.dateOptions = days;

    if (self.selectedDate) {
        NSString *curApi = FHMskApiDateString(self.selectedDate);
        NSDate *matched = nil;
        for (NSDate *d in days) {
            if ([FHMskApiDateString(d) isEqualToString:curApi]) {
                matched = d;
                break;
            }
        }
        self.selectedDate = matched ?: days.firstObject;
    } else if (editStart) {
        self.selectedDate = [cal startOfDayForDate:editStart];
        self.selectedHour = [cal component:NSCalendarUnitHour fromDate:editStart];
    } else {
        NSDate *firstDay = days.firstObject;
        if (firstDay && days.count > 1) {
            BOOL hasFutureToday = NO;
            for (NSInteger h = 0; h < 24; h++) {
                if (![self isPastSlotAtDay:firstDay hour:h]) {
                    hasFutureToday = YES;
                    break;
                }
            }
            self.selectedDate = hasFutureToday ? firstDay : days[1];
        } else {
            self.selectedDate = firstDay;
        }
    }

    if (self.selectedHour < 0 || self.selectedHour > 23) {
        self.selectedHour = self.selectedDate ? [self firstPreferredHourForDay:self.selectedDate] : 0;
    }

    NSInteger maxLen = [self effectiveMaxLength];
    if (self.selectedLength < 1) self.selectedLength = 1;
    if (self.selectedLength > maxLen) self.selectedLength = maxLen;
}

- (void)adjustDefaultSlotAfterBookingsLoad {
    if (self.userEditedSelection || self.editingBooking || !self.selectedDate) return;
    if (self.selectedHour < 0 || [self isPastSlotAtDay:self.selectedDate hour:self.selectedHour] ||
        [self isBusySlotAtDay:self.selectedDate hour:self.selectedHour]) {
        self.selectedHour = [self firstPreferredHourForDay:self.selectedDate];
    }
}

- (void)syncStepper {
    self.lengthStepper.minimumValue = 1;
    self.lengthStepper.maximumValue = (double)[self effectiveMaxLength];
    NSInteger maxLen = [self effectiveMaxLength];
    if (self.selectedLength > maxLen) self.selectedLength = maxLen;
    if (self.selectedLength < 1) self.selectedLength = 1;
    self.lengthStepper.value = (double)self.selectedLength;
    self.lengthStepper.enabled = !self.submitting;
}

- (NSString *)displayDateForDay:(NSDate *)dayStart {
    if (!dayStart) return @"—";
    NSCalendar *cal = FHMskCalendar();
    NSDate *todayStart = [cal startOfDayForDate:[NSDate date]];
    NSDateComponents *diff = [cal components:NSCalendarUnitDay fromDate:todayStart toDate:dayStart options:0];
    if (diff.day == 0) {
        return [NSString stringWithFormat:@"Сегодня, %@", FHMskShortDayMonthString(dayStart)];
    }
    if (diff.day == 1) {
        return [NSString stringWithFormat:@"Завтра, %@", FHMskShortDayMonthString(dayStart)];
    }
    return FHMskApiDateString(dayStart);
}

- (void)lengthStepperChanged:(UIStepper *)sender {
    self.userEditedSelection = YES;
    self.selectedLength = MAX(1, MIN([self effectiveMaxLength], (NSInteger)llround(sender.value)));
    [self.tableView reloadData];
}

- (void)submitTapped {
    if (self.submitting) return;

    if (![FHClient shared].hasStoredAuth) {
        __weak FHBookingSlotViewController *weakSelf = self;
        [FHActions presentLoginFrom:self completion:^(BOOL ok) {
            FHBookingSlotViewController *s = weakSelf;
            if (ok && s) [s refreshTriggered];
        }];
        return;
    }

    if (!self.selectedDate || self.selectedHour < 0) {
        [FHActions showError:@"Выберите дату и время начала." from:self];
        return;
    }
    if (self.loadingPcView && !self.pc.booking) {
        [FHActions showError:@"Подождите загрузки правил бронирования ПК" from:self];
        return;
    }
    if (!self.pc.booking && !self.editingBooking) {
        [FHActions showError:@"Не удалось загрузить правила бронирования ПК. Потяните вниз, чтобы обновить." from:self];
        return;
    }
    if ([self isSelectedStartPast]) {
        [FHActions showError:@"Выбранное время уже прошло по МСК. Выберите другой час или день." from:self];
        return;
    }
    FHPcBooking *conflict = [self selectedIntervalConflict];
    if (conflict) {
        [FHActions showError:[NSString stringWithFormat:@"Выбранный интервал пересекается с занятым слотом (%@).", FHFormatBookingRange(conflict)]
                        from:self];
        return;
    }

    NSString *apiDate = FHMskApiDateString(self.selectedDate);
    NSString *apiTime = [NSString stringWithFormat:@"%02ld:00", (long)self.selectedHour];
    NSDate *startDate = [self dateForDay:self.selectedDate hour:self.selectedHour];
    NSDate *endDate = [startDate dateByAddingTimeInterval:(NSTimeInterval)self.selectedLength * 3600.0];
    NSString *endTime = FHMskTimeString(endDate);

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"ПК: %@", [self pcDisplayName]]];
    [lines addObject:[NSString stringWithFormat:@"Дата: %@ (%@)", [self displayDateForDay:self.selectedDate], apiDate]];
    if (FHDeviceDiffersFromMsk(startDate)) {
        [lines addObject:[NSString stringWithFormat:@"Время: %@–%@ МСК (%@–%@ у вас)",
                          apiTime, endTime, FHLocalShortDateTimeString(startDate), FHLocalTimeString(endDate)]];
    } else {
        [lines addObject:[NSString stringWithFormat:@"Время: %@–%@ (МСК)", apiTime, endTime]];
    }
    if (self.pc && self.pc.priceKopecks > 0) {
        int64_t totalKop = self.pc.priceKopecks * self.selectedLength;
        NSString *costText = (totalKop % 100 == 0)
            ? [NSString stringWithFormat:@"%lld ₽", totalKop / 100]
            : [NSString stringWithFormat:@"%.2f ₽", totalKop / 100.0];
        [lines addObject:[NSString stringWithFormat:@"Длительность: %ld ч (примерно %@)", (long)self.selectedLength, costText]];
    } else {
        [lines addObject:[NSString stringWithFormat:@"Длительность: %ld ч", (long)self.selectedLength]];
    }

    FHPcBookingInfo *rules = self.pc.booking;
    NSInteger penalty = rules ? rules.penalty : self.editingBooking.penalty;
    if (rules.delay > 0) {
        [lines addObject:[NSString stringWithFormat:@"Если опоздаете больше чем на %ld мин, бронь сгорит.", (long)rules.delay]];
    }
    if (penalty > 0) {
        [lines addObject:[NSString stringWithFormat:@"Штраф за пропуск: %ld ₽.", (long)penalty]];
    }

    NSString *title = self.editingBooking ? @"Изменить бронь?" : @"Подтвердить бронь?";
    NSString *confirmTitle = self.editingBooking ? @"Сохранить" : @"Забронировать";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:[lines componentsJoinedByString:@"\n"]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];

    __weak FHBookingSlotViewController *weakSelf = self;
    [alert addAction:[UIAlertAction fh_actionWithTitle:confirmTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        FHBookingSlotViewController *s = weakSelf;
        if (!s) return;
        [s performSubmitWithDate:apiDate time:apiTime length:s.selectedLength];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performSubmitWithDate:(NSString *)apiDate time:(NSString *)apiTime length:(NSInteger)length {
    if (self.submitting) return;
    self.submitting = YES;
    [self syncStepper];
    [self.tableView reloadData];

    __weak FHBookingSlotViewController *weakSelf = self;
    void (^done)(FHPcBooking * _Nullable, NSError * _Nullable) = ^(FHPcBooking * _Nullable booking, NSError * _Nullable error) {
        FHBookingSlotViewController *s = weakSelf;
        if (!s) return;
        s.submitting = NO;
        [s syncStepper];
        if (error || !booking) {
            [s.tableView reloadData];
            [FHActions showError:(error.localizedDescription ?: @"Не удалось сохранить бронь") from:s];
            return;
        }
        if (booking.pcName.length == 0 && s.pc.name.length > 0) {
            booking.pcName = s.pc.name;
        }
        FHScheduleBookingReminder(booking, [s pcDisplayName]);
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        void (^cb)(FHPcBooking *) = s.onSuccess;
        if (s.navigationController && s.navigationController.viewControllers.firstObject != s) {
            [s.navigationController popViewControllerAnimated:YES];
            if (cb) cb(booking);
        } else if (s.presentingViewController) {
            [s dismissViewControllerAnimated:YES completion:^{
                if (cb) cb(booking);
            }];
        } else {
            [s.navigationController popViewControllerAnimated:YES];
            if (cb) cb(booking);
        }
    };

    if (self.editingBooking) {
        [[FHClient shared] updateBooking:self.editingBooking.bookingId date:apiDate time:apiTime length:length completion:done];
    } else {
        [[FHClient shared] createBookingForPc:self.pcId date:apiDate time:apiTime length:length completion:done];
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)summaryRows {
    NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray array];
    NSString *price = [self.pc formattedPricePerHour];
    [rows addObject:@{
        @"title": [self pcDisplayName],
        @"detail": (price && ![price isEqualToString:@"-"]) ? price : @"",
        @"multiline": @(NO),
        @"warning": @(NO)
    }];

    FHPcBookingInfo *rules = self.pc.booking;
    if (rules) {
        [rows addObject:@{
            @"title": @"Лимит брони",
            @"detail": [NSString stringWithFormat:@"до %ld ч · на %ld дн. вперёд", (long)[self effectiveMaxLength], (long)MAX(rules.days, 1)],
            @"multiline": @(NO),
            @"warning": @(NO)
        }];
        if (rules.delay > 0) {
            [rows addObject:@{
                @"title": [NSString stringWithFormat:@"Если опоздаете больше чем на %ld мин, бронь сгорит", (long)rules.delay],
                @"detail": @"",
                @"multiline": @(YES),
                @"warning": @(NO)
            }];
        }
        if (rules.penalty > 0) {
            [rows addObject:@{
                @"title": [NSString stringWithFormat:@"Штраф за пропуск: %ld ₽", (long)rules.penalty],
                @"detail": @"",
                @"multiline": @(YES),
                @"warning": @(YES)
            }];
        }
        if (rules.delay <= 0 && rules.penalty <= 0) {
            [rows addObject:@{
                @"title": @"Штраф за пропуск не взимается",
                @"detail": @"",
                @"multiline": @(YES),
                @"warning": @(NO)
            }];
        }
    } else if (self.loadingPcView) {
        [rows addObject:@{
            @"title": @"Загрузка правил бронирования…",
            @"detail": @"",
            @"multiline": @(NO),
            @"warning": @(NO)
        }];
    }
    return rows;
}

- (NSInteger)parameterDateRowCount {
    return 1 + (self.datePickerExpanded ? (NSInteger)self.dateOptions.count : 0);
}

- (NSInteger)parameterTimeHeaderRow {
    return [self parameterDateRowCount];
}

- (NSInteger)parameterTimeSlotCount {
    if (!self.timePickerExpanded) return 0;
    NSArray<NSNumber *> *hours = [self visibleHoursForSelectedDay];
    return MAX((NSInteger)hours.count, 1);
}

- (NSInteger)parameterDurationRow {
    return [self parameterTimeHeaderRow] + 1 + [self parameterTimeSlotCount];
}

- (BOOL)hasParameterWarning {
    return [self isSelectedStartPast] || [self selectedIntervalConflict] != nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHBookingSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHBookingSectionSummary: return @"Компьютер и правила";
        case FHBookingSectionParameters: return @"Дата и время (МСК)";
        case FHBookingSectionBusySlots: return @"Занятые слоты (МСК)";
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHBookingSectionSummary:
            return (NSInteger)[self summaryRows].count;
        case FHBookingSectionParameters:
            return [self parameterDurationRow] + 1 + ([self hasParameterWarning] ? 1 : 0);
        case FHBookingSectionSubmit:
            return 1;
        case FHBookingSectionBusySlots:
            return MAX((NSInteger)self.bookings.count, 1);
        default:
            return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHBookingSectionSummary) {
        NSDictionary *item = [self summaryRows][ip.row];
        BOOL multiline = [item[@"multiline"] boolValue];
        BOOL warning = [item[@"warning"] boolValue];
        NSString *rid = multiline ? @"summaryText" : @"summaryKV";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:rid]
            ?: [[UITableViewCell alloc] initWithStyle:(multiline ? UITableViewCellStyleDefault : UITableViewCellStyleValue1)
                                      reuseIdentifier:rid];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = item[@"title"];
        cell.textLabel.numberOfLines = multiline ? 0 : 1;
        cell.textLabel.textColor = warning ? [UIColor systemOrangeColor] : (multiline ? [UIColor secondaryLabelColor] : [UIColor labelColor]);
        if (!multiline) {
            cell.detailTextLabel.text = item[@"detail"];
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        return cell;
    }

    if (ip.section == FHBookingSectionParameters) {
        NSInteger dateRowCount = [self parameterDateRowCount];
        NSInteger timeHeaderRow = [self parameterTimeHeaderRow];
        NSInteger durationRow = [self parameterDurationRow];

        if (ip.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"paramKV"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"paramKV"];
            cell.accessoryView = nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"Дата";
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = [self displayDateForDay:self.selectedDate];
            cell.detailTextLabel.textColor = self.datePickerExpanded ? self.view.tintColor : [UIColor secondaryLabelColor];
            return cell;
        }

        if (self.datePickerExpanded && ip.row > 0 && ip.row < dateRowCount) {
            NSDate *day = self.dateOptions[(NSUInteger)(ip.row - 1)];
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dateOpt"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"dateOpt"];
            cell.accessoryView = nil;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = [self displayDateForDay:day];
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = FHMskApiDateString(day);
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            BOOL isSel = self.selectedDate && [FHMskApiDateString(day) isEqualToString:FHMskApiDateString(self.selectedDate)];
            cell.accessoryType = isSel ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
            return cell;
        }

        if (ip.row == timeHeaderRow) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"paramKV"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"paramKV"];
            cell.accessoryView = nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.text = @"Время начала";
            cell.textLabel.textColor = [UIColor labelColor];
            if (self.selectedHour >= 0) {
                BOOL past = [self isSelectedStartPast];
                BOOL busy = self.selectedDate ? [self isBusySlotAtDay:self.selectedDate hour:self.selectedHour] : NO;
                NSDate *slotDate = self.selectedDate ? [self dateForDay:self.selectedDate hour:self.selectedHour] : nil;
                NSString *timeStr = [NSString stringWithFormat:@"%02ld:00", (long)self.selectedHour];
                if (slotDate && FHDeviceDiffersFromMsk(slotDate)) {
                    timeStr = [NSString stringWithFormat:@"%@ МСК (%@ у вас)", timeStr, FHLocalTimeString(slotDate)];
                }
                if (past) {
                    cell.detailTextLabel.text = [timeStr stringByAppendingString:@" (прошло)"];
                    cell.detailTextLabel.textColor = [UIColor systemRedColor];
                } else if (busy) {
                    cell.detailTextLabel.text = [timeStr stringByAppendingString:@" (занято)"];
                    cell.detailTextLabel.textColor = [UIColor systemRedColor];
                } else {
                    cell.detailTextLabel.text = timeStr;
                    cell.detailTextLabel.textColor = self.timePickerExpanded ? self.view.tintColor : [UIColor secondaryLabelColor];
                }
            } else {
                cell.detailTextLabel.text = @"Выбрать";
                cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
            }
            return cell;
        }

        if (self.timePickerExpanded && ip.row > timeHeaderRow && ip.row < durationRow) {
            NSArray<NSNumber *> *hours = [self visibleHoursForSelectedDay];
            if (hours.count == 0) {
                UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"noHours"]
                    ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"noHours"];
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryNone;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                cell.textLabel.numberOfLines = 0;
                cell.textLabel.text = @"На сегодня свободных часов нет, выберите другой день";
                cell.textLabel.textColor = [UIColor secondaryLabelColor];
                return cell;
            }
            NSInteger h = hours[(NSUInteger)(ip.row - timeHeaderRow - 1)].integerValue;
            BOOL busy = self.selectedDate ? [self isBusySlotAtDay:self.selectedDate hour:h] : NO;
            BOOL isSel = (h == self.selectedHour);
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"hourOpt"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"hourOpt"];
            cell.accessoryView = nil;
            NSDate *slotDate = self.selectedDate ? [self dateForDay:self.selectedDate hour:h] : nil;
            if (slotDate && FHDeviceDiffersFromMsk(slotDate)) {
                cell.textLabel.text = [NSString stringWithFormat:@"%02ld:00 МСК · %@ у вас", (long)h, FHLocalTimeString(slotDate)];
            } else {
                cell.textLabel.text = [NSString stringWithFormat:@"%02ld:00", (long)h];
            }
            if (busy) {
                cell.textLabel.textColor = [UIColor tertiaryLabelColor];
                cell.detailTextLabel.text = @"занято";
                cell.detailTextLabel.textColor = [UIColor systemRedColor];
                cell.accessoryType = UITableViewCellAccessoryNone;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else {
                cell.textLabel.textColor = [UIColor labelColor];
                cell.detailTextLabel.text = @"свободно";
                cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
                cell.accessoryType = isSel ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            return cell;
        }

        if (ip.row == durationRow) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"duration"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"duration"];
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Длительность";
            cell.textLabel.textColor = [UIColor labelColor];
            if (self.pc && self.pc.priceKopecks > 0) {
                int64_t totalKop = self.pc.priceKopecks * self.selectedLength;
                NSString *costText = (totalKop % 100 == 0)
                    ? [NSString stringWithFormat:@"%lld ₽", totalKop / 100]
                    : [NSString stringWithFormat:@"%.2f ₽", totalKop / 100.0];
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld ч · ~%@", (long)self.selectedLength, costText];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld ч", (long)self.selectedLength];
            }
            cell.detailTextLabel.textColor = [self selectedIntervalConflict] ? [UIColor systemRedColor] : [UIColor labelColor];
            [self syncStepper];
            cell.accessoryView = self.lengthStepper;
            return cell;
        }

        UITableViewCell *warn = [tableView dequeueReusableCellWithIdentifier:@"warn"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"warn"];
        warn.accessoryView = nil;
        warn.accessoryType = UITableViewCellAccessoryNone;
        warn.selectionStyle = UITableViewCellSelectionStyleNone;
        warn.textLabel.numberOfLines = 0;
        warn.textLabel.textColor = [UIColor systemRedColor];
        if ([self isSelectedStartPast]) {
            warn.textLabel.text = @"Выбранное время уже прошло по МСК. Выберите другой час или день.";
        } else {
            FHPcBooking *conflict = [self selectedIntervalConflict];
            warn.textLabel.text = [NSString stringWithFormat:@"Пересечение с занятым слотом (%@). Выберите другое время или длительность.",
                                   FHFormatBookingRange(conflict)];
        }
        return warn;
    }

    if (ip.section == FHBookingSectionSubmit) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"submit"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"submit"];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        if (self.submitting) {
            cell.textLabel.text = @"Сохранение…";
            cell.textLabel.textColor = [UIColor tertiaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = self.editingBooking ? @"Изменить время…" : @"Забронировать…";
            BOOL valid = ![self hasParameterWarning] && self.selectedHour >= 0;
            cell.textLabel.textColor = valid ? self.view.tintColor : [UIColor tertiaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
        return cell;
    }

    if (self.bookings.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"busyState"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"busyState"];
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.loadError.length > 0) {
            cell.textLabel.text = [NSString stringWithFormat:@"Ошибка: %@\nНажмите, чтобы повторить", self.loadError];
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if (self.loadingBookings) {
            cell.textLabel.text = @"Загрузка занятых слотов…";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.textLabel.text = @"Занятых слотов нет";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }

    FHPcBooking *b = self.bookings[(NSUInteger)ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"busySlot"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"busySlot"];
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = FHFormatBookingRange(b);
    cell.textLabel.textColor = [UIColor labelColor];

    NSMutableArray<NSString *> *sub = [NSMutableArray array];
    if (b.statusText.length > 0) [sub addObject:b.statusText];
    if (b.isOwn) {
        if (self.editingBooking && b.bookingId == self.editingBooking.bookingId) {
            [sub addObject:@"Моя бронь (текущая)"];
        } else {
            [sub addObject:@"Моя бронь"];
        }
    }
    cell.detailTextLabel.text = sub.count ? [sub componentsJoinedByString:@" · "] : nil;
    cell.detailTextLabel.textColor = b.isOwn ? self.view.tintColor : [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];

    if (ip.section == FHBookingSectionParameters) {
        NSInteger dateRowCount = [self parameterDateRowCount];
        NSInteger timeHeaderRow = [self parameterTimeHeaderRow];
        NSInteger durationRow = [self parameterDurationRow];

        if (ip.row == 0) {
            self.datePickerExpanded = !self.datePickerExpanded;
            if (self.datePickerExpanded) self.timePickerExpanded = NO;
            [tableView reloadData];
            return;
        }
        if (self.datePickerExpanded && ip.row > 0 && ip.row < dateRowCount) {
            self.userEditedSelection = YES;
            self.selectedDate = self.dateOptions[(NSUInteger)(ip.row - 1)];
            self.datePickerExpanded = NO;
            if (self.selectedHour < 0 || [self isPastSlotAtDay:self.selectedDate hour:self.selectedHour]) {
                self.selectedHour = [self firstPreferredHourForDay:self.selectedDate];
            }
            [tableView reloadData];
            return;
        }
        if (ip.row == timeHeaderRow) {
            self.timePickerExpanded = !self.timePickerExpanded;
            if (self.timePickerExpanded) self.datePickerExpanded = NO;
            [tableView reloadData];
            return;
        }
        if (self.timePickerExpanded && ip.row > timeHeaderRow && ip.row < durationRow) {
            NSArray<NSNumber *> *hours = [self visibleHoursForSelectedDay];
            if (hours.count == 0) return;
            NSInteger h = hours[(NSUInteger)(ip.row - timeHeaderRow - 1)].integerValue;
            if (self.selectedDate && [self isBusySlotAtDay:self.selectedDate hour:h]) return;
            self.userEditedSelection = YES;
            self.selectedHour = h;
            self.timePickerExpanded = NO;
            [tableView reloadData];
            return;
        }
        return;
    }

    if (ip.section == FHBookingSectionSubmit) {
        [self submitTapped];
        return;
    }

    if (ip.section == FHBookingSectionBusySlots && self.bookings.count == 0 && self.loadError.length > 0 && !self.loadingBookings) {
        [self refreshTriggered];
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTriggered];
        return YES;
    }
    return NO;
}

@end
