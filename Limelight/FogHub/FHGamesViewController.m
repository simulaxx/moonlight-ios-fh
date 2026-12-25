//
//  FHGamesViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHGamesViewController.h"
#import "FHClient.h"
#import "FHImageCache.h"
#import "FHActions.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

static const CGSize kLogo = {92, 35};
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

static NSString *FHSubtitleForGame(FHGame *g) {
    NSMutableArray<NSString *> *bits = [NSMutableArray array];
    if (g.important) [bits addObject:@"Рекомендуем"];
    if (g.launcherType.length) [bits addObject:g.launcherType];
    if (g.tag.length) [bits addObject:g.tag];
    if (g.fhSave) [bits addObject:@"Облако FH"];
    if (g.rusVoice && g.originalVoice) [bits addObject:@"Озвучка: RU/ориг."];
    else if (g.rusVoice) [bits addObject:@"Озвучка: RU"];
    else if (g.originalVoice) [bits addObject:@"Озвучка: ориг."];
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
    return bits.count ? [bits componentsJoinedByString:@" · "] : nil;
}

@interface FHGameCardView : UIControl
@property (nonatomic) NSInteger gameId;
@property (nonatomic) uint64_t artworkToken;
@property (nonatomic) BOOL hasLogoOverlay;
@property (nonatomic, strong, nullable) FHGame *game;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UIView *logoScrim;
@property (nonatomic, strong) UIImageView *logoView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIButton *infoButton;
@property (nonatomic, copy, nullable) void (^onInfoTap)(FHGame *game);
- (void)configureWithGame:(FHGame *)game showInfoButton:(BOOL)showInfoButton;
- (void)refreshArtworkIfNeeded;
- (void)resetForReuse;
@end

@implementation FHGameCardView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12.0;
        self.layer.borderWidth = 0.5;
        self.layer.borderColor = [UIColor separatorColor].CGColor;
        self.clipsToBounds = YES;

        _coverView = [UIImageView new];
        _coverView.translatesAutoresizingMaskIntoConstraints = NO;
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        _coverView.layer.cornerRadius = 8.0;
        _coverView.backgroundColor = [UIColor tertiarySystemFillColor];
        [_coverView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [_coverView.widthAnchor constraintEqualToConstant:112.0],
            [_coverView.heightAnchor constraintEqualToConstant:52.0],
        ]];

        _logoScrim = [UIView new];
        _logoScrim.translatesAutoresizingMaskIntoConstraints = NO;
        _logoScrim.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.26];
        _logoScrim.hidden = YES;
        _logoScrim.userInteractionEnabled = NO;
        [_coverView addSubview:_logoScrim];

        _logoView = [UIImageView new];
        _logoView.translatesAutoresizingMaskIntoConstraints = NO;
        _logoView.contentMode = UIViewContentModeScaleAspectFit;
        _logoView.layer.shadowColor = [UIColor blackColor].CGColor;
        _logoView.layer.shadowOpacity = 0.45;
        _logoView.layer.shadowRadius = 3.0;
        _logoView.layer.shadowOffset = CGSizeMake(0.0, 1.0);
        _logoView.hidden = YES;
        _logoView.userInteractionEnabled = NO;
        [_coverView addSubview:_logoView];

        [NSLayoutConstraint activateConstraints:@[
            [_logoScrim.topAnchor constraintEqualToAnchor:_coverView.topAnchor],
            [_logoScrim.bottomAnchor constraintEqualToAnchor:_coverView.bottomAnchor],
            [_logoScrim.leadingAnchor constraintEqualToAnchor:_coverView.leadingAnchor],
            [_logoScrim.trailingAnchor constraintEqualToAnchor:_coverView.trailingAnchor],
            [_logoView.topAnchor constraintEqualToAnchor:_coverView.topAnchor constant:6.0],
            [_logoView.bottomAnchor constraintEqualToAnchor:_coverView.bottomAnchor constant:-6.0],
            [_logoView.leadingAnchor constraintEqualToAnchor:_coverView.leadingAnchor constant:8.0],
            [_logoView.trailingAnchor constraintEqualToAnchor:_coverView.trailingAnchor constant:-8.0],
        ]];

        _titleLabel = [UILabel new];
        _titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                            scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        _subtitleLabel = [UILabel new];
        _subtitleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
                               scaledFontForFont:[UIFont systemFontOfSize:12 weight:UIFontWeightRegular]];
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 3.0;
        textStack.userInteractionEnabled = NO;

        _infoButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_infoButton setImage:[UIImage systemImageNamed:@"info.circle"] forState:UIControlStateNormal];
        [_infoButton addTarget:self action:@selector(infoTapped) forControlEvents:UIControlEventTouchUpInside];
        [_infoButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_infoButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_coverView, textStack, _infoButton]];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 10.0;
        [self addSubview:row];

        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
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

- (void)infoTapped {
    if (self.game && self.onInfoTap) self.onInfoTap(self.game);
}

- (void)resetForReuse {
    self.artworkToken++;
    self.game = nil;
    self.gameId = 0;
    self.hasLogoOverlay = NO;
    self.coverView.image = nil;
    self.logoView.image = nil;
    self.logoView.hidden = YES;
    self.logoScrim.hidden = YES;
}

