// FHPcListViewController.m — GPLv3

#import "FHPcListViewController.h"
#import "FHPcViewController.h"
#import "FHPcSorter.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHAutoPair.h"
#import "FHPingService.h"
#import "FHGamesViewController.h"
#import "FHProfileViewController.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import "FHImageCache.h"
#import <CFNetwork/CFNetwork.h>

static NSString * const kFHDefaultsListMode = @"FHListFilterMode";
static NSString * const kFHDefaultsListSort = @"FHListFilterSort";
static NSString * const kFHDefaultsRegionId = @"FHListFilterRegionId";
static NSString * const kFHDefaultsRegionName = @"FHListFilterRegionName";
static NSString * const kFHDefaultsSearchText = @"FHListFilterSearchText";
static NSString * const kFHDefaultsOnlyAvailable = @"FHListFilterOnlyAvailable";
static NSString * const kFHDefaultsOnlyBookableSlot = @"FHListFilterOnlyBookableSlot";
static NSString * const kFHDefaultsOnlyFreeInstall = @"FHListFilterOnlyFreeInstall";
static NSString * const kFHDefaultsOnlyWithBonus = @"FHListFilterOnlyWithBonus";

static NSString * const kFHPcCellId = @"FHPcCell";
static NSString * const kFHPcGridCellId = @"FHPcGridRowCell";

