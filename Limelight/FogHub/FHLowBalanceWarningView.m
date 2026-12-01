//
//  FHLowBalanceWarningView.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHLowBalanceWarningView.h"
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static const CGFloat kFHBaseDesignWidth = 550.0;
static const CGFloat kFHBaseScalePhone = 0.58;
static const CGFloat kFHBaseScalePad = 0.66;

static const NSTimeInterval kFHDefaultHoldDuration = 5.21;
static const NSTimeInterval kFHEntranceTotalDuration = 0.94;
static const NSTimeInterval kFHCounterStartOffset = 0.66;
static const NSTimeInterval kFHCounterDuration = 0.28;
static const NSTimeInterval kFHReduceMotionDuration = 0.20;

static NSString * const kFHClipBoundsAnimKey = @"fh.clip.bounds.size";
static NSString * const kFHIconOpacityAnimKey = @"fh.icon.opacity";
static NSString * const kFHTitleGroupAnimKey = @"fh.title.group";
static NSString * const kFHSubGroupAnimKey = @"fh.sub.group";

typedef struct {
    CGFloat scale;
    CGFloat cardW;
    CGFloat cardH;
    CGFloat barW;
    CGFloat sliverW;
    CGFloat iconSize;
    CGFloat padV;
    CGFloat padH;
    CGFloat gap;
    CGFloat slideDx;
    CGFloat hideDx;
    CGFloat titleFontSize;
    CGFloat subFontSize;
} FHLowBalanceMetrics;

@class FHLowBalanceWarningView;

@interface FHLowBalanceWarningView (FHDisplayLink)
- (void)handleDisplayLink:(CADisplayLink *)link;
@end

@interface _FHLowBalanceDisplayLinkProxy : NSObject
@property (nonatomic, weak) FHLowBalanceWarningView *owner;
- (instancetype)initWithOwner:(FHLowBalanceWarningView *)owner;
- (void)handleDisplayLink:(CADisplayLink *)link;
@end

@implementation _FHLowBalanceDisplayLinkProxy

- (instancetype)initWithOwner:(FHLowBalanceWarningView *)owner {
    if ((self = [super init])) {
        _owner = owner;
    }
    return self;
}

- (void)handleDisplayLink:(CADisplayLink *)link {
    FHLowBalanceWarningView *owner = self.owner;
    if (!owner) {
        [link invalidate];
        return;
    }
    [owner handleDisplayLink:link];
}

@end

@interface FHLowBalanceWarningView ()
@property (nonatomic, strong) UIView *clipView;
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIView *iconBlockView;
@property (nonatomic, strong) UIImageView *iconImageView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;

@property (nonatomic, strong, nullable) NSTimer *hideTimer;
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic) NSUInteger animationToken;
@property (nonatomic) BOOL isHiding;

@property (nonatomic) NSInteger targetMinutes;
@property (nonatomic) NSInteger displayedMinutes;
@property (nonatomic) CFTimeInterval counterStartTime;

@property (nonatomic) CGFloat renderedIconSize;
@property (nonatomic) CGFloat appliedTitleFontSize;
@property (nonatomic) CGFloat appliedSubFontSize;
@end

@implementation FHLowBalanceWarningView

#pragma mark - Metrics & Helpers

+ (UIFont *)titleFontForSize:(CGFloat)fontSize {
    return [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
}

+ (UIFont *)subtitleFontForSize:(CGFloat)fontSize {
    return [UIFont monospacedDigitSystemFontOfSize:fontSize weight:UIFontWeightRegular];
}

+ (FHLowBalanceMetrics)metricsForMaxWidth:(CGFloat)maxWidth {
    CGFloat baseScale = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) ? kFHBaseScalePad : kFHBaseScalePhone;
    CGFloat scale = baseScale;
    if (maxWidth > 0.0 && (kFHBaseDesignWidth * baseScale) > maxWidth) {
        scale = MIN(baseScale, maxWidth / kFHBaseDesignWidth);
    }

    FHLowBalanceMetrics m;
    m.scale = scale;
    m.cardW = round(kFHBaseDesignWidth * scale);
    m.barW = round(72.0 * scale);
    m.sliverW = MAX(3.0, round(6.0 * scale));
    m.iconSize = round(30.0 * scale);
    m.padV = round(18.0 * scale);
    m.padH = round(22.0 * scale);
    m.gap = round(5.0 * scale);
    m.slideDx = round(18.0 * scale);
    m.hideDx = round(12.0 * scale);
    m.titleFontSize = MAX(13.0, round(26.0 * scale * 2.0) / 2.0);
    m.subFontSize = MAX(11.0, round(19.0 * scale * 2.0) / 2.0);

    UIFont *titleFont = [self titleFontForSize:m.titleFontSize];
    UIFont *subFont = [self subtitleFontForSize:m.subFontSize];
    m.cardH = m.padV * 2.0 + ceil(titleFont.lineHeight) + m.gap + ceil(subFont.lineHeight) + 2.0;
    return m;
}

