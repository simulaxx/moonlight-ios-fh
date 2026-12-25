//
//  FHGamepadGlyphView.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHGamepadGlyphView.h"
#import <objc/runtime.h>
#import <math.h>

static const CGFloat kFHDefaultGlyphPointSize = 16.0;
static const void *kFHButtonGlyphViewKey = &kFHButtonGlyphViewKey;
static const void *kFHButtonAppliedTrailingDeltaKey = &kFHButtonAppliedTrailingDeltaKey;

@interface FHGamepadGlyphView ()
@property (nonatomic, strong, readwrite) UIImageView *imageView;
@property (nonatomic, copy, nullable) void (^onStateUpdate)(void);
@end

@interface FHGamepadBarButtonControl : UIControl
@property (nonatomic, strong) UIStackView *stackView;
@property (nonatomic, strong, nullable) UIImageView *iconView;
@property (nonatomic, strong, nullable) UILabel *titleLabel;
@property (nonatomic, strong) FHGamepadGlyphView *glyphView;
@property (nonatomic) BOOL collapseWhenDisconnected;
@property (nonatomic, weak, nullable) UIBarButtonItem *barButtonItem;
@end

@implementation FHGamepadBarButtonControl

- (instancetype)initWithTitle:(nullable NSString *)title
                  systemImage:(nullable NSString *)systemImage
                gamepadAction:(FHGamepadAction)action
     collapseWhenDisconnected:(BOOL)collapseWhenDisconnected {
    if ((self = [super initWithFrame:CGRectZero])) {
        _collapseWhenDisconnected = collapseWhenDisconnected;

        _stackView = [[UIStackView alloc] init];
        _stackView.axis = UILayoutConstraintAxisHorizontal;
        _stackView.alignment = UIStackViewAlignmentCenter;
        _stackView.spacing = 4.0;
        _stackView.userInteractionEnabled = NO;
        _stackView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_stackView];

        [NSLayoutConstraint activateConstraints:@[
            [_stackView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_stackView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_stackView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_stackView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];

        if (systemImage.length > 0) {
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:17.0
                                                                                              weight:UIImageSymbolWeightRegular];
            UIImage *img = [UIImage systemImageNamed:systemImage withConfiguration:cfg];
            _iconView = [[UIImageView alloc] initWithImage:img];
            _iconView.contentMode = UIViewContentModeScaleAspectFit;
            _iconView.tintColor = self.tintColor;
            [_stackView addArrangedSubview:_iconView];
        }

        if (title.length > 0) {
            _titleLabel = [[UILabel alloc] init];
            _titleLabel.text = title;
            _titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightRegular];
            _titleLabel.textColor = self.tintColor;
            [_stackView addArrangedSubview:_titleLabel];
        }

        _glyphView = [[FHGamepadGlyphView alloc] initWithAction:action pointSize:15.0];
        _glyphView.userInteractionEnabled = NO;
        [_stackView addArrangedSubview:_glyphView];

        __weak typeof(self) weakSelf = self;
        _glyphView.onStateUpdate = ^{
            [weakSelf refreshLayout];
        };

        [self refreshLayout];
    }
    return self;
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    self.iconView.tintColor = self.tintColor;
    self.titleLabel.textColor = self.tintColor;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.45 : (self.enabled ? 1.0 : 0.4);
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.4;
    self.userInteractionEnabled = enabled;
}

- (void)refreshLayout {
    BOOL connected = [FHGamepadService shared].isConnected;
    if (self.collapseWhenDisconnected) {
        self.hidden = !connected;
        if (@available(iOS 16.0, *)) {
            self.barButtonItem.hidden = !connected;
        }
    }
    [self invalidateIntrinsicContentSize];
    [self sizeToFit];
    [self.superview setNeedsLayout];
}