- (void)applyBackground:(nullable UIImage *)bg logo:(nullable UIImage *)logo animated:(BOOL)animated {
    [self.coverView fh_setImage:bg animated:animated];
    self.hasLogoOverlay = (logo != nil);
    if (logo) {
        [self.logoView fh_setImage:logo animated:animated];
        self.logoView.hidden = NO;
        self.logoScrim.hidden = NO;
    } else {
        self.logoView.image = nil;
        self.logoView.hidden = YES;
        self.logoScrim.hidden = YES;
    }
}

- (void)loadArtworkForGame:(FHGame *)g forceReload:(BOOL)forceReload {
    uint64_t token = ++self.artworkToken;
    NSInteger gid = g.gameId;

    UIImage *cachedBg = nil;
    UIImage *cachedLogo = nil;
    [[FHSteamMediaResolver shared] cachedCardArtworkForGame:g background:&cachedBg logo:&cachedLogo];
    if (cachedBg) {
        [self applyBackground:cachedBg logo:cachedLogo animated:NO];
        if (cachedLogo != nil || !forceReload) return;
    } else if (!forceReload) {
        self.coverView.image = nil;
        self.logoView.image = nil;
        self.logoView.hidden = YES;
        self.logoScrim.hidden = YES;
        self.hasLogoOverlay = NO;
    }

    __weak FHGameCardView *weakCard = self;
    [[FHSteamMediaResolver shared] loadCardArtworkForGame:g completion:^(UIImage * _Nullable bg, UIImage * _Nullable logo) {
        FHGameCardView *card = weakCard;
        if (!card || card.artworkToken != token || card.gameId != gid) return;
        if (!bg && card.coverView.image != nil) return;
        BOOL animate = (card.coverView.image == nil || (logo != nil && !card.hasLogoOverlay));
        [card applyBackground:bg logo:logo animated:animate];
    }];
}

- (void)configureWithGame:(FHGame *)g showInfoButton:(BOOL)showInfoButton {
    self.game = g;
    self.gameId = g.gameId;
    NSString *baseTitle = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
    self.titleLabel.text = g.isFavorite ? [NSString stringWithFormat:@"★ %@", baseTitle] : baseTitle;
    self.subtitleLabel.text = FHSubtitleForGame(g);
    self.infoButton.hidden = !showInfoButton;
    [self loadArtworkForGame:g forceReload:NO];
}

- (void)refreshArtworkIfNeeded {
    if (!self.game || self.hasLogoOverlay) return;
    [self loadArtworkForGame:self.game forceReload:YES];
}

@end

@interface FHGameGridRowCell : UITableViewCell
@property (nonatomic, strong) FHGameCardView *leftCard;
@property (nonatomic, strong) FHGameCardView *rightCard;
@property (nonatomic, copy, nullable) void (^onSelectGame)(FHGame *game);
@property (nonatomic, copy, nullable) void (^onInfoGame)(FHGame *game);
- (void)configureWithLeftGame:(FHGame *)leftGame rightGame:(nullable FHGame *)rightGame showInfo:(BOOL)showInfo;
- (void)refreshArtworkForVisibleCards;
@end

@implementation FHGameGridRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];

        _leftCard = [FHGameCardView new];
        _rightCard = [FHGameCardView new];
        [_leftCard addTarget:self action:@selector(leftTapped) forControlEvents:UIControlEventTouchUpInside];
        [_rightCard addTarget:self action:@selector(rightTapped) forControlEvents:UIControlEventTouchUpInside];
        __weak FHGameGridRowCell *weakSelf = self;
        _leftCard.onInfoTap = ^(FHGame *g) { if (weakSelf.onInfoGame) weakSelf.onInfoGame(g); };
        _rightCard.onInfoTap = ^(FHGame *g) { if (weakSelf.onInfoGame) weakSelf.onInfoGame(g); };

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
    self.onSelectGame = nil;
    self.onInfoGame = nil;
    [self.leftCard resetForReuse];
    [self.rightCard resetForReuse];
}

- (void)refreshArtworkForVisibleCards {
    [self.leftCard refreshArtworkIfNeeded];
    [self.rightCard refreshArtworkIfNeeded];
}

- (void)configureWithLeftGame:(FHGame *)leftGame rightGame:(nullable FHGame *)rightGame showInfo:(BOOL)showInfo {
    [self.leftCard configureWithGame:leftGame showInfoButton:showInfo];
    if (rightGame) {
        [self.rightCard configureWithGame:rightGame showInfoButton:showInfo];
        self.rightCard.alpha = 1.0;
        self.rightCard.userInteractionEnabled = YES;
        self.rightCard.accessibilityElementsHidden = NO;
    } else {
        [self.rightCard resetForReuse];
        self.rightCard.alpha = 0.0;
        self.rightCard.userInteractionEnabled = NO;
        self.rightCard.accessibilityElementsHidden = YES;
    }
}

- (void)leftTapped {
    if (self.leftCard.game && self.onSelectGame) self.onSelectGame(self.leftCard.game);
}

- (void)rightTapped {
    if (self.rightCard.game && self.onSelectGame) self.onSelectGame(self.rightCard.game);
}

@end

@interface FHGamesViewController () <UISearchBarDelegate, FHGamepadNavigable>
@property (nonatomic) BOOL lastTwoColumnGrid;
@property (nonatomic) BOOL searchMode;
@property (nonatomic, strong) NSArray<FHGame *> *all;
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

typedef NS_ENUM(NSInteger, FHGameDetailSection) {
    FHGameDetailSectionInfo = 0,
    FHGameDetailSectionTags,
    FHGameDetailSectionDescription,
    FHGameDetailSectionAction,
    FHGameDetailSectionCount
};

