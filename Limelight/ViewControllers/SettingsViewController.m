//
//  SettingsViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/27/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "SettingsViewController.h"
#import "TemporarySettings.h"
#import "DataManager.h"
#if !TARGET_OS_TV
#import "SWRevealViewController.h"
#endif

#import <VideoToolbox/VideoToolbox.h>
#import <AVFoundation/AVFoundation.h>

static inline UIAlertAction* FHMakeAlertAction(NSString* title, UIAlertActionStyle style, void (^handler)(UIAlertAction*)) {
#if !TARGET_OS_TV
    return [UIAlertAction fh_actionWithTitle:title style:style handler:handler];
#else
    return [UIAlertAction actionWithTitle:title style:style handler:handler];
#endif
}

@interface SettingsViewController () <UIScrollViewDelegate>
@end

@implementation SettingsViewController {
    NSInteger _bitrate;
    NSInteger _lastSelectedResolutionIndex;
    NSArray<UIView *> *_orderedSettingsViews;
    UIView *_headerView;
    UILabel *_headerTitleLabel;
    UIButton *_closeButton;
    UIView *_headerSeparator;
    UILabel *_resTitleLabel;
    UILabel *_resValueLabel;
    CGFloat _lastLaidOutWidth;
#if !TARGET_OS_TV
    UIStackView *_headerTabHintStack;
    FHGamepadGlyphView *_prevTabGlyph;
    FHGamepadGlyphView *_nextTabGlyph;
    NSInteger _gamepadFocusIndex;
#endif
}

@dynamic overrideUserInterfaceStyle;

static NSString* bitrateFormat = @"Bitrate: %.1f Mbps";
static const int bitrateTable[] = {
    500,
    1000,
    1500,
    2000,
    2500,
    3000,
    4000,
    5000,
    6000,
    7000,
    8000,
    9000,
    10000,
    12000,
    15000,
    18000,
    20000,
    30000,
    40000,
    50000,
    60000,
    70000,
    80000,
    100000,
    120000,
    150000,
};

const int RESOLUTION_TABLE_SIZE = 7;
const int RESOLUTION_TABLE_CUSTOM_INDEX = RESOLUTION_TABLE_SIZE - 1;
CGSize resolutionTable[RESOLUTION_TABLE_SIZE];

-(int)getSliderValueForBitrate:(NSInteger)bitrate {
    int i;
    
    for (i = 0; i < (sizeof(bitrateTable) / sizeof(*bitrateTable)); i++) {
        if (bitrate <= bitrateTable[i]) {
            return i;
        }
    }
    
    // Return the last entry in the table
    return i - 1;
}

// В портрете iPhone ширина панели равна ширине экрана, иначе 510 pt.
- (CGFloat)visibleDrawerWidth {
    CGFloat w = self.scrollView.bounds.size.width;
#if !TARGET_OS_TV
    SWRevealViewController *reveal = self.revealViewController;
    if (reveal != nil) {
        CGFloat containerWidth = reveal.view.bounds.size.width;
        if (containerWidth > 0) {
            CGFloat targetRevealWidth = (containerWidth < 570.0) ? containerWidth : 510.0f;
            CGFloat targetOverdraw = (containerWidth < 570.0) ? 0.0f : 60.0f;
            if (fabs(reveal.rearViewRevealWidth - targetRevealWidth) > 0.5 ||
                fabs(reveal.rearViewRevealOverdraw - targetOverdraw) > 0.5) {
                reveal.rearViewRevealWidth = targetRevealWidth;
                reveal.rearViewRevealOverdraw = targetOverdraw;
                [reveal.view setNeedsLayout];
            }
            if (w <= 0 || w > targetRevealWidth) {
                w = targetRevealWidth;
            }
        }
    }
#endif
    return MAX(w, 280.0);
}

- (void)fitSegmentedControl:(UISegmentedControl *)seg toWidth:(CGFloat)maxWidth {
    if (seg.numberOfSegments == 0) {
        return;
    }
    BOOL multiOrLong = (seg.numberOfSegments > 2 ||
                        seg == self.touchModeSelector ||
                        seg == self.framePacingSelector ||
                        seg == self.hdrSelector);
    seg.apportionsSegmentWidthsByContent = multiOrLong;

    NSArray<NSNumber *> *sizes = @[@13.0, @12.0, @11.0, @10.0, @9.0];
    for (NSNumber *sz in sizes) {
        UIFont *font = [UIFont systemFontOfSize:sz.doubleValue weight:UIFontWeightMedium];
        [seg setTitleTextAttributes:@{NSFontAttributeName: font} forState:UIControlStateNormal];
        [seg setTitleTextAttributes:@{NSFontAttributeName: font} forState:UIControlStateSelected];
        [seg invalidateIntrinsicContentSize];
        CGSize intrinsic = seg.intrinsicContentSize;
        if (intrinsic.width <= maxWidth) {
            break;
        }
    }
}

