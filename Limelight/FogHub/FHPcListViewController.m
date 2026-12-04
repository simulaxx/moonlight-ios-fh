//
//  FHPcListViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHPcListViewController.h"
#import "FHPcViewController.h"
#import "FHPcSorter.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHPingService.h"
#import "FHGamesViewController.h"
#import "FHProfileViewController.h"
#import <CFNetwork/CFNetwork.h>

static NSString * const kFHDefaultsListMode = @"FHListFilterMode";
static NSString * const kFHDefaultsListSort = @"FHListFilterSort";
static NSString * const kFHDefaultsRegionId = @"FHListFilterRegionId";
static NSString * const kFHDefaultsRegionName = @"FHListFilterRegionName";
static NSString * const kFHDefaultsSearchText = @"FHListFilterSearchText";
static NSString * const kFHDefaultsGameId = @"FHListFilterGameId";
static NSString * const kFHDefaultsGameName = @"FHListFilterGameName";
static NSString * const kFHDefaultsGameLogoURL = @"FHListFilterGameLogoURL";

static BOOL FHIsVpnActive(void) {
    CFDictionaryRef proxySettingsRef = CFNetworkCopySystemProxySettings();
    if (!proxySettingsRef) {
        return NO;
    }
    NSDictionary *proxySettings = CFBridgingRelease(proxySettingsRef);
    id scopedObj = proxySettings[@"__SCOPED__"];
    if (![scopedObj isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSDictionary *scoped = (NSDictionary *)scopedObj;
    NSArray<NSString *> *vpnKeywords = @[@"utun", @"ipsec", @"ppp", @"tap", @"tun"];
    for (id rawKey in scoped.allKeys) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        NSString *key = [(NSString *)rawKey lowercaseString];
        for (NSString *kw in vpnKeywords) {
            if ([key containsString:kw]) {
                return YES;
            }
        }
    }
    return NO;
}

static NSString * const kFHPcCellId = @"FHPcCell";

static NSArray<NSNumber *> *FHAllListModes(void) {
    return @[
        @(FHListModeFH),
        @(FHListModeAll),
        @(FHListModePowerful),
        @(FHListModeValue),
        @(FHListModePopular),
        @(FHListModePowerfulFH),
        @(FHListModeFavorites),
    ];
}

static NSArray<NSNumber *> *FHAllListSorts(void) {
    return @[
        @(FHListSortDefault),
        @(FHListSortPriceAsc),
        @(FHListSortPriceDesc),
        @(FHListSortPingAsc),
    ];
}

static NSString *FHLabelForMode(FHListMode mode) {
    switch (mode) {
        case FHListModeFH: return @"Только FH";
        case FHListModeAll: return @"Все серверы";
        case FHListModePowerful: return @"Мощные";
        case FHListModeValue: return @"Выгодные";
        case FHListModePopular: return @"Популярные";
        case FHListModePowerfulFH: return @"Мощные FH";
        case FHListModeFavorites: return @"Избранные";
    }
    return @"Только FH";
}

static BOOL FHIsValidListMode(NSInteger rawMode) {
    switch (rawMode) {
        case FHListModeAll:
        case FHListModePowerful:
        case FHListModeValue:
        case FHListModePopular:
        case FHListModeFavorites:
        case FHListModeFH:
        case FHListModePowerfulFH:
            return YES;
        default:
            return NO;
    }
}

static UIStackView *FHMakeCompactBadgeStack(NSString *symbolName, UIColor *symbolTint, UILabel * __strong *outLabel) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbolName withConfiguration:cfg]];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.tintColor = symbolTint;
    [iconView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [iconView setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *label = [UILabel new];
    label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                  scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium]];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 1;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (outLabel) *outLabel = label;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[iconView, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 2;
    [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [stack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return stack;
}

static UILabel *FHMakePcSecondaryLabel(void) {
    UILabel *label = [UILabel new];
    label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
                  scaledFontForFont:[UIFont systemFontOfSize:13 weight:UIFontWeightRegular]];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

@interface FHPcCell : UITableViewCell
@property (nonatomic, strong) UIImageView *dotView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIStackView *gamesBadge;
@property (nonatomic, strong) UILabel *gamesLabel;
@property (nonatomic, strong) UIStackView *ratingBadge;
@property (nonatomic, strong) UILabel *ratingLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *cpuLabel;
@property (nonatomic, strong) UILabel *priceLabel;
@property (nonatomic, strong) UIImageView *wifiView;
@property (nonatomic, strong) UILabel *pingLabel;
- (void)configureWithPc:(FHPc *)pc;
@end

@implementation FHPcCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16, 10, 8);

        UIImageSymbolConfiguration *dotCfg = [UIImageSymbolConfiguration configurationWithPointSize:8 weight:UIFontWeightRegular];
        _dotView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"circle.fill" withConfiguration:dotCfg]];
        _dotView.contentMode = UIViewContentModeScaleAspectFit;
        [_dotView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_dotView setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [_dotView.widthAnchor constraintEqualToConstant:8],
            [_dotView.heightAnchor constraintEqualToConstant:8],
        ]];

        _nameLabel = [UILabel new];
        _nameLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                           scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightMedium]];
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_nameLabel setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [_nameLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

        UILabel *gamesLbl = nil;
        _gamesBadge = FHMakeCompactBadgeStack(@"gamecontroller.fill", [UIColor secondaryLabelColor], &gamesLbl);
        _gamesLabel = gamesLbl;

        UILabel *ratingLbl = nil;
        _ratingBadge = FHMakeCompactBadgeStack(@"star.fill", [UIColor systemOrangeColor], &ratingLbl);
        _ratingLabel = ratingLbl;

        UIStackView *topLeftStack = [[UIStackView alloc] initWithArrangedSubviews:@[_dotView, _nameLabel, _gamesBadge, _ratingBadge]];
        topLeftStack.translatesAutoresizingMaskIntoConstraints = NO;
        topLeftStack.axis = UILayoutConstraintAxisHorizontal;
        topLeftStack.alignment = UIStackViewAlignmentCenter;
        topLeftStack.spacing = 6;

        UIView *topLeftWrap = [UIView new];
        [topLeftWrap addSubview:topLeftStack];
        NSLayoutConstraint *wrapHugWidth = [topLeftWrap.widthAnchor constraintEqualToAnchor:topLeftStack.widthAnchor];
        wrapHugWidth.priority = UILayoutPriorityDefaultLow;
        [NSLayoutConstraint activateConstraints:@[
            [topLeftStack.topAnchor constraintEqualToAnchor:topLeftWrap.topAnchor],
            [topLeftStack.bottomAnchor constraintEqualToAnchor:topLeftWrap.bottomAnchor],
            [topLeftStack.leadingAnchor constraintEqualToAnchor:topLeftWrap.leadingAnchor],
            [topLeftStack.trailingAnchor constraintLessThanOrEqualToAnchor:topLeftWrap.trailingAnchor],
            wrapHugWidth,
        ]];
        [topLeftStack setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [topLeftStack setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [topLeftWrap setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [topLeftWrap setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

        _subtitleLabel = FHMakePcSecondaryLabel();
        _cpuLabel = FHMakePcSecondaryLabel();

        [_subtitleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_cpuLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_cpuLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *leftStack = [[UIStackView alloc] initWithArrangedSubviews:@[topLeftWrap, _subtitleLabel, _cpuLabel]];
        leftStack.axis = UILayoutConstraintAxisVertical;
        leftStack.alignment = UIStackViewAlignmentFill;
        leftStack.spacing = 2;
        [leftStack setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [leftStack setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

        _priceLabel = [UILabel new];
        _priceLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCallout]
                            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightBold]];
        _priceLabel.adjustsFontForContentSizeCategory = YES;
        _priceLabel.textAlignment = NSTextAlignmentRight;
        _priceLabel.numberOfLines = 1;
        [_priceLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_priceLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIImageSymbolConfiguration *wifiCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold];
        _wifiView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"wifi" withConfiguration:wifiCfg]];
        _wifiView.contentMode = UIViewContentModeScaleAspectFit;
        [_wifiView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_wifiView setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _pingLabel = [UILabel new];
        _pingLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                           scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold]];
        _pingLabel.adjustsFontForContentSizeCategory = YES;
        _pingLabel.textAlignment = NSTextAlignmentRight;
        _pingLabel.numberOfLines = 1;
        [_pingLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_pingLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *pingStack = [[UIStackView alloc] initWithArrangedSubviews:@[_wifiView, _pingLabel]];
        pingStack.axis = UILayoutConstraintAxisHorizontal;
        pingStack.alignment = UIStackViewAlignmentCenter;
        pingStack.spacing = 4;
        [pingStack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [pingStack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *rightStack = [[UIStackView alloc] initWithArrangedSubviews:@[_priceLabel, pingStack]];
        rightStack.axis = UILayoutConstraintAxisVertical;
        rightStack.alignment = UIStackViewAlignmentTrailing;
        rightStack.spacing = 3;
        [rightStack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [rightStack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *mainStack = [[UIStackView alloc] initWithArrangedSubviews:@[leftStack, rightStack]];
        mainStack.translatesAutoresizingMaskIntoConstraints = NO;
        mainStack.axis = UILayoutConstraintAxisHorizontal;
        mainStack.alignment = UIStackViewAlignmentCenter;
        mainStack.spacing = 12;
        [self.contentView addSubview:mainStack];

        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [mainStack.topAnchor constraintEqualToAnchor:margins.topAnchor],
            [mainStack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
            [mainStack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [mainStack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        ]];
    }
    return self;
}

- (void)configureWithPc:(FHPc *)pc {
    if (pc.bookable) {
        self.dotView.tintColor = [UIColor systemGreenColor];
    } else if (pc.busy) {
        self.dotView.tintColor = [UIColor systemRedColor];
    } else {
        self.dotView.tintColor = [UIColor tertiaryLabelColor];
    }

    self.nameLabel.text = pc.name.length ? pc.name : [NSString stringWithFormat:@"ПК #%ld", (long)pc.pcId];

    if (pc.gameCount > 0) {
        self.gamesLabel.text = [NSString stringWithFormat:@"%ld", (long)pc.gameCount];
        self.gamesBadge.hidden = NO;
    } else {
        self.gamesBadge.hidden = YES;
    }

    if (pc.ratingTotal > 0.0) {
        self.ratingLabel.text = [NSString stringWithFormat:@"%.1f", pc.ratingTotal];
        self.ratingBadge.hidden = NO;
    } else {
        self.ratingBadge.hidden = YES;
    }

    BOOL hasGpu = pc.gpu.length > 0;
    BOOL hasCpu = pc.cpu.length > 0;
    if (hasGpu) {
        self.subtitleLabel.text = pc.gpu;
        self.subtitleLabel.hidden = NO;
    } else if (!hasCpu) {
        self.subtitleLabel.text = pc.city.length > 0 ? pc.city : @"—";
        self.subtitleLabel.hidden = NO;
    } else {
        self.subtitleLabel.text = nil;
        self.subtitleLabel.hidden = YES;
    }

    if (hasCpu) {
        self.cpuLabel.text = pc.cpu;
        self.cpuLabel.hidden = NO;
    } else {
        self.cpuLabel.text = nil;
        self.cpuLabel.hidden = YES;
    }

    if (pc.priceKopecks > 0) {
        self.priceLabel.text = [pc formattedPricePerHour];
        self.priceLabel.textColor = [UIColor labelColor];
    } else {
        self.priceLabel.text = @"-";
        self.priceLabel.textColor = [UIColor tertiaryLabelColor];
    }

    FHPingService *ps = [FHPingService shared];
    FHPingResult *r = [ps resultForPc:pc.pcId];
    BOOL measuring = [ps isMeasuring:pc.pcId];

    if (r && r.ms > 0) {
        self.pingLabel.text = [NSString stringWithFormat:@"%ld мс", (long)r.ms];
        UIColor *color = nil;
        if (r.ms <= 40) color = [UIColor systemGreenColor];
        else if (r.ms <= 80) color = [UIColor systemOrangeColor];
        else color = [UIColor systemRedColor];
        self.pingLabel.textColor = color;
        self.wifiView.tintColor = color;
    } else if (r) {
        self.pingLabel.text = measuring ? @"…" : @"нет ответа";
        self.pingLabel.textColor = [UIColor tertiaryLabelColor];
        self.wifiView.tintColor = [UIColor tertiaryLabelColor];
    } else if (pc.siteLatencyMs > 0) {
        self.pingLabel.text = [NSString stringWithFormat:@"~%ld мс", (long)pc.siteLatencyMs];
        self.pingLabel.textColor = [UIColor secondaryLabelColor];
        self.wifiView.tintColor = [UIColor secondaryLabelColor];
    } else {
        self.pingLabel.text = measuring ? @"…" : @"—";
        self.pingLabel.textColor = [UIColor tertiaryLabelColor];
        self.wifiView.tintColor = [UIColor tertiaryLabelColor];
    }
}

@end

typedef NS_ENUM(NSInteger, FHFiltersSection) {
    FHFiltersSectionMode = 0,
    FHFiltersSectionSort,
    FHFiltersSectionAttributes,
    FHFiltersSectionReset,
    FHFiltersSectionCount,
};

@interface FHFiltersViewController : UITableViewController
@property (nonatomic) FHListMode mode;
@property (nonatomic) FHListSort sort;
@property (nonatomic, strong, nullable) NSNumber *regionId;
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic, strong, nullable) FHGame *gameFilter;
@property (nonatomic) BOOL hasSearchText;
@property (nonatomic) BOOL resetSearchRequested;
@property (nonatomic, copy, nullable) void (^onApply)(FHListMode mode,
                                                     FHListSort sort,
                                                     NSNumber * _Nullable regionId,
                                                     NSString * _Nullable regionName,
                                                     FHGame * _Nullable gameFilter,
                                                     BOOL clearSearch);
@end

@implementation FHFiltersViewController

- (instancetype)initWithMode:(FHListMode)mode
                        sort:(FHListSort)sort
                    regionId:(nullable NSNumber *)regionId
                  regionName:(nullable NSString *)regionName
                  gameFilter:(nullable FHGame *)gameFilter
               hasSearchText:(BOOL)hasSearchText {
    if ((self = [self initWithStyle:UITableViewStyleInsetGrouped])) {
        _mode = mode;
        _sort = sort;
        _regionId = regionId;
        _regionName = [regionName copy];
        _gameFilter = gameFilter;
        _hasSearchText = hasSearchText;
        self.title = @"Фильтры";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                         target:self
                                                                                         action:@selector(cancelTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                          target:self
                                                                                          action:@selector(doneTapped)];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)doneTapped {
    void (^applyBlock)(FHListMode, FHListSort, NSNumber *, NSString *, FHGame *, BOOL) = self.onApply;
    FHListMode m = self.mode;
    FHListSort s = self.sort;
    NSNumber *rid = self.regionId;
    NSString *rname = [self.regionName copy];
    FHGame *game = self.gameFilter;
    BOOL clearSearch = self.resetSearchRequested;
    [self dismissViewControllerAnimated:YES completion:^{
        if (applyBlock) applyBlock(m, s, rid, rname, game, clearSearch);
    }];
}

- (BOOL)hasAnyDraftFilter {
    return (self.mode != FHListModeFH ||
            self.sort != FHListSortDefault ||
            self.regionId != nil ||
            self.gameFilter != nil ||
            (self.hasSearchText && !self.resetSearchRequested));
}

- (void)clearRegionTapped {
    self.regionId = nil;
    self.regionName = nil;
    [self.tableView reloadData];
}

- (void)clearGameTapped {
    self.gameFilter = nil;
    [self.tableView reloadData];
}

- (UIButton *)clearAccessoryButtonWithAction:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
    cfg.baseForegroundColor = [UIColor tertiaryLabelColor];
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 4, 4, 4);
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [btn sizeToFit];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    btn.accessibilityLabel = @"Сбросить";
    return btn;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHFiltersSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHFiltersSectionMode: return (NSInteger)FHAllListModes().count;
        case FHFiltersSectionSort: return (NSInteger)FHAllListSorts().count;
        case FHFiltersSectionAttributes: return 2;
        case FHFiltersSectionReset: return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHFiltersSectionMode: return @"Режим";
        case FHFiltersSectionSort: return @"Сортировка";
        case FHFiltersSectionAttributes: return @"Регион и игра";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHFiltersSectionMode) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mode"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"mode"];
        FHListMode m = (FHListMode)FHAllListModes()[ip.row].integerValue;
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        cfg.text = FHLabelForMode(m);
        cell.contentConfiguration = cfg;
        cell.accessoryType = (self.mode == m) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }
    if (ip.section == FHFiltersSectionSort) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sort"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sort"];
        FHListSort st = (FHListSort)FHAllListSorts()[ip.row].integerValue;
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        cfg.text = [FHPcSorter labelForSort:st];
        cell.contentConfiguration = cfg;
        cell.accessoryType = (self.sort == st) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }
    if (ip.section == FHFiltersSectionAttributes) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"attr"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"attr"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        if (ip.row == 0) {
            cfg.text = @"Регион";
            cfg.image = [UIImage systemImageNamed:@"mappin.and.ellipse"];
            if (self.regionName.length > 0) cfg.secondaryText = self.regionName;
            else if (self.regionId) cfg.secondaryText = [NSString stringWithFormat:@"ID %@", self.regionId];
            else cfg.secondaryText = @"Все";
            cell.accessoryView = self.regionId ? [self clearAccessoryButtonWithAction:@selector(clearRegionTapped)] : nil;
            cell.accessoryType = self.regionId ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cfg.text = @"Игра";
            cfg.image = [UIImage systemImageNamed:@"gamecontroller"];
            cfg.secondaryText = self.gameFilter ? self.gameFilter.name : @"Все";
            cell.accessoryView = self.gameFilter ? [self clearAccessoryButtonWithAction:@selector(clearGameTapped)] : nil;
            cell.accessoryType = self.gameFilter ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
        }
        cell.contentConfiguration = cfg;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"reset"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"reset"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
    cfg.text = @"Сбросить все фильтры";
    cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
    BOOL enabled = [self hasAnyDraftFilter];
    cfg.textProperties.color = enabled ? [UIColor systemRedColor] : [UIColor tertiaryLabelColor];
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = enabled ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHFiltersSectionMode) {
        self.mode = (FHListMode)FHAllListModes()[ip.row].integerValue;
        [tableView reloadData];
        return;
    }
    if (ip.section == FHFiltersSectionSort) {
        self.sort = (FHListSort)FHAllListSorts()[ip.row].integerValue;
        [tableView reloadData];
        return;
    }
    if (ip.section == FHFiltersSectionAttributes) {
        __weak FHFiltersViewController *weakSelf = self;
        if (ip.row == 0) {
            FHRegionPickerViewController *picker = [[FHRegionPickerViewController alloc] initWithSelectedRegionId:self.regionId];
            picker.clearOptionTitle = @"Все регионы (сбросить)";
            picker.onSelect = ^(NSNumber *regionId, NSString *regionName) {
                FHFiltersViewController *s = weakSelf;
                if (!s) return;
                s.regionId = regionId;
                s.regionName = regionName;
                [s.tableView reloadData];
            };
            [self.navigationController pushViewController:picker animated:YES];
        } else {
            FHGamesViewController *games = [[FHGamesViewController alloc] initForSearch];
            games.onPick = ^(FHGame *game) {
                FHFiltersViewController *s = weakSelf;
                if (!s) return;
                s.gameFilter = game;
                [s.tableView reloadData];
            };
            [self.navigationController pushViewController:games animated:YES];
        }
        return;
    }
    if (ip.section == FHFiltersSectionReset && [self hasAnyDraftFilter]) {
        self.mode = FHListModeFH;
        self.sort = FHListSortDefault;
        self.regionId = nil;
        self.regionName = nil;
        self.gameFilter = nil;
        self.resetSearchRequested = YES;
        [tableView reloadData];
    }
}