@interface FHGameDetailViewController () <FHGamepadNavigable>
@property (nonatomic, strong) FHGame *game;
@property (nonatomic, copy, nullable) void (^onFavoriteChanged)(FHGame *game);
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIImageView *bannerImageView;
@property (nonatomic, strong) UIView *bannerScrim;
@property (nonatomic, strong) UIImageView *bannerLogoView;
@property (nonatomic, strong, nullable) UIButton *headerPickButton;
@property (nonatomic, strong) UIBarButtonItem *refreshBarButton;
@property (nonatomic, strong, nullable) UIBarButtonItem *favBarButton;
@property (nonatomic) BOOL favBarFilled;
@property (nonatomic) uint64_t bannerToken;
@property (nonatomic) BOOL bannerHasLogo;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *infoRows;
@property (nonatomic, copy, nullable) NSString *tagsText;
@property (nonatomic, copy, nullable) NSString *descText;
@property (nonatomic) BOOL loading, hasLoadedView;
@property (nonatomic, copy, nullable) NSString *loadError;
@property (nonatomic) NSUInteger requestToken;
@property (nonatomic, strong, nullable) FHSteamGameRequirements *steamRequirements;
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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_debounce invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64.0;
    [self.tableView registerClass:[FHGameGridRowCell class] forCellReuseIdentifier:@"gameGrid"];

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
        UIView *modeHeader = [FHGamepadGlyphView segmentedHeaderWithControl:self.modeControl];
        self.headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[modeHeader, self.searchBar]];

        UIBarButtonItem *refreshBtn = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                        gamepadAction:FHGamepadActionRefresh
                                                                               target:self
                                                                             selector:@selector(pullToRefresh)];
        refreshBtn.accessibilityLabel = @"Обновить";
        self.navigationItem.rightBarButtonItem = refreshBtn;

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
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(close)];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(authStateChanged)
                                                 name:FHAuthStateDidChangeNotification
                                               object:nil];
    if (self.searchMode) [self load:YES forceRefresh:NO];
}

- (void)authStateChanged {
    if (self.searchMode) [self load:YES forceRefresh:YES];
}

- (void)fh_focusSearch {
    if (self.searchBar) {
        [self.searchBar becomeFirstResponder];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateBackGlyphBarItem];
}

- (void)updateBackGlyphBarItem {
    if (self.navigationController && self.navigationController.viewControllers.firstObject != self) {
        if ([FHGamepadService shared].isConnected) {
            self.navigationItem.leftItemsSupplementBackButton = YES;
            if (!self.navigationItem.leftBarButtonItem) {
                self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView backGlyphBarButtonItemWithTarget:nil selector:nil];
            }
        } else {
            self.navigationItem.leftBarButtonItem = nil;
        }
    }
}

- (BOOL)usesTwoColumnGrid {
    return self.tableView.bounds.size.width >= 660.0;
}

- (NSInteger)gameRowCount {
    if (self.rows.count == 0) return 0;
    if ([self usesTwoColumnGrid]) {
        return (NSInteger)((self.rows.count + 1) / 2);
    }
    return (NSInteger)self.rows.count;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateHeaderLayout];
    BOOL twoCol = [self usesTwoColumnGrid];
    if (twoCol != self.lastTwoColumnGrid) {
        self.lastTwoColumnGrid = twoCol;
        [self.tableView reloadData];
    }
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
    return self.searchMode && q.length < 2 && self.currentMode == FHGameListModeFavorites && ![FHClient shared].hasStoredAuth;
}

- (void)pullToRefresh {
    [self.debounce invalidate];
    [self load:YES forceRefresh:YES];
}

- (void)modeChanged {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    switch (self.modeControl.selectedSegmentIndex) {
        case 1: self.currentMode = FHGameListModePopular; break;
        case 2: self.currentMode = FHGameListModeNew; break;
        case 3: self.currentMode = FHGameListModeFavorites; break;
        default: self.currentMode = FHGameListModeAll; break;
    }
    [self.debounce invalidate];
    if ([self trimmedQuery].length >= 2) {
        self.searchBar.text = @"";
    }
    [self.rows removeAllObjects];
    self.hasMore = NO;
    self.totalCount = -1;
    self.loadError = nil;
    [self load:YES forceRefresh:NO];
}

- (void)load:(BOOL)reset {
    [self load:reset forceRefresh:NO];
}

- (void)load:(BOOL)reset forceRefresh:(BOOL)forceRefresh {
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
    if (q.length >= 2) {
        [[FHClient shared] searchGamesQuery:q page:targetPage forceRefresh:forceRefresh completion:^(NSArray<FHGame *> * _Nullable games, BOOL hasMore, NSError * _Nullable error) {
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
            if (reset) [s.tableView fh_animateStaggeredReveal];
            [[FHSteamMediaResolver shared] resolveMediaForGames:s.rows completion:^{
                FHGamesViewController *s2 = weakSelf;
                if (s2 && s2.requestToken == token) [s2 refreshVisibleGameArtwork];
            }];
        }];
    } else {
        NSString *nameFilter = q.length > 0 ? q : nil;
        [[FHClient shared] fetchGamesWithMode:self.currentMode name:nameFilter page:targetPage perPage:kGamesPerPage
                                 forceRefresh:forceRefresh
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
            if (reset) [s.tableView fh_animateStaggeredReveal];
            [[FHSteamMediaResolver shared] resolveMediaForGames:s.rows completion:^{
                FHGamesViewController *s2 = weakSelf;
                if (s2 && s2.requestToken == token) [s2 refreshVisibleGameArtwork];
            }];
        }];
    }
}