+ (CAMediaTimingFunction *)power2OutTimingFunction {
    return [CAMediaTimingFunction functionWithControlPoints:0.215f :0.61f :0.355f :1.0f];
}

+ (CAMediaTimingFunction *)power2InTimingFunction {
    return [CAMediaTimingFunction functionWithControlPoints:0.55f :0.085f :0.68f :0.53f];
}

+ (UIImage *)walletIconImageForSize:(CGFloat)iconSize {
    if (iconSize <= 0.0) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(iconSize, iconSize) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull rendererContext) {
        CGContextRef ctx = rendererContext.CGContext;
        CGFloat scale = iconSize / 24.0;
        CGContextScaleCTM(ctx, scale, scale);

        UIColor *inkColor = [UIColor colorWithRed:20.0/255.0 green:22.0/255.0 blue:27.0/255.0 alpha:1.0];
        CGContextSetStrokeColorWithColor(ctx, inkColor.CGColor);
        CGContextSetFillColorWithColor(ctx, inkColor.CGColor);
        CGContextSetLineWidth(ctx, 2.0);
        CGContextSetLineCap(ctx, kCGLineCapSquare);
        CGContextSetLineJoin(ctx, kCGLineJoinMiter);

        CGContextStrokeRect(ctx, CGRectMake(3.0, 6.0, 18.0, 12.0));
        CGContextStrokeRect(ctx, CGRectMake(15.0, 10.0, 6.0, 4.0));
        CGContextFillRect(ctx, CGRectMake(16.5, 11.5, 1.5, 1.0));
    }];
}

#pragma mark - Lifecycle

+ (CGSize)preferredSizeForMaxWidth:(CGFloat)maxWidth {
    FHLowBalanceMetrics m = [self metricsForMaxWidth:maxWidth];
    return CGSizeMake(m.cardW, m.cardH);
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self commonInit];
    }
    return self;
}

- (nullable instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) {
        [self commonInit];
    }
    return self;
}

- (void)commonInit {
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.clipsToBounds = NO;
    self.layer.cornerRadius = 0.0;
    self.hidden = YES;

    _showing = NO;
    _isHiding = NO;
    _displayedMinutes = -1;

    _clipView = [[UIView alloc] initWithFrame:CGRectZero];
    _clipView.userInteractionEnabled = NO;
    _clipView.backgroundColor = [UIColor clearColor];
    _clipView.clipsToBounds = YES;
    _clipView.layer.cornerRadius = 0.0;
    _clipView.layer.anchorPoint = CGPointMake(0.0, 0.0);
    _clipView.layer.position = CGPointMake(0.0, 0.0);
    [self addSubview:_clipView];

    _cardView = [[UIView alloc] initWithFrame:CGRectZero];
    _cardView.userInteractionEnabled = NO;
    _cardView.autoresizingMask = UIViewAutoresizingNone;
    _cardView.clipsToBounds = YES;
    _cardView.backgroundColor = [UIColor colorWithRed:20.0/255.0 green:22.0/255.0 blue:27.0/255.0 alpha:0.94];
    _cardView.layer.cornerRadius = 0.0;
    _cardView.layer.borderWidth = 1.0;
    _cardView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    [_clipView addSubview:_cardView];

    _iconBlockView = [[UIView alloc] initWithFrame:CGRectZero];
    _iconBlockView.userInteractionEnabled = NO;
    _iconBlockView.backgroundColor = [UIColor colorWithRed:229.0/255.0 green:148.0/255.0 blue:0.0 alpha:1.0];
    _iconBlockView.layer.cornerRadius = 0.0;
    [_cardView addSubview:_iconBlockView];

    _iconImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconImageView.userInteractionEnabled = NO;
    _iconImageView.contentMode = UIViewContentModeScaleToFill;
    _iconImageView.layer.cornerRadius = 0.0;
    _iconImageView.layer.opacity = 0.0f;
    [_iconBlockView addSubview:_iconImageView];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.userInteractionEnabled = NO;
    _titleLabel.numberOfLines = 1;
    _titleLabel.adjustsFontSizeToFitWidth = YES;
    _titleLabel.minimumScaleFactor = 0.8;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.layer.cornerRadius = 0.0;
    _titleLabel.layer.opacity = 0.0f;
    [_cardView addSubview:_titleLabel];

    _subLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _subLabel.userInteractionEnabled = NO;
    _subLabel.numberOfLines = 1;
    _subLabel.adjustsFontSizeToFitWidth = YES;
    _subLabel.minimumScaleFactor = 0.8;
    _subLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _subLabel.textColor = [UIColor colorWithRed:184.0/255.0 green:191.0/255.0 blue:201.0/255.0 alpha:1.0];
    _subLabel.layer.cornerRadius = 0.0;
    _subLabel.layer.opacity = 0.0f;
    [_cardView addSubview:_subLabel];

    [self updateSubtitleWithMinutes:0];
    [self applyLayoutWithMetrics:[self currentMetrics]];
}

