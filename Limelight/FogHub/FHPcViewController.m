//
//  FHPcViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHPcViewController.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "FHPing.h"
#import "FHPingService.h"
#import "FHImageCache.h"
#import "FHGamesViewController.h"
#import "FHAutoPair.h"
#import "FHBookingSlotViewController.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import "DataManager.h"
#import "TemporarySettings.h"

static BOOL FHIsMoonlightStreamResolution16By9(void) {
    TemporarySettings *settings = [[[DataManager alloc] init] getSettings];
    NSInteger width = [settings.width integerValue];
    NSInteger height = [settings.height integerValue];
    if (width <= 0 || height <= 0) {
        return YES;
    }
    double ratio = (double)width / (double)height;
    return fabs(ratio - (16.0 / 9.0)) < 0.01;
}

typedef NS_ENUM(NSInteger, FHPcSection) {
    FHPcSectionSummary = 0,
    FHPcSectionGames,
    FHPcSectionDetails,
    FHPcSectionActions,
    FHPcSectionCount
};

typedef NS_ENUM(NSInteger, FHPcSummaryRow) {
    FHPcSummaryRowStatus = 0,
    FHPcSummaryRowPlayNow,
    FHPcSummaryRowPrice,
    FHPcSummaryRowBonusMinutes,
    FHPcSummaryRowMerchant,
    FHPcSummaryRowPing,
    FHPcSummaryRowGpu,
    FHPcSummaryRowCpu,
    FHPcSummaryRowButtons,
};

typedef NS_ENUM(NSInteger, FHPcActionRow) {
    FHPcActionFavorite = 0,
    FHPcActionMeasurePing,
    FHPcActionOpenWeb,
    FHPcActionCount
};

static const NSUInteger kGamesPreview = 6;
static const CGSize kLogo = {92, 35};

@interface FHPcSummaryButtonsCell : UITableViewCell
@property (nonatomic, strong, readonly) UIStackView *buttonsStack;
@property (nonatomic, strong, readonly) UIButton *playButton;
@property (nonatomic, strong, readonly) UIButton *scheduleButton;
@property (nonatomic, copy, nullable) void (^onPlayTap)(void);
@property (nonatomic, copy, nullable) void (^onScheduleTap)(void);
- (void)configureBookable:(BOOL)bookable canScheduleBooking:(BOOL)canScheduleBooking;
@end

@implementation FHPcSummaryButtonsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _playButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _playButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_playButton addTarget:self action:@selector(handlePlayTap) forControlEvents:UIControlEventTouchUpInside];

        _scheduleButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _scheduleButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_scheduleButton addTarget:self action:@selector(handleScheduleTap) forControlEvents:UIControlEventTouchUpInside];

        _buttonsStack = [[UIStackView alloc] initWithArrangedSubviews:@[_playButton, _scheduleButton]];
        _buttonsStack.axis = UILayoutConstraintAxisVertical;
        _buttonsStack.spacing = 10.0;
        _buttonsStack.alignment = UIStackViewAlignmentFill;
        _buttonsStack.distribution = UIStackViewDistributionFill;
        _buttonsStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_buttonsStack];

        NSLayoutConstraint *bottom = [_buttonsStack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12.0];
        bottom.priority = UILayoutPriorityDefaultHigh;

        [NSLayoutConstraint activateConstraints:@[
            [_buttonsStack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12.0],
            bottom,
            [_buttonsStack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16.0],
            [_buttonsStack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16.0],
        ]];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    BOOL wide = (self.contentView.bounds.size.width >= 560.0) && !self.scheduleButton.hidden;
    UILayoutConstraintAxis targetAxis = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    UIStackViewDistribution targetDist = wide ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    if (self.buttonsStack.axis != targetAxis || self.buttonsStack.distribution != targetDist) {
        self.buttonsStack.axis = targetAxis;
        self.buttonsStack.distribution = targetDist;
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.onPlayTap = nil;
    self.onScheduleTap = nil;
}

- (void)configureBookable:(BOOL)bookable canScheduleBooking:(BOOL)canScheduleBooking {
    UIButtonConfiguration *playCfg = [UIButtonConfiguration filledButtonConfiguration];
    playCfg.buttonSize = UIButtonConfigurationSizeLarge;
    playCfg.title = @"Забронировать и подключить";
    playCfg.image = [UIImage systemImageNamed:@"play.fill"];
    playCfg.imagePadding = 8.0;
    if (bookable) {
        playCfg.baseBackgroundColor = [UIColor systemGreenColor];
        playCfg.baseForegroundColor = [UIColor whiteColor];
    }
    self.playButton.configuration = playCfg;
    self.playButton.enabled = bookable;

    UIButtonConfiguration *schedCfg = [UIButtonConfiguration tintedButtonConfiguration];
    schedCfg.buttonSize = UIButtonConfigurationSizeLarge;
    schedCfg.title = @"Забронировать на время";
    schedCfg.image = [UIImage systemImageNamed:@"calendar.badge.plus"];
    schedCfg.imagePadding = 8.0;
    self.scheduleButton.configuration = schedCfg;
    self.scheduleButton.hidden = !canScheduleBooking;
    [self setNeedsLayout];
}