static BOOL FHIsVpnActive(void) {
    CFDictionaryRef proxySettingsRef = CFNetworkCopySystemProxySettings();
    if (!proxySettingsRef) return NO;
    NSDictionary *proxySettings = CFBridgingRelease(proxySettingsRef);
    id scopedObj = proxySettings[@"__SCOPED__"];
    if (![scopedObj isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *scoped = (NSDictionary *)scopedObj;
    NSArray<NSString *> *vpnKeywords = @[@"utun", @"ipsec", @"ppp", @"tap", @"tun"];
    for (id rawKey in scoped.allKeys) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        NSString *key = [(NSString *)rawKey lowercaseString];
        for (NSString *kw in vpnKeywords) {
            if ([key containsString:kw]) return YES;
        }
    }
    return NO;
}

static NSArray<NSNumber *> *FHAllListModes(void) {
    return @[
        @(FHListModeAll),
        @(FHListModePowerful),
        @(FHListModePopular),
        @(FHListModeFavorites),
    ];
}

static NSArray<NSNumber *> *FHAllListSorts(void) {
    return @[
        @(FHListSortDefault),
        @(FHListSortPingAsc),
        @(FHListSortPriceAsc),
        @(FHListSortPriceDesc),
        @(FHListSortRatingDesc),
        @(FHListSortHardwareDesc),
    ];
}

static NSString *FHLabelForMode(FHListMode mode) {
    switch (mode) {
        case FHListModeAll: return @"Все";
        case FHListModePowerful: return @"Мощные";
        case FHListModePopular: return @"Популярные";
        case FHListModeFavorites: return @"Избранные";
        default: return @"Все";
    }
}

static FHListMode FHNormalizeListMode(NSInteger rawMode) {
    switch (rawMode) {
        case FHListModePowerful:
        case FHListModePowerfulFH:
            return FHListModePowerful;
        case FHListModePopular:
            return FHListModePopular;
        case FHListModeFavorites:
            return FHListModeFavorites;
        default:
            return FHListModeAll;
    }
}

static FHListSort FHNormalizeListSort(NSInteger rawSort) {
    if (rawSort >= FHListSortDefault && rawSort <= FHListSortHardwareDesc) {
        return (FHListSort)rawSort;
    }
    return FHListSortDefault;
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

static UIStackView *FHMakeBonusPill(UILabel * __strong *outLabel) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"gift.fill" withConfiguration:cfg]];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.tintColor = [UIColor systemGreenColor];
    [iconView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [iconView setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *label = [UILabel new];
    label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                  scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold]];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [UIColor systemGreenColor];
    label.numberOfLines = 1;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (outLabel) *outLabel = label;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[iconView, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 3;
    stack.layoutMargins = UIEdgeInsetsMake(2, 6, 2, 6);
    stack.layoutMarginsRelativeArrangement = YES;
    stack.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.14];
    stack.layer.cornerRadius = 6.0;
    stack.clipsToBounds = YES;
    [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [stack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return stack;
}

static UIStackView *FHMakeCompatPill(UIImageView * __strong *outIcon, UILabel * __strong *outLabel) {
    UIImageView *iconView = [UIImageView new];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    [iconView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [iconView setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (outIcon) *outIcon = iconView;

    UILabel *label = [UILabel new];
    label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                  scaledFontForFont:[UIFont systemFontOfSize:11 weight:UIFontWeightSemibold]];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    if (outLabel) *outLabel = label;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[iconView, label]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 3;
    stack.layoutMargins = UIEdgeInsetsMake(2, 6, 2, 6);
    stack.layoutMarginsRelativeArrangement = YES;
    stack.layer.cornerRadius = 6.0;
    stack.clipsToBounds = YES;
    stack.hidden = YES;
    [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [stack setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    return stack;
}

static void FHConfigureCompatPill(FHPc *pc,
                                  FHSteamGameRequirements * _Nullable reqs,
                                  UIStackView *pill,
                                  UIImageView *iconView,
                                  UILabel *label) {
    if (!pc || !reqs) {
        pill.hidden = YES;
        return;
    }
    NSString *reason = nil;
    FHPcCompatibilityLevel level = [FHPcSorter compatibilityOfPc:pc withRequirements:reqs reason:&reason];
    if (level == FHPcCompatibilityUnknown) {
        pill.hidden = YES;
        return;
    }
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold];
    UIColor *tint = nil;
    NSString *symbol = nil;
    NSString *text = nil;
    switch (level) {
        case FHPcCompatibilityRecommended:
            tint = [UIColor systemGreenColor];
            symbol = @"checkmark.circle.fill";
            text = @"Подходит";
            break;
        case FHPcCompatibilityMinimum:
            tint = [UIColor systemOrangeColor];
            symbol = @"exclamationmark.circle.fill";
            text = reason.length ? [NSString stringWithFormat:@"Мин. · %@", reason] : @"Минимальные";
            break;
        case FHPcCompatibilityLow:
            tint = [UIColor systemRedColor];
            symbol = @"xmark.circle.fill";
            text = reason.length ? [NSString stringWithFormat:@"Слабый · %@", reason] : @"Слабый ПК";
            break;
        default:
            pill.hidden = YES;
            return;
    }
    iconView.image = [UIImage systemImageNamed:symbol withConfiguration:cfg];
    iconView.tintColor = tint;
    label.text = text;
    label.textColor = tint;
    pill.backgroundColor = [tint colorWithAlphaComponent:0.14];
    pill.hidden = NO;
}

static NSString *FHPcGpuLineText(FHPc *pc) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (pc.launcherType.length > 0) [parts addObject:pc.launcherType];
    if (pc.gpu.length > 0) [parts addObject:pc.gpu];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : @"";
}

static void FHConfigurePingVisuals(FHPc *pc, UILabel *pingLabel, UIImageView *wifiView) {
    FHPingService *ps = [FHPingService shared];
    FHPingResult *r = [ps resultForPc:pc.pcId];
    BOOL measuring = [ps isMeasuring:pc.pcId];
    if (r && r.ms > 0) {
        pingLabel.text = [NSString stringWithFormat:@"%ld мс", (long)r.ms];
        UIColor *color = nil;
        if (r.ms <= 40) color = [UIColor systemGreenColor];
        else if (r.ms <= 80) color = [UIColor systemOrangeColor];
        else color = [UIColor systemRedColor];
        pingLabel.textColor = color;
        wifiView.tintColor = color;
    } else if (r) {
        pingLabel.text = measuring ? @"…" : @"нет ответа";
        pingLabel.textColor = [UIColor tertiaryLabelColor];
        wifiView.tintColor = [UIColor tertiaryLabelColor];
    } else if (measuring) {
        pingLabel.text = @"…";
        pingLabel.textColor = [UIColor secondaryLabelColor];
        wifiView.tintColor = [UIColor secondaryLabelColor];
    } else if (pc.siteLatencyMs > 0) {
        pingLabel.text = [NSString stringWithFormat:@"~%ld мс", (long)pc.siteLatencyMs];
        pingLabel.textColor = [UIColor secondaryLabelColor];
        wifiView.tintColor = [UIColor secondaryLabelColor];
    } else {
        pingLabel.text = @"-";
        pingLabel.textColor = [UIColor tertiaryLabelColor];
        wifiView.tintColor = [UIColor tertiaryLabelColor];
    }
}

#pragma mark - FHPcCell

@interface FHPcCell : UITableViewCell
@property (nonatomic, strong, nullable) FHPc *boundPc;
@property (nonatomic, strong) UIImageView *dotView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIStackView *gamesBadge;
@property (nonatomic, strong) UILabel *gamesLabel;
@property (nonatomic, strong) UIStackView *ratingBadge;
@property (nonatomic, strong) UILabel *ratingLabel;
@property (nonatomic, strong) UIStackView *metaRow;
@property (nonatomic, strong) UIStackView *merchantBadge;
@property (nonatomic, strong) UILabel *merchantLabel;
@property (nonatomic, strong) UIStackView *bonusBadge;
@property (nonatomic, strong) UILabel *bonusLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *cpuLabel;
@property (nonatomic, strong) UIStackView *compatRow;
@property (nonatomic, strong) UIStackView *compatBadge;
@property (nonatomic, strong) UIImageView *compatIcon;
@property (nonatomic, strong) UILabel *compatLabel;
@property (nonatomic, strong) UILabel *priceLabel;
@property (nonatomic, strong) UIImageView *wifiView;
@property (nonatomic, strong) UILabel *pingLabel;
- (void)configureWithPc:(FHPc *)pc gameRequirements:(nullable FHSteamGameRequirements *)reqs;
- (void)refreshPingOnly;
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

        UILabel *merchantLbl = nil;
        _merchantBadge = FHMakeCompactBadgeStack(@"person.fill", [UIColor secondaryLabelColor], &merchantLbl);
        _merchantLabel = merchantLbl;
        _merchantLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_merchantLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_merchantLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_merchantBadge setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_merchantBadge setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        UILabel *bonusLbl = nil;
        _bonusBadge = FHMakeBonusPill(&bonusLbl);
        _bonusLabel = bonusLbl;

        UIView *metaSpacer = [UIView new];
        [metaSpacer setContentHuggingPriority:UILayoutPriorityFittingSizeLevel forAxis:UILayoutConstraintAxisHorizontal];
        _metaRow = [[UIStackView alloc] initWithArrangedSubviews:@[_merchantBadge, _bonusBadge, metaSpacer]];
        _metaRow.axis = UILayoutConstraintAxisHorizontal;
        _metaRow.alignment = UIStackViewAlignmentCenter;
        _metaRow.spacing = 8;

        [_subtitleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_cpuLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_cpuLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        UIImageView *compatIconView = nil;
        UILabel *compatLbl = nil;
        _compatBadge = FHMakeCompatPill(&compatIconView, &compatLbl);
        _compatIcon = compatIconView;
        _compatLabel = compatLbl;

        UIView *compatSpacer = [UIView new];
        [compatSpacer setContentHuggingPriority:UILayoutPriorityFittingSizeLevel forAxis:UILayoutConstraintAxisHorizontal];
        _compatRow = [[UIStackView alloc] initWithArrangedSubviews:@[_compatBadge, compatSpacer]];
        _compatRow.axis = UILayoutConstraintAxisHorizontal;
        _compatRow.alignment = UIStackViewAlignmentCenter;
        _compatRow.hidden = YES;

        UIStackView *leftStack = [[UIStackView alloc] initWithArrangedSubviews:@[topLeftWrap, _metaRow, _subtitleLabel, _cpuLabel, _compatRow]];
        leftStack.axis = UILayoutConstraintAxisVertical;
        leftStack.alignment = UIStackViewAlignmentFill;
        leftStack.spacing = 3;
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

- (void)configureWithPc:(FHPc *)pc gameRequirements:(nullable FHSteamGameRequirements *)reqs {
    self.boundPc = pc;
    if (pc.bookable) {
        self.dotView.tintColor = [UIColor systemGreenColor];
        self.dotView.accessibilityLabel = @"Свободен";
    } else if (pc.busy) {
        self.dotView.tintColor = [UIColor systemRedColor];
        self.dotView.accessibilityLabel = @"Занят";
    } else {
        self.dotView.tintColor = [UIColor tertiaryLabelColor];
        self.dotView.accessibilityLabel = @"Не в сети";
    }
    self.dotView.isAccessibilityElement = YES;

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

    NSString *gpuLine = FHPcGpuLineText(pc);
    BOOL hasCpu = pc.cpu.length > 0;
    if (gpuLine.length > 0) {
        self.subtitleLabel.text = gpuLine;
        self.subtitleLabel.hidden = NO;
    } else if (!hasCpu) {
        self.subtitleLabel.text = pc.city.length > 0 ? pc.city : @"-";
        self.subtitleLabel.hidden = NO;
    } else {
        self.subtitleLabel.text = nil;
        self.subtitleLabel.hidden = YES;
    }

    BOOL hasMerchant = pc.merchant.length > 0;
    BOOL hasBonus = pc.bonusMinutes > 0;
    if (hasMerchant) {
        self.merchantLabel.text = pc.merchant;
        self.merchantBadge.hidden = NO;
    } else {
        self.merchantLabel.text = nil;
        self.merchantBadge.hidden = YES;
    }
    if (hasBonus) {
        self.bonusLabel.text = [NSString stringWithFormat:@"%ld мин", (long)pc.bonusMinutes];
        self.bonusBadge.hidden = NO;
    } else {
        self.bonusLabel.text = nil;
        self.bonusBadge.hidden = YES;
    }
    self.metaRow.hidden = (!hasMerchant && !hasBonus);

    if (hasCpu) {
        self.cpuLabel.text = pc.cpu;
        self.cpuLabel.hidden = NO;
    } else {
        self.cpuLabel.text = nil;
        self.cpuLabel.hidden = YES;
    }

    FHConfigureCompatPill(pc, reqs, self.compatBadge, self.compatIcon, self.compatLabel);
    self.compatRow.hidden = self.compatBadge.hidden;

    if (pc.priceKopecks > 0) {
        self.priceLabel.text = [pc formattedPricePerHour];
        self.priceLabel.textColor = [UIColor labelColor];
    } else {
        self.priceLabel.text = @"-";
        self.priceLabel.textColor = [UIColor tertiaryLabelColor];
    }

    [self refreshPingOnly];
}

- (void)refreshPingOnly {
    if (!self.boundPc) return;
    FHConfigurePingVisuals(self.boundPc, self.pingLabel, self.wifiView);
}

@end

#pragma mark - FHPcCardView & Grid Row

@interface FHPcCardView : UIControl
@property (nonatomic, strong, nullable) FHPc *pc;
@property (nonatomic, strong) UIImageView *dotView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIStackView *gamesBadge;
@property (nonatomic, strong) UILabel *gamesLabel;
@property (nonatomic, strong) UIStackView *ratingBadge;
@property (nonatomic, strong) UILabel *ratingLabel;
@property (nonatomic, strong) UIStackView *metaRow;
@property (nonatomic, strong) UIStackView *merchantBadge;
@property (nonatomic, strong) UILabel *merchantLabel;
@property (nonatomic, strong) UIStackView *bonusBadge;
@property (nonatomic, strong) UILabel *bonusLabel;
@property (nonatomic, strong) UILabel *gpuLabel;
@property (nonatomic, strong) UILabel *cpuLabel;
@property (nonatomic, strong) UIStackView *compatBadge;
@property (nonatomic, strong) UIImageView *compatIcon;
@property (nonatomic, strong) UILabel *compatLabel;
@property (nonatomic, strong) UILabel *priceLabel;
@property (nonatomic, strong) UIImageView *wifiView;
@property (nonatomic, strong) UILabel *pingLabel;
- (void)configureWithPc:(FHPc *)pc gameRequirements:(nullable FHSteamGameRequirements *)reqs;
- (void)refreshPingOnly;
@end

@implementation FHPcCardView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12.0;
        self.layer.borderWidth = 0.5;
        self.layer.borderColor = [UIColor separatorColor].CGColor;
        self.clipsToBounds = YES;

        UIImageSymbolConfiguration *dotCfg = [UIImageSymbolConfiguration configurationWithPointSize:8 weight:UIFontWeightRegular];
        _dotView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"circle.fill" withConfiguration:dotCfg]];
        _dotView.contentMode = UIViewContentModeScaleAspectFit;
        [_dotView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [_dotView.widthAnchor constraintEqualToConstant:8],
            [_dotView.heightAnchor constraintEqualToConstant:8],
        ]];

        _nameLabel = [UILabel new];
        _nameLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                           scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.numberOfLines = 1;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        _priceLabel = [UILabel new];
        _priceLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCallout]
                            scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightBold]];
        _priceLabel.adjustsFontForContentSizeCategory = YES;
        _priceLabel.textAlignment = NSTextAlignmentRight;
        [_priceLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_priceLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_dotView, _nameLabel, _priceLabel]];
        topRow.axis = UILayoutConstraintAxisHorizontal;
        topRow.alignment = UIStackViewAlignmentCenter;
        topRow.spacing = 6;

        UILabel *merchantLbl = nil;
        _merchantBadge = FHMakeCompactBadgeStack(@"person.fill", [UIColor secondaryLabelColor], &merchantLbl);
        _merchantLabel = merchantLbl;
        _merchantLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_merchantLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_merchantBadge setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        UILabel *bonusLbl = nil;
        _bonusBadge = FHMakeBonusPill(&bonusLbl);
        _bonusLabel = bonusLbl;

        UILabel *gamesLbl = nil;
        _gamesBadge = FHMakeCompactBadgeStack(@"gamecontroller.fill", [UIColor secondaryLabelColor], &gamesLbl);
        _gamesLabel = gamesLbl;

        UILabel *ratingLbl = nil;
        _ratingBadge = FHMakeCompactBadgeStack(@"star.fill", [UIColor systemOrangeColor], &ratingLbl);
        _ratingLabel = ratingLbl;

        UIView *metaSpacer = [UIView new];
        [metaSpacer setContentHuggingPriority:UILayoutPriorityFittingSizeLevel forAxis:UILayoutConstraintAxisHorizontal];
        _metaRow = [[UIStackView alloc] initWithArrangedSubviews:@[_merchantBadge, _bonusBadge, _gamesBadge, _ratingBadge, metaSpacer]];
        _metaRow.axis = UILayoutConstraintAxisHorizontal;
        _metaRow.alignment = UIStackViewAlignmentCenter;
        _metaRow.spacing = 8;

        _gpuLabel = FHMakePcSecondaryLabel();
        _cpuLabel = FHMakePcSecondaryLabel();

        UIImageSymbolConfiguration *wifiCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold];
        _wifiView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"wifi" withConfiguration:wifiCfg]];
        _wifiView.contentMode = UIViewContentModeScaleAspectFit;
        [_wifiView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        _pingLabel = [UILabel new];
        _pingLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                           scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold]];
        _pingLabel.adjustsFontForContentSizeCategory = YES;
        [_pingLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIImageView *compatIconView = nil;
        UILabel *compatLbl = nil;
        _compatBadge = FHMakeCompatPill(&compatIconView, &compatLbl);
        _compatIcon = compatIconView;
        _compatLabel = compatLbl;

        UIView *pingSpacer = [UIView new];
        [pingSpacer setContentHuggingPriority:UILayoutPriorityFittingSizeLevel forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *bottomRow = [[UIStackView alloc] initWithArrangedSubviews:@[_compatBadge, pingSpacer, _wifiView, _pingLabel]];
        bottomRow.axis = UILayoutConstraintAxisHorizontal;
        bottomRow.alignment = UIStackViewAlignmentCenter;
        bottomRow.spacing = 6;

        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, _metaRow, _gpuLabel, _cpuLabel, bottomRow]];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        content.axis = UILayoutConstraintAxisVertical;
        content.spacing = 4;
        content.userInteractionEnabled = NO;
        [self addSubview:content];

        [NSLayoutConstraint activateConstraints:@[
            [content.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
            [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-12],
            [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
            [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        ]];
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self fh_animateSpringPress:highlighted];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.layer.borderColor = [UIColor separatorColor].CGColor;
}

- (void)configureWithPc:(FHPc *)pc gameRequirements:(nullable FHSteamGameRequirements *)reqs {
    self.pc = pc;
    if (pc.bookable) {
        self.dotView.tintColor = [UIColor systemGreenColor];
        self.dotView.accessibilityLabel = @"Свободен";
    } else if (pc.busy) {
        self.dotView.tintColor = [UIColor systemRedColor];
        self.dotView.accessibilityLabel = @"Занят";
    } else {
        self.dotView.tintColor = [UIColor tertiaryLabelColor];
        self.dotView.accessibilityLabel = @"Не в сети";
    }
    self.dotView.isAccessibilityElement = YES;

    self.nameLabel.text = pc.name.length ? pc.name : [NSString stringWithFormat:@"ПК #%ld", (long)pc.pcId];
    if (pc.priceKopecks > 0) {
        self.priceLabel.text = [pc formattedPricePerHour];
        self.priceLabel.textColor = [UIColor labelColor];
    } else {
        self.priceLabel.text = @"-";
        self.priceLabel.textColor = [UIColor tertiaryLabelColor];
    }

    if (pc.merchant.length > 0) {
        self.merchantLabel.text = pc.merchant;
        self.merchantBadge.hidden = NO;
    } else {
        self.merchantBadge.hidden = YES;
    }
    if (pc.bonusMinutes > 0) {
        self.bonusLabel.text = [NSString stringWithFormat:@"%ld мин", (long)pc.bonusMinutes];
        self.bonusBadge.hidden = NO;
    } else {
        self.bonusBadge.hidden = YES;
    }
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
    self.metaRow.hidden = (self.merchantBadge.hidden && self.bonusBadge.hidden && self.gamesBadge.hidden && self.ratingBadge.hidden);

    NSString *gpuLine = FHPcGpuLineText(pc);
    if (gpuLine.length > 0) {
        self.gpuLabel.text = gpuLine;
        self.gpuLabel.hidden = NO;
    } else if (pc.cpu.length == 0) {
        self.gpuLabel.text = pc.city.length > 0 ? pc.city : @"-";
        self.gpuLabel.hidden = NO;
    } else {
        self.gpuLabel.hidden = YES;
    }
    if (pc.cpu.length > 0) {
        self.cpuLabel.text = pc.cpu;
        self.cpuLabel.hidden = NO;
    } else {
        self.cpuLabel.hidden = YES;
    }
    FHConfigureCompatPill(pc, reqs, self.compatBadge, self.compatIcon, self.compatLabel);
    [self refreshPingOnly];
}

- (void)refreshPingOnly {
    if (!self.pc) return;
    FHConfigurePingVisuals(self.pc, self.pingLabel, self.wifiView);
}

@end

@interface FHPcGridRowCell : UITableViewCell
@property (nonatomic, strong) FHPcCardView *leftCard;
@property (nonatomic, strong) FHPcCardView *rightCard;
@property (nonatomic, copy, nullable) void (^onSelectPc)(FHPc *pc);
- (void)configureWithLeftPc:(FHPc *)leftPc rightPc:(nullable FHPc *)rightPc gameRequirements:(nullable FHSteamGameRequirements *)reqs;
- (void)refreshPingForPcId:(NSInteger)pcId;
@end

@implementation FHPcGridRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];

        _leftCard = [FHPcCardView new];
        _rightCard = [FHPcCardView new];
        [_leftCard addTarget:self action:@selector(leftTapped) forControlEvents:UIControlEventTouchUpInside];
        [_rightCard addTarget:self action:@selector(rightTapped) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_leftCard, _rightCard]];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentFill;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 12.0;
        [self.contentView addSubview:row];

        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        ]];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.onSelectPc = nil;
}