- (void)dealloc {
    [self cancelActiveTimersAndAnimations];
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (newSuperview == nil) {
        [self cancelActiveTimersAndAnimations];
        _showing = NO;
        _isHiding = NO;
        self.hidden = YES;
    }
}

#pragma mark - Layout

- (FHLowBalanceMetrics)currentMetrics {
    CGFloat width = CGRectGetWidth(self.bounds);
    return [[self class] metricsForMaxWidth:(width > 0.0 ? width : 0.0)];
}

- (CGSize)intrinsicContentSize {
    return [[self class] preferredSizeForMaxWidth:0.0];
}

- (CGSize)sizeThatFits:(CGSize)size {
    return [[self class] preferredSizeForMaxWidth:size.width];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self applyLayoutWithMetrics:[self currentMetrics]];
}

- (void)applyLayoutWithMetrics:(FHLowBalanceMetrics)m {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    self.clipView.layer.anchorPoint = CGPointMake(0.0, 0.0);
    self.clipView.layer.position = CGPointMake(0.0, 0.0);

    if (!_showing) {
        self.clipView.bounds = CGRectMake(0.0, 0.0, 0.0, 0.0);
    } else if (!_isHiding) {
        self.clipView.bounds = CGRectMake(0.0, 0.0, m.cardW, m.cardH);
    }

    self.cardView.frame = CGRectMake(0.0, 0.0, m.cardW, m.cardH);

    CGRect iconBlockFrame = CGRectMake(1.0, 1.0, MAX(0.0, m.barW - 1.0), MAX(0.0, m.cardH - 2.0));
    self.iconBlockView.frame = iconBlockFrame;

    if (fabs(_renderedIconSize - m.iconSize) > 0.01 || self.iconImageView.image == nil) {
        self.iconImageView.image = [[self class] walletIconImageForSize:m.iconSize];
        _renderedIconSize = m.iconSize;
    }
    self.iconImageView.frame = CGRectMake((CGRectGetWidth(iconBlockFrame) - m.iconSize) * 0.5,
                                          (CGRectGetHeight(iconBlockFrame) - m.iconSize) * 0.5,
                                          m.iconSize,
                                          m.iconSize);

    UIFont *titleFont = [[self class] titleFontForSize:m.titleFontSize];
    if (fabs(_appliedTitleFontSize - m.titleFontSize) > 0.01 || self.titleLabel.attributedText.length == 0) {
        _appliedTitleFontSize = m.titleFontSize;
        self.titleLabel.font = titleFont;
        self.titleLabel.textColor = [UIColor whiteColor];
        NSDictionary *attrs = @{
            NSFontAttributeName: titleFont,
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSKernAttributeName: @(-0.01 * m.titleFontSize)
        };
        self.titleLabel.attributedText = [[NSAttributedString alloc] initWithString:@"Баланс заканчивается" attributes:attrs];
    }

    UIFont *subFont = [[self class] subtitleFontForSize:m.subFontSize];
    if (fabs(_appliedSubFontSize - m.subFontSize) > 0.01 || self.subLabel.font == nil) {
        _appliedSubFontSize = m.subFontSize;
        self.subLabel.font = subFont;
    }

    CGFloat textX = m.barW + m.padH;
    CGFloat textW = MAX(0.0, m.cardW - textX - m.padH - 1.0);
    CGFloat titleY = 1.0 + m.padV;
    CGFloat titleH = ceil(titleFont.lineHeight);
    CGFloat subY = titleY + titleH + m.gap;
    CGFloat subH = ceil(subFont.lineHeight);

    self.titleLabel.bounds = CGRectMake(0.0, 0.0, textW, titleH);
    self.titleLabel.center = CGPointMake(textX + textW * 0.5, titleY + titleH * 0.5);

    self.subLabel.bounds = CGRectMake(0.0, 0.0, textW, subH);
    self.subLabel.center = CGPointMake(textX + textW * 0.5, subY + subH * 0.5);

    [CATransaction commit];
}