- (void)handlePlayTap {
    if (self.onPlayTap) self.onPlayTap();
}

- (void)handleScheduleTap {
    if (self.onScheduleTap) self.onScheduleTap();
}

@end

@interface FHPcViewController () <FHGamepadNavigable>
@property (nonatomic, strong) FHPc *pc;
@property (nonatomic, strong, nullable) NSArray<FHGame *> *games;
@property (nonatomic) BOOL playStationKnown;
@property (nonatomic) NSInteger foghubPingMs;
@property (nonatomic, strong) NSDate *foghubPingAt;
@property (nonatomic, strong) NSArray<NSNumber *> *summaryRows;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *detailsInfo;
@property (nonatomic) BOOL detailsExpanded;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) NSArray<FHGame *> *topGames;
@property (nonatomic, strong) UIBarButtonItem *refreshButton;
@property (nonatomic, strong) UIBarButtonItem *favButton;
@property (nonatomic) BOOL favBarIsFilled;
@property (nonatomic) BOOL loadingView, loadingPreview;
@property (nonatomic) NSUInteger refreshToken;
@property (nonatomic, copy, nullable) NSString *gamesLoadError;
@end

@implementation FHPcViewController

- (instancetype)initWithPc:(FHPc *)pc {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pc = pc;
        self.games = pc.games ?: [[FHClient shared] cachedGamesForPc:pc.pcId];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.pc.name;
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.refreshButton = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                           gamepadAction:FHGamepadActionRefresh
                                                                  target:self
                                                                selector:@selector(refreshTapped)];
    self.refreshButton.accessibilityLabel = @"Обновить";
    [self updateFavoriteBarButton:(self.pc.hasViewDetails && self.pc.isFavorite) forceUpdate:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pingUpdated:) name:FHPingUpdatedNotification object:nil];
    [self rebuild];
    [self refreshWithForce:NO];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
    [self refreshPingRows];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak FHPcViewController *weakSelf = self;
    [self.timer invalidate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *t) {
        FHPcViewController *s = weakSelf; if (!s) { [t invalidate]; return; }
        [[FHPingService shared] requestPcs:@[@(s.pc.pcId)] force:NO];   // Замеряет повторно не чаще раза в 30 с
        [s refreshPingRows];
    }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.timer invalidate];
    self.timer = nil;
}

- (void)refreshTapped {
    [self refreshWithForce:YES];
}

- (void)refresh {
    [self refreshWithForce:YES];
}

- (void)refreshWithForce:(BOOL)force {
    __weak FHPcViewController *weakSelf = self;
    NSUInteger token = ++self.refreshToken;
    self.loadingView = YES;
    self.loadingPreview = YES;
    self.gamesLoadError = nil;
    [self rebuild];

    [[FHClient shared] fetchPcView:self.pc.pcId expandGames:YES forceRefresh:force completion:^(FHPc * _Nullable pc, NSError * _Nullable err) {
        FHPcViewController *s = weakSelf;
        if (!s || s.refreshToken != token) return;
        s.loadingView = NO;
        if (pc) {
            pc.playStation = s.playStationKnown;
            s.pc = pc;
            if (pc.name.length) s.title = pc.name;
            s.games = pc.games ?: @[];
            s.gamesLoadError = nil;
        } else if (!s.games) {
            s.gamesLoadError = err.localizedDescription ?: @"Не удалось загрузить игры";
        } else if (err && s.view.window) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось обновить карточку ПК" from:s];
        }
        [s rebuild];
    }];

    [[FHClient shared] fetchPreviewExtras:self.pc.pcId forceRefresh:force completion:^(BOOL ps5, NSString * _Nullable moonlightAddr, NSError * _Nullable err) {
        FHPcViewController *s = weakSelf;
        if (!s || s.refreshToken != token) return;
        s.loadingPreview = NO;
        if (err) {
            [s rebuild];
            if ([[FHClient shared] bestMoonlightAddress:s.pc.pcId]) [s measure:YES];
            return;
        }
        s.playStationKnown = ps5;
        s.pc.playStation = ps5;
        [s rebuild];
        [s measure:YES];
    }];
}

- (void)measure:(BOOL)force {
    [[FHPingService shared] requestPcs:@[@(self.pc.pcId)] force:force];
    __weak FHPcViewController *weakSelf = self;
    NSString *siteHost = [NSURL URLWithString:FHBaseURL].host ?: @"foghub.ru";
    [FHPing tcpPingHost:siteHost port:443 timeout:3 completion:^(NSInteger ms) {
        FHPcViewController *s = weakSelf;
        if (!s) return;
        s.foghubPingMs = ms == 0 ? 1 : ms;
        s.foghubPingAt = [NSDate date];
        [s refreshPingRows];
    }];
    [self refreshPingRows];
}