- (CGSize)intrinsicContentSize {
    if (self.collapseWhenDisconnected && ![FHGamepadService shared].isConnected) {
        return CGSizeZero;
    }
    CGSize fit = [self.stackView systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    CGFloat minWidth = self.collapseWhenDisconnected ? 24.0 : 28.0;
    return CGSizeMake(MAX(minWidth, ceil(fit.width)), MAX(32.0, ceil(fit.height)));
}

- (CGSize)sizeThatFits:(CGSize)size {
    return [self intrinsicContentSize];
}

@end

@implementation FHGamepadGlyphView

- (instancetype)initWithAction:(FHGamepadAction)action {
    return [self initWithAction:action pointSize:kFHDefaultGlyphPointSize];
}

- (instancetype)initWithAction:(FHGamepadAction)action pointSize:(CGFloat)pointSize {
    if ((self = [super initWithFrame:CGRectZero])) {
        _action = action;
        _pointSize = pointSize > 0.0 ? pointSize : kFHDefaultGlyphPointSize;
        self.userInteractionEnabled = NO;

        _imageView = [[UIImageView alloc] init];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_imageView];

        [NSLayoutConstraint activateConstraints:@[
            [_imageView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_imageView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_imageView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_imageView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];

        [self setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
        [self setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleGamepadStateChanged:)
                                                     name:FHGamepadServiceStateDidChangeNotification
                                                   object:nil];
        [self updateAppearance];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setAction:(FHGamepadAction)action {
    if (_action != action) {
        _action = action;
        [self updateAppearance];
    }
}

- (void)setPointSize:(CGFloat)pointSize {
    CGFloat valid = pointSize > 0.0 ? pointSize : kFHDefaultGlyphPointSize;
    if (fabs(_pointSize - valid) > 0.1) {
        _pointSize = valid;
        [self updateAppearance];
    }
}

- (void)handleGamepadStateChanged:(NSNotification *)note {
    [self updateAppearance];
}

- (void)updateAppearance {
    FHGamepadService *service = [FHGamepadService shared];
    BOOL connected = service.isConnected;
    self.hidden = !connected;

    if (connected) {
        self.imageView.image = [FHGamepadService imageForAction:self.action pointSize:self.pointSize];
        self.imageView.tintColor = [service tintColorForAction:self.action];
    } else {
        self.imageView.image = nil;
    }

    [self invalidateIntrinsicContentSize];
    [self.superview setNeedsLayout];

    if (self.onStateUpdate != nil) {
        self.onStateUpdate();
    }
}

- (CGSize)intrinsicContentSize {
    if (self.hidden) {
        return CGSizeZero;
    }
    CGSize imgSize = self.imageView.image.size;
    CGFloat minSide = ceil(self.pointSize + 2.0);
    return CGSizeMake(MAX(minSide, ceil(imgSize.width)), MAX(minSide, ceil(imgSize.height)));
}

#pragma mark - Вспомогательные конструкторы

+ (UIBarButtonItem *)barButtonItemWithSystemItem:(UIBarButtonSystemItem)systemItem
                                   gamepadAction:(FHGamepadAction)gamepadAction
                                          target:(nullable id)target
                                        selector:(nullable SEL)sel {
    NSString *title = nil;
    NSString *systemImage = nil;

    switch (systemItem) {
        case UIBarButtonSystemItemRefresh:
            systemImage = @"arrow.clockwise";
            break;
        case UIBarButtonSystemItemAdd:
            systemImage = @"plus";
            break;
        case UIBarButtonSystemItemTrash:
            systemImage = @"trash";
            break;
        case UIBarButtonSystemItemSearch:
            systemImage = @"magnifyingglass";
            break;
        case UIBarButtonSystemItemAction:
            systemImage = @"square.and.arrow.up";
            break;
        case UIBarButtonSystemItemCompose:
            systemImage = @"square.and.pencil";
            break;
        case UIBarButtonSystemItemStop:
            systemImage = @"xmark";
            break;
        case UIBarButtonSystemItemClose:
            systemImage = @"xmark.circle";
            break;
        case UIBarButtonSystemItemDone:
            title = @"Готово";
            break;
        case UIBarButtonSystemItemCancel:
            title = @"Отмена";
            break;
        case UIBarButtonSystemItemSave:
            title = @"Сохранить";
            break;
        case UIBarButtonSystemItemEdit:
            title = @"Править";
            break;
        default:
            systemImage = @"ellipsis.circle";
            break;
    }

    return [self barButtonItemWithTitle:title
                            systemImage:systemImage
                          gamepadAction:gamepadAction
                                 target:target
                               selector:sel];
}

+ (UIBarButtonItem *)barButtonItemWithTitle:(nullable NSString *)title
                                systemImage:(nullable NSString *)systemImage
                              gamepadAction:(FHGamepadAction)gamepadAction
                                     target:(nullable id)target
                                   selector:(nullable SEL)sel {
    FHGamepadBarButtonControl *control = [[FHGamepadBarButtonControl alloc] initWithTitle:title
                                                                              systemImage:systemImage
                                                                            gamepadAction:gamepadAction
                                                                 collapseWhenDisconnected:NO];
    if (target != nil && sel != NULL) {
        [control addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    }
    return [[UIBarButtonItem alloc] initWithCustomView:control];
}

+ (nullable UIBarButtonItem *)backGlyphBarButtonItemWithTarget:(nullable id)target
                                                      selector:(nullable SEL)sel {
    if (target == nil && sel == NULL && ![FHGamepadService shared].isConnected) {
        return nil;
    }
    FHGamepadBarButtonControl *control = [[FHGamepadBarButtonControl alloc] initWithTitle:nil
                                                                              systemImage:nil
                                                                            gamepadAction:FHGamepadActionBack
                                                                 collapseWhenDisconnected:YES];
    if (target != nil && sel != NULL) {
        [control addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    } else {
        control.userInteractionEnabled = NO;
    }
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithCustomView:control];
    control.barButtonItem = item;
    if (@available(iOS 16.0, *)) {
        item.hidden = ![FHGamepadService shared].isConnected;
    }
    return item;
}

+ (void)configureBackGlyphForViewController:(UIViewController *)vc {
    if (!vc || !vc.navigationController || vc.navigationController.viewControllers.firstObject == vc) {
        return;
    }
    if ([FHGamepadService shared].isConnected) {
        vc.navigationItem.leftItemsSupplementBackButton = YES;
        if (!vc.navigationItem.leftBarButtonItem) {
            vc.navigationItem.leftBarButtonItem = [self backGlyphBarButtonItemWithTarget:nil selector:nil];
        }
    } else if (vc.navigationItem.leftItemsSupplementBackButton) {
        vc.navigationItem.leftBarButtonItem = nil;
    }
}

+ (void)updateTrailingInsetForButton:(UIButton *)button glyph:(FHGamepadGlyphView *)glyph {
    if (button == nil || glyph == nil) return;
    CGFloat prevDelta = [objc_getAssociatedObject(button, kFHButtonAppliedTrailingDeltaKey) doubleValue];
    CGFloat desiredDelta = [FHGamepadService shared].isConnected ? (glyph.pointSize + 12.0) : 0.0;
    if (fabs(prevDelta - desiredDelta) < 0.1) return;

    CGFloat diff = desiredDelta - prevDelta;
    if (button.configuration != nil) {
        UIButtonConfiguration *cfg = [button.configuration copy];
        NSDirectionalEdgeInsets insets = cfg.contentInsets;
        insets.trailing = MAX(0.0, insets.trailing + diff);
        cfg.contentInsets = insets;
        button.configuration = cfg;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        UIEdgeInsets insets = button.contentEdgeInsets;
        insets.right = MAX(0.0, insets.right + diff);
        button.contentEdgeInsets = insets;
#pragma clang diagnostic pop
    }
    objc_setAssociatedObject(button, kFHButtonAppliedTrailingDeltaKey, @(desiredDelta), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)attachGlyph:(FHGamepadAction)action toButton:(UIButton *)button {
    if (button == nil) return;

    FHGamepadGlyphView *existing = objc_getAssociatedObject(button, kFHButtonGlyphViewKey);
    if (existing != nil) {
        existing.action = action;
        [self updateTrailingInsetForButton:button glyph:existing];
        return;
    }

    FHGamepadGlyphView *glyph = [[FHGamepadGlyphView alloc] initWithAction:action pointSize:16.0];
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    glyph.userInteractionEnabled = NO;
    [button addSubview:glyph];

    [NSLayoutConstraint activateConstraints:@[
        [glyph.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-10.0],
        [glyph.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
    ]];

    objc_setAssociatedObject(button, kFHButtonGlyphViewKey, glyph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak typeof(button) weakButton = button;
    __weak typeof(glyph) weakGlyph = glyph;
    glyph.onStateUpdate = ^{
        [FHGamepadGlyphView updateTrailingInsetForButton:weakButton glyph:weakGlyph];
    };
    [self updateTrailingInsetForButton:button glyph:glyph];
}

+ (UIView *)segmentedHeaderWithControl:(UISegmentedControl *)segmented {
    FHGamepadGlyphView *prevGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionPrevTab pointSize:15.0];
    FHGamepadGlyphView *nextGlyph = [[FHGamepadGlyphView alloc] initWithAction:FHGamepadActionNextTab pointSize:15.0];

    [segmented setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [segmented setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[prevGlyph, segmented, nextGlyph]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.distribution = UIStackViewDistributionFill;
    stack.spacing = 6.0;
    return stack;
}

@end