@end

typedef NS_ENUM(NSInteger, FHPcListSection) {
    FHPcListSectionPcs = 0,
    FHPcListSectionCount,
};

@interface FHPcListViewController () <UISearchResultsUpdating, UISearchBarDelegate>
@property (nonatomic, strong, nullable) FHGame *initialGameFilter;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong) UIView *filterHeaderView;
@property (nonatomic, strong) UIButton *modeButton;
@property (nonatomic, strong) UIButton *sortButton;
@property (nonatomic, strong) UIButton *filtersButton;
@property (nonatomic, strong) UIBarButtonItem *filtersBarItem;
@property (nonatomic) FHListMode currentMode;
@property (nonatomic) FHListSort currentSort;
@property (nonatomic, strong, nullable) FHGame *gameFilter;
@property (nonatomic, strong, nullable) NSNumber *regionFilterId;
@property (nonatomic, copy, nullable) NSString *regionFilterName;
@property (nonatomic, copy) NSString *activeSearchText;
@property (nonatomic, strong) NSMutableArray<FHPc *> *pcs;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger page;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger listRequestToken;
@property (nonatomic, strong, nullable) NSTimer *searchDebounceTimer;
@property (nonatomic, strong, nullable) NSTimer *pingTimer;
@property (nonatomic, strong, nullable) NSTimer *pingResortTimer;
@property (nonatomic) BOOL pendingPingResort;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *pendingPingUpdatedPcIds;
@end