#pragma mark - Text & Counter

- (void)updateSubtitleWithMinutes:(NSInteger)displayN {
    if (_displayedMinutes == displayN && self.subLabel.text.length > 0) {
        return;
    }
    _displayedMinutes = displayN;
    self.subLabel.text = [NSString stringWithFormat:@"Осталось %ld мин. Пополните баланс", (long)displayN];
}

- (void)startDisplayLinkForTargetMinutes:(NSInteger)targetMinutes {
    _targetMinutes = targetMinutes;
    if (targetMinutes <= 0) {
        [self updateSubtitleWithMinutes:0];
        return;
    }

    _counterStartTime = CACurrentMediaTime() + kFHCounterStartOffset;
    _FHLowBalanceDisplayLinkProxy *proxy = [[_FHLowBalanceDisplayLinkProxy alloc] initWithOwner:self];
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleDisplayLink:)];
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    _displayLink = link;
}

- (void)handleDisplayLink:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    if (now < _counterStartTime) {
        return;
    }
    CFTimeInterval elapsed = now - _counterStartTime;
    if (elapsed >= kFHCounterDuration) {
        [self updateSubtitleWithMinutes:_targetMinutes];
        [_displayLink invalidate];
        _displayLink = nil;
        return;
    }
    double progress = elapsed / kFHCounterDuration;
    NSInteger stepValue = (NSInteger)floor(progress * (double)_targetMinutes);
    stepValue = MAX(0, MIN(_targetMinutes, stepValue));
    [self updateSubtitleWithMinutes:stepValue];
}

#pragma mark - Timers & Cleanup

- (void)removeLayerAnimations {
    [self.layer removeAllAnimations];
    [_clipView.layer removeAllAnimations];
    [_iconImageView.layer removeAllAnimations];
    [_titleLabel.layer removeAllAnimations];
    [_subLabel.layer removeAllAnimations];
}

- (void)cancelActiveTimersAndAnimations {
    ++_animationToken;
    [_hideTimer invalidate];
    _hideTimer = nil;
    [_displayLink invalidate];
    _displayLink = nil;
    [self removeLayerAnimations];
}

- (void)scheduleHideTimerWithDelay:(NSTimeInterval)delay token:(NSUInteger)token {
    [_hideTimer invalidate];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer * _Nonnull t) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.animationToken != token) {
            return;
        }
        [strongSelf hideAnimated];
    }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    _hideTimer = timer;
}

- (void)finishHideTransition {
    [self removeLayerAnimations];
    self.hidden = YES;
    self.alpha = 1.0;
    _showing = NO;
    _isHiding = NO;
    self.clipView.bounds = CGRectMake(0.0, 0.0, 0.0, 0.0);
    self.iconImageView.layer.opacity = 0.0f;
    self.titleLabel.layer.opacity = 0.0f;
    self.titleLabel.layer.transform = CATransform3DIdentity;
    self.subLabel.layer.opacity = 0.0f;
    self.subLabel.layer.transform = CATransform3DIdentity;
}

#pragma mark - Public API

- (void)showWithRemainingMinutes:(NSInteger)minutes {
    [self showWithRemainingMinutes:minutes holdDuration:kFHDefaultHoldDuration];
}