- (void)refreshVisibleGameArtwork {
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if ([cell isKindOfClass:[FHGameGridRowCell class]]) {
            [(FHGameGridRowCell *)cell refreshArtworkForVisibleCards];
        }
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
                (g.launcherType.length && [g.launcherType rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                (g.tag.length && [g.tag rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound)) {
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

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if ([self needsAuthForFavoritesWithQuery:[self trimmedQuery]]) return 1;
    if (self.rows.count == 0) {
        if (self.searchMode && self.loading) return [self usesTwoColumnGrid] ? 4 : 6;
        return 1;
    }
    return [self gameRowCount] + (self.searchMode && self.hasMore ? 1 : 0);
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
        if (self.searchMode && self.loading) {
            return [FHSkeletonTableCell dequeueInTableView:tableView
                                                     style:([self usesTwoColumnGrid] ? FHSkeletonStyleGameGrid : FHSkeletonStyleGameRow)];
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"state"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"state"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.numberOfLines = 0;
        if (self.searchMode && self.loadError.length) {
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
    NSInteger gameRows = [self gameRowCount];
    if (ip.row >= gameRows) {
        UITableViewCell *more = [tableView dequeueReusableCellWithIdentifier:@"more"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"more"];
        more.textLabel.text = self.loading ? @"Загрузка…" : @"Показать ещё";
        more.textLabel.textColor = self.view.tintColor;
        more.accessoryType = UITableViewCellAccessoryNone;
        more.selectionStyle = UITableViewCellSelectionStyleDefault;
        return more;
    }

    if ([self usesTwoColumnGrid]) {
        FHGameGridRowCell *gridCell = [tableView dequeueReusableCellWithIdentifier:@"gameGrid" forIndexPath:ip];
        NSUInteger leftIdx = (NSUInteger)ip.row * 2;
        FHGame *leftGame = self.rows[leftIdx];
        FHGame *rightGame = (leftIdx + 1 < self.rows.count) ? self.rows[leftIdx + 1] : nil;
        [gridCell configureWithLeftGame:leftGame rightGame:rightGame showInfo:(self.onPick != nil)];
        __weak FHGamesViewController *weakSelf = self;
        gridCell.onSelectGame = ^(FHGame *picked) {
            FHGamesViewController *s = weakSelf;
            if (!s) return;
            if (s.onPick) [s finishPickWithGame:picked];
            else [s openDetailForGame:picked];
        };
        gridCell.onInfoGame = ^(FHGame *picked) {
            [weakSelf openDetailForGame:picked];
        };
        return gridCell;
    }

    FHGame *g = self.rows[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"game"];
    NSString *baseTitle = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
    cell.textLabel.text = g.isFavorite ? [NSString stringWithFormat:@"★ %@", baseTitle] : baseTitle;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 1;
    cell.detailTextLabel.text = FHSubtitleForGame(g);
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = self.onPick ? UITableViewCellAccessoryDetailDisclosureButton : UITableViewCellAccessoryDisclosureIndicator;

    FHSteamGameMedia *media = [[FHSteamMediaResolver shared] cachedMediaForGame:g];
    NSString *coverURL = media.coverURL.length ? media.coverURL : FHThumbnailURLForGame(g);
    UIImage *cached = coverURL.length ? [[FHImageCache shared] cachedImageForURL:coverURL] : nil;
    cell.imageView.image = [FHImageCache thumbnail:cached size:kLogo];
    if (!cached) {
        NSInteger gid = g.gameId;
        __weak FHGamesViewController *weakSelf = self;
        [[FHSteamMediaResolver shared] loadCoverForGame:g completion:^(UIImage * _Nullable img, NSString * _Nullable usedURL) {
            FHGamesViewController *s = weakSelf;
            if (!s || !img) return;
            UITableViewCell *c = [s.tableView cellForRowAtIndexPath:ip];
            if (c && (NSUInteger)ip.row < s.rows.count && s.rows[ip.row].gameId == gid) {
                [c.imageView fh_setImage:[FHImageCache thumbnail:img size:kLogo] animated:YES];
            }
        }];
    }
    return cell;
}

- (void)finishPickWithGame:(FHGame *)g {
    if (!self.onPick) return;
    [[FHSteamMediaResolver shared] loadRequirementsForGame:g completion:nil];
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
    __weak FHGamesViewController *weakSelf = self;
    detail.onFavoriteChanged = ^(FHGame *updated) {
        FHGamesViewController *s = weakSelf;
        if (!s || !updated) return;
        for (FHGame *item in s.all) {
            if (item.gameId == updated.gameId) {
                item.isFavorite = updated.isFavorite;
                item.favoriteCount = updated.favoriteCount;
            }
        }
        for (FHGame *item in s.rows) {
            if (item.gameId == updated.gameId) {
                item.isFavorite = updated.isFavorite;
                item.favoriteCount = updated.favoriteCount;
            }
        }
        if (s.searchMode && s.currentMode == FHGameListModeFavorites) {
            [s load:YES forceRefresh:YES];
        } else {
            [s.tableView reloadData];
        }
    };
    if (self.navigationController) {
        [self.navigationController pushViewController:detail animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:detail];
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if (!self.searchMode || !self.hasMore || self.loading || self.rows.count == 0) return;
    NSInteger gameRows = [self gameRowCount];
    if (ip.row >= MAX(0, gameRows - 4)) {
        [self load:NO forceRefresh:NO];
    }
}

- (nullable UIContextMenuConfiguration *)tableView:(UITableView *)tableView
         contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                             point:(CGPoint)point {
    if ([self usesTwoColumnGrid] || self.rows.count == 0 || (NSUInteger)indexPath.row >= self.rows.count) return nil;
    FHGame *g = self.rows[indexPath.row];
    __weak FHGamesViewController *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        if (weakSelf.onPick) {
            [actions addObject:[UIAction actionWithTitle:@"Найти ПК с этой игрой"
                                                   image:[UIImage systemImageNamed:@"desktopcomputer"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [weakSelf finishPickWithGame:g];
            }]];
        }
        [actions addObject:[UIAction actionWithTitle:@"Карточка игры"
                                               image:[UIImage systemImageNamed:@"info.circle"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [weakSelf openDetailForGame:g];
        }]];
        return [UIMenu menuWithTitle:(g.name.length ? g.name : @"Игра") children:actions];
    }];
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
            [self load:YES forceRefresh:YES];
        }
        return;
    }
    NSInteger gameRows = [self gameRowCount];
    if (ip.row >= gameRows) {
        [self load:NO forceRefresh:NO];
        [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    if ([self usesTwoColumnGrid]) return;
    FHGame *g = self.rows[ip.row];
    if (self.onPick) {
        [self finishPickWithGame:g];
    } else {
        [self openDetailForGame:g];
    }
}

- (nullable NSIndexPath *)focusedIndexPathInTableView {
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if (cell.layer.borderWidth > 1.0) {
            NSIndexPath *ip = [self.tableView indexPathForCell:cell];
            if (ip) return ip;
        }
    }
    return nil;
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionPrevTab:
        case FHGamepadActionNextTab: {
            if (!self.searchMode || !self.modeControl || self.modeControl.numberOfSegments <= 0) {
                return NO;
            }
            NSInteger count = (NSInteger)self.modeControl.numberOfSegments;
            NSInteger current = self.modeControl.selectedSegmentIndex;
            if (current == UISegmentedControlNoSegment || current < 0 || current >= count) {
                current = 0;
            }
            NSInteger delta = (action == FHGamepadActionNextTab) ? 1 : -1;
            self.modeControl.selectedSegmentIndex = (current + delta + count) % count;
            [self modeChanged];
            return YES;
        }
        case FHGamepadActionRefresh:
            if (!self.searchMode) return NO;
            [self pullToRefresh];
            return YES;
        case FHGamepadActionSecondary: {
            if (self.onPick && ![self needsAuthForFavoritesWithQuery:[self trimmedQuery]] && self.rows.count > 0) {
                NSIndexPath *focusedIP = [self focusedIndexPathInTableView];
                if (focusedIP && (NSUInteger)focusedIP.row < self.rows.count) {
                    [self openDetailForGame:self.rows[focusedIP.row]];
                    return YES;
                }
            }
            if (!self.searchBar.isFirstResponder) {
                [self.searchBar becomeFirstResponder];
            }
            return YES;
        }
        default:
            return NO;
    }
}

- (void)fh_gamepadStateDidChange {
    [self updateHeaderLayout];
    [self updateBackGlyphBarItem];
}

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
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.sectionHeaderTopPadding = 0.0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 48.0;

    self.refreshBarButton = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                              gamepadAction:FHGamepadActionRefresh
                                                                     target:self
                                                                   selector:@selector(refreshTapped)];
    self.refreshBarButton.accessibilityLabel = @"Обновить";
    [self updateFavoriteNavButtonForce:YES];

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(closeTapped)];
    }

    self.headerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(self.view.bounds.size.width, 320.0), 220.0)];
    self.bannerImageView = [[UIImageView alloc] init];
    self.bannerImageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.bannerImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.bannerImageView.clipsToBounds = YES;
    self.bannerImageView.layer.cornerRadius = 12.0;
    self.bannerImageView.backgroundColor = [UIColor tertiarySystemFillColor];
    [self.headerView addSubview:self.bannerImageView];

    self.bannerScrim = [UIView new];
    self.bannerScrim.translatesAutoresizingMaskIntoConstraints = NO;
    self.bannerScrim.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.26];
    self.bannerScrim.hidden = YES;
    [self.bannerImageView addSubview:self.bannerScrim];

    self.bannerLogoView = [UIImageView new];
    self.bannerLogoView.translatesAutoresizingMaskIntoConstraints = NO;
    self.bannerLogoView.contentMode = UIViewContentModeScaleAspectFit;
    self.bannerLogoView.layer.shadowColor = [UIColor blackColor].CGColor;
    self.bannerLogoView.layer.shadowOpacity = 0.45;
    self.bannerLogoView.layer.shadowRadius = 4.0;
    self.bannerLogoView.layer.shadowOffset = CGSizeMake(0.0, 1.0);
    self.bannerLogoView.hidden = YES;
    [self.bannerImageView addSubview:self.bannerLogoView];
    [NSLayoutConstraint activateConstraints:@[
        [self.bannerScrim.topAnchor constraintEqualToAnchor:self.bannerImageView.topAnchor],
        [self.bannerScrim.bottomAnchor constraintEqualToAnchor:self.bannerImageView.bottomAnchor],
        [self.bannerScrim.leadingAnchor constraintEqualToAnchor:self.bannerImageView.leadingAnchor],
        [self.bannerScrim.trailingAnchor constraintEqualToAnchor:self.bannerImageView.trailingAnchor],
        [self.bannerLogoView.centerXAnchor constraintEqualToAnchor:self.bannerImageView.centerXAnchor],
        [self.bannerLogoView.centerYAnchor constraintEqualToAnchor:self.bannerImageView.centerYAnchor],
        [self.bannerLogoView.widthAnchor constraintEqualToAnchor:self.bannerImageView.widthAnchor multiplier:0.68],
        [self.bannerLogoView.heightAnchor constraintEqualToAnchor:self.bannerImageView.heightAnchor multiplier:0.56],
    ]];

    NSLayoutConstraint *preferredWidth = [self.bannerImageView.widthAnchor constraintEqualToAnchor:self.headerView.widthAnchor constant:-32.0];
    preferredWidth.priority = UILayoutPriorityDefaultHigh;
    NSMutableArray<NSLayoutConstraint *> *headerConstraints = [NSMutableArray arrayWithArray:@[
        [self.bannerImageView.centerXAnchor constraintEqualToAnchor:self.headerView.centerXAnchor],
        [self.bannerImageView.topAnchor constraintEqualToAnchor:self.headerView.topAnchor constant:12.0],
        [self.bannerImageView.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.headerView.leadingAnchor constant:16.0],
        [self.bannerImageView.trailingAnchor constraintLessThanOrEqualToAnchor:self.headerView.trailingAnchor constant:-16.0],
        [self.bannerImageView.widthAnchor constraintLessThanOrEqualToConstant:360.0],
        preferredWidth,
        [self.bannerImageView.heightAnchor constraintEqualToAnchor:self.bannerImageView.widthAnchor multiplier:(215.0 / 460.0)],
    ]];

    if (self.onPick) {
        UIButtonConfiguration *pickCfg = [UIButtonConfiguration filledButtonConfiguration];
        pickCfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
        pickCfg.buttonSize = UIButtonConfigurationSizeLarge;
        pickCfg.image = [UIImage systemImageNamed:@"desktopcomputer"];
        pickCfg.imagePadding = 8.0;
        pickCfg.title = self.pickButtonTitle.length ? self.pickButtonTitle : @"Найти ПК с этой игрой";
        UIButton *pickBtn = [UIButton buttonWithConfiguration:pickCfg primaryAction:nil];
        pickBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [pickBtn addTarget:self action:@selector(headerPickTapped) forControlEvents:UIControlEventTouchUpInside];
        self.headerPickButton = pickBtn;
        [self.headerView addSubview:pickBtn];
        [headerConstraints addObjectsFromArray:@[
            [pickBtn.topAnchor constraintEqualToAnchor:self.bannerImageView.bottomAnchor constant:12.0],
            [pickBtn.leadingAnchor constraintEqualToAnchor:self.bannerImageView.leadingAnchor],
            [pickBtn.trailingAnchor constraintEqualToAnchor:self.bannerImageView.trailingAnchor],
            [pickBtn.heightAnchor constraintGreaterThanOrEqualToConstant:48.0],
            [pickBtn.bottomAnchor constraintEqualToAnchor:self.headerView.bottomAnchor constant:-8.0],
        ]];
    } else {
        [headerConstraints addObject:[self.bannerImageView.bottomAnchor constraintEqualToAnchor:self.headerView.bottomAnchor constant:-6.0]];
    }
    [NSLayoutConstraint activateConstraints:headerConstraints];

    [self updateHeaderBannerForce:NO];
    [self resolveBannerMedia];
    [self loadSteamRequirementsIfNeeded];
    [self rebuild];
    [self refreshForce:NO];
}