- (void)pingUpdated:(NSNotification *)n {
    if ([n.userInfo[@"pcId"] integerValue] == self.pc.pcId) {
        [self refreshPingRows];
    }
}

- (NSString *)address { return [[FHClient shared] bestMoonlightAddress:self.pc.pcId]; }

- (NSString *)foghubPingText {
    NSString *fh = self.foghubPingMs == 0 ? @"…" : (self.foghubPingMs > 0 ? [NSString stringWithFormat:@"%ld мс", (long)self.foghubPingMs] : @"нет ответа");
    if (self.foghubPingAt) fh = [fh stringByAppendingFormat:@" · %@", [FHPingService ageText:self.foghubPingAt]];
    return fh;
}

- (NSArray<NSNumber *> *)buildSummaryRows {
    FHPc *pc = self.pc;
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    [rows addObject:@(FHPcSummaryRowStatus)];
    if (pc.hasViewDetails && pc.viewLoadedWithAuth) {
        [rows addObject:@(FHPcSummaryRowPlayNow)];
    }
    [rows addObject:@(FHPcSummaryRowPrice)];
    if (pc.bonusMinutes > 0) {
        [rows addObject:@(FHPcSummaryRowBonusMinutes)];
    }
    if (pc.merchant.length > 0) {
        [rows addObject:@(FHPcSummaryRowMerchant)];
    }
    [rows addObject:@(FHPcSummaryRowPing)];
    if (pc.gpu.length > 0) {
        [rows addObject:@(FHPcSummaryRowGpu)];
    }
    if (pc.cpu.length > 0) {
        [rows addObject:@(FHPcSummaryRowCpu)];
    }
    [rows addObject:@(FHPcSummaryRowButtons)];
    return rows;
}

- (NSArray<NSArray<NSString *> *> *)buildDetailsInfo {
    FHPc *pc = self.pc;
    NSMutableArray<NSArray<NSString *> *> *details = [NSMutableArray array];

    NSString *insecPrice = [pc formattedInsecurePricePerHour];
    if (insecPrice.length) [details addObject:@[@"Тариф insecure (без шифрования)", insecPrice]];
    if (pc.hasViewDetails && pc.hourback > 0) {
        [details addObject:@[@"Кешбэк (бонусы/час)", [NSString stringWithFormat:@"%ld%%", (long)pc.hourback]]];
    }
    if (pc.bonusMinutes > 0) {
        [details addObject:@[@"Бонусные минуты", [NSString stringWithFormat:@"%ld мин", (long)pc.bonusMinutes]]];
    }
    if (pc.hasAllowBonus) {
        [details addObject:@[@"Оплата бонусами", pc.allowBonus ? @"да" : @"нет"]];
    }
    if (pc.ramGb > 0) {
        [details addObject:@[@"ОЗУ", pc.ramAuto ? [NSString stringWithFormat:@"%ld ГБ (авто)", (long)pc.ramGb]
                                                 : [NSString stringWithFormat:@"%ld ГБ", (long)pc.ramGb]]];
    }
    if (pc.resolutionText.length) [details addObject:@[@"Разрешение", pc.resolutionText]];
    if (pc.ratingTotal > 0 || pc.ratingHardware > 0) {
        [details addObject:@[@"Рейтинг", [NSString stringWithFormat:@"общий %.1f · железо %.1f", pc.ratingTotal, pc.ratingHardware]]];
    }
    [details addObject:@[@"Виртуальный дисплей", pc.virtualDisplay ? @"да" : @"нет"]];
    NSString *mic = @"нет";
    if (pc.microphone && pc.streamingMicrophone) mic = @"да (передача в стрим)";
    else if (pc.microphone) mic = @"да (без передачи в стрим)";
    else if (pc.streamingMicrophone) mic = @"передача в стрим";
    [details addObject:@[@"Микрофон", mic]];
    [details addObject:@[@"DLSS", pc.dlss5 ? @"да" : @"нет"]];
    [details addObject:@[@"Бесплатная установка", pc.freeInstall ? @"да" : @"нет"]];
    [details addObject:@[@"PS5", pc.playStation ? @"есть" : @"нет"]];
    if (pc.booking && pc.booking.enabled) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (pc.booking.maxLength > 0) [parts addObject:[NSString stringWithFormat:@"до %ld ч", (long)pc.booking.maxLength]];
        if (pc.booking.days > 0) [parts addObject:[NSString stringWithFormat:@"на %ld дн.", (long)pc.booking.days]];
        if (pc.booking.delay > 0) [parts addObject:[NSString stringWithFormat:@"опоздание %ld мин", (long)pc.booking.delay]];
        if (pc.booking.penalty > 0) [parts addObject:[NSString stringWithFormat:@"штраф %ld ₽", (long)pc.booking.penalty]];
        NSString *summary = parts.count ? [parts componentsJoinedByString:@" · "] : (pc.canScheduleBooking ? @"доступно" : @"недоступно");
        [details addObject:@[@"Бронирование", summary]];
    }
    if (pc.merchant.length) [details addObject:@[@"Мерчант", pc.merchant]];
    if (pc.regionName.length || pc.region) {
        [details addObject:@[@"Регион", pc.regionName.length ? pc.regionName : [NSString stringWithFormat:@"ID %@", pc.region]]];
    }
    if (pc.hasViewDetails && pc.viewLoadedWithAuth) {
        NSString *favText;
        if (pc.isFavorite) {
            favText = pc.favoriteComment.length ? [NSString stringWithFormat:@"да (%@)", pc.favoriteComment] : @"да";
        } else {
            favText = pc.favoriteCount > 0 ? [NSString stringWithFormat:@"нет (у игроков: %ld)", (long)pc.favoriteCount] : @"нет";
        }
        [details addObject:@[@"Избранное", favText]];
    } else if (pc.favoriteCount > 0) {
        [details addObject:@[@"В избранном у игроков", [NSString stringWithFormat:@"%ld", (long)pc.favoriteCount]]];
    }
    if (pc.dateUpdate.length) [details addObject:@[@"Обновлено", pc.dateUpdate]];

    NSString *addr = [self address];
    [details addObject:@[@"Адрес сервера", addr ? [FHActions plainAddress:addr] : (self.loadingPreview ? @"…" : @"-")]];
    [details addObject:@[@"Пинг до сайта foghub.ru", [self foghubPingText]]];
    return details;
}