@implementation FHPcListViewController

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pcs = [NSMutableArray array];
        _pendingPingUpdatedPcIds = [NSMutableSet set];
        _totalCount = -1;
        _page = 1;
        _currentMode = FHListModeFH;
        _currentSort = FHListSortDefault;
        _activeSearchText = @"";
        self.title = @"Компьютеры";
    }
    return self;
}

- (instancetype)initWithInitialGameFilter:(nullable FHGame *)game {
    if ((self = [self initWithStyle:UITableViewStyleInsetGrouped])) {
        _initialGameFilter = game;
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_searchDebounceTimer invalidate];
    [_pingTimer invalidate];
    [_pingResortTimer invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 62.0;
    [self.tableView registerClass:[FHPcCell class] forCellReuseIdentifier:kFHPcCellId];

    [self restoreFilterState];
    if (self.initialGameFilter && self.initialGameFilter.gameId > 0) {
        self.gameFilter = self.initialGameFilter;
    } else {
        self.gameFilter = nil;
    }
    [self saveFilterState];

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"Имя ПК, например 2c2X";
    self.searchController.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchController.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchController.searchBar.text = self.activeSearchText;
    self.searchController.searchBar.delegate = self;
    self.searchController.searchResultsUpdater = self;
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                             target:self
                                                                             action:@selector(refreshTapped)];
    refresh.accessibilityLabel = @"Обновить";
    self.filtersBarItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"]
                                                           style:UIBarButtonItemStylePlain
                                                          target:self
                                                          action:@selector(openFilters)];
    self.filtersBarItem.accessibilityLabel = @"Фильтры";
    self.navigationItem.rightBarButtonItems = @[refresh, self.filtersBarItem];

    [self setupFilterStrip];
    [self updateFilterControls];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTapped) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(pingUpdated:)
                                                 name:FHPingUpdatedNotification
                                               object:nil];
    [self reloadPcsReset:YES];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.filterHeaderView) {
        CGFloat w = self.tableView.bounds.size.width;
        if (w > 0 && fabs(self.filterHeaderView.frame.size.width - w) > 0.5) {
            CGRect f = self.filterHeaderView.frame;
            f.size.width = w;
            self.filterHeaderView.frame = f;
            self.tableView.tableHeaderView = self.filterHeaderView;
        }
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self startPingTimer];
    [self presentVpnWarningIfNeeded];
}