- (CGFloat)layoutResolutionDisplayViewForWidth:(CGFloat)contentWidth originX:(CGFloat)originX originY:(CGFloat)originY {
    if (!self.resolutionDisplayView || !_resTitleLabel || !_resValueLabel) {
        return 35.0;
    }
    CGFloat padding = 10.0;
    CGFloat innerWidth = MAX(100.0, contentWidth - 2.0 * padding);
    CGSize valueSize = [_resValueLabel sizeThatFits:CGSizeMake(innerWidth, CGFLOAT_MAX)];
    CGFloat availableTitleWidth = innerWidth - valueSize.width - 8.0;

    if (availableTitleWidth >= 120.0) {
        CGSize titleSize = [_resTitleLabel sizeThatFits:CGSizeMake(availableTitleWidth, CGFLOAT_MAX)];
        CGFloat rowHeight = MAX(35.0, ceil(MAX(titleSize.height, valueSize.height)) + 12.0);
        self.resolutionDisplayView.frame = CGRectIntegral(CGRectMake(originX, originY, contentWidth, rowHeight));
        _resTitleLabel.frame = CGRectIntegral(CGRectMake(padding, (rowHeight - titleSize.height) / 2.0, availableTitleWidth, titleSize.height));
        _resValueLabel.textAlignment = NSTextAlignmentRight;
        _resValueLabel.frame = CGRectIntegral(CGRectMake(contentWidth - padding - valueSize.width, (rowHeight - valueSize.height) / 2.0, valueSize.width, valueSize.height));
        return rowHeight;
    }

    CGSize titleSize = [_resTitleLabel sizeThatFits:CGSizeMake(innerWidth, CGFLOAT_MAX)];
    CGFloat rowHeight = ceil(titleSize.height + valueSize.height) + 18.0;
    self.resolutionDisplayView.frame = CGRectIntegral(CGRectMake(originX, originY, contentWidth, rowHeight));
    _resTitleLabel.frame = CGRectIntegral(CGRectMake(padding, 6.0, innerWidth, titleSize.height));
    _resValueLabel.textAlignment = NSTextAlignmentLeft;
    _resValueLabel.frame = CGRectIntegral(CGRectMake(padding, 10.0 + titleSize.height, innerWidth, valueSize.height));
    return rowHeight;
}

- (void)positionHeaderBarForVisibleWidth:(CGFloat)visibleWidth leftInset:(CGFloat)leftInset rightInset:(CGFloat)rightInset {
    if (!_headerView) return;
    CGFloat safeTop = 0.0;
    if (@available(iOS 11.0, *)) {
        safeTop = self.view.safeAreaInsets.top;
    }
    CGFloat barBodyHeight = 46.0;
    CGFloat totalHeaderHeight = safeTop + barBodyHeight;
    CGFloat yOffset = self.scrollView.contentOffset.y;
    _headerView.frame = CGRectMake(0.0, yOffset, visibleWidth, totalHeaderHeight);

    CGFloat contentWidth = MAX(120.0, visibleWidth - leftInset - rightInset);
    CGSize closeSize = [_closeButton sizeThatFits:CGSizeMake(contentWidth, barBodyHeight)];
    CGFloat closeW = MIN(contentWidth * 0.5, MAX(64.0, ceil(closeSize.width)));
    CGFloat closeH = MAX(32.0, ceil(closeSize.height));
    _closeButton.frame = CGRectIntegral(CGRectMake(visibleWidth - rightInset - closeW,
                                                   safeTop + (barBodyHeight - closeH) / 2.0,
                                                   closeW,
                                                   closeH));

    CGFloat hintReserved = 0.0;
#if !TARGET_OS_TV
    if (_headerTabHintStack != nil && [FHGamepadService shared].isConnected) {
        CGSize hintSize = [_headerTabHintStack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
        CGFloat hintW = ceil(hintSize.width);
        CGFloat hintH = MAX(20.0, ceil(hintSize.height));
        _headerTabHintStack.hidden = NO;
        _headerTabHintStack.frame = CGRectIntegral(CGRectMake(CGRectGetMinX(_closeButton.frame) - 8.0 - hintW,
                                                              safeTop + (barBodyHeight - hintH) / 2.0,
                                                              hintW,
                                                              hintH));
        hintReserved = hintW + 8.0;
    } else {
        _headerTabHintStack.hidden = YES;
    }
#endif

    CGFloat titleW = MAX(60.0, contentWidth - closeW - hintReserved - 10.0);
    _headerTitleLabel.frame = CGRectIntegral(CGRectMake(leftInset,
                                                        safeTop,
                                                        titleW,
                                                        barBodyHeight));
    _headerSeparator.frame = CGRectMake(0.0, totalHeaderHeight - 0.5, visibleWidth, 0.5);
    [self.scrollView bringSubviewToFront:_headerView];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    CGFloat visibleWidth = [self visibleDrawerWidth];
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        safe = self.view.safeAreaInsets;
    }
    CGFloat leftInset = MAX(safe.left, 16.0);
    CGFloat rightInset = MAX(safe.right, 16.0);
    [self positionHeaderBarForVisibleWidth:visibleWidth leftInset:leftInset rightInset:rightInset];
}