- (void)updateFavoriteBarButton:(BOOL)isFav forceUpdate:(BOOL)forceUpdate {
    if (!forceUpdate && self.favButton && self.favBarIsFilled == isFav) return;
    self.favBarIsFilled = isFav;
    self.favButton = [FHGamepadGlyphView barButtonItemWithTitle:nil
                                                    systemImage:(isFav ? @"star.fill" : @"star")
                                                  gamepadAction:FHGamepadActionSecondary
                                                         target:self
                                                       selector:@selector(toggleFavorite)];
    self.favButton.accessibilityLabel = @"Избранное";
    if (self.refreshButton) {
        self.navigationItem.rightBarButtonItems = @[self.refreshButton, self.favButton];
    }
}

- (void)toggleFavorite {
    [self promptFavorite];
}

- (void)rebuild {
    FHPc *pc = self.pc;
    [self updateFavoriteBarButton:(pc.hasViewDetails && pc.isFavorite) forceUpdate:NO];
    self.summaryRows = [self buildSummaryRows];
    self.detailsInfo = [self buildDetailsInfo];
    [self.tableView reloadData];
}

- (void)refreshPingRows {
    self.detailsInfo = [self buildDetailsInfo];
    if (!self.isViewLoaded || self.tableView.numberOfSections <= FHPcSectionDetails) return;

    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray array];
    NSUInteger pingIdx = [self.summaryRows indexOfObject:@(FHPcSummaryRowPing)];
    if (pingIdx != NSNotFound && (NSInteger)pingIdx < [self.tableView numberOfRowsInSection:FHPcSectionSummary]) {
        [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)pingIdx inSection:FHPcSectionSummary]];
    }
    if (self.detailsExpanded && self.detailsInfo.count > 0) {
        NSInteger fhRow = (NSInteger)self.detailsInfo.count;
        if (fhRow < [self.tableView numberOfRowsInSection:FHPcSectionDetails]) {
            [paths addObject:[NSIndexPath indexPathForRow:fhRow inSection:FHPcSectionDetails]];
        }
    }
    if (paths.count > 0) {
        [self.tableView reconfigureRowsAtIndexPaths:paths];
    }
}

- (void)toggleDetails {
    NSUInteger count = self.detailsInfo.count;
    if (count == 0) return;
    BOOL expanding = !self.detailsExpanded;
    self.detailsExpanded = expanding;

    NSMutableArray<NSIndexPath *> *changed = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        [changed addObject:[NSIndexPath indexPathForRow:(NSInteger)(i + 1) inSection:FHPcSectionDetails]];
    }
    NSIndexPath *toggle = [NSIndexPath indexPathForRow:0 inSection:FHPcSectionDetails];
    [self.tableView performBatchUpdates:^{
        if (expanding) {
            [self.tableView insertRowsAtIndexPaths:changed withRowAnimation:UITableViewRowAnimationFade];
        } else {
            [self.tableView deleteRowsAtIndexPaths:changed withRowAnimation:UITableViewRowAnimationFade];
        }
    } completion:nil];
    [self.tableView reconfigureRowsAtIndexPaths:@[toggle]];
}