- (void)presentVpnWarningIfNeeded {
    if (!self.view.window || self.presentedViewController != nil) return;
    if (!FHIsVpnActive()) return;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Включён VPN"
                                                                   message:@"Из-за включённого VPN пинг до компьютеров может отображаться некорректно, а стрим игры может быть нестабильным."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Понятно" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;
    [self.pingTimer invalidate];
    self.pingTimer = nil;
    [self.pingResortTimer invalidate];
    self.pingResortTimer = nil;
    [[FHPingService shared] cancelPending];
}

- (void)setupFilterStrip {
    CGFloat width = MAX(self.view.bounds.size.width, 320.0);
    self.filterHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 42.0)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.showsVerticalScrollIndicator = NO;
    scroll.alwaysBounceHorizontal = YES;
    [self.filterHeaderView addSubview:scroll];

    self.modeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modeButton.showsMenuAsPrimaryAction = YES;

    self.sortButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sortButton.showsMenuAsPrimaryAction = YES;

    self.filtersButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.filtersButton addTarget:self action:@selector(openFilters) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.modeButton, self.sortButton, self.filtersButton]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.layoutMargins = UIEdgeInsetsMake(6, 16, 6, 16);
    stack.layoutMarginsRelativeArrangement = YES;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.filterHeaderView.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.filterHeaderView.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.filterHeaderView.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.filterHeaderView.trailingAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.heightAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.heightAnchor],
    ]];

    self.tableView.tableHeaderView = self.filterHeaderView;
}