// This view is rooted at a ScrollView. Lay out all controls within safe area width and update contentSize.
-(void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat visibleWidth = [self visibleDrawerWidth];
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        safe = self.view.safeAreaInsets;
    }
    CGFloat leftInset = MAX(safe.left, 16.0);
    CGFloat rightInset = MAX(safe.right, 16.0);
    CGFloat contentWidth = MAX(180.0, visibleWidth - leftInset - rightInset);

    [self positionHeaderBarForVisibleWidth:visibleWidth leftInset:leftInset rightInset:rightInset];

    CGFloat y = safe.top + 46.0 + 12.0;
    for (UIView *view in _orderedSettingsViews) {
        if ([view isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)view;
            lbl.numberOfLines = 0;
            lbl.lineBreakMode = NSLineBreakByWordWrapping;
            CGSize fit = [lbl sizeThatFits:CGSizeMake(contentWidth, CGFLOAT_MAX)];
            CGFloat h = MAX(21.0, ceil(fit.height));
            lbl.frame = CGRectIntegral(CGRectMake(leftInset, y, contentWidth, h));
            y += h + 6.0;
        } else if ([view isKindOfClass:[UISegmentedControl class]]) {
            UISegmentedControl *seg = (UISegmentedControl *)view;
            if (fabs(_lastLaidOutWidth - contentWidth) > 0.5) {
                [self fitSegmentedControl:seg toWidth:contentWidth];
            }
            CGFloat h = MAX(31.0, seg.frame.size.height);
            seg.frame = CGRectIntegral(CGRectMake(leftInset, y, contentWidth, h));
            y += h + 14.0;
        } else if ([view isKindOfClass:[UISlider class]]) {
            CGFloat h = MAX(30.0, view.frame.size.height);
            view.frame = CGRectIntegral(CGRectMake(leftInset, y, contentWidth, h));
            y += h + 14.0;
        } else if (view == self.resolutionDisplayView) {
            CGFloat h = [self layoutResolutionDisplayViewForWidth:contentWidth originX:leftInset originY:y];
            y += h + 14.0;
        }
    }
    _lastLaidOutWidth = contentWidth;

    CGFloat bottomPad = MAX(safe.bottom, 20.0);
    self.scrollView.contentSize = CGSizeMake(visibleWidth, y + bottomPad);
}

// Adjust layout when safe area changes.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}

- (void)closeSettingsTapped {
    [self saveSettings];
#if !TARGET_OS_TV
    if (self.revealViewController != nil) {
        [self.revealViewController setFrontViewPosition:FrontViewPositionLeft animated:YES];
        return;
    }
#endif
    if (self.presentingViewController != nil) {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

BOOL isCustomResolution(CGSize res) {
    if (res.width == 0 && res.height == 0) {
        return NO;
    }
    
    for (int i = 0; i < RESOLUTION_TABLE_CUSTOM_INDEX; i++) {
        if (res.width == resolutionTable[i].width && res.height == resolutionTable[i].height) {
            return NO;
        }
    }
    
    return YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    // Always run settings in dark mode because we want the light fonts
    if (@available(iOS 13.0, tvOS 13.0, *)) {
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }

    NSMutableArray<UIView *> *items = [NSMutableArray array];
    for (UIView *view in self.scrollView.subviews) {
        if ([view isKindOfClass:[UILabel class]] ||
            [view isKindOfClass:[UISegmentedControl class]] ||
            [view isKindOfClass:[UISlider class]] ||
            view == self.resolutionDisplayView) {
            [items addObject:view];
        }
    }
    [items sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        if (a.frame.origin.y != b.frame.origin.y) {
            return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
        }
        return a.frame.origin.x < b.frame.origin.x ? NSOrderedAscending : NSOrderedDescending;
    }];
    _orderedSettingsViews = [items copy];

    self.scrollView.delegate = self;
    self.scrollView.alwaysBounceHorizontal = NO;
    self.scrollView.showsHorizontalScrollIndicator = NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    self.automaticallyAdjustsScrollViewInsets = NO;
#pragma clang diagnostic pop
    if (@available(iOS 11.0, *)) {
        self.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }

    _headerView = [[UIView alloc] initWithFrame:CGRectZero];
    _headerView.backgroundColor = self.scrollView.backgroundColor ?: [UIColor systemBackgroundColor];

    _headerTitleLabel = [[UILabel alloc] init];
    _headerTitleLabel.text = @"Настройки";
    _headerTitleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    _headerTitleLabel.textColor = [UIColor labelColor];
    [_headerView addSubview:_headerTitleLabel];

    UIButtonConfiguration *closeCfg = [UIButtonConfiguration tintedButtonConfiguration];
    closeCfg.title = @"Готово";
    closeCfg.buttonSize = UIButtonConfigurationSizeSmall;
    closeCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    closeCfg.baseForegroundColor = [UIColor whiteColor];
    closeCfg.baseBackgroundColor = self.resolutionSelector.tintColor ?: [UIColor systemPurpleColor];
    _closeButton = [UIButton buttonWithConfiguration:closeCfg primaryAction:nil];
    _closeButton.accessibilityLabel = @"Закрыть настройки";
    [_closeButton addTarget:self action:@selector(closeSettingsTapped) forControlEvents:UIControlEventTouchUpInside];
#if !TARGET_OS_TV
    [FHGamepadGlyphView attachGlyph:FHGamepadActionBack toButton:_closeButton];
#endif
    [_headerView addSubview:_closeButton];

#if !TARGET_OS_TV
    _prevTabGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionPrevTab pointSize:14.0];
    _nextTabGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionNextTab pointSize:14.0];
    _headerTabHintStack = [[UIStackView alloc] initWithArrangedSubviews:@[_prevTabGlyph, _nextTabGlyph]];
    _headerTabHintStack.axis = UILayoutConstraintAxisHorizontal;
    _headerTabHintStack.alignment = UIStackViewAlignmentCenter;
    _headerTabHintStack.spacing = 4.0;
    _headerTabHintStack.userInteractionEnabled = NO;
    [_headerView addSubview:_headerTabHintStack];