- (void)promptFavorite {
    if (![FHClient shared].hasStoredAuth) {
        __weak FHPcViewController *weakSelf = self;
        [FHActions presentLoginFrom:self completion:^(BOOL ok) {
            FHPcViewController *s = weakSelf;
            if (ok && s) [s refreshWithForce:YES];
        }];
        return;
    }
    BOOL currentlyFav = self.pc.hasViewDetails && self.pc.isFavorite;
    NSString *currentComment = self.pc.favoriteComment ?: @"";
    UIAlertController *a = [UIAlertController alertControllerWithTitle:(currentlyFav ? @"Избранное" : @"Добавить в избранное")
                                                               message:@"Необязательный комментарий (до 200 символов)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Например, любимый сервер";
        tf.text = currentComment;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak FHPcViewController *weakSelf = self;
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction fh_actionWithTitle:(currentlyFav ? @"Сохранить" : @"Добавить") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        FHPcViewController *s0 = weakSelf;
        if (!s0) return;
        NSString *comment = wa.textFields.firstObject.text ?: @"";
        [[FHClient shared] setFavoritePc:s0.pc.pcId remove:NO comment:comment completion:^(FHFavoriteResult * _Nullable res, NSError * _Nullable err) {
            FHPcViewController *s = weakSelf; if (!s) return;
            if (err || !res) { [FHActions showError:err.localizedDescription ?: @"Не удалось обновить избранное" from:s]; return; }
            if (!s.pc.isFavorite && res.isFavorite) s.pc.favoriteCount += 1;
            s.pc.hasViewDetails = YES;
            s.pc.viewLoadedWithAuth = YES;
            s.pc.isFavorite = res.isFavorite;
            s.pc.favoriteComment = res.comment;
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            [s rebuild];
            if (s.onChange) s.onChange();
        }];
    }]];
    if (currentlyFav) {
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Удалить из избранного" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHPcViewController *s0 = weakSelf;
            if (!s0) return;
            [[FHClient shared] setFavoritePc:s0.pc.pcId remove:YES comment:nil completion:^(FHFavoriteResult * _Nullable res, NSError * _Nullable err) {
                FHPcViewController *s = weakSelf; if (!s) return;
                if (err || !res) { [FHActions showError:err.localizedDescription ?: @"Не удалось удалить из избранного" from:s]; return; }
                if (s.pc.isFavorite && !res.isFavorite && s.pc.favoriteCount > 0) s.pc.favoriteCount -= 1;
                s.pc.hasViewDetails = YES;
                s.pc.viewLoadedWithAuth = YES;
                s.pc.isFavorite = res.isFavorite;
                s.pc.favoriteComment = res.comment;
                [s rebuild];
                if (s.onChange) s.onChange();
            }];
        }]];
    }
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return FHPcSectionCount; }

- (NSInteger)gameRows {
    if (!self.games) return 1;
    if (self.games.count == 0) return 1;
    return (NSInteger)MIN(self.games.count, kGamesPreview) + (self.games.count > kGamesPreview ? 1 : 0);
}

- (void)openScheduleBooking {
    if (!self.pc.canScheduleBooking) return;
    __weak FHPcViewController *weakSelf = self;
    if (![FHClient shared].hasStoredAuth) {
        [FHActions presentLoginFrom:self completion:^(BOOL ok) {
            FHPcViewController *s = weakSelf;
            if (ok && s) [s refreshWithForce:YES];
        }];
        return;
    }
    FHBookingSlotViewController *vc = [[FHBookingSlotViewController alloc] initForCreateWithPc:self.pc];
    vc.onSuccess = ^(FHPcBooking *booking) {
        FHPcViewController *s = weakSelf;
        if (!s) return;
        if (s.onChange) s.onChange();
        [s refreshWithForce:YES];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHPcSectionSummary: return (NSInteger)self.summaryRows.count;
        case FHPcSectionGames: return [self gameRows];
        case FHPcSectionDetails: return 1 + (self.detailsExpanded ? (NSInteger)self.detailsInfo.count : 0);
        case FHPcSectionActions: return FHPcActionCount;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == FHPcSectionGames) {
        NSUInteger count = self.games ? self.games.count : (self.pc.gameCount > 0 ? (NSUInteger)self.pc.gameCount : 0);
        return count > 0 ? [NSString stringWithFormat:@"Игры на ПК (%lu)", (unsigned long)count] : @"Игры на ПК";
    }
    return nil;
}