- (void)configureWithLeftPc:(FHPc *)leftPc rightPc:(nullable FHPc *)rightPc gameRequirements:(nullable FHSteamGameRequirements *)reqs {
    [self.leftCard configureWithPc:leftPc gameRequirements:reqs];
    if (rightPc) {
        [self.rightCard configureWithPc:rightPc gameRequirements:reqs];
        self.rightCard.alpha = 1.0;
        self.rightCard.userInteractionEnabled = YES;
        self.rightCard.accessibilityElementsHidden = NO;
    } else {
        self.rightCard.pc = nil;
        self.rightCard.alpha = 0.0;
        self.rightCard.userInteractionEnabled = NO;
        self.rightCard.accessibilityElementsHidden = YES;
    }
}

- (void)refreshPingForPcId:(NSInteger)pcId {
    if (pcId <= 0 || self.leftCard.pc.pcId == pcId) [self.leftCard refreshPingOnly];
    if (self.rightCard.pc && (pcId <= 0 || self.rightCard.pc.pcId == pcId)) [self.rightCard refreshPingOnly];
}

- (void)leftTapped {
    if (self.leftCard.pc && self.onSelectPc) self.onSelectPc(self.leftCard.pc);
}

- (void)rightTapped {
    if (self.rightCard.pc && self.onSelectPc) self.onSelectPc(self.rightCard.pc);
}

@end

#pragma mark - FHFiltersViewController

typedef NS_ENUM(NSInteger, FHFiltersSection) {
    FHFiltersSectionAttributes = 0,
    FHFiltersSectionToggles,
    FHFiltersSectionMode,
    FHFiltersSectionSort,
    FHFiltersSectionReset,
    FHFiltersSectionCount,
};

@interface FHFiltersViewController : UITableViewController <FHGamepadNavigable>
@property (nonatomic) FHListMode mode;
@property (nonatomic) FHListSort sort;
@property (nonatomic, strong, nullable) NSNumber *regionId;
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic, strong, nullable) FHGame *gameFilter;
@property (nonatomic) BOOL onlyAvailable;
@property (nonatomic) BOOL onlyBookableSlot;
@property (nonatomic) BOOL onlyFreeInstall;
@property (nonatomic) BOOL onlyWithBonus;
@property (nonatomic) BOOL onlyRecommendedForGame;
@property (nonatomic) BOOL hasGameRequirements;
@property (nonatomic) BOOL hasSearchText;
@property (nonatomic) BOOL resetSearchRequested;
@property (nonatomic, copy, nullable) void (^onApply)(FHListMode mode,
                                                     FHListSort sort,
                                                     NSNumber * _Nullable regionId,
                                                     NSString * _Nullable regionName,
                                                     FHGame * _Nullable gameFilter,
                                                     BOOL onlyAvailable,
                                                     BOOL onlyBookableSlot,
                                                     BOOL onlyFreeInstall,
                                                     BOOL onlyWithBonus,
                                                     BOOL onlyRecommendedForGame,
                                                     BOOL clearSearch);