#endif

    _headerSeparator = [[UIView alloc] initWithFrame:CGRectZero];
    _headerSeparator.backgroundColor = [UIColor separatorColor];
    [_headerView addSubview:_headerSeparator];

    [self.scrollView addSubview:_headerView];
#if !TARGET_OS_TV
    _gamepadFocusIndex = 0;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(fh_gamepadStateDidChange)
                                                 name:FHGamepadServiceStateDidChangeNotification
                                               object:nil];
#endif
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* currentSettings = [dataMan getSettings];
    
    // Ensure we pick a bitrate that falls exactly onto a slider notch
    _bitrate = bitrateTable[[self getSliderValueForBitrate:[currentSettings.bitrate intValue]]];

    // Get the size of the screen with and without safe area insets (always in landscape for streaming)
    UIWindow *window = UIApplication.sharedApplication.windows.firstObject;
    CGRect windowBounds = window != nil ? window.bounds : [UIScreen mainScreen].bounds;
    CGFloat screenScale = window != nil ? window.screen.scale : [UIScreen mainScreen].scale;
    CGFloat landscapePointsWidth = MAX(windowBounds.size.width, windowBounds.size.height);
    CGFloat landscapePointsHeight = MIN(windowBounds.size.width, windowBounds.size.height);
    CGFloat horizontalSafePoints = 0;
    if (window != nil) {
        if (windowBounds.size.width >= windowBounds.size.height) {
            horizontalSafePoints = window.safeAreaInsets.left + window.safeAreaInsets.right;
        } else if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPhone && window.safeAreaInsets.bottom > 0) {
            horizontalSafePoints = 2.0 * window.safeAreaInsets.top;
        }
    }
    CGFloat safeAreaWidth = (landscapePointsWidth - horizontalSafePoints) * screenScale;
    CGFloat fullScreenWidth = landscapePointsWidth * screenScale;
    CGFloat fullScreenHeight = landscapePointsHeight * screenScale;
    
    self.resolutionDisplayView.layer.cornerRadius = 10;
    self.resolutionDisplayView.clipsToBounds = YES;
    UITapGestureRecognizer *resolutionDisplayViewTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resolutionDisplayViewTapped:)];
    [self.resolutionDisplayView addGestureRecognizer:resolutionDisplayViewTap];
    
    resolutionTable[0] = CGSizeMake(640, 360);
    resolutionTable[1] = CGSizeMake(1280, 720);
    resolutionTable[2] = CGSizeMake(1920, 1080);
    resolutionTable[3] = CGSizeMake(3840, 2160);
    resolutionTable[4] = CGSizeMake(safeAreaWidth, fullScreenHeight);
    resolutionTable[5] = CGSizeMake(fullScreenWidth, fullScreenHeight);
    resolutionTable[6] = CGSizeMake([currentSettings.width integerValue], [currentSettings.height integerValue]); // custom initial value
    
    // Don't populate the custom entry unless we have a custom resolution
    if (!isCustomResolution(resolutionTable[6])) {
        resolutionTable[6] = CGSizeMake(0, 0);
    }
    
    NSInteger framerate;
    switch ([currentSettings.framerate integerValue]) {
        case 30:
            framerate = 0;
            break;
        default:
        case 60:
            framerate = 1;
            break;
        case 120:
            framerate = 2;
            break;
    }

    NSInteger resolution = 1;
    for (int i = 0; i < RESOLUTION_TABLE_SIZE; i++) {
        if ((int) resolutionTable[i].height == [currentSettings.height intValue]
            && (int) resolutionTable[i].width == [currentSettings.width intValue]) {
            resolution = i;
            break;
        }
    }

    // Only show the 120 FPS option if we have a > 60-ish Hz display
    bool enable120Fps = false;
    if (@available(iOS 10.3, tvOS 10.3, *)) {
        if ([UIScreen mainScreen].maximumFramesPerSecond > 62) {
            enable120Fps = true;
        }
    }
    if (!enable120Fps) {
        [self.framerateSelector removeSegmentAtIndex:2 animated:NO];
    }

    // Disable codec selector segments for unsupported codecs
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
#endif
    {
        [self.codecSelector removeSegmentAtIndex:2 animated:NO];
    }
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        [self.codecSelector removeSegmentAtIndex:1 animated:NO];

        // Only enable the 4K option for "recent" devices. We'll judge that by whether
        // they support HEVC decoding (A9 or later).
        [self.resolutionSelector setEnabled:NO forSegmentAtIndex:3];
    }
    switch (currentSettings.preferredCodec) {
        case CODEC_PREF_AUTO:
            [self.codecSelector setSelectedSegmentIndex:self.codecSelector.numberOfSegments - 1];
            break;
            
        case CODEC_PREF_AV1:
            [self.codecSelector setSelectedSegmentIndex:MIN((NSInteger)2, (NSInteger)self.codecSelector.numberOfSegments - 1)];
            break;
            
        case CODEC_PREF_HEVC:
            [self.codecSelector setSelectedSegmentIndex:1];
            break;
            
        case CODEC_PREF_H264:
            [self.codecSelector setSelectedSegmentIndex:0];
            break;
    }
    
    if (!VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) || !(AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10)) {
        [self.hdrSelector removeAllSegments];
        [self.hdrSelector insertSegmentWithTitle:@"Unsupported on this device" atIndex:0 animated:NO];
        [self.hdrSelector setEnabled:NO];
    }
    else {
        [self.hdrSelector setSelectedSegmentIndex:currentSettings.enableHdr ? 1 : 0];
    }
    
    [self.touchModeSelector setSelectedSegmentIndex:currentSettings.absoluteTouchMode ? 1 : 0];
    [self.touchModeSelector addTarget:self action:@selector(touchModeChanged) forControlEvents:UIControlEventValueChanged];
    [self.statsOverlaySelector setSelectedSegmentIndex:currentSettings.statsOverlay ? 1 : 0];
    [self.btMouseSelector setSelectedSegmentIndex:currentSettings.btMouseSupport ? 1 : 0];
    [self.optimizeSettingsSelector setSelectedSegmentIndex:currentSettings.optimizeGames ? 1 : 0];
    [self.framePacingSelector setSelectedSegmentIndex:currentSettings.useFramePacing ? 1 : 0];
    NSInteger frameBufferDepth = currentSettings.frameBufferDepth;
    if (frameBufferDepth < 0 || frameBufferDepth > 3) {
        frameBufferDepth = currentSettings.useFramePacing ? 1 : 0;
    }
    [self.frameBufferSelector setSelectedSegmentIndex:frameBufferDepth];
    [self.framePacingSelector addTarget:self action:@selector(framePacingChanged) forControlEvents:UIControlEventValueChanged];
    [self.multiControllerSelector setSelectedSegmentIndex:currentSettings.multiController ? 1 : 0];
    [self.swapABXYButtonsSelector setSelectedSegmentIndex:currentSettings.swapABXYButtons ? 1 : 0];
    [self.audioOnPCSelector setSelectedSegmentIndex:currentSettings.playAudioOnPC ? 1 : 0];
    NSInteger onscreenControls = [currentSettings.onscreenControls integerValue];
    _lastSelectedResolutionIndex = resolution;
    [self.resolutionSelector setSelectedSegmentIndex:resolution];
    [self.resolutionSelector addTarget:self action:@selector(newResolutionChosen) forControlEvents:UIControlEventValueChanged];
    [self.framerateSelector setSelectedSegmentIndex:framerate];
    [self.framerateSelector addTarget:self action:@selector(updateBitrate) forControlEvents:UIControlEventValueChanged];
    [self.onscreenControlSelector setSelectedSegmentIndex:onscreenControls];
    [self.onscreenControlSelector setEnabled:!currentSettings.absoluteTouchMode];
    [self.bitrateSlider setMinimumValue:0];
    [self.bitrateSlider setMaximumValue:(sizeof(bitrateTable) / sizeof(*bitrateTable)) - 1];
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    [self.bitrateSlider addTarget:self action:@selector(bitrateSliderMoved) forControlEvents:UIControlEventValueChanged];
    [self updateBitrateText];
    [self updateResolutionDisplayViewText];
}