- (UIButtonConfiguration *)capsuleConfigActive:(BOOL)active
                                         title:(NSString *)title
                                    symbolName:(NSString *)symbolName
                               trailingSymbol:(BOOL)trailingSymbol {
    UIButtonConfiguration *cfg = active
        ? [UIButtonConfiguration tintedButtonConfiguration]
        : [UIButtonConfiguration grayButtonConfiguration];
    cfg.buttonSize = UIButtonConfigurationSizeSmall;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.title = title;
    cfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    if (symbolName.length > 0) {
        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:10.5 weight:UIFontWeightSemibold];
        cfg.image = [UIImage systemImageNamed:symbolName withConfiguration:symCfg];
        cfg.imagePlacement = trailingSymbol ? NSDirectionalRectEdgeTrailing : NSDirectionalRectEdgeLeading;
        cfg.imagePadding = 4;
    }
    return cfg;
}

- (UIMenu *)buildModeMenu {
    __weak FHPcListViewController *weakSelf = self;
    NSArray<NSNumber *> *modes = FHAllListModes();
    NSMutableArray<UIAction *> *actions = [NSMutableArray arrayWithCapacity:modes.count];
    for (NSNumber *num in modes) {
        FHListMode m = (FHListMode)num.integerValue;
        UIAction *act = [UIAction actionWithTitle:FHLabelForMode(m)
                                            image:nil
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
            [weakSelf selectMode:m];
        }];
        act.state = (self.currentMode == m) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:act];
    }
    return [UIMenu menuWithTitle:@"Режим" children:actions];
}

- (UIMenu *)buildSortMenu {
    __weak FHPcListViewController *weakSelf = self;
    NSArray<NSNumber *> *sorts = FHAllListSorts();
    NSMutableArray<UIAction *> *actions = [NSMutableArray arrayWithCapacity:sorts.count];
    for (NSNumber *num in sorts) {
        FHListSort st = (FHListSort)num.integerValue;
        UIAction *act = [UIAction actionWithTitle:[FHPcSorter labelForSort:st]
                                            image:nil
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
            [weakSelf selectSort:st];
        }];
        act.state = (self.currentSort == st) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:act];
    }
    return [UIMenu menuWithTitle:@"Сортировка" children:actions];
}

- (void)updateFilterControls {
    BOOL modeActive = (self.currentMode != FHListModeFH);
    self.modeButton.configuration = [self capsuleConfigActive:modeActive
                                                        title:FHLabelForMode(self.currentMode)
                                                   symbolName:@"chevron.down"
                                               trailingSymbol:YES];
    self.modeButton.menu = [self buildModeMenu];

    BOOL sortActive = (self.currentSort != FHListSortDefault);
    NSString *sortTitle = sortActive ? [FHPcSorter labelForSort:self.currentSort] : @"Сортировка";
    self.sortButton.configuration = [self capsuleConfigActive:sortActive
                                                        title:sortTitle
                                                   symbolName:@"arrow.up.arrow.down"
                                               trailingSymbol:NO];
    self.sortButton.menu = [self buildSortMenu];

    NSInteger extraCount = (self.regionFilterId ? 1 : 0) + (self.gameFilter ? 1 : 0);
    NSString *filtersTitle = extraCount > 0
        ? [NSString stringWithFormat:@"Фильтры · %ld", (long)extraCount]
        : @"Фильтры";
    self.filtersButton.configuration = [self capsuleConfigActive:(extraCount > 0)
                                                           title:filtersTitle
                                                      symbolName:@"line.3.horizontal.decrease"
                                                  trailingSymbol:NO];

    BOOL anyFilterActive = (modeActive || sortActive || extraCount > 0);
    self.filtersBarItem.image = [UIImage systemImageNamed:anyFilterActive
                                 ? @"line.3.horizontal.decrease.circle.fill"
                                 : @"line.3.horizontal.decrease.circle"];
}