@end

@implementation FHFiltersViewController

- (instancetype)initWithMode:(FHListMode)mode
                        sort:(FHListSort)sort
                    regionId:(nullable NSNumber *)regionId
                  regionName:(nullable NSString *)regionName
                  gameFilter:(nullable FHGame *)gameFilter
               onlyAvailable:(BOOL)onlyAvailable
            onlyBookableSlot:(BOOL)onlyBookableSlot
             onlyFreeInstall:(BOOL)onlyFreeInstall
               onlyWithBonus:(BOOL)onlyWithBonus
      onlyRecommendedForGame:(BOOL)onlyRecommendedForGame
         hasGameRequirements:(BOOL)hasGameRequirements
               hasSearchText:(BOOL)hasSearchText {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _mode = mode;
        _sort = sort;
        _regionId = regionId;
        _regionName = [regionName copy];
        _gameFilter = gameFilter;
        _onlyAvailable = onlyAvailable;
        _onlyBookableSlot = onlyBookableSlot;
        _onlyFreeInstall = onlyFreeInstall;
        _onlyWithBonus = onlyWithBonus;
        _onlyRecommendedForGame = onlyRecommendedForGame;
        _hasGameRequirements = hasGameRequirements;
        _hasSearchText = hasSearchText;
        self.title = @"Фильтры";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(cancelTapped)];
    self.navigationItem.rightBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemDone
                                                                               gamepadAction:FHGamepadActionRefresh
                                                                                      target:self
                                                                                    selector:@selector(doneTapped)];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)doneTapped {
    void (^applyBlock)(FHListMode, FHListSort, NSNumber *, NSString *, FHGame *, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL) = self.onApply;
    FHListMode m = self.mode;
    FHListSort s = self.sort;
    NSNumber *rid = self.regionId;
    NSString *rname = [self.regionName copy];
    FHGame *game = self.gameFilter;
    BOOL avail = self.onlyAvailable;
    BOOL slot = self.onlyBookableSlot;
    BOOL freeInst = self.onlyFreeInstall;
    BOOL bonus = self.onlyWithBonus;
    BOOL recOnly = (self.gameFilter != nil && self.hasGameRequirements) ? self.onlyRecommendedForGame : NO;
    BOOL clearSearch = self.resetSearchRequested;
    [self dismissViewControllerAnimated:YES completion:^{
        if (applyBlock) applyBlock(m, s, rid, rname, game, avail, slot, freeInst, bonus, recOnly, clearSearch);
    }];
}

- (BOOL)hasAnyDraftFilter {
    return (self.mode != FHListModeAll ||
            self.sort != FHListSortDefault ||
            self.regionId != nil ||
            self.gameFilter != nil ||
            self.onlyAvailable ||
            self.onlyBookableSlot ||
            self.onlyFreeInstall ||
            self.onlyWithBonus ||
            self.onlyRecommendedForGame ||
            (self.hasSearchText && !self.resetSearchRequested));
}

- (void)clearRegionTapped {
    self.regionId = nil;
    self.regionName = nil;
    [self.tableView reloadData];
}

- (void)clearGameTapped {
    self.gameFilter = nil;
    self.hasGameRequirements = NO;
    self.onlyRecommendedForGame = NO;
    [self.tableView reloadData];
}

- (void)toggleChanged:(UISwitch *)sw {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    switch (sw.tag) {
        case 1: self.onlyAvailable = sw.on; break;
        case 2: self.onlyBookableSlot = sw.on; break;
        case 3: self.onlyFreeInstall = sw.on; break;
        case 4: self.onlyWithBonus = sw.on; break;
        case 5: self.onlyRecommendedForGame = sw.on; break;
        default: break;
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHFiltersSectionReset] withRowAnimation:UITableViewRowAnimationNone];
}

- (UIButton *)clearAccessoryButtonWithAction:(SEL)action {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
    cfg.baseForegroundColor = [UIColor tertiaryLabelColor];
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 4, 4, 4);
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [FHGamepadGlyphView attachGlyph:FHGamepadActionSecondary toButton:btn];
    [btn sizeToFit];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    btn.accessibilityLabel = @"Сбросить";
    return btn;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHFiltersSectionCount;
}

- (BOOL)showsRecommendedToggle {
    return (self.gameFilter != nil && self.hasGameRequirements);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHFiltersSectionAttributes: return 2;
        case FHFiltersSectionToggles: return [self showsRecommendedToggle] ? 5 : 4;
        case FHFiltersSectionMode: return (NSInteger)FHAllListModes().count;
        case FHFiltersSectionSort: return (NSInteger)FHAllListSorts().count;
        case FHFiltersSectionReset: return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHFiltersSectionAttributes: return @"Регион и игра";
        case FHFiltersSectionToggles: return @"Параметры ПК";
        case FHFiltersSectionMode: return @"Подборка";
        case FHFiltersSectionSort: return @"Сортировка";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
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
    if (ip.section == FHFiltersSectionToggles) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"toggle"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"toggle"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        BOOL isOn = NO;
        if (ip.row == 0) { cfg.text = @"Только свободные"; isOn = self.onlyAvailable; }
        else if (ip.row == 1) { cfg.text = @"С бронью на время"; isOn = self.onlyBookableSlot; }
        else if (ip.row == 2) { cfg.text = @"Бесплатная установка игр"; isOn = self.onlyFreeInstall; }
        else if (ip.row == 3) { cfg.text = @"Есть бонусные минуты"; isOn = self.onlyWithBonus; }
        else { cfg.text = @"Подходит под рекомендуемые"; isOn = self.onlyRecommendedForGame; }
        cell.contentConfiguration = cfg;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        UISwitch *sw = [UISwitch new];
        sw.on = isOn;
        sw.tag = ip.row + 1;
        sw.onTintColor = self.view.tintColor;
        [sw addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }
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
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
        [tableView reloadData];
        return;
    }
    if (ip.section == FHFiltersSectionSort) {
        self.sort = (FHListSort)FHAllListSorts()[ip.row].integerValue;
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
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
                FHSteamGameRequirements *cached = [[FHSteamMediaResolver shared] cachedRequirementsForGame:game];
                s.hasGameRequirements = (cached != nil);
                if (!cached) s.onlyRecommendedForGame = NO;
                [s.tableView reloadData];
                if (!cached && game) {
                    NSInteger gid = game.gameId;
                    [[FHSteamMediaResolver shared] loadRequirementsForGame:game completion:^(FHSteamGameRequirements * _Nullable reqs) {
                        FHFiltersViewController *s2 = weakSelf;
                        if (!s2 || s2.gameFilter.gameId != gid) return;
                        s2.hasGameRequirements = (reqs != nil);
                        [s2.tableView reloadData];
                    }];
                }
            };
            [self.navigationController pushViewController:games animated:YES];
        }
        return;
    }
    if (ip.section == FHFiltersSectionReset && [self hasAnyDraftFilter]) {
        self.mode = FHListModeAll;
        self.sort = FHListSortDefault;
        self.regionId = nil;
        self.regionName = nil;
        self.gameFilter = nil;
        self.hasGameRequirements = NO;
        self.onlyAvailable = NO;
        self.onlyBookableSlot = NO;
        self.onlyFreeInstall = NO;
        self.onlyWithBonus = NO;
        self.onlyRecommendedForGame = NO;
        self.resetSearchRequested = YES;
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
        [tableView reloadData];
    }
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionRefresh: [self doneTapped]; return YES;
        case FHGamepadActionBack: [self cancelTapped]; return YES;
        default: return NO;
    }
}

- (void)fh_gamepadStateDidChange {
    [self.tableView reloadData];
}

@end

#pragma mark - FHPcListViewController

typedef NS_ENUM(NSInteger, FHPcListSection) {
    FHPcListSectionPcs = 0,
    FHPcListSectionCount,
};

@interface FHPcListViewController () <UISearchResultsUpdating, UISearchBarDelegate, FHGamepadNavigable>
@property (nonatomic, strong, nullable) FHGame *initialGameFilter;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong) UIView *filterHeaderView;
@property (nonatomic, strong) UIButton *modeButton;
@property (nonatomic, strong) UIButton *sortButton;
@property (nonatomic, strong) UIButton *freeOnlyButton;
@property (nonatomic, strong) UIButton *filtersButton;
@property (nonatomic, strong) UIBarButtonItem *refreshBarItem;
@property (nonatomic) BOOL hasSortGlyph;
@property (nonatomic) BOOL hasFiltersGlyph;