- (void)framePacingChanged {
    NSInteger depth = [self.frameBufferSelector selectedSegmentIndex];
    if (depth == 0 || depth == 1) {
        [self.frameBufferSelector setSelectedSegmentIndex:[self.framePacingSelector selectedSegmentIndex] == 1 ? 1 : 0];
    }
}

- (void) touchModeChanged {
    // Disable on-screen controls in absolute touch mode
    [self.onscreenControlSelector setEnabled:[self.touchModeSelector selectedSegmentIndex] == 0];
}

- (void) updateBitrate {
    NSInteger fps = [self getChosenFrameRate];
    NSInteger width = [self getChosenStreamWidth];
    NSInteger height = [self getChosenStreamHeight];
    NSInteger defaultBitrate;
    
    // This logic is shamelessly stolen from Moonlight Qt:
    // https://github.com/moonlight-stream/moonlight-qt/blob/master/app/settings/streamingpreferences.cpp
    
    // Don't scale bitrate linearly beyond 60 FPS. It's definitely not a linear
    // bitrate increase for frame rate once we get to values that high.
    float frameRateFactor = (fps <= 60 ? fps : (sqrtf(fps / 60.f) * 60.f)) / 30.f;

    // TODO: Collect some empirical data to see if these defaults make sense.
    // We're just using the values that the Shield used, as we have for years.
    struct {
        NSInteger pixels;
        int factor;
    } resTable[] = {
        { 640 * 360, 1 },
        { 854 * 480, 2 },
        { 1280 * 720, 5 },
        { 1920 * 1080, 10 },
        { 2560 * 1440, 20 },
        { 3840 * 2160, 40 },
        { -1, -1 }
    };

    // Calculate the resolution factor by linear interpolation of the resolution table
    float resolutionFactor;
    NSInteger pixels = width * height;
    for (int i = 0;; i++) {
        if (pixels == resTable[i].pixels) {
            // We can bail immediately for exact matches
            resolutionFactor = resTable[i].factor;
            break;
        }
        else if (pixels < resTable[i].pixels) {
            if (i == 0) {
                // Never go below the lowest resolution entry
                resolutionFactor = resTable[i].factor;
            }
            else {
                // Interpolate between the entry greater than the chosen resolution (i) and the entry less than the chosen resolution (i-1)
                resolutionFactor = ((float)(pixels - resTable[i-1].pixels) / (resTable[i].pixels - resTable[i-1].pixels)) * (resTable[i].factor - resTable[i-1].factor) + resTable[i-1].factor;
            }
            break;
        }
        else if (resTable[i].pixels == -1) {
            // Never go above the highest resolution entry
            resolutionFactor = resTable[i-1].factor;
            break;
        }
    }

    defaultBitrate = round(resolutionFactor * frameRateFactor) * 1000;
    _bitrate = MIN(defaultBitrate, 100000);
    [self.bitrateSlider setValue:[self getSliderValueForBitrate:_bitrate] animated:YES];
    
    [self updateBitrateText];
}