- (void)configurePingContent:(UIListContentConfiguration *)cfg {
    FHPc *pc = self.pc;
    FHPingService *ps = [FHPingService shared];
    FHPingResult *r = [ps resultForPc:pc.pcId];
    BOOL measuring = [ps isMeasuring:pc.pcId];
    NSString *pingText;
    UIColor *pingColor;
    if (r) {
        if (r.ms >= 0) {
            pingText = [NSString stringWithFormat:@"%ld мс · %@", (long)r.ms, [FHPingService ageText:r.at]];
            pingColor = r.ms <= 40 ? [UIColor systemGreenColor] : (r.ms <= 80 ? [UIColor systemOrangeColor] : [UIColor systemRedColor]);
        } else {
            pingText = [NSString stringWithFormat:@"нет ответа · %@", [FHPingService ageText:r.at]];
            pingColor = [UIColor systemRedColor];
        }
        if (measuring) pingText = [pingText stringByAppendingString:@" ↻"];
    } else if (measuring) {
        pingText = @"замеряю…";
        pingColor = [UIColor secondaryLabelColor];
    } else if (pc.siteLatencyMs >= 0) {
        pingText = [NSString stringWithFormat:@"%ld мс (сервер)", (long)pc.siteLatencyMs];
        pingColor = [UIColor secondaryLabelColor];
    } else {
        pingText = @"-";
        pingColor = [UIColor tertiaryLabelColor];
    }
    cfg.text = @"Пинг";
    cfg.secondaryText = pingText;
    cfg.secondaryTextProperties.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
    cfg.image = [UIImage systemImageNamed:@"wifi"];
    cfg.imageProperties.tintColor = pingColor;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHPcSectionSummary) {
        FHPcSummaryRow rowType = (FHPcSummaryRow)self.summaryRows[(NSUInteger)ip.row].integerValue;
        if (rowType == FHPcSummaryRowButtons) {
            FHPcSummaryButtonsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"summaryButtons"];
            if (!cell) {
                cell = [[FHPcSummaryButtonsCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"summaryButtons"];
            }
            [cell configureBookable:self.pc.bookable canScheduleBooking:self.pc.canScheduleBooking];
            __weak FHPcViewController *weakSelf = self;
            cell.onPlayTap = ^{
                [weakSelf startBookingWithGameId:nil];
            };
            cell.onScheduleTap = ^{
                [weakSelf openScheduleBooking];
            };
            return cell;
        }

        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"summaryInfo"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"summaryInfo"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        FHPc *pc = self.pc;
        switch (rowType) {
            case FHPcSummaryRowStatus: {
                UIColor *statusColor = pc.bookable ? [UIColor systemGreenColor]
                    : (pc.busy ? [UIColor systemRedColor] : [UIColor tertiaryLabelColor]);
                NSString *statusText = pc.bookable ? @"свободен (FH)"
                    : (pc.busy ? @"занят" : (pc.status.length ? pc.status : @"?"));
                UIImageSymbolConfiguration *dotCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightRegular];
                cfg.text = @"Статус";
                cfg.secondaryText = statusText;
                cfg.secondaryTextProperties.color = pc.bookable ? [UIColor systemGreenColor]
                    : (pc.busy ? [UIColor systemRedColor] : [UIColor secondaryLabelColor]);
                cfg.image = [UIImage systemImageNamed:@"circle.fill" withConfiguration:dotCfg];
                cfg.imageProperties.tintColor = statusColor;
                break;
            }
            case FHPcSummaryRowPlayNow:
                cfg.text = @"Запуск сейчас";
                cfg.secondaryText = pc.canPlay ? @"доступен" : @"недоступен";
                cfg.secondaryTextProperties.color = pc.canPlay ? [UIColor systemGreenColor] : [UIColor secondaryLabelColor];
                break;
            case FHPcSummaryRowPrice:
                cfg.text = @"Цена";
                cfg.secondaryText = [pc formattedPricePerHour];
                cfg.secondaryTextProperties.font = [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightBold];
                cfg.secondaryTextProperties.color = [UIColor labelColor];
                break;
            case FHPcSummaryRowBonusMinutes:
                cfg.text = @"Бонусные минуты";
                cfg.secondaryText = [NSString stringWithFormat:@"%ld мин", (long)pc.bonusMinutes];
                cfg.secondaryTextProperties.color = [UIColor systemGreenColor];
                cfg.image = [UIImage systemImageNamed:@"gift.fill"];
                cfg.imageProperties.tintColor = [UIColor systemGreenColor];
                break;
            case FHPcSummaryRowMerchant:
                cfg.text = @"Мерчант";
                cfg.secondaryText = pc.merchant;
                cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
                cfg.image = [UIImage systemImageNamed:@"person.fill"];
                cfg.imageProperties.tintColor = [UIColor secondaryLabelColor];
                break;
            case FHPcSummaryRowPing:
                [self configurePingContent:cfg];
                break;
            case FHPcSummaryRowGpu:
                cfg.text = @"Видеокарта";
                cfg.secondaryText = pc.gpu;
                cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
                cfg.secondaryTextProperties.numberOfLines = 2;
                break;
            case FHPcSummaryRowCpu:
                cfg.text = @"Процессор";
                cfg.secondaryText = pc.cpu;
                cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
                cfg.secondaryTextProperties.numberOfLines = 2;
                break;
            case FHPcSummaryRowButtons:
                break;
        }
        cell.contentConfiguration = cfg;
        return cell;
    }

    if (ip.section == FHPcSectionGames) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"game"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        if (!self.games) {
            if (!self.gamesLoadError.length) {
                return [FHSkeletonTableCell dequeueInTableView:tableView style:FHSkeletonStyleGameRow];
            }
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = [NSString stringWithFormat:@"Ошибка загрузки игр: %@ (нажмите, чтобы повторить)", self.gamesLoadError];
            cfg.textProperties.color = [UIColor systemRedColor];
            cfg.textProperties.numberOfLines = 0;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.contentConfiguration = cfg;
            return cell;
        }
        if (self.games.count == 0) {
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = @"Список игр пуст";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
            cell.contentConfiguration = cfg;
            return cell;
        }
        if ((NSUInteger)ip.row >= kGamesPreview) {
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = [NSString stringWithFormat:@"Все игры (%lu)…", (unsigned long)self.games.count];
            cfg.textProperties.color = self.view.tintColor;
            cell.contentConfiguration = cfg;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }

        FHGame *g = [self previewGames][ip.row];
        NSString *thumb = [g preferredThumbnailURL];
        NSString *logoURL = g.urlCapsuleImage.length ? g.urlCapsuleImage
            : (g.urlImage.length ? g.urlImage
               : (thumb.length ? thumb : [[FHClient shared] cachedLogoForGameId:g.gameId]));
        UIImage *cached = logoURL.length ? [[FHImageCache shared] cachedImageForURL:logoURL] : nil;

        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.text = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
        cfg.textProperties.numberOfLines = 1;
        cfg.secondaryText = [g pcGameMetadataSummary];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 2;
        cfg.imageProperties.maximumSize = kLogo;
        cfg.imageProperties.reservedLayoutSize = kLogo;
        cfg.imageProperties.cornerRadius = 6.0;
        cfg.image = [FHImageCache thumbnail:cached size:kLogo];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDetailDisclosureButton;
        cell.selectionStyle = self.pc.bookable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;

        if (!cached && logoURL.length) {
            NSInteger gid = g.gameId;
            __weak FHPcViewController *weakSelf = self;
            [[FHImageCache shared] imageForURL:logoURL completion:^(UIImage * _Nullable img) {
                FHPcViewController *s = weakSelf;
                if (!s || !img) return;
                UITableViewCell *c = [s.tableView cellForRowAtIndexPath:ip];
                NSArray<FHGame *> *cur = [s previewGames];
                if (c && (NSUInteger)ip.row < cur.count && cur[ip.row].gameId == gid) {
                    if ([c.contentConfiguration isKindOfClass:[UIListContentConfiguration class]]) {
                        UIListContentConfiguration *updated = [(UIListContentConfiguration *)c.contentConfiguration copy];
                        updated.image = [FHImageCache thumbnail:img size:kLogo];
                        [UIView transitionWithView:c.contentView duration:0.20 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
                            c.contentConfiguration = updated;
                        } completion:nil];
                    }
                }
            }];
        }
        return cell;
    }

    if (ip.section == FHPcSectionDetails) {
        if (ip.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"detailsToggle"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"detailsToggle"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = self.detailsExpanded ? @"Свернуть" : @"Подробнее";
            cfg.textProperties.color = self.view.tintColor;
            cfg.image = [UIImage systemImageNamed:(self.detailsExpanded ? @"chevron.up" : @"chevron.down")];
            cfg.imageProperties.tintColor = self.view.tintColor;
            cell.contentConfiguration = cfg;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"detailsInfo"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"detailsInfo"];
        NSArray<NSString *> *item = self.detailsInfo[(NSUInteger)(ip.row - 1)];
        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        cfg.text = item[0];
        cfg.textProperties.color = [UIColor labelColor];
        cfg.secondaryText = item[1];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 2;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"action"];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
    cfg.textProperties.color = self.view.tintColor;
    cfg.imageProperties.tintColor = self.view.tintColor;

    switch ((FHPcActionRow)ip.row) {
        case FHPcActionFavorite: {
            BOOL isFav = (self.pc.hasViewDetails && self.pc.isFavorite);
            cfg.text = isFav ? @"Избранное: изменить или удалить…" : @"Добавить в избранное…";
            cfg.image = [UIImage systemImageNamed:(isFav ? @"star.fill" : @"star")];
            if (isFav) cfg.imageProperties.tintColor = [UIColor systemYellowColor];
            break;
        }
        case FHPcActionMeasurePing:
            cfg.text = @"Измерить пинг сейчас";
            cfg.image = [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"];
            break;
        case FHPcActionOpenWeb:
            cfg.text = @"Открыть на foghub.ru";
            cfg.image = [UIImage systemImageNamed:@"safari"];
            break;
        case FHPcActionCount:
            break;
    }
    cell.contentConfiguration = cfg;
    return cell;
}