@property (nonatomic) FHListMode currentMode;
@property (nonatomic) FHListSort currentSort;
@property (nonatomic, strong, nullable) FHGame *gameFilter;
@property (nonatomic, strong, nullable) NSNumber *regionFilterId;
@property (nonatomic, copy, nullable) NSString *regionFilterName;
@property (nonatomic) BOOL onlyAvailable;
@property (nonatomic) BOOL onlyBookableSlot;
@property (nonatomic) BOOL onlyFreeInstall;
@property (nonatomic) BOOL onlyWithBonus;
@property (nonatomic) BOOL onlyRecommendedForGame;
@property (nonatomic, strong, nullable) FHSteamGameRequirements *gameRequirements;
@property (nonatomic) NSUInteger gameReqRequestToken;
@property (nonatomic, copy) NSString *activeSearchText;

@property (nonatomic, strong) NSMutableArray<FHPc *> *rawPcs;
@property (nonatomic, strong) NSMutableArray<FHPc *> *pcs;
@property (nonatomic) BOOL loadedAllPages;
@property (nonatomic) NSInteger totalCount;
@property (nonatomic) NSInteger page;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger listRequestToken;

@property (nonatomic, strong, nullable) NSTimer *searchDebounceTimer;
@property (nonatomic, strong, nullable) NSTimer *pingResortTimer;
@property (nonatomic) BOOL pendingPingResort;
@property (nonatomic) BOOL vpnWarningShown;
@property (nonatomic) BOOL lastTwoColumnGrid;
@end

@implementation FHPcListViewController

- (instancetype)initWithStyle:(UITableViewStyle)style {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _rawPcs = [NSMutableArray array];
        _pcs = [NSMutableArray array];
        _totalCount = -1;
        _page = 1;
        _currentMode = FHListModeAll;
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
    [_pingResortTimer invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64.0;
    [self.tableView registerClass:[FHPcCell class] forCellReuseIdentifier:kFHPcCellId];
    [self.tableView registerClass:[FHPcGridRowCell class] forCellReuseIdentifier:kFHPcGridCellId];

    [self restoreFilterState];
    if (self.initialGameFilter && self.initialGameFilter.gameId > 0) {
        self.gameFilter = self.initialGameFilter;
    } else {
        self.gameFilter = nil;
    }
    [self loadGameRequirementsIfNeeded];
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

    self.refreshBarItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                            gamepadAction:FHGamepadActionRefresh
                                                                   target:self
                                                                 selector:@selector(refreshButtonTapped:)];
    self.refreshBarItem.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItems = @[self.refreshBarItem];

    [self setupFilterStrip];
    [self updateFilterControls];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshButtonTapped:) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(pingUpdated:)
                                                 name:FHPingUpdatedNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(authStateChanged)
                                                 name:FHAuthStateDidChangeNotification
                                               object:nil];
    [self reloadPcsReset:YES forceRefresh:NO];
}

- (void)authStateChanged {
    [self reloadPcsReset:YES forceRefresh:YES];
}

- (void)fh_focusSearch {
    if (self.searchController) {
        self.searchController.active = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.searchController.searchBar becomeFirstResponder];
        });
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

- (BOOL)usesTwoColumnGrid {
    return self.tableView.bounds.size.width >= 680.0;
}

- (NSInteger)pcRowCount {
    if (self.pcs.count == 0) return 0;
    if ([self usesTwoColumnGrid]) return (NSInteger)((self.pcs.count + 1) / 2);
    return (NSInteger)self.pcs.count;
}

- (void)loadGameRequirementsIfNeeded {
    NSUInteger reqToken = ++self.gameReqRequestToken;
    if (!self.gameFilter || self.gameFilter.gameId <= 0) {
        self.gameRequirements = nil;
        self.onlyRecommendedForGame = NO;
        return;
    }
    FHSteamGameRequirements *cached = [[FHSteamMediaResolver shared] cachedRequirementsForGame:self.gameFilter];
    self.gameRequirements = cached;
    if (cached) return;

    NSInteger gid = self.gameFilter.gameId;
    __weak FHPcListViewController *weakSelf = self;
    [[FHSteamMediaResolver shared] loadRequirementsForGame:self.gameFilter completion:^(FHSteamGameRequirements * _Nullable requirements) {
        FHPcListViewController *s = weakSelf;
        if (!s || s.gameReqRequestToken != reqToken || s.gameFilter.gameId != gid) return;
        s.gameRequirements = requirements;
        if (!requirements) return;
        [s updateFilterControls];
        if (s.onlyRecommendedForGame) {
            [s applyLocalFilterAndSortReloadTable:YES];
        } else {
            [UIView performWithoutAnimation:^{
                [s.tableView reloadData];
            }];
        }
    }];
}

- (BOOL)needsFullDatasetForCurrentState {
    return (self.currentSort != FHListSortDefault ||
            self.onlyAvailable ||
            self.onlyBookableSlot ||
            self.onlyFreeInstall ||
            self.onlyWithBonus ||
            (self.onlyRecommendedForGame && self.gameRequirements != nil));
}

- (BOOL)hasAnyActiveFilter {
    return (self.currentMode != FHListModeAll ||
            self.currentSort != FHListSortDefault ||
            self.regionFilterId != nil ||
            self.gameFilter != nil ||
            self.onlyAvailable ||
            self.onlyBookableSlot ||
            self.onlyFreeInstall ||
            self.onlyWithBonus ||
            (self.onlyRecommendedForGame && self.gameRequirements != nil) ||
            self.activeSearchText.length > 0);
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
    BOOL twoCol = [self usesTwoColumnGrid];
    if (twoCol != self.lastTwoColumnGrid) {
        self.lastTwoColumnGrid = twoCol;
        [self.tableView reloadData];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self queuePingsForCurrentStateForce:NO];
    [self presentVpnWarningIfNeeded];
}

- (void)presentVpnWarningIfNeeded {
    if (self.vpnWarningShown) return;
    if (!self.view.window || self.presentedViewController != nil) return;
    if (!FHIsVpnActive()) return;

    self.vpnWarningShown = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Включён VPN"
                                                                   message:@"Из-за включённого VPN пинг до компьютеров может отображаться некорректно, а стрим игры может быть нестабильным."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction fh_actionWithTitle:@"Понятно" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;
    [self.pingResortTimer invalidate];
    self.pingResortTimer = nil;
    [[FHPingService shared] cancelPending];
}

- (void)setupFilterStrip {
    CGFloat width = MAX(self.view.bounds.size.width, 320.0);
    self.filterHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 44.0)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.showsVerticalScrollIndicator = NO;
    scroll.alwaysBounceHorizontal = YES;
    [self.filterHeaderView addSubview:scroll];

    self.modeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modeButton.showsMenuAsPrimaryAction = YES;

    FHGamepadGlyphView *prevModeGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionPrevTab pointSize:13.0];
    FHGamepadGlyphView *nextModeGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionNextTab pointSize:13.0];
    UIStackView *modeGroup = [[UIStackView alloc] initWithArrangedSubviews:@[prevModeGlyph, self.modeButton, nextModeGlyph]];
    modeGroup.axis = UILayoutConstraintAxisHorizontal;
    modeGroup.alignment = UIStackViewAlignmentCenter;
    modeGroup.spacing = 4;

    self.sortButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sortButton.showsMenuAsPrimaryAction = YES;

    self.freeOnlyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.freeOnlyButton addTarget:self action:@selector(toggleFreeOnlyTapped) forControlEvents:UIControlEventTouchUpInside];

    self.filtersButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.filtersButton addTarget:self action:@selector(openFilters) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[modeGroup, self.sortButton, self.freeOnlyButton, self.filtersButton]];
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
                                    symbolName:(nullable NSString *)symbolName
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
    return [UIMenu menuWithTitle:@"Подборка" children:actions];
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
    BOOL modeActive = (self.currentMode != FHListModeAll);
    self.modeButton.configuration = [self capsuleConfigActive:modeActive
                                                        title:FHLabelForMode(self.currentMode)
                                                   symbolName:@"chevron.down"
                                               trailingSymbol:YES];
    self.modeButton.menu = [self buildModeMenu];

    BOOL sortActive = (self.currentSort != FHListSortDefault);
    UIButtonConfiguration *sortCfg = [self capsuleConfigActive:sortActive
                                                         title:[FHPcSorter shortLabelForSort:self.currentSort]
                                                    symbolName:@"arrow.up.arrow.down"
                                                trailingSymbol:NO];
    if (self.hasSortGlyph && [FHGamepadService shared].isConnected) {
        NSDirectionalEdgeInsets insets = sortCfg.contentInsets;
        insets.trailing += 28.0;
        sortCfg.contentInsets = insets;
    }
    self.sortButton.configuration = sortCfg;
    if (!self.hasSortGlyph) {
        [FHGamepadGlyphView attachGlyph:FHGamepadActionMenu toButton:self.sortButton];
        self.hasSortGlyph = YES;
    }
    self.sortButton.menu = [self buildSortMenu];

    self.freeOnlyButton.configuration = [self capsuleConfigActive:self.onlyAvailable
                                                            title:@"Свободные"
                                                       symbolName:(self.onlyAvailable ? @"checkmark.circle.fill" : @"circle")
                                                   trailingSymbol:NO];

    NSInteger extraCount = (self.regionFilterId ? 1 : 0)
        + (self.gameFilter ? 1 : 0)
        + (self.onlyBookableSlot ? 1 : 0)
        + (self.onlyFreeInstall ? 1 : 0)
        + (self.onlyWithBonus ? 1 : 0)
        + ((self.onlyRecommendedForGame && self.gameRequirements != nil) ? 1 : 0);
    NSString *filtersTitle = extraCount > 0
        ? [NSString stringWithFormat:@"Фильтры · %ld", (long)extraCount]
        : @"Фильтры";
    UIButtonConfiguration *filtersCfg = [self capsuleConfigActive:(extraCount > 0)
                                                            title:filtersTitle
                                                       symbolName:@"line.3.horizontal.decrease"
                                                   trailingSymbol:NO];
    if (self.hasFiltersGlyph && [FHGamepadService shared].isConnected) {
        NSDirectionalEdgeInsets insets = filtersCfg.contentInsets;
        insets.trailing += 28.0;
        filtersCfg.contentInsets = insets;
    }
    self.filtersButton.configuration = filtersCfg;
    if (!self.hasFiltersGlyph) {
        [FHGamepadGlyphView attachGlyph:FHGamepadActionSecondary toButton:self.filtersButton];
        self.hasFiltersGlyph = YES;
    }
}