- (void)loadSteamRequirementsIfNeeded {
    if (!self.game) return;
    FHSteamGameRequirements *cached = [[FHSteamMediaResolver shared] cachedRequirementsForGame:self.game];
    if (cached) {
        self.steamRequirements = cached;
        return;
    }
    NSInteger gid = self.game.gameId;
    __weak FHGameDetailViewController *weakSelf = self;
    [[FHSteamMediaResolver shared] loadRequirementsForGame:self.game completion:^(FHSteamGameRequirements * _Nullable requirements) {
        FHGameDetailViewController *s = weakSelf;
        if (!s || s.game.gameId != gid || !requirements) return;
        s.steamRequirements = requirements;
        [s rebuild];
    }];
}

- (void)headerPickTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    if (self.onPick) {
        void (^pick)(FHGame *) = self.onPick;
        pick(self.game);
    }
}

- (void)updateFavoriteNavButtonForce:(BOOL)force {
    BOOL isFav = self.game.isFavorite;
    if (!force && self.favBarButton && self.favBarFilled == isFav) return;
    self.favBarFilled = isFav;
    self.favBarButton = [FHGamepadGlyphView barButtonItemWithTitle:nil
                                                       systemImage:(isFav ? @"star.fill" : @"star")
                                                     gamepadAction:FHGamepadActionSecondary
                                                            target:self
                                                          selector:@selector(promptFavorite)];
    self.favBarButton.accessibilityLabel = isFav ? @"Убрать из избранного" : @"Добавить в избранное";
    if (self.refreshBarButton) {
        self.navigationItem.rightBarButtonItems = @[self.refreshBarButton, self.favBarButton];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateBackGlyphBarItem];
}