- (void) newResolutionChosen {
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        [self promptCustomResolutionDialog];
    }
    else {
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        _lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
    }
}

- (void) promptCustomResolutionDialog {
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Enter Custom Resolution" message:nil preferredStyle:UIAlertControllerStyleAlert];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Width";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width];
        }
    }];

    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Video Height";
        textField.clearButtonMode = UITextFieldViewModeAlways;
        textField.borderStyle = UITextBorderStyleRoundedRect;
        textField.keyboardType = UIKeyboardTypeNumberPad;
        
        if (resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height == 0) {
            textField.text = @"";
        }
        else {
            textField.text = [NSString stringWithFormat:@"%d", (int) resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height];
        }
    }];

    [alertController addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, ^(UIAlertAction *action) {
        NSArray * textfields = alertController.textFields;
        UITextField *widthField = textfields[0];
        UITextField *heightField = textfields[1];
        
        long width = [widthField.text integerValue];
        long height = [heightField.text integerValue];
        if (width <= 0 || height <= 0) {
            // Restore the previous selection
            [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
            return;
        }
        
        // H.264 maximum
        int maxResolutionDimension = 4096;
        if (@available(iOS 11.0, tvOS 11.0, *)) {
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                // HEVC maximum
                maxResolutionDimension = 8192;
            }
        }
        
        // Cap to maximum valid dimensions
        width = MIN(width, maxResolutionDimension);
        height = MIN(height, maxResolutionDimension);
        
        // Cap to minimum valid dimensions
        width = MAX(width, 256);
        height = MAX(height, 256);

        resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX] = CGSizeMake(width, height);
        [self updateBitrate];
        [self updateResolutionDisplayViewText];
        self->_lastSelectedResolutionIndex = [self.resolutionSelector selectedSegmentIndex];
        
        UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Custom Resolution Selected" message: @"Custom resolutions are not officially supported by GeForce Experience, so it will not set your host display resolution. You will need to set it manually while in game.\n\nResolutions that are not supported by your client or host PC may cause streaming errors." preferredStyle:UIAlertControllerStyleAlert];
        [alertController addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
        [self presentViewController:alertController animated:YES completion:nil];
    })];

    [alertController addAction:FHMakeAlertAction(@"Cancel", UIAlertActionStyleCancel, ^(UIAlertAction *action) {
        // Restore the previous selection
        [self.resolutionSelector setSelectedSegmentIndex:self->_lastSelectedResolutionIndex];
    })];

    [self presentViewController:alertController animated:YES completion:nil];
}