- (void)applyLocalFilterAndSortReloadTable:(BOOL)reloadTable {
    NSMutableArray<FHPc *> *filtered = [NSMutableArray arrayWithCapacity:self.rawPcs.count];
    for (FHPc *pc in self.rawPcs) {
        if (self.onlyAvailable && !pc.bookable) continue;
        if (self.onlyBookableSlot && !(pc.booking && pc.booking.enabled)) continue;
        if (self.onlyFreeInstall && !pc.freeInstall) continue;
        if (self.onlyWithBonus && pc.bonusMinutes <= 0) continue;
        if (self.onlyRecommendedForGame && self.gameRequirements) {
            FHPcCompatibilityLevel lvl = [FHPcSorter compatibilityOfPc:pc withRequirements:self.gameRequirements reason:nil];
            if (lvl != FHPcCompatibilityRecommended) continue;
        }
        [filtered addObject:pc];
    }
    NSArray<FHPc *> *sorted = [self sortedPcs:filtered];
    [self.pcs setArray:sorted];
    if (reloadTable) {
        [UIView performWithoutAnimation:^{
            [self.tableView reloadData];
        }];
    }
}

- (void)selectMode:(FHListMode)mode {
    if (self.currentMode == mode) return;
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    self.currentMode = mode;
    [self updateFilterControls];
    [self saveFilterState];
    [self reloadPcsReset:YES];
}

- (void)selectSort:(FHListSort)sort {
    if (self.currentSort == sort) return;
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    self.currentSort = sort;
    [self.pingResortTimer invalidate];
    self.pingResortTimer = nil;
    self.pendingPingResort = NO;
    [self updateFilterControls];
    [self saveFilterState];

    if (self.loadedAllPages || (!self.hasMore && self.rawPcs.count > 0)) {
        [self applyLocalFilterAndSortReloadTable:YES];
        [self queuePingsForCurrentStateForce:NO];
    } else {
        [self reloadPcsReset:YES];
    }
}

- (void)toggleFreeOnlyTapped {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    self.onlyAvailable = !self.onlyAvailable;
    [self updateFilterControls];
    [self saveFilterState];
    if (self.loadedAllPages || (!self.hasMore && self.rawPcs.count > 0)) {
        [self applyLocalFilterAndSortReloadTable:YES];
        [self queuePingsForCurrentStateForce:NO];
    } else {
        [self reloadPcsReset:YES];
    }
}