- (void)updateBackGlyphBarItem {
    if (self.navigationController && self.navigationController.viewControllers.firstObject != self) {
        if ([FHGamepadService shared].isConnected) {
            self.navigationItem.leftItemsSupplementBackButton = YES;
            if (!self.navigationItem.leftBarButtonItem) {
                self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView backGlyphBarButtonItemWithTarget:nil selector:nil];
            }
        } else {
            self.navigationItem.leftBarButtonItem = nil;
        }
    }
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

- (void)resolveBannerMedia {
    if (!self.game) return;
    NSInteger gid = self.game.gameId;
    __weak FHGameDetailViewController *weakSelf = self;
    [[FHSteamMediaResolver shared] resolveMediaForGames:@[self.game] completion:^{
        FHGameDetailViewController *s = weakSelf;
        if (!s || s.game.gameId != gid || s.bannerHasLogo) return;
        [s updateHeaderBannerForce:YES];
    }];
}

- (void)applyBannerBackground:(nullable UIImage *)bg logo:(nullable UIImage *)logo animated:(BOOL)animated {
    [self.bannerImageView fh_setImage:bg animated:animated];
    self.bannerHasLogo = (logo != nil);
    if (logo) {
        [self.bannerLogoView fh_setImage:logo animated:animated];
        self.bannerLogoView.hidden = NO;
        self.bannerScrim.hidden = NO;
    } else {
        self.bannerLogoView.image = nil;
        self.bannerLogoView.hidden = YES;
        self.bannerScrim.hidden = YES;
    }
}