- (void)selectMode:(FHListMode)mode {
    if (self.currentMode == mode) return;
    self.currentMode = mode;
    [self updateFilterControls];
    [self saveFilterState];
    [self reloadPcsReset:YES];
}

- (void)selectSort:(FHListSort)sort {
    if (self.currentSort == sort) return;
    self.currentSort = sort;
    [self updateFilterControls];
    [self saveFilterState];
    [self reloadPcsReset:YES];
}

- (void)openFilters {
    FHFiltersViewController *vc = [[FHFiltersViewController alloc] initWithMode:self.currentMode
                                                                           sort:self.currentSort
                                                                       regionId:self.regionFilterId
                                                                     regionName:self.regionFilterName
                                                                     gameFilter:self.gameFilter
                                                                  hasSearchText:(self.activeSearchText.length > 0)];
    __weak FHPcListViewController *weakSelf = self;
    vc.onApply = ^(FHListMode mode,
                   FHListSort sort,
                   NSNumber *regionId,
                   NSString *regionName,
                   FHGame *gameFilter,
                   BOOL clearSearch) {
        FHPcListViewController *s = weakSelf;
        if (!s) return;
        s.currentMode = mode;
        s.currentSort = sort;
        s.regionFilterId = regionId;
        s.regionFilterName = regionName;
        s.gameFilter = gameFilter;
        if (clearSearch) {
            [s.searchDebounceTimer invalidate];
            s.searchDebounceTimer = nil;
            s.activeSearchText = @"";
            s.searchController.searchBar.text = @"";
        }
        [s updateFilterControls];
        [s saveFilterState];
        [s reloadPcsReset:YES];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)restoreFilterState {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    id rawModeObj = [ud objectForKey:kFHDefaultsListMode];
    if (rawModeObj) {
        NSInteger rawMode = [ud integerForKey:kFHDefaultsListMode];
        self.currentMode = FHIsValidListMode(rawMode) ? (FHListMode)rawMode : FHListModeFH;
    } else {
        self.currentMode = FHListModeFH;
    }

    NSInteger rawSort = [ud integerForKey:kFHDefaultsListSort];
    self.currentSort = (rawSort >= FHListSortDefault && rawSort <= FHListSortPingAsc) ? (FHListSort)rawSort : FHListSortDefault;

    id regObj = [ud objectForKey:kFHDefaultsRegionId];
    if ([regObj isKindOfClass:[NSNumber class]] && [(NSNumber *)regObj integerValue] > 0) {
        self.regionFilterId = (NSNumber *)regObj;
        self.regionFilterName = [ud stringForKey:kFHDefaultsRegionName];
    } else {
        self.regionFilterId = nil;
        self.regionFilterName = nil;
    }

    NSString *savedQuery = [[ud stringForKey:kFHDefaultsSearchText]
                            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.activeSearchText = savedQuery ?: @"";
    self.gameFilter = nil;
}

- (void)saveFilterState {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:self.currentMode forKey:kFHDefaultsListMode];
    [ud setInteger:self.currentSort forKey:kFHDefaultsListSort];
    if (self.regionFilterId) {
        [ud setObject:self.regionFilterId forKey:kFHDefaultsRegionId];
    } else {
        [ud removeObjectForKey:kFHDefaultsRegionId];
    }
    if (self.regionFilterName.length) {
        [ud setObject:self.regionFilterName forKey:kFHDefaultsRegionName];
    } else {
        [ud removeObjectForKey:kFHDefaultsRegionName];
    }
    if (self.activeSearchText.length) {
        [ud setObject:self.activeSearchText forKey:kFHDefaultsSearchText];
    } else {
        [ud removeObjectForKey:kFHDefaultsSearchText];
    }
    if (self.gameFilter && self.gameFilter.gameId > 0) {
        [ud setObject:@(self.gameFilter.gameId) forKey:kFHDefaultsGameId];
        [ud setObject:(self.gameFilter.name ?: @"") forKey:kFHDefaultsGameName];
        if (self.gameFilter.logoURL.length) {
            [ud setObject:self.gameFilter.logoURL forKey:kFHDefaultsGameLogoURL];
        } else {
            [ud removeObjectForKey:kFHDefaultsGameLogoURL];
        }
    } else {
        [ud removeObjectForKey:kFHDefaultsGameId];
        [ud removeObjectForKey:kFHDefaultsGameName];
        [ud removeObjectForKey:kFHDefaultsGameLogoURL];
    }
}

- (void)commitSearchText:(NSString *)rawText reload:(BOOL)reload {
    NSString *trimmed = [rawText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([trimmed isEqualToString:self.activeSearchText] && !reload) return;
    self.activeSearchText = trimmed;
    [self saveFilterState];
    [self reloadPcsReset:YES];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *trimmed = [searchController.searchBar.text
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([trimmed isEqualToString:self.activeSearchText]) return;

    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;

    if (trimmed.length == 0) {
        [self commitSearchText:@"" reload:NO];
        return;
    }

    __weak FHPcListViewController *weakSelf = self;
    self.searchDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:NO block:^(NSTimer *t) {
        FHPcListViewController *s = weakSelf;
        if (!s) return;
        [s commitSearchText:(s.searchController.searchBar.text ?: @"") reload:NO];
    }];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;
    [searchBar resignFirstResponder];
    [self commitSearchText:(searchBar.text ?: @"") reload:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;
    [self commitSearchText:@"" reload:NO];
}

- (void)refreshTapped {
    [self reloadPcsReset:YES];
    [self pingVisible:YES];
}

- (NSDictionary<NSNumber *, NSNumber *> *)livePingMapForPcs:(NSArray<FHPc *> *)pcs {
    FHPingService *ps = [FHPingService shared];
    NSMutableDictionary<NSNumber *, NSNumber *> *map = [NSMutableDictionary dictionaryWithCapacity:pcs.count];
    for (FHPc *pc in pcs) {
        FHPingResult *r = [ps resultForPc:pc.pcId];
        if (r) {
            map[@(pc.pcId)] = @(r.ms);
        }
    }
    return map;
}

- (NSArray<FHPc *> *)sortedPcs:(NSArray<FHPc *> *)pcs {
    if (self.currentSort == FHListSortDefault || pcs.count <= 1) {
        return pcs ?: @[];
    }
    NSDictionary<NSNumber *, NSNumber *> *liveMap = (self.currentSort == FHListSortPingAsc)
        ? [self livePingMapForPcs:pcs]
        : nil;
    return [FHPcSorter sortPcs:pcs sort:self.currentSort livePingByPcId:liveMap];
}

- (void)reloadPcsReset:(BOOL)reset {
    if (!reset && (self.loading || self.currentSort != FHListSortDefault)) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.listRequestToken;
    if (reset) {
        [self.pingResortTimer invalidate];
        self.pingResortTimer = nil;
        self.pendingPingResort = NO;
        [self.pendingPingUpdatedPcIds removeAllObjects];
        [[FHPingService shared] cancelPending];
    }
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
    if (reset && self.pcs.count == 0) {
        [self.tableView reloadData];
    }

    __weak FHPcListViewController *weakSelf = self;
    NSString *q = self.activeSearchText;
    NSNumber *gid = self.gameFilter ? @(self.gameFilter.gameId) : nil;

    if (self.currentSort != FHListSortDefault) {
        [[FHClient shared] fetchAllList:self.currentMode
                                 search:q
                               regionId:self.regionFilterId
                                 gameId:gid
                            expandGames:NO
                               maxPages:10
                             completion:^(NSArray<FHPc *> *pcs, NSInteger totalCount, NSError *err) {
            FHPcListViewController *s = weakSelf;
            if (!s || s.listRequestToken != token) return;
            s.loading = NO;
            [s.refreshControl endRefreshing];
            if (err || !pcs) {
                if (reset) {
                    [s.pcs removeAllObjects];
                    s.totalCount = -1;
                    s.hasMore = NO;
                }
                [s.tableView reloadData];
                if (s.view.window) {
                    [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить список ПК" from:s];
                }
                return;
            }
            s.page = 1;
            [s.pcs removeAllObjects];
            [s.pcs addObjectsFromArray:[s sortedPcs:pcs]];
            s.totalCount = totalCount >= 0 ? totalCount : (NSInteger)s.pcs.count;
            s.hasMore = NO;
            [s.tableView reloadData];
            dispatch_async(dispatch_get_main_queue(), ^{
                FHPcListViewController *s2 = weakSelf;
                if (s2 && s2.listRequestToken == token) [s2 pingVisible:NO];
            });
        }];
        return;
    }

    [[FHClient shared] fetchList:self.currentMode
                            page:targetPage
                          search:q
                        regionId:self.regionFilterId
                          gameId:gid
                     expandGames:NO
                      completion:^(FHPcListPage *pageResult, NSError *err) {
        FHPcListViewController *s = weakSelf;
        if (!s || s.listRequestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (err || !pageResult) {
            if (reset) {
                [s.pcs removeAllObjects];
                s.totalCount = -1;
                s.hasMore = NO;
            }
            [s.tableView reloadData];
            if (s.view.window) {
                [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить список ПК" from:s];
            }
            return;
        }
        s.page = targetPage;
        if (reset) [s.pcs removeAllObjects];
        [s.pcs addObjectsFromArray:pageResult.items];
        s.totalCount = pageResult.totalCount;
        s.hasMore = pageResult.hasMore;
        [s.tableView reloadData];
        dispatch_async(dispatch_get_main_queue(), ^{
            FHPcListViewController *s2 = weakSelf;
            if (s2 && s2.listRequestToken == token) [s2 pingVisible:NO];
        });
    }];
}

- (void)startPingTimer {
    [self.pingTimer invalidate];
    __weak FHPcListViewController *weakSelf = self;
    self.pingTimer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *t) {
        FHPcListViewController *s = weakSelf;
        if (!s) { [t invalidate]; return; }
        [s pingVisible:NO];
    }];
    [self pingVisible:NO];
}

- (NSArray<NSIndexPath *> *)visiblePcIndexPaths {
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray array];
    for (NSIndexPath *ip in self.tableView.indexPathsForVisibleRows) {
        if (ip.section == FHPcListSectionPcs && (NSUInteger)ip.row < self.pcs.count) {
            [rows addObject:ip];
        }
    }
    return rows;
}

- (void)pingVisible:(BOOL)force {
    if (!self.view.window || self.pcs.count == 0) return;
    NSMutableOrderedSet<NSNumber *> *ids = [NSMutableOrderedSet orderedSet];
    for (NSIndexPath *ip in [self visiblePcIndexPaths]) {
        [ids addObject:@(self.pcs[ip.row].pcId)];
    }
    if (self.currentSort == FHListSortPingAsc) {
        FHPingService *ps = [FHPingService shared];
        NSInteger queuedUnmeasured = 0;
        for (FHPc *pc in self.pcs) {
            if ([ps resultForPc:pc.pcId] != nil) continue;
            NSNumber *pcIdNum = @(pc.pcId);
            if (![ids containsObject:pcIdNum]) {
                [ids addObject:pcIdNum];
            }
            queuedUnmeasured++;
            if (queuedUnmeasured >= 24) break;
        }
    }
    if (ids.count > 0) {
        [[FHPingService shared] requestPcs:[ids array] force:force];
    }
}

- (void)reconfigureVisibleRowsForPcIds:(nullable NSSet<NSNumber *> *)pcIds {
    NSArray<NSIndexPath *> *visible = [self visiblePcIndexPaths];
    if (visible.count == 0) return;
    NSMutableArray<NSIndexPath *> *toUpdate = [NSMutableArray array];
    for (NSIndexPath *ip in visible) {
        if (!pcIds || [pcIds containsObject:@(self.pcs[ip.row].pcId)]) {
            [toUpdate addObject:ip];
        }
    }
    if (toUpdate.count > 0) {
        [self.tableView reconfigureRowsAtIndexPaths:toUpdate];
    }
}

- (void)pingUpdated:(NSNotification *)n {
    NSNumber *pcId = [n.userInfo[@"pcId"] isKindOfClass:[NSNumber class]] ? n.userInfo[@"pcId"] : nil;
    void (^work)(void) = ^{
        if (![self isViewLoaded] || !self.view.window) return;
        if (pcId) {
            [self reconfigureVisibleRowsForPcIds:[NSSet setWithObject:pcId]];
        } else {
            [self reconfigureVisibleRowsForPcIds:nil];
        }
        if (self.currentSort != FHListSortPingAsc || self.pcs.count <= 1) return;

        if (pcId) [self.pendingPingUpdatedPcIds addObject:pcId];
        [self.pingResortTimer invalidate];
        __weak FHPcListViewController *weakSelf = self;
        self.pingResortTimer = [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:NO block:^(NSTimer *t) {
            [weakSelf applyPingSortUpdate];
        }];
    };
    if ([NSThread isMainThread]) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

- (void)applyPingSortUpdate {
    self.pingResortTimer = nil;
    if (self.currentSort != FHListSortPingAsc || self.pcs.count <= 1) return;
    if (self.tableView.isDragging || self.tableView.isDecelerating) {
        self.pendingPingResort = YES;
        return;
    }
    self.pendingPingResort = NO;

    NSArray<FHPc *> *sorted = [self sortedPcs:self.pcs];
    BOOL orderChanged = (sorted.count != self.pcs.count);
    if (!orderChanged) {
        for (NSUInteger i = 0; i < sorted.count; i++) {
            if (sorted[i].pcId != self.pcs[i].pcId) {
                orderChanged = YES;
                break;
            }
        }
    }

    NSSet<NSNumber *> *changedIds = [self.pendingPingUpdatedPcIds copy];
    [self.pendingPingUpdatedPcIds removeAllObjects];

    if (orderChanged) {
        self.pcs = [sorted mutableCopy];
        [self.tableView reloadData];
        __weak FHPcListViewController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf pingVisible:NO];
        });
    } else if (changedIds.count > 0) {
        [self reconfigureVisibleRowsForPcIds:changedIds];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self pingVisible:NO];
    if (self.pendingPingResort) [self applyPingSortUpdate];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) {
        [self pingVisible:NO];
        if (self.pendingPingResort) [self applyPingSortUpdate];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHPcListSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.pcs.count == 0) return 1;
    return (NSInteger)self.pcs.count + (self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:(self.totalCount >= 0
                      ? [NSString stringWithFormat:@"Компьютеры (%ld)", (long)self.totalCount]
                      : @"Компьютеры")];
    if (self.gameFilter.name.length > 0) {
        [parts addObject:self.gameFilter.name];
    }
    if (self.regionFilterName.length > 0) {
        [parts addObject:self.regionFilterName];
    } else if (self.regionFilterId) {
        [parts addObject:[NSString stringWithFormat:@"Регион %@", self.regionFilterId]];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.pcs.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        if (self.loading) {
            cfg.text = @"Загрузка списка компьютеров…";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
        } else if (self.currentMode == FHListModeFavorites && ![FHClient shared].hasStoredAuth) {
            cfg.text = @"Войдите в аккаунт для просмотра избранных ПК";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
        } else {
            cfg.text = @"Компьютеры не найдены";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
        }
        cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if ((NSUInteger)ip.row >= self.pcs.count) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"more"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        cfg.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        cfg.textProperties.color = self.view.tintColor;
        cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    FHPcCell *cell = [tableView dequeueReusableCellWithIdentifier:kFHPcCellId forIndexPath:ip];
    [cell configureWithPc:self.pcs[ip.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.pcs.count == 0) return;

    if ((NSUInteger)ip.row >= self.pcs.count) {
        [self reloadPcsReset:NO];
        if (ip.section < tableView.numberOfSections &&
            ip.row < [tableView numberOfRowsInSection:ip.section]) {
            [tableView reconfigureRowsAtIndexPaths:@[ip]];
        }
        return;
    }

    FHPc *pc = self.pcs[ip.row];
    FHPcViewController *detail = [[FHPcViewController alloc] initWithPc:pc];
    __weak FHPcListViewController *weakSelf = self;
    detail.onChange = ^{
        FHPcListViewController *s = weakSelf;
        if (!s) return;
        if (s.onSessionOrBalanceChange) s.onSessionOrBalanceChange();
        if (s.currentMode == FHListModeFavorites) [s reloadPcsReset:YES];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

@end