- (void)openFilters {
    FHFiltersViewController *vc = [[FHFiltersViewController alloc] initWithMode:self.currentMode
                                                                           sort:self.currentSort
                                                                       regionId:self.regionFilterId
                                                                     regionName:self.regionFilterName
                                                                     gameFilter:self.gameFilter
                                                                  onlyAvailable:self.onlyAvailable
                                                               onlyBookableSlot:self.onlyBookableSlot
                                                                onlyFreeInstall:self.onlyFreeInstall
                                                                  onlyWithBonus:self.onlyWithBonus
                                                         onlyRecommendedForGame:self.onlyRecommendedForGame
                                                            hasGameRequirements:(self.gameRequirements != nil)
                                                                  hasSearchText:(self.activeSearchText.length > 0)];
    __weak FHPcListViewController *weakSelf = self;
    vc.onApply = ^(FHListMode mode,
                   FHListSort sort,
                   NSNumber *regionId,
                   NSString *regionName,
                   FHGame *gameFilter,
                   BOOL onlyAvailable,
                   BOOL onlyBookableSlot,
                   BOOL onlyFreeInstall,
                   BOOL onlyWithBonus,
                   BOOL onlyRecommendedForGame,
                   BOOL clearSearch) {
        FHPcListViewController *s = weakSelf;
        if (!s) return;
        BOOL gameChanged = (s.gameFilter.gameId != gameFilter.gameId);
        BOOL serverChanged = (s.currentMode != mode)
            || ((s.regionFilterId != nil) != (regionId != nil))
            || (s.regionFilterId && ![s.regionFilterId isEqualToNumber:regionId])
            || gameChanged
            || (clearSearch && s.activeSearchText.length > 0);

        s.currentMode = mode;
        s.currentSort = sort;
        s.regionFilterId = regionId;
        s.regionFilterName = regionName;
        s.gameFilter = gameFilter;
        s.onlyAvailable = onlyAvailable;
        s.onlyBookableSlot = onlyBookableSlot;
        s.onlyFreeInstall = onlyFreeInstall;
        s.onlyWithBonus = onlyWithBonus;
        s.onlyRecommendedForGame = onlyRecommendedForGame;
        if (gameChanged) {
            [s loadGameRequirementsIfNeeded];
        }
        if (clearSearch) {
            [s.searchDebounceTimer invalidate];
            s.searchDebounceTimer = nil;
            s.activeSearchText = @"";
            s.searchController.searchBar.text = @"";
        }
        [s updateFilterControls];
        [s saveFilterState];

        if (!serverChanged && (s.loadedAllPages || (!s.hasMore && s.rawPcs.count > 0))) {
            [s applyLocalFilterAndSortReloadTable:YES];
            [s queuePingsForCurrentStateForce:NO];
        } else {
            [s reloadPcsReset:YES];
        }
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)restoreFilterState {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    id rawModeObj = [ud objectForKey:kFHDefaultsListMode];
    self.currentMode = rawModeObj ? FHNormalizeListMode([ud integerForKey:kFHDefaultsListMode]) : FHListModeAll;
    self.currentSort = FHNormalizeListSort([ud integerForKey:kFHDefaultsListSort]);
    self.onlyAvailable = [ud boolForKey:kFHDefaultsOnlyAvailable];
    self.onlyBookableSlot = [ud boolForKey:kFHDefaultsOnlyBookableSlot];
    self.onlyFreeInstall = [ud boolForKey:kFHDefaultsOnlyFreeInstall];
    self.onlyWithBonus = [ud boolForKey:kFHDefaultsOnlyWithBonus];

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
    [ud setBool:self.onlyAvailable forKey:kFHDefaultsOnlyAvailable];
    [ud setBool:self.onlyBookableSlot forKey:kFHDefaultsOnlyBookableSlot];
    [ud setBool:self.onlyFreeInstall forKey:kFHDefaultsOnlyFreeInstall];
    [ud setBool:self.onlyWithBonus forKey:kFHDefaultsOnlyWithBonus];
    if (self.regionFilterId) [ud setObject:self.regionFilterId forKey:kFHDefaultsRegionId];
    else [ud removeObjectForKey:kFHDefaultsRegionId];
    if (self.regionFilterName.length) [ud setObject:self.regionFilterName forKey:kFHDefaultsRegionName];
    else [ud removeObjectForKey:kFHDefaultsRegionName];
    if (self.activeSearchText.length) [ud setObject:self.activeSearchText forKey:kFHDefaultsSearchText];
    else [ud removeObjectForKey:kFHDefaultsSearchText];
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

- (void)refreshButtonTapped:(nullable id)sender {
    [self reloadPcsReset:YES forceRefresh:YES];
}

- (NSDictionary<NSNumber *, NSNumber *> *)livePingMapForPcs:(NSArray<FHPc *> *)pcs {
    FHPingService *ps = [FHPingService shared];
    NSMutableDictionary<NSNumber *, NSNumber *> *map = [NSMutableDictionary dictionaryWithCapacity:pcs.count];
    for (FHPc *pc in pcs) {
        FHPingResult *r = [ps resultForPc:pc.pcId];
        if (r) map[@(pc.pcId)] = @(r.ms);
    }
    return map;
}

- (NSArray<FHPc *> *)sortedPcs:(NSArray<FHPc *> *)pcs {
    if (pcs.count <= 1) return pcs ?: @[];
    NSDictionary<NSNumber *, NSNumber *> *liveMap = (self.currentSort == FHListSortPingAsc)
        ? [self livePingMapForPcs:pcs]
        : nil;
    return [FHPcSorter sortPcs:pcs sort:self.currentSort livePingByPcId:liveMap];
}

- (void)reloadPcsReset:(BOOL)reset {
    [self reloadPcsReset:reset forceRefresh:NO];
}

- (void)reloadPcsReset:(BOOL)reset forceRefresh:(BOOL)forceRefresh {
    if (!reset && (self.loading || [self needsFullDatasetForCurrentState])) return;
    NSInteger targetPage = reset ? 1 : MAX(self.page + 1, 1);
    NSUInteger token = ++self.listRequestToken;
    if (reset) {
        [self.pingResortTimer invalidate];
        self.pingResortTimer = nil;
        self.pendingPingResort = NO;
        self.loadedAllPages = NO;
        [[FHPingService shared] cancelPending];
    }
    if (self.currentMode == FHListModeFavorites && ![FHClient shared].hasStoredAuth) {
        self.loading = NO;
        self.page = 1;
        [self.rawPcs removeAllObjects];
        [self.pcs removeAllObjects];
        self.totalCount = 0;
        self.hasMore = NO;
        self.loadedAllPages = YES;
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

    if ([self needsFullDatasetForCurrentState]) {
        [[FHClient shared] fetchAllList:self.currentMode
                                 search:q
                               regionId:self.regionFilterId
                                 gameId:gid
                            expandGames:NO
                               maxPages:10
                           forceRefresh:forceRefresh
                             completion:^(NSArray<FHPc *> *pcs, NSInteger totalCount, NSError *err) {
            FHPcListViewController *s = weakSelf;
            if (!s || s.listRequestToken != token) return;
            s.loading = NO;
            [s.refreshControl endRefreshing];
            if (err || !pcs) {
                if (reset) {
                    [s.rawPcs removeAllObjects];
                    [s.pcs removeAllObjects];
                    s.totalCount = -1;
                    s.hasMore = NO;
                }
                [s.tableView reloadData];
                if (s.view.window) [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить список ПК" from:s];
                return;
            }
            s.page = 1;
            s.loadedAllPages = YES;
            s.hasMore = NO;
            [s.rawPcs setArray:pcs];
            s.totalCount = totalCount >= 0 ? totalCount : (NSInteger)pcs.count;
            [s applyLocalFilterAndSortReloadTable:YES];
            if (reset) [s.tableView fh_animateStaggeredReveal];
            dispatch_async(dispatch_get_main_queue(), ^{
                FHPcListViewController *s2 = weakSelf;
                if (s2 && s2.listRequestToken == token) [s2 queuePingsForCurrentStateForce:forceRefresh];
            });
        }];
        return;
    }

    [[FHClient shared] fetchList:self.currentMode
                            page:targetPage
                         perPage:48
                          search:q
                        regionId:self.regionFilterId
                          gameId:gid
                     expandGames:NO
                    forceRefresh:forceRefresh
                      completion:^(FHPcListPage *pageResult, NSError *err) {
        FHPcListViewController *s = weakSelf;
        if (!s || s.listRequestToken != token) return;
        s.loading = NO;
        [s.refreshControl endRefreshing];
        if (err || !pageResult) {
            if (reset) {
                [s.rawPcs removeAllObjects];
                [s.pcs removeAllObjects];
                s.totalCount = -1;
                s.hasMore = NO;
            }
            [s.tableView reloadData];
            if (s.view.window) [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить список ПК" from:s];
            return;
        }
        s.page = targetPage;
        if (reset) [s.rawPcs removeAllObjects];
        NSMutableSet<NSNumber *> *seen = [NSMutableSet setWithCapacity:s.rawPcs.count];
        for (FHPc *existing in s.rawPcs) [seen addObject:@(existing.pcId)];
        for (FHPc *item in pageResult.items) {
            if (![seen containsObject:@(item.pcId)]) {
                [seen addObject:@(item.pcId)];
                [s.rawPcs addObject:item];
            }
        }
        s.totalCount = pageResult.totalCount;
        s.hasMore = pageResult.hasMore;
        s.loadedAllPages = !pageResult.hasMore;
        [s applyLocalFilterAndSortReloadTable:YES];
        if (reset) [s.tableView fh_animateStaggeredReveal];
        dispatch_async(dispatch_get_main_queue(), ^{
            FHPcListViewController *s2 = weakSelf;
            if (s2 && s2.listRequestToken == token) [s2 queuePingsForCurrentStateForce:forceRefresh];
        });
    }];
}

#pragma mark - Ping Queue & Stable Resort

- (NSArray<NSNumber *> *)pingSortTargetPcIds {
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    for (FHPc *pc in self.pcs) {
        if (pc.bookable) [ids addObject:@(pc.pcId)];
    }
    if (ids.count == 0) {
        for (FHPc *pc in self.pcs) [ids addObject:@(pc.pcId)];
    }
    return ids;
}

- (NSArray<NSIndexPath *> *)visiblePcIndexPaths {
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray array];
    NSInteger maxPcRows = [self pcRowCount];
    for (NSIndexPath *ip in self.tableView.indexPathsForVisibleRows) {
        if (ip.section == FHPcListSectionPcs && ip.row < maxPcRows) [rows addObject:ip];
    }
    return rows;
}

- (void)queuePingsForCurrentStateForce:(BOOL)force {
    if (!self.view.window || self.pcs.count == 0) return;
    NSMutableOrderedSet<NSNumber *> *ids = [NSMutableOrderedSet orderedSet];
    BOOL twoCol = [self usesTwoColumnGrid];
    for (NSIndexPath *ip in [self visiblePcIndexPaths]) {
        if (twoCol) {
            NSUInteger leftIdx = (NSUInteger)ip.row * 2;
            if (leftIdx < self.pcs.count) [ids addObject:@(self.pcs[leftIdx].pcId)];
            if (leftIdx + 1 < self.pcs.count) [ids addObject:@(self.pcs[leftIdx + 1].pcId)];
        } else if ((NSUInteger)ip.row < self.pcs.count) {
            [ids addObject:@(self.pcs[ip.row].pcId)];
        }
    }
    if (self.currentSort == FHListSortPingAsc) {
        for (NSNumber *n in [self pingSortTargetPcIds]) {
            [ids addObject:n];
        }
    }
    if (ids.count > 0) {
        [[FHPingService shared] requestPcs:[ids array] force:force];
    }
}

- (void)refreshVisiblePingCellsForPcId:(NSInteger)pcId {
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if ([cell isKindOfClass:[FHPcCell class]]) {
            FHPcCell *c = (FHPcCell *)cell;
            if (pcId <= 0 || c.boundPc.pcId == pcId) [c refreshPingOnly];
        } else if ([cell isKindOfClass:[FHPcGridRowCell class]]) {
            [(FHPcGridRowCell *)cell refreshPingForPcId:pcId];
        }
    }
}

- (void)refreshSectionHeaderTitleInPlace {
    UITableViewHeaderFooterView *hdr = [self.tableView headerViewForSection:FHPcListSectionPcs];
    if (hdr && hdr.textLabel) {
        hdr.textLabel.text = [self tableView:self.tableView titleForHeaderInSection:FHPcListSectionPcs];
        [hdr setNeedsLayout];
    }
}

- (void)pingUpdated:(NSNotification *)n {
    NSNumber *pcIdNum = [n.userInfo[@"pcId"] isKindOfClass:[NSNumber class]] ? n.userInfo[@"pcId"] : nil;
    NSInteger pcId = pcIdNum ? pcIdNum.integerValue : 0;
    void (^work)(void) = ^{
        if (![self isViewLoaded] || !self.view.window) return;
        [self refreshVisiblePingCellsForPcId:pcId];
        if (self.currentSort != FHListSortPingAsc || self.pcs.count <= 1) return;

        [self refreshSectionHeaderTitleInPlace];

        NSArray<NSNumber *> *targets = [self pingSortTargetPcIds];
        BOOL allDone = ![[FHPingService shared] hasPendingForPcIds:targets];
        if (allDone) {
            [self.pingResortTimer invalidate];
            __weak FHPcListViewController *weakSelf = self;
            self.pingResortTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:NO block:^(NSTimer *t) {
                [weakSelf applyPingSortUpdate];
            }];
            return;
        }
        if (self.pingResortTimer == nil) {
            __weak FHPcListViewController *weakSelf = self;
            self.pingResortTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:NO block:^(NSTimer *t) {
                [weakSelf applyPingSortUpdate];
            }];
        }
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
    [self refreshSectionHeaderTitleInPlace];
    if (orderChanged) {
        [self.pcs setArray:sorted];
        [UIView performWithoutAnimation:^{
            [self.tableView reloadData];
        }];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self queuePingsForCurrentStateForce:NO];
    if (self.pendingPingResort) [self applyPingSortUpdate];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) {
        [self queuePingsForCurrentStateForce:NO];
        if (self.pendingPingResort) [self applyPingSortUpdate];
    }
}

#pragma mark - Table DataSource & Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHPcListSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.pcs.count == 0) {
        if (self.loading) return [self usesTwoColumnGrid] ? 4 : 6;
        return 1;
    }
    return [self pcRowCount] + (self.hasMore ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    BOOL localFiltered = (self.onlyAvailable || self.onlyBookableSlot || self.onlyFreeInstall || self.onlyWithBonus || (self.onlyRecommendedForGame && self.gameRequirements != nil));
    NSInteger shownCount = (localFiltered || self.loadedAllPages) ? (NSInteger)self.pcs.count : self.totalCount;
    [parts addObject:(shownCount >= 0
                      ? [NSString stringWithFormat:@"Компьютеры (%ld)", (long)shownCount]
                      : @"Компьютеры")];

    if (self.currentSort == FHListSortPingAsc && self.pcs.count > 0) {
        NSArray<NSNumber *> *targets = [self pingSortTargetPcIds];
        if (targets.count > 0 && [[FHPingService shared] hasPendingForPcIds:targets]) {
            NSInteger done = [[FHPingService shared] measuredCountForPcIds:targets];
            [parts addObject:[NSString stringWithFormat:@"Замер пинга %ld/%lu…", (long)done, (unsigned long)targets.count]];
        }
    }
    if (self.gameFilter.name.length > 0) {
        [parts addObject:self.gameFilter.name];
        NSString *recSum = [self.gameRequirements recommendedSummary];
        if (recSum.length > 0) [parts addObject:[NSString stringWithFormat:@"Рек.: %@", recSum]];
    }
    if (self.regionFilterName.length > 0) [parts addObject:self.regionFilterName];
    else if (self.regionFilterId) [parts addObject:[NSString stringWithFormat:@"Регион %@", self.regionFilterId]];
    return [parts componentsJoinedByString:@" · "];
}