- (void)updateHeaderBannerForce:(BOOL)force {
    FHSteamGameMedia *media = [[FHSteamMediaResolver shared] cachedMediaForGame:self.game];
    BOOL hasAnySource = (media.steamAppId.length > 0 || media.coverURL.length > 0 || FHHeaderURLForGame(self.game).length > 0);
    if (!hasAnySource && !self.headerPickButton) {
        self.bannerToken++;
        self.bannerHasLogo = NO;
        self.bannerImageView.image = nil;
        self.bannerLogoView.image = nil;
        self.bannerLogoView.hidden = YES;
        self.bannerScrim.hidden = YES;
        self.tableView.tableHeaderView = nil;
        return;
    }
    if (self.tableView.tableHeaderView != self.headerView) {
        self.tableView.tableHeaderView = self.headerView;
    }
    [self updateHeaderLayout];

    uint64_t token = ++self.bannerToken;
    UIImage *cachedBg = nil;
    UIImage *cachedLogo = nil;
    [[FHSteamMediaResolver shared] cachedCardArtworkForGame:self.game background:&cachedBg logo:&cachedLogo];
    if (cachedBg) {
        [self applyBannerBackground:cachedBg logo:cachedLogo animated:NO];
        if (cachedLogo != nil || !force) return;
    }

    __weak FHGameDetailViewController *weakSelf = self;
    [[FHSteamMediaResolver shared] loadCardArtworkForGame:self.game completion:^(UIImage * _Nullable bg, UIImage * _Nullable logo) {
        FHGameDetailViewController *s = weakSelf;
        if (!s || s.bannerToken != token) return;
        if (!bg && s.bannerImageView.image != nil) return;
        BOOL animate = (s.bannerImageView.image == nil || (logo != nil && !s.bannerHasLogo));
        [s applyBannerBackground:bg logo:logo animated:animate];
    }];
}

- (void)refreshTapped {
    [self refreshForce:YES];
}

- (void)refresh {
    [self refreshForce:YES];
}