- (void)showWithRemainingMinutes:(NSInteger)minutes holdDuration:(NSTimeInterval)holdDuration {
    [self cancelActiveTimersAndAnimations];
    NSUInteger token = _animationToken;

    NSInteger targetMinutes = MAX(0, minutes);
    NSTimeInterval effectiveHold = (holdDuration > 0.0) ? holdDuration : kFHDefaultHoldDuration;

    _showing = YES;
    _isHiding = NO;
    self.hidden = NO;

    FHLowBalanceMetrics m = [self currentMetrics];
    [self applyLayoutWithMetrics:m];

    if (UIAccessibilityIsReduceMotionEnabled()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.clipView.bounds = CGRectMake(0.0, 0.0, m.cardW, m.cardH);
        self.iconImageView.layer.opacity = 1.0f;
        self.titleLabel.layer.opacity = 1.0f;
        self.titleLabel.layer.transform = CATransform3DIdentity;
        self.subLabel.layer.opacity = 1.0f;
        self.subLabel.layer.transform = CATransform3DIdentity;
        [self updateSubtitleWithMinutes:targetMinutes];
        self.alpha = 0.0;
        [CATransaction commit];

        [UIView animateWithDuration:kFHReduceMotionDuration
                              delay:0.0
                            options:(UIViewAnimationOptionBeginFromCurrentState |
                                     UIViewAnimationOptionAllowUserInteraction |
                                     UIViewAnimationOptionCurveEaseOut)
                         animations:^{
            self.alpha = 1.0;
        } completion:nil];

        [self scheduleHideTimerWithDelay:(kFHReduceMotionDuration + effectiveHold) token:token];
        return;
    }

    self.alpha = 1.0;
    [self updateSubtitleWithMinutes:0];

    CFTimeInterval t0 = [self.clipView.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    CAMediaTimingFunction *easeOut = [[self class] power2OutTimingFunction];
    CAMediaTimingFunction *linear = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    // Итоговые model-значения, чтобы после завершения анимаций не было отката
    self.clipView.bounds = CGRectMake(0.0, 0.0, m.cardW, m.cardH);
    self.iconImageView.layer.opacity = 1.0f;
    self.titleLabel.layer.opacity = 1.0f;
    self.titleLabel.layer.transform = CATransform3DIdentity;
    self.subLabel.layer.opacity = 1.0f;
    self.subLabel.layer.transform = CATransform3DIdentity;

    // 1-3. Полоса вырастает вниз (0..0.16), расширяется в блок иконки (0.16..0.34), раскрывается в карточку (0.34..0.62)
    CAKeyframeAnimation *clipAnim = [CAKeyframeAnimation animationWithKeyPath:@"bounds.size"];
    clipAnim.values = @[
        [NSValue valueWithCGSize:CGSizeMake(m.sliverW, 0.0)],
        [NSValue valueWithCGSize:CGSizeMake(m.sliverW, m.cardH)],
        [NSValue valueWithCGSize:CGSizeMake(m.barW, m.cardH)],
        [NSValue valueWithCGSize:CGSizeMake(m.cardW, m.cardH)]
    ];
    clipAnim.keyTimes = @[
        @(0.0),
        @(0.16 / 0.62),
        @(0.34 / 0.62),
        @(1.0)
    ];
    clipAnim.timingFunctions = @[easeOut, easeOut, easeOut];
    clipAnim.beginTime = t0;
    clipAnim.duration = 0.62;
    clipAnim.fillMode = kCAFillModeBoth;
    clipAnim.removedOnCompletion = YES;
    [self.clipView.layer addAnimation:clipAnim forKey:kFHClipBoundsAnimKey];

    // 2б. Иконка кошелька проявляет opacity 0 -> 1 на 0.24..0.38
    CABasicAnimation *iconFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    iconFade.fromValue = @(0.0);
    iconFade.toValue = @(1.0);
    iconFade.beginTime = t0 + 0.24;
    iconFade.duration = 0.14;
    iconFade.timingFunction = linear;
    iconFade.fillMode = kCAFillModeBackwards;
    iconFade.removedOnCompletion = YES;
    [self.iconImageView.layer addAnimation:iconFade forKey:kFHIconOpacityAnimKey];

    // 4. Заголовок въезжает справа налево на 0.54..0.76
    CAAnimationGroup *titleGroup = [self slideFadeGroupFromX:m.slideDx
                                                         toX:0.0
                                                 fromOpacity:0.0
                                                   toOpacity:1.0
                                                   beginTime:(t0 + 0.54)
                                                    duration:0.22
                                              timingFunction:easeOut
                                         removedOnCompletion:YES];
    [self.titleLabel.layer addAnimation:titleGroup forKey:kFHTitleGroupAnimKey];

    // 5. Подзаголовок въезжает справа налево на 0.66..0.88
    CAAnimationGroup *subGroup = [self slideFadeGroupFromX:m.slideDx
                                                       toX:0.0
                                               fromOpacity:0.0
                                                 toOpacity:1.0
                                                 beginTime:(t0 + 0.66)
                                                  duration:0.22
                                            timingFunction:easeOut
                                       removedOnCompletion:YES];
    [self.subLabel.layer addAnimation:subGroup forKey:kFHSubGroupAnimKey];

    [CATransaction commit];

    // 6. Дощёлкивание цифры минут на 0.66..0.94
    [self startDisplayLinkForTargetMinutes:targetMinutes];
    [self scheduleHideTimerWithDelay:(kFHEntranceTotalDuration + effectiveHold) token:token];
}

- (void)hideAnimated {
    if (!_showing || _isHiding) {
        return;
    }

    CALayer *selfPres = self.layer.presentationLayer;
    CGFloat startSelfAlpha = (selfPres != nil) ? selfPres.opacity : self.alpha;

    CALayer *clipPres = self.clipView.layer.presentationLayer;
    CALayer *iconPres = self.iconImageView.layer.presentationLayer;
    CALayer *titlePres = self.titleLabel.layer.presentationLayer;
    CALayer *subPres = self.subLabel.layer.presentationLayer;

    FHLowBalanceMetrics m = [self currentMetrics];

    CGSize startClipSize;
    if (clipPres != nil) {
        startClipSize = CGSizeMake(MIN(m.cardW, MAX(m.sliverW, clipPres.bounds.size.width)),
                                   MIN(m.cardH, MAX(0.0, clipPres.bounds.size.height)));
    } else if (CGRectGetWidth(self.clipView.bounds) > 0.0 && CGRectGetHeight(self.clipView.bounds) > 0.0) {
        startClipSize = CGSizeMake(MIN(m.cardW, MAX(m.sliverW, CGRectGetWidth(self.clipView.bounds))),
                                   MIN(m.cardH, MAX(0.0, CGRectGetHeight(self.clipView.bounds))));
    } else {
        startClipSize = CGSizeMake(m.cardW, m.cardH);
    }
    CGFloat startIconOpacity = (iconPres != nil) ? iconPres.opacity : self.iconImageView.layer.opacity;
    CGFloat startTitleOpacity = (titlePres != nil) ? titlePres.opacity : self.titleLabel.layer.opacity;
    CGFloat startTitleTx = (titlePres != nil) ? titlePres.transform.m41 : self.titleLabel.layer.transform.m41;
    CGFloat startSubOpacity = (subPres != nil) ? subPres.opacity : self.subLabel.layer.opacity;
    CGFloat startSubTx = (subPres != nil) ? subPres.transform.m41 : self.subLabel.layer.transform.m41;

    [self cancelActiveTimersAndAnimations];
    NSUInteger token = _animationToken;
    _isHiding = YES;

    if (UIAccessibilityIsReduceMotionEnabled()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.alpha = startSelfAlpha;
        [CATransaction commit];

        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:kFHReduceMotionDuration
                              delay:0.0
                            options:(UIViewAnimationOptionBeginFromCurrentState |
                                     UIViewAnimationOptionAllowUserInteraction |
                                     UIViewAnimationOptionCurveEaseIn)
                         animations:^{
            self.alpha = 0.0;
        } completion:^(BOOL finished) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.animationToken != token) {
                return;
            }
            [strongSelf finishHideTransition];
        }];
        return;
    }

    CFTimeInterval t0 = [self.clipView.layer convertTime:CACurrentMediaTime() fromLayer:nil];
    CAMediaTimingFunction *easeIn = [[self class] power2InTimingFunction];
    CAMediaTimingFunction *linear = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];

    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [CATransaction setCompletionBlock:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.animationToken != token) {
            return;
        }
        [strongSelf finishHideTransition];
    }];

    // Конечные model-значения закрытого состояния
    self.subLabel.layer.opacity = 0.0f;
    self.subLabel.layer.transform = CATransform3DMakeTranslation(m.hideDx, 0.0, 0.0);
    self.titleLabel.layer.opacity = 0.0f;
    self.titleLabel.layer.transform = CATransform3DMakeTranslation(m.hideDx, 0.0, 0.0);
    self.iconImageView.layer.opacity = 0.0f;
    self.clipView.bounds = CGRectMake(0.0, 0.0, m.sliverW, 0.0);

    // 1. Подзаголовок уходит вправо и гаснет (0.00..0.16)
    CAAnimationGroup *subGroup = [self slideFadeGroupFromX:startSubTx
                                                       toX:m.hideDx
                                               fromOpacity:startSubOpacity
                                                 toOpacity:0.0
                                                 beginTime:t0
                                                  duration:0.16
                                            timingFunction:easeIn
                                       removedOnCompletion:NO];
    [self.subLabel.layer addAnimation:subGroup forKey:kFHSubGroupAnimKey];

    // 2. Заголовок уходит вправо и гаснет (0.08..0.24)
    CAAnimationGroup *titleGroup = [self slideFadeGroupFromX:startTitleTx
                                                         toX:m.hideDx
                                                 fromOpacity:startTitleOpacity
                                                   toOpacity:0.0
                                                   beginTime:(t0 + 0.08)
                                                    duration:0.16
                                              timingFunction:easeIn
                                         removedOnCompletion:NO];
    [self.titleLabel.layer addAnimation:titleGroup forKey:kFHTitleGroupAnimKey];

    // 4. Иконка гаснет (0.33..0.43)
    CABasicAnimation *iconFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    iconFade.fromValue = @(startIconOpacity);
    iconFade.toValue = @(0.0);
    iconFade.beginTime = t0 + 0.33;
    iconFade.duration = 0.10;
    iconFade.timingFunction = linear;
    iconFade.fillMode = kCAFillModeBoth;
    iconFade.removedOnCompletion = NO;
    [self.iconImageView.layer addAnimation:iconFade forKey:kFHIconOpacityAnimKey];

    // 3, 5, 6. Схлопывание карточки: cardW -> barW (0.17..0.39), barW -> sliverW (0.39..0.51), cardH -> 0 (0.51..0.65)
    CGFloat barStepW = MIN(startClipSize.width, m.barW);
    CGFloat sliverStepW = MIN(barStepW, m.sliverW);
    CAKeyframeAnimation *clipAnim = [CAKeyframeAnimation animationWithKeyPath:@"bounds.size"];
    clipAnim.values = @[
        [NSValue valueWithCGSize:startClipSize],
        [NSValue valueWithCGSize:CGSizeMake(barStepW, startClipSize.height)],
        [NSValue valueWithCGSize:CGSizeMake(sliverStepW, startClipSize.height)],
        [NSValue valueWithCGSize:CGSizeMake(sliverStepW, 0.0)]
    ];
    clipAnim.keyTimes = @[
        @(0.0),
        @(0.22 / 0.48),
        @(0.34 / 0.48),
        @(1.0)
    ];
    clipAnim.timingFunctions = @[easeIn, easeIn, easeIn];
    clipAnim.beginTime = t0 + 0.17;
    clipAnim.duration = 0.48;
    clipAnim.fillMode = kCAFillModeBoth;
    clipAnim.removedOnCompletion = NO;
    [self.clipView.layer addAnimation:clipAnim forKey:kFHClipBoundsAnimKey];

    [CATransaction commit];
}

- (void)dismissImmediately {
    [self cancelActiveTimersAndAnimations];
    [self finishHideTransition];
}

- (CAAnimationGroup *)slideFadeGroupFromX:(CGFloat)fromX
                                      toX:(CGFloat)toX
                              fromOpacity:(CGFloat)fromOpacity
                                toOpacity:(CGFloat)toOpacity
                                beginTime:(CFTimeInterval)beginTime
                                 duration:(NSTimeInterval)duration
                           timingFunction:(CAMediaTimingFunction *)timingFunction
                      removedOnCompletion:(BOOL)removedOnCompletion {
    CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    move.fromValue = @(fromX);
    move.toValue = @(toX);
    move.duration = duration;
    move.timingFunction = timingFunction;
    move.fillMode = kCAFillModeBoth;

    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(fromOpacity);
    fade.toValue = @(toOpacity);
    fade.duration = duration;
    fade.timingFunction = timingFunction;
    fade.fillMode = kCAFillModeBoth;

    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[move, fade];
    group.beginTime = beginTime;
    group.duration = duration;
    group.fillMode = kCAFillModeBoth;
    group.removedOnCompletion = removedOnCompletion;
    return group;
}

@end