- (void)openPcDetail:(FHPc *)pc {
    FHPcViewController *detail = [[FHPcViewController alloc] initWithPc:pc];
    __weak FHPcListViewController *weakSelf = self;
    detail.onChange = ^{
        FHPcListViewController *s = weakSelf;
        if (!s) return;
        if (s.onSessionOrBalanceChange) s.onSessionOrBalanceChange();
        if (s.currentMode == FHListModeFavorites) [s reloadPcsReset:YES forceRefresh:YES];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.pcs.count == 0) {
        if (self.loading) {
            return [FHSkeletonTableCell dequeueInTableView:tableView
                                                     style:([self usesTwoColumnGrid] ? FHSkeletonStylePcGrid : FHSkeletonStylePcRow)];
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        if (self.currentMode == FHListModeFavorites && ![FHClient shared].hasStoredAuth) {
            cfg.text = @"Войдите в аккаунт для просмотра избранных ПК";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else if ([self hasAnyActiveFilter]) {
            cfg.text = @"Компьютеры не найдены\nНажмите, чтобы сбросить фильтры";
            cfg.textProperties.color = self.view.tintColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            cfg.text = @"Компьютеры не найдены";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    NSInteger pcRows = [self pcRowCount];
    if (ip.row >= pcRows) {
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

    if ([self usesTwoColumnGrid]) {
        FHPcGridRowCell *cell = [tableView dequeueReusableCellWithIdentifier:kFHPcGridCellId forIndexPath:ip];
        NSUInteger leftIdx = (NSUInteger)ip.row * 2;
        FHPc *leftPc = self.pcs[leftIdx];
        FHPc *rightPc = (leftIdx + 1 < self.pcs.count) ? self.pcs[leftIdx + 1] : nil;
        [cell configureWithLeftPc:leftPc rightPc:rightPc gameRequirements:self.gameRequirements];
        __weak FHPcListViewController *weakSelf = self;
        cell.onSelectPc = ^(FHPc *picked) { [weakSelf openPcDetail:picked]; };
        return cell;
    }

    FHPcCell *cell = [tableView dequeueReusableCellWithIdentifier:kFHPcCellId forIndexPath:ip];
    [cell configureWithPc:self.pcs[ip.row] gameRequirements:self.gameRequirements];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if (!self.hasMore || self.loading || [self needsFullDatasetForCurrentState] || self.pcs.count == 0) return;
    NSInteger pcRows = [self pcRowCount];
    if (ip.row >= MAX(0, pcRows - 4)) {
        [self reloadPcsReset:NO];
    }
}

- (nullable UIContextMenuConfiguration *)tableView:(UITableView *)tableView
         contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                             point:(CGPoint)point {
    if ([self usesTwoColumnGrid] || self.pcs.count == 0 || (NSUInteger)indexPath.row >= self.pcs.count) return nil;
    FHPc *pc = self.pcs[indexPath.row];
    __weak FHPcListViewController *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        if (pc.bookable) {
            [actions addObject:[UIAction actionWithTitle:@"Забронировать и подключить"
                                                   image:[UIImage systemImageNamed:@"play.fill"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                FHPcListViewController *s = weakSelf;
                if (!s) return;
                NSNumber *gid = s.gameFilter ? @(s.gameFilter.gameId) : nil;
                [FHAutoPair confirmAndRunForPcId:pc.pcId name:pc.name gameId:gid priceKopecks:pc.priceKopecks from:(s.navigationController ?: s) completion:^(BOOL booked) {
                    if (booked && s.onSessionOrBalanceChange) s.onSessionOrBalanceChange();
                }];
            }]];
        }
        [actions addObject:[UIAction actionWithTitle:@"Замерить пинг"
                                               image:[UIImage systemImageNamed:@"wifi"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [[FHPingService shared] requestPcs:@[@(pc.pcId)] force:YES];
        }]];
        [actions addObject:[UIAction actionWithTitle:@"Скопировать ID ПК"
                                               image:[UIImage systemImageNamed:@"doc.on.doc"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [UIPasteboard generalPasteboard].string = [NSString stringWithFormat:@"%ld", (long)pc.pcId];
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        }]];
        return [UIMenu menuWithTitle:(pc.name.length ? pc.name : @"Компьютер") children:actions];
    }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.pcs.count == 0) {
        if ([self hasAnyActiveFilter] && !(self.currentMode == FHListModeFavorites && ![FHClient shared].hasStoredAuth)) {
            self.currentMode = FHListModeAll;
            self.currentSort = FHListSortDefault;
            self.regionFilterId = nil;
            self.regionFilterName = nil;
            self.gameFilter = nil;
            self.gameRequirements = nil;
            self.onlyAvailable = NO;
            self.onlyBookableSlot = NO;
            self.onlyFreeInstall = NO;
            self.onlyWithBonus = NO;
            self.onlyRecommendedForGame = NO;
            self.activeSearchText = @"";
            self.searchController.searchBar.text = @"";
            [self updateFilterControls];
            [self saveFilterState];
            [self reloadPcsReset:YES];
        }
        return;
    }

    NSInteger pcRows = [self pcRowCount];
    if (ip.row >= pcRows) {
        [self reloadPcsReset:NO];
        return;
    }

    if ([self usesTwoColumnGrid]) return;
    [self openPcDetail:self.pcs[ip.row]];
}

- (void)presentSortActionSheet {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Сортировка"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHPcListViewController *weakSelf = self;
    for (NSNumber *num in FHAllListSorts()) {
        FHListSort st = (FHListSort)num.integerValue;
        NSString *label = [FHPcSorter labelForSort:st];
        NSString *title = (st == self.currentSort) ? [NSString stringWithFormat:@"✓ %@", label] : label;
        [sheet addAction:[UIAlertAction fh_actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [weakSelf selectSort:st];
        }]];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.sortButton ?: self.view;
    sheet.popoverPresentationController.sourceRect = self.sortButton
        ? self.sortButton.bounds
        : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionPrevTab:
        case FHGamepadActionNextTab: {
            NSArray<NSNumber *> *modes = FHAllListModes();
            if (modes.count == 0) return NO;
            NSUInteger idx = [modes indexOfObject:@(self.currentMode)];
            if (idx == NSNotFound) idx = 0;
            NSInteger count = (NSInteger)modes.count;
            NSInteger delta = (action == FHGamepadActionNextTab) ? 1 : -1;
            NSInteger next = ((NSInteger)idx + delta + count) % count;
            [self selectMode:(FHListMode)modes[(NSUInteger)next].integerValue];
            return YES;
        }
        case FHGamepadActionRefresh:
            [self refreshButtonTapped:nil];
            return YES;
        case FHGamepadActionSecondary:
            [self openFilters];
            return YES;
        case FHGamepadActionMenu:
            [self presentSortActionSheet];
            return YES;
        default:
            return NO;
    }
}

- (void)fh_gamepadStateDidChange {
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
    [self updateFilterControls];
}

@end