- (void)refreshForce:(BOOL)force {
    if (self.game.gameId <= 0) return;
    NSUInteger token = ++self.requestToken;
    self.loading = YES;
    self.loadError = nil;
    [self rebuild];

    __weak FHGameDetailViewController *weakSelf = self;
    [[FHClient shared] fetchGameView:self.game.gameId forceRefresh:force completion:^(FHGame * _Nullable loaded, NSError * _Nullable err) {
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
        if (!loaded.tag.length && s.game.tag.length) {
            loaded.tag = s.game.tag;
        }
        if (!loaded.fhSave && s.game.fhSave) {
            loaded.fhSave = YES;
        }
        if (!loaded.rusVoice && s.game.rusVoice) {
            loaded.rusVoice = YES;
        }
        if (!loaded.originalVoice && s.game.originalVoice) {
            loaded.originalVoice = YES;
        }
        s.game = loaded;
        s.hasLoadedView = YES;
        s.loadError = nil;
        if (loaded.name.length) s.title = loaded.name;
        [s updateHeaderBannerForce:NO];
        [s resolveBannerMedia];
        if (!s.steamRequirements) [s loadSteamRequirementsIfNeeded];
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
    if (g.tag.length) [rows addObject:@[@"Сборка", g.tag]];
    if (g.fhSave) [rows addObject:@[@"Облачные сохранения", @"FH Cloud"]];
    NSString *voice = [g voiceSummary];
    if (voice.length) [rows addObject:@[@"Озвучка", voice]];
    if (g.ratingMetacritic && g.ratingMetacritic.integerValue > 0) {
        [rows addObject:@[@"Metacritic", [NSString stringWithFormat:@"%ld / 100", (long)g.ratingMetacritic.integerValue]]];
    }
    if (g.dateRelease.length) [rows addObject:@[@"Дата выхода", g.dateRelease]];
    NSString *recReq = [self.steamRequirements recommendedSummary];
    if (recReq.length) [rows addObject:@[@"Рекомендуемые (Steam)", recReq]];
    NSString *minReq = [self.steamRequirements minimumSummary];
    if (minReq.length) [rows addObject:@[@"Минимальные (Steam)", minReq]];
    if (g.fhPcCount >= 0) [rows addObject:@[@"ПК на FogHub", [NSString stringWithFormat:@"%ld", (long)g.fhPcCount]]];
    if (g.pcCount >= 0) [rows addObject:@[@"Всего ПК", [NSString stringWithFormat:@"%ld", (long)g.pcCount]]];
    if (g.favoriteCount > 0 || self.hasLoadedView || g.isFavorite) {
        NSString *favText;
        if ([FHClient shared].hasStoredAuth) {
            if (g.isFavorite) {
                favText = g.favoriteCount > 0
                    ? [NSString stringWithFormat:@"да (всего %ld)", (long)g.favoriteCount]
                    : @"да";
            } else {
                favText = g.favoriteCount > 0
                    ? [NSString stringWithFormat:@"нет (у игроков: %ld)", (long)g.favoriteCount]
                    : @"нет";
            }
        } else {
            favText = [NSString stringWithFormat:@"%ld", (long)g.favoriteCount];
        }
        [rows addObject:@[@"В избранном", favText]];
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
    [self updateFavoriteNavButtonForce:NO];

    [self.tableView reloadData];
}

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
            return (self.onPick ? 1 : 0) + 1;
        default:
            return 0;
    }
}

- (void)promptFavorite {
    if (![FHClient shared].hasStoredAuth) {
        __weak FHGameDetailViewController *weakSelf = self;
        [FHActions presentLoginFrom:self completion:^(BOOL ok) {
            FHGameDetailViewController *s = weakSelf;
            if (ok && s) [s refreshForce:YES];
        }];
        return;
    }
    BOOL currentlyFav = self.game.isFavorite;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:(currentlyFav ? @"Избранное" : @"Добавить в избранное")
                                                               message:@"Необязательный комментарий (до 200 символов)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Например, хочу поиграть";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak FHGameDetailViewController *weakSelf = self;
    __weak UIAlertController *wa = a;
    void (^sendFavorite)(BOOL, BOOL) = ^(BOOL remove, BOOL isWant) {
        FHGameDetailViewController *s0 = weakSelf;
        if (!s0) return;
        NSString *comment = remove ? nil : (wa.textFields.firstObject.text ?: @"");
        [[FHClient shared] setFavoriteGame:s0.game.gameId remove:remove isWant:isWant comment:comment
                                completion:^(FHFavoriteResult * _Nullable res, NSError * _Nullable err) {
            FHGameDetailViewController *s = weakSelf;
            if (!s) return;
            if (err || !res) {
                [FHActions showError:err.localizedDescription ?: @"Не удалось обновить избранное" from:s];
                return;
            }
            BOOL wasFav = s.game.isFavorite;
            s.game.isFavorite = res.isFavorite;
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            if (!wasFav && res.isFavorite) {
                s.game.favoriteCount += 1;
            } else if (wasFav && !res.isFavorite && s.game.favoriteCount > 0) {
                s.game.favoriteCount -= 1;
            }
            [s rebuild];
            if (s.onFavoriteChanged) s.onFavoriteChanged(s.game);
        }];
    };
    [a addAction:[UIAlertAction fh_actionWithTitle:(currentlyFav ? @"Сохранить" : @"Добавить")
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *x) { sendFavorite(NO, NO); }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"В избранное + «Я разыскиваю»"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *x) { sendFavorite(NO, YES); }]];
    if (currentlyFav) {
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Удалить из избранного"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction *x) { sendFavorite(YES, NO); }]];
    }
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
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

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    if ([self tableView:tableView numberOfRowsInSection:section] == 0) return CGFLOAT_MIN;
    return UITableViewAutomaticDimension;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    if ([self tableView:tableView numberOfRowsInSection:section] == 0) return CGFLOAT_MIN;
    return UITableViewAutomaticDimension;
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
    BOOL isFavoriteRow = (!self.onPick || ip.row == 1);
    if (isFavoriteRow) {
        UITableViewCell *fav = [tableView dequeueReusableCellWithIdentifier:@"fav"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"fav"];
        fav.textLabel.text = self.game.isFavorite ? @"Избранное (изменить / убрать)" : @"Добавить в избранное";
        fav.textLabel.textColor = self.game.isFavorite ? [UIColor systemOrangeColor] : self.view.tintColor;
        fav.textLabel.textAlignment = NSTextAlignmentCenter;
        fav.textLabel.numberOfLines = 0;
        fav.selectionStyle = UITableViewCellSelectionStyleDefault;
        return fav;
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
        if (!self.loading && self.loadError.length) [self refreshForce:YES];
        return;
    }
    if (ip.section == FHGameDetailSectionAction) {
        if (!self.onPick || ip.row == 1) {
            [self promptFavorite];
            return;
        }
        if (self.onPick) {
            void (^pick)(FHGame *) = self.onPick;
            pick(self.game);
        }
    }
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTapped];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [self updateBackGlyphBarItem];
}

@end