- (void)resolutionDisplayViewTapped:(UITapGestureRecognizer *)sender {
    NSURL *url = [NSURL URLWithString:@"https://moonlight-stream.org/custom-resolution"];
    if ([[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void) updateResolutionDisplayViewText {
    NSInteger width = [self getChosenStreamWidth];
    NSInteger height = [self getChosenStreamHeight];

    if (_resTitleLabel == nil) {
        for (UIView *subview in self.resolutionDisplayView.subviews) {
            [subview removeFromSuperview];
        }
        _resTitleLabel = [[UILabel alloc] init];
        _resTitleLabel.font = [UIFont systemFontOfSize:13.0];
        _resTitleLabel.textColor = [UIColor labelColor];
        _resTitleLabel.numberOfLines = 0;
        _resTitleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [self.resolutionDisplayView addSubview:_resTitleLabel];

        _resValueLabel = [[UILabel alloc] init];
        _resValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
        _resValueLabel.textColor = [UIColor labelColor];
        _resValueLabel.numberOfLines = 1;
        _resValueLabel.adjustsFontSizeToFitWidth = YES;
        _resValueLabel.minimumScaleFactor = 0.75;
        [self.resolutionDisplayView addSubview:_resValueLabel];
    }

    _resTitleLabel.text = @"Set PC/Game resolution:";
    _resValueLabel.text = [NSString stringWithFormat:@"%ld x %ld", (long)width, (long)height];
    [self.view setNeedsLayout];
}

- (void) bitrateSliderMoved {
    assert(self.bitrateSlider.value < (sizeof(bitrateTable) / sizeof(*bitrateTable)));
    _bitrate = bitrateTable[(int)self.bitrateSlider.value];
    [self updateBitrateText];
}

- (void) updateBitrateText {
    // Display bitrate in Mbps
    [self.bitrateLabel setText:[NSString stringWithFormat:bitrateFormat, _bitrate / 1000.]];
}

- (NSInteger) getChosenFrameRate {
    switch ([self.framerateSelector selectedSegmentIndex]) {
        case 0:
            return 30;
        case 1:
            return 60;
        case 2:
            return 120;
        default:
            abort();
    }
}

- (uint32_t) getChosenCodecPreference {
    // Auto is always the last segment
    if (self.codecSelector.selectedSegmentIndex == self.codecSelector.numberOfSegments - 1) {
        return CODEC_PREF_AUTO;
    }
    else {
        switch (self.codecSelector.selectedSegmentIndex) {
            case 0:
                return CODEC_PREF_H264;
                
            case 1:
                return CODEC_PREF_HEVC;
                
            case 2:
                return CODEC_PREF_AV1;
                
            default:
                abort();
        }
    }
}

- (NSInteger) getChosenStreamHeight {
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].height;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].height;
}

- (NSInteger) getChosenStreamWidth {
    // because the 4k resolution can be removed
    BOOL lastSegmentSelected = [self.resolutionSelector selectedSegmentIndex] + 1 == [self.resolutionSelector numberOfSegments];
    if (lastSegmentSelected) {
        return resolutionTable[RESOLUTION_TABLE_CUSTOM_INDEX].width;
    }

    return resolutionTable[[self.resolutionSelector selectedSegmentIndex]].width;
}

- (void) saveSettings {
    DataManager* dataMan = [[DataManager alloc] init];
    NSInteger framerate = [self getChosenFrameRate];
    NSInteger height = [self getChosenStreamHeight];
    NSInteger width = [self getChosenStreamWidth];
    NSInteger onscreenControls = [self.onscreenControlSelector selectedSegmentIndex];
    BOOL optimizeGames = [self.optimizeSettingsSelector selectedSegmentIndex] == 1;
    BOOL multiController = [self.multiControllerSelector selectedSegmentIndex] == 1;
    BOOL swapABXYButtons = [self.swapABXYButtonsSelector selectedSegmentIndex] == 1;
    BOOL audioOnPC = [self.audioOnPCSelector selectedSegmentIndex] == 1;
    uint32_t preferredCodec = [self getChosenCodecPreference];
    BOOL btMouseSupport = [self.btMouseSelector selectedSegmentIndex] == 1;
    BOOL useFramePacing = [self.framePacingSelector selectedSegmentIndex] == 1;
    NSInteger frameBufferDepth = [self.frameBufferSelector selectedSegmentIndex];
    BOOL absoluteTouchMode = [self.touchModeSelector selectedSegmentIndex] == 1;
    BOOL statsOverlay = [self.statsOverlaySelector selectedSegmentIndex] == 1;
    BOOL enableHdr = [self.hdrSelector selectedSegmentIndex] == 1;
    [dataMan saveSettingsWithBitrate:_bitrate
                           framerate:framerate
                              height:height
                               width:width
                         audioConfig:2 // Stereo
                    onscreenControls:onscreenControls
                       optimizeGames:optimizeGames
                     multiController:multiController
                     swapABXYButtons:swapABXYButtons
                           audioOnPC:audioOnPC
                      preferredCodec:preferredCodec
                      useFramePacing:useFramePacing
                    frameBufferDepth:frameBufferDepth
                           enableHdr:enableHdr
                      btMouseSupport:btMouseSupport
                   absoluteTouchMode:absoluteTouchMode
                        statsOverlay:statsOverlay];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}


#pragma mark - Navigation

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    [self fh_gamepadStateDidChange];
#endif
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self saveSettings];
}

#if !TARGET_OS_TV
#pragma mark - Навигация геймпадом

- (NSArray<UIView *> *)gamepadFocusableControls {
    NSMutableArray<UIView *> *controls = [NSMutableArray array];
    for (UIView *view in _orderedSettingsViews) {
        if (view.hidden || view.alpha <= 0.01) {
            continue;
        }
        if ([view isKindOfClass:[UISegmentedControl class]] ||
            [view isKindOfClass:[UISlider class]] ||
            view == self.resolutionDisplayView) {
            [controls addObject:view];
        }
    }
    return controls;
}

- (BOOL)shouldShowGamepadFocus {
    if (![FHGamepadService shared].isConnected) {
        return NO;
    }
    SWRevealViewController *reveal = self.revealViewController;
    if (reveal != nil) {
        return (reveal.frontViewPosition == FrontViewPositionRight ||
                reveal.frontViewPosition == FrontViewPositionRightMost);
    }
    return self.isViewLoaded && self.view.window != nil;
}

- (void)refreshGamepadFocusHighlight {
    NSArray<UIView *> *controls = [self gamepadFocusableControls];
    if (controls.count == 0) {
        return;
    }
    _gamepadFocusIndex = MAX(0, MIN((NSInteger)controls.count - 1, _gamepadFocusIndex));
    BOOL active = [self shouldShowGamepadFocus];
    for (NSInteger i = 0; i < (NSInteger)controls.count; i++) {
        [FHGamepadService applyFocusHighlight:(active && i == _gamepadFocusIndex)
                                       toView:controls[(NSUInteger)i]
                                 cornerRadius:8.0];
    }
}