- (void)setGames:(NSArray<FHGame *> *)games {
    _games = games;
    NSArray *sorted = [games sortedArrayUsingComparator:^NSComparisonResult(FHGame *a, FHGame *b) {
        BOOL aHas = (a.urlCapsuleImage.length > 0 || a.urlImage.length > 0 || [a preferredThumbnailURL].length > 0);
        BOOL bHas = (b.urlCapsuleImage.length > 0 || b.urlImage.length > 0 || [b preferredThumbnailURL].length > 0);
        if (aHas != bHas) return aHas ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    _topGames = [sorted subarrayWithRange:NSMakeRange(0, MIN(sorted.count, kGamesPreview))];
}

- (NSArray<FHGame *> *)previewGames { return self.topGames ?: @[]; }

- (void)startBookingWithGameId:(nullable NSNumber *)gameId {
    if (!self.pc.bookable) {
        [FHActions showError:@"ПК сейчас занят или недоступен через FH" from:self];
        return;
    }
    __weak FHPcViewController *weakSelf = self;
    void (^proceed)(void) = ^{
        FHPcViewController *s0 = weakSelf;
        if (!s0) return;
        UIViewController *presenter = s0.navigationController ?: s0;
        [FHAutoPair confirmAndRunForPcId:s0.pc.pcId name:s0.pc.name gameId:gameId priceKopecks:s0.pc.priceKopecks
                                    from:presenter completion:^(BOOL booked) {
            FHPcViewController *s = weakSelf;
            if (!s) return;
            if (booked && s.onChange) s.onChange();
            [s refreshWithForce:YES];
        }];
    };
    if (!self.pc.virtualDisplay && !FHIsMoonlightStreamResolution16By9()) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Нестандартное соотношение сторон"
                                                                       message:@"В настройках стрима выбрано нестандартное соотношение сторон. Этот ПК не поддерживает динамическое разрешение, поэтому во время игры по краям появятся чёрные полосы."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction fh_actionWithTitle:@"Продолжить" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            proceed();
        }]];
        [alert addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    proceed();
}

- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)ip {
    if (ip.section != FHPcSectionGames) return;
    NSArray<FHGame *> *cur = [self previewGames];
    if (!self.games || (NSUInteger)ip.row >= kGamesPreview || (NSUInteger)ip.row >= cur.count) return;
    FHGame *g = cur[ip.row];
    FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:g];
    if (self.pc.bookable) {
        detail.pickButtonTitle = @"Забронировать ПК с этой игрой…";
        __weak FHPcViewController *weakSelf = self;
        detail.onPick = ^(FHGame *picked) {
            FHPcViewController *s = weakSelf;
            if (!s) return;
            [s.navigationController popToViewController:s animated:YES];
            id<UIViewControllerTransitionCoordinator> tc = s.navigationController.transitionCoordinator;
            if (tc) {
                [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                    if (!ctx.isCancelled) [s startBookingWithGameId:@(picked.gameId)];
                }];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{ [s startBookingWithGameId:@(picked.gameId)]; });
            }
        };
    }
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHPcViewController *weakSelf = self;
    if (ip.section == FHPcSectionDetails) {
        if (ip.row == 0) [self toggleDetails];
        return;
    }
    if (ip.section == FHPcSectionGames) {
        if (!self.games && self.gamesLoadError.length && !self.loadingView) {
            [self refreshWithForce:YES];
            return;
        }
        if (self.games.count > kGamesPreview && (NSUInteger)ip.row >= kGamesPreview) {
            FHGamesViewController *g = [[FHGamesViewController alloc] initWithGames:self.games title:[NSString stringWithFormat:@"Игры · %@", self.pc.name]];
            if (self.pc.bookable) {
                g.onPick = ^(FHGame *picked) {
                    FHPcViewController *s = weakSelf;
                    if (!s) return;
                    [s startBookingWithGameId:@(picked.gameId)];
                };
            }
            [self.navigationController pushViewController:g animated:YES];
            return;
        }
        if ((NSUInteger)ip.row < [self previewGames].count && self.pc.bookable) {
            FHGame *picked = [self previewGames][ip.row];
            [self startBookingWithGameId:@(picked.gameId)];
        }
        return;
    }
    if (ip.section != FHPcSectionActions) return;
    switch ((FHPcActionRow)ip.row) {
        case FHPcActionFavorite:
            [self promptFavorite];
            break;
        case FHPcActionMeasurePing:
            [self measure:YES];
            break;
        case FHPcActionOpenWeb: {
            NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/pc/preview?id=%ld", FHBaseURL, (long)self.pc.pcId]];
            if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
            break;
        }
        case FHPcActionCount:
            break;
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionRefresh:
            [self refreshWithForce:YES];
            return YES;
        case FHGamepadActionSecondary:
            [self toggleFavorite];
            return YES;
        default:
            return NO;
    }
}

- (void)fh_gamepadStateDidChange {
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

@end