- (void)scrollToControl:(UIView *)ctrl animated:(BOOL)animated {
    if (ctrl == nil) {
        return;
    }
    CGFloat safeTop = 0.0;
    CGFloat safeBottom = 0.0;
    if (@available(iOS 11.0, *)) {
        safeTop = self.view.safeAreaInsets.top;
        safeBottom = self.view.safeAreaInsets.bottom;
    }
    // Центрируем элемент ниже закреплённой шапки _headerView.
    CGFloat headerHeight = safeTop + 46.0;
    CGFloat visibleHeight = MAX(60.0, self.scrollView.bounds.size.height - headerHeight - safeBottom);
    CGFloat targetY = CGRectGetMidY(ctrl.frame) - headerHeight - visibleHeight * 0.5;
    CGFloat maxY = MAX(0.0, self.scrollView.contentSize.height - self.scrollView.bounds.size.height);
    targetY = MAX(0.0, MIN(maxY, targetY));
    [self.scrollView setContentOffset:CGPointMake(self.scrollView.contentOffset.x, targetY) animated:animated];
}

- (void)stepSegmentedControl:(UISegmentedControl *)seg delta:(NSInteger)delta wrap:(BOOL)wrap {
    if (!seg.enabled || seg.numberOfSegments <= 0) {
        return;
    }
    NSInteger count = (NSInteger)seg.numberOfSegments;
    NSInteger current = seg.selectedSegmentIndex;
    if (current < 0 || current >= count) {
        current = 0;
    }

    NSInteger candidate = current;
    for (NSInteger step = 0; step < count; step++) {
        candidate += delta;
        if (wrap) {
            candidate = (candidate % count + count) % count;
        } else if (candidate < 0 || candidate >= count) {
            return;
        }
        if ([seg isEnabledForSegmentAtIndex:(NSUInteger)candidate]) {
            if (candidate != seg.selectedSegmentIndex) {
                seg.selectedSegmentIndex = candidate;
                [seg sendActionsForControlEvents:UIControlEventValueChanged];
            }
            return;
        }
    }
}

- (void)stepControl:(UIView *)ctrl delta:(NSInteger)delta wrap:(BOOL)wrap {
    if ([ctrl isKindOfClass:[UISegmentedControl class]]) {
        [self stepSegmentedControl:(UISegmentedControl *)ctrl delta:delta wrap:wrap];
    } else if (ctrl == self.bitrateSlider && self.bitrateSlider.enabled) {
        NSInteger minVal = (NSInteger)llroundf(self.bitrateSlider.minimumValue);
        NSInteger maxVal = (NSInteger)llroundf(self.bitrateSlider.maximumValue);
        NSInteger curVal = (NSInteger)llroundf(self.bitrateSlider.value);
        NSInteger nextVal = MAX(minVal, MIN(maxVal, curVal + delta));
        if (nextVal != curVal) {
            self.bitrateSlider.value = (float)nextVal;
            [self.bitrateSlider sendActionsForControlEvents:UIControlEventValueChanged];
        }
    }
}

- (void)fh_gamepadStateDidChange {
    [self refreshGamepadFocusHighlight];
    [self.view setNeedsLayout];
}

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    NSArray<UIView *> *controls = [self gamepadFocusableControls];
    if (controls.count == 0) {
        return NO;
    }
    _gamepadFocusIndex = MAX(0, MIN((NSInteger)controls.count - 1, _gamepadFocusIndex));

    if (direction == FHGamepadDirectionUp || direction == FHGamepadDirectionDown) {
        NSInteger next = (direction == FHGamepadDirectionUp)
            ? MAX(0, _gamepadFocusIndex - 1)
            : MIN((NSInteger)controls.count - 1, _gamepadFocusIndex + 1);
        _gamepadFocusIndex = next;
        [self refreshGamepadFocusHighlight];
        [self scrollToControl:controls[(NSUInteger)next] animated:YES];
        return YES;
    }

    UIView *focused = controls[(NSUInteger)_gamepadFocusIndex];
    NSInteger delta = (direction == FHGamepadDirectionLeft) ? -1 : 1;
    [self stepControl:focused delta:delta wrap:NO];
    return YES;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionBack || action == FHGamepadActionMenu) {
        [self closeSettingsTapped];
        return YES;
    }

    NSArray<UIView *> *controls = [self gamepadFocusableControls];
    if (controls.count == 0) {
        return NO;
    }
    _gamepadFocusIndex = MAX(0, MIN((NSInteger)controls.count - 1, _gamepadFocusIndex));
    UIView *focused = controls[(NSUInteger)_gamepadFocusIndex];

    if (action == FHGamepadActionPrevTab) {
        [self stepControl:focused delta:-1 wrap:NO];
        return YES;
    }
    if (action == FHGamepadActionNextTab) {
        [self stepControl:focused delta:1 wrap:NO];
        return YES;
    }
    if (action == FHGamepadActionConfirm) {
        if ([focused isKindOfClass:[UISegmentedControl class]]) {
            [self stepSegmentedControl:(UISegmentedControl *)focused delta:1 wrap:YES];
            return YES;
        }
        if (focused == self.resolutionDisplayView) {
            [self resolutionDisplayViewTapped:nil];
            return YES;
        }
        return YES;
    }
    return NO;
}
#endif

@end
