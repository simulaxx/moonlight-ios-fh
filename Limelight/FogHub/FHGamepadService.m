//
//  FHGamepadService.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHGamepadService.h"
#import "SWRevealViewController.h"
#import <objc/runtime.h>
#import <math.h>

NSString *const FHGamepadServiceStateDidChangeNotification = @"FHGamepadServiceStateDidChangeNotification";

static const void *kFHAlertActionHandlerKey = &kFHAlertActionHandlerKey;
static const void *kFHAlertFocusIndexKey = &kFHAlertFocusIndexKey;
static const void *kFHAlertHighlightedViewKey = &kFHAlertHighlightedViewKey;

static const void *kFHTableFocusedIndexPathKey = &kFHTableFocusedIndexPathKey;
static const void *kFHTableSubFocusIndexKey = &kFHTableSubFocusIndexKey;
static const void *kFHTableHighlightedViewKey = &kFHTableHighlightedViewKey;

static const void *kFHControllerStateKey = &kFHControllerStateKey;

static const void *kFHFocusActiveKey = &kFHFocusActiveKey;
static const void *kFHFocusOrigWidthKey = &kFHFocusOrigWidthKey;
static const void *kFHFocusOrigColorKey = &kFHFocusOrigColorKey;
static const void *kFHFocusOrigRadiusKey = &kFHFocusOrigRadiusKey;

static const NSTimeInterval kFHInitialRepeatDelay = 0.35;
static const NSTimeInterval kFHRepeatInterval = 0.13;
static const CGFloat kFHDpadThreshold = 0.50f;
static const CGFloat kFHLeftStickThreshold = 0.55f;
static const CGFloat kFHRightStickDeadzone = 0.20f;
static const CGFloat kFHRightStickScrollSpeed = 900.0;

@interface FHGamepadButtonState : NSObject
@property (nonatomic) BOOL a;
@property (nonatomic) BOOL b;
@property (nonatomic) BOOL x;
@property (nonatomic) BOOL y;
@property (nonatomic) BOOL lb;
@property (nonatomic) BOOL rb;
@property (nonatomic) BOOL menu;
@end

@implementation FHGamepadButtonState
@end

@interface FHWeakViewBox : NSObject
@property (nonatomic, weak, nullable) UIView *view;
@end

@implementation FHWeakViewBox
@end

@interface FHGamepadService ()
@property (nonatomic, readwrite) BOOL isConnected;
@property (nonatomic, readwrite) FHGamepadStyle style;
@property (nonatomic, strong, readwrite, nullable) GCController *activeController;

@property (nonatomic, strong) NSHashTable<GCController *> *attachedControllers;
@property (nonatomic, strong, nullable) id connectObserver;
@property (nonatomic, strong, nullable) id disconnectObserver;

@property (nonatomic) NSInteger currentDirection;
@property (nonatomic, strong, nullable) NSTimer *directionRepeatTimer;

@property (nonatomic) CGFloat rightStickY;
@property (nonatomic, strong, nullable) CADisplayLink *scrollDisplayLink;
@end

@interface FHGamepadService (FHDisplayLink)
- (void)handleScrollDisplayLink:(CADisplayLink *)link;
@end

@interface FHGamepadDisplayLinkProxy : NSObject
@property (nonatomic, weak) FHGamepadService *owner;
- (instancetype)initWithOwner:(FHGamepadService *)owner;
- (void)handleScrollDisplayLink:(CADisplayLink *)link;
@end

@implementation FHGamepadDisplayLinkProxy

- (instancetype)initWithOwner:(FHGamepadService *)owner {
    if ((self = [super init])) {
        _owner = owner;
    }
    return self;
}

- (void)handleScrollDisplayLink:(CADisplayLink *)link {
    FHGamepadService *owner = self.owner;
    if (!owner) {
        [link invalidate];
        return;
    }
    [owner handleScrollDisplayLink:link];
}

@end

#pragma mark - UIAlertAction / UIAlertController (FHGamepad)

@implementation UIAlertAction (FHGamepad)

+ (UIAlertAction *)fh_actionWithTitle:(NSString *)title
                                style:(UIAlertActionStyle)style
                              handler:(void (^)(UIAlertAction *))handler {
    UIAlertAction *action = [UIAlertAction actionWithTitle:title style:style handler:handler];
    if (handler != nil) {
        objc_setAssociatedObject(action, kFHAlertActionHandlerKey, handler, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return action;
}

@end

@implementation UIAlertController (FHGamepad)

- (UIAlertAction *)fh_addActionWithTitle:(NSString *)title
                                   style:(UIAlertActionStyle)style
                                 handler:(void (^)(UIAlertAction *))handler {
    UIAlertAction *action = [UIAlertAction fh_actionWithTitle:title style:style handler:handler];
    [self addAction:action];
    return action;
}

@end

#pragma mark - FHGamepadService

@implementation FHGamepadService

+ (instancetype)shared {
    static FHGamepadService *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[FHGamepadService alloc] init];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _attachedControllers = [NSHashTable weakObjectsHashTable];
        _currentDirection = -1;
        _style = FHGamepadStyleNone;

        __weak typeof(self) weakSelf = self;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        _connectObserver = [nc addObserverForName:GCControllerDidConnectNotification
                                           object:nil
                                            queue:[NSOperationQueue mainQueue]
                                       usingBlock:^(NSNotification *note) {
            [weakSelf handleControllerConnected:note.object];
        }];
        _disconnectObserver = [nc addObserverForName:GCControllerDidDisconnectNotification
                                              object:nil
                                               queue:[NSOperationQueue mainQueue]
                                          usingBlock:^(NSNotification *note) {
            [weakSelf handleControllerDisconnected:note.object];
        }];

        [self refreshConnectedControllersAndNotify:NO];
    }
    return self;
}

- (void)dealloc {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_connectObserver) [nc removeObserver:_connectObserver];
    if (_disconnectObserver) [nc removeObserver:_disconnectObserver];
    [self stopTimers];
}

#pragma mark - Определение типа геймпада

+ (FHGamepadStyle)styleForController:(nullable GCController *)controller {
    if (controller == nil) {
        return FHGamepadStyleNone;
    }

    GCExtendedGamepad *ext = controller.extendedGamepad;
    NSString *category = controller.productCategory.lowercaseString ?: @"";
    NSString *vendor = controller.vendorName.lowercaseString ?: @"";

    if ([ext isKindOfClass:[GCDualSenseGamepad class]] ||
        [ext isKindOfClass:[GCDualShockGamepad class]] ||
        [category containsString:@"dualsense"] ||
        [category containsString:@"dualshock"] ||
        [category containsString:@"playstation"]) {
        return FHGamepadStylePlayStation;
    }

    if ([ext isKindOfClass:[GCXboxGamepad class]] ||
        [category containsString:@"xbox"]) {
        return FHGamepadStyleXbox;
    }

    // Не используем GCProductCategorySwitchProController (iOS 16+), чтобы собираться под iOS 15.0.
    if ([category containsString:@"nintendo"] ||
        [category containsString:@"switch"] ||
        [category containsString:@"joy-con"] ||
        [vendor containsString:@"nintendo"]) {
        return FHGamepadStyleNintendo;
    }

    return FHGamepadStyleGeneric;
}

- (nullable GCController *)pickPreferredControllerExcluding:(nullable GCController *)excluded {
    if (@available(iOS 14.0, *)) {
        GCController *current = [GCController current];
        if (current != nil && current != excluded && current.extendedGamepad != nil) {
            return current;
        }
    }
    for (GCController *controller in [GCController controllers]) {
        if (controller != excluded && controller.extendedGamepad != nil) {
            return controller;
        }
    }
    for (GCController *controller in [GCController controllers]) {
        if (controller != excluded) {
            return controller;
        }
    }
    return nil;
}

- (void)handleControllerConnected:(id)object {
    GCController *connected = [object isKindOfClass:[GCController class]] ? (GCController *)object : nil;
    GCController *preferred = [self pickPreferredControllerExcluding:nil];
    if (preferred == nil) {
        preferred = connected;
    } else if (self.activeController == nil && connected != nil) {
        preferred = connected;
    }

    self.activeController = preferred;
    self.isConnected = (preferred != nil);
    self.style = [FHGamepadService styleForController:preferred];

    if (!self.streamActive) {
        [self attachHandlersToAllControllers];
        if (connected != nil) {
            [self attachHandlersToController:connected];
        }
    }

    [self postStateDidChangeNotification];
}

- (void)handleControllerDisconnected:(id)object {
    GCController *disconnected = [object isKindOfClass:[GCController class]] ? (GCController *)object : nil;
    if (disconnected != nil) {
        [self detachHandlersFromController:disconnected];
    }

    GCController *nextController = [self pickPreferredControllerExcluding:disconnected];
    if (nextController == nil || nextController == disconnected) {
        self.activeController = nil;
        self.isConnected = NO;
        self.style = FHGamepadStyleNone;
        [self stopTimers];
    } else {
        if (self.activeController == disconnected || self.activeController == nil) {
            self.activeController = nextController;
        }
        self.isConnected = YES;
        self.style = [FHGamepadService styleForController:self.activeController];
    }

    if (!self.streamActive && self.isConnected) {
        [self attachHandlersToAllControllers];
    }

    [self postStateDidChangeNotification];
}

- (void)refreshConnectedControllersAndNotify:(BOOL)shouldNotify {
    BOOL prevConnected = self.isConnected;
    FHGamepadStyle prevStyle = self.style;
    GCController *prevController = self.activeController;

    GCController *preferred = [self pickPreferredControllerExcluding:nil];
    self.activeController = preferred;
    self.isConnected = (preferred != nil);
    self.style = [FHGamepadService styleForController:preferred];

    if (!self.streamActive) {
        [self attachHandlersToAllControllers];
    }

    if (shouldNotify ||
        prevConnected != self.isConnected ||
        prevStyle != self.style ||
        prevController != self.activeController) {
        [self postStateDidChangeNotification];
    }
}

- (void)postStateDidChangeNotification {
    [[NSNotificationCenter defaultCenter] postNotificationName:FHGamepadServiceStateDidChangeNotification object:self];
    UIViewController *topVC = [self activeTopViewController];
    if ([topVC conformsToProtocol:@protocol(FHGamepadNavigable)] &&
        [topVC respondsToSelector:@selector(fh_gamepadStateDidChange)]) {
        [(id<FHGamepadNavigable>)topVC fh_gamepadStateDidChange];
    }
}

#pragma mark - Изоляция стрима и обработчики GCController

- (void)setStreamActive:(BOOL)streamActive {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.streamActive = streamActive;
        });
        return;
    }

    if (_streamActive == streamActive) {
        return;
    }
    _streamActive = streamActive;

    if (streamActive) {
        [self detachAllAttachedHandlers];
        [self stopTimers];
    } else {
        [self refreshConnectedControllersAndNotify:YES];
    }
}

- (void)stopTimers {
    if (_directionRepeatTimer) {
        [_directionRepeatTimer invalidate];
        _directionRepeatTimer = nil;
    }
    _currentDirection = -1;

    if (_scrollDisplayLink) {
        [_scrollDisplayLink invalidate];
        _scrollDisplayLink = nil;
    }
    _rightStickY = 0.0;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

- (void)detachHandlersFromController:(GCController *)controller {
    if (controller == nil) return;
    if ([self.attachedControllers containsObject:controller]) {
        controller.controllerPausedHandler = nil;
        if (controller.extendedGamepad != nil) {
            controller.extendedGamepad.valueChangedHandler = nil;
        }
        [self.attachedControllers removeObject:controller];
    }
    objc_setAssociatedObject(controller, kFHControllerStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)detachAllAttachedHandlers {
    NSArray<GCController *> *controllers = [self.attachedControllers allObjects];
    for (GCController *controller in controllers) {
        controller.controllerPausedHandler = nil;
        if (controller.extendedGamepad != nil) {
            controller.extendedGamepad.valueChangedHandler = nil;
        }
        objc_setAssociatedObject(controller, kFHControllerStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [self.attachedControllers removeAllObjects];
}

- (void)attachHandlersToAllControllers {
    if (self.streamActive) return;

    for (GCController *controller in [GCController controllers]) {
        [self attachHandlersToController:controller];
    }
}

- (void)attachHandlersToController:(GCController *)controller {
    if (controller == nil || self.streamActive) return;

    [self.attachedControllers addObject:controller];

    FHGamepadButtonState *state = objc_getAssociatedObject(controller, kFHControllerStateKey);
    if (state == nil) {
        state = [[FHGamepadButtonState alloc] init];
        objc_setAssociatedObject(controller, kFHControllerStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    __weak typeof(self) weakSelf = self;
    GCExtendedGamepad *ext = controller.extendedGamepad;

    if (ext == nil || ext.buttonMenu == nil) {
        controller.controllerPausedHandler = ^(GCController *ctrl) {
            dispatch_block_t work = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.streamActive) return;
                [strongSelf activateControllerIfNeeded:ctrl];
                [strongSelf dispatchAction:FHGamepadActionMenu];
            };
            if ([NSThread isMainThread]) {
                work();
            } else {
                dispatch_async(dispatch_get_main_queue(), work);
            }
        };
    } else {
        controller.controllerPausedHandler = nil;
    }

    if (ext != nil) {
        ext.valueChangedHandler = ^(GCExtendedGamepad *gamepad, GCControllerElement *element) {
            dispatch_block_t work = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.streamActive) return;
                [strongSelf handleGamepad:gamepad element:element];
            };
            if ([NSThread isMainThread]) {
                work();
            } else {
                dispatch_async(dispatch_get_main_queue(), work);
            }
        };
    }
}

#pragma clang diagnostic pop

- (void)activateControllerIfNeeded:(GCController *)controller {
    if (controller == nil) return;
    FHGamepadStyle newStyle = [FHGamepadService styleForController:controller];
    if (self.activeController != controller || self.style != newStyle || !self.isConnected) {
        self.activeController = controller;
        self.isConnected = YES;
        self.style = newStyle;
        [self postStateDidChangeNotification];
    }
}

- (void)handleGamepad:(GCExtendedGamepad *)gamepad element:(GCControllerElement *)element {
    GCController *controller = gamepad.controller;
    [self activateControllerIfNeeded:controller];

    FHGamepadButtonState *state = objc_getAssociatedObject(controller, kFHControllerStateKey);
    if (state == nil) {
        state = [[FHGamepadButtonState alloc] init];
        objc_setAssociatedObject(controller, kFHControllerStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    BOOL isNintendo = (self.style == FHGamepadStyleNintendo);

    BOOL aPressed = gamepad.buttonA.isPressed;
    if (aPressed && !state.a) {
        [self dispatchAction:(isNintendo ? FHGamepadActionBack : FHGamepadActionConfirm)];
    }
    state.a = aPressed;

    BOOL bPressed = gamepad.buttonB.isPressed;
    if (bPressed && !state.b) {
        [self dispatchAction:(isNintendo ? FHGamepadActionConfirm : FHGamepadActionBack)];
    }
    state.b = bPressed;

    BOOL xPressed = gamepad.buttonX.isPressed;
    if (xPressed && !state.x) {
        [self dispatchAction:FHGamepadActionSecondary];
    }
    state.x = xPressed;

    BOOL yPressed = gamepad.buttonY.isPressed;
    if (yPressed && !state.y) {
        [self dispatchAction:FHGamepadActionRefresh];
    }
    state.y = yPressed;

    BOOL lbPressed = gamepad.leftShoulder.isPressed;
    if (lbPressed && !state.lb) {
        [self dispatchAction:FHGamepadActionPrevTab];
    }
    state.lb = lbPressed;

    BOOL rbPressed = gamepad.rightShoulder.isPressed;
    if (rbPressed && !state.rb) {
        [self dispatchAction:FHGamepadActionNextTab];
    }
    state.rb = rbPressed;

    if (gamepad.buttonMenu != nil) {
        BOOL menuPressed = gamepad.buttonMenu.isPressed;
        if (menuPressed && !state.menu) {
            [self dispatchAction:FHGamepadActionMenu];
        }
        state.menu = menuPressed;
    }

    [self updateDirectionFromGamepad:gamepad];
    [self updateRightStickScrollFromGamepad:gamepad];
}

#pragma mark - Крестовина и стики

- (NSInteger)discreteDirectionFromPad:(GCControllerDirectionPad *)pad threshold:(float)threshold {
    float x = pad.xAxis.value;
    float y = pad.yAxis.value;
    if (fabsf(x) <= threshold && fabsf(y) <= threshold) {
        return -1;
    }
    if (fabsf(x) >= fabsf(y)) {
        return (x > 0.0f) ? FHGamepadDirectionRight : FHGamepadDirectionLeft;
    }
    return (y > 0.0f) ? FHGamepadDirectionUp : FHGamepadDirectionDown;
}

- (void)updateDirectionFromGamepad:(GCExtendedGamepad *)gamepad {
    NSInteger dir = [self discreteDirectionFromPad:gamepad.dpad threshold:kFHDpadThreshold];
    if (dir < 0) {
        dir = [self discreteDirectionFromPad:gamepad.leftThumbstick threshold:kFHLeftStickThreshold];
    }

    if (dir == self.currentDirection) {
        return;
    }

    if (self.directionRepeatTimer != nil) {
        [self.directionRepeatTimer invalidate];
        self.directionRepeatTimer = nil;
    }

    self.currentDirection = dir;
    if (dir < 0) {
        return;
    }

    [self dispatchDirection:(FHGamepadDirection)dir];

    NSTimer *timer = [NSTimer timerWithTimeInterval:kFHInitialRepeatDelay
                                             target:self
                                           selector:@selector(handleInitialDirectionRepeat:)
                                           userInfo:@(dir)
                                            repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    self.directionRepeatTimer = timer;
}

- (void)handleInitialDirectionRepeat:(NSTimer *)timer {
    NSInteger dir = [timer.userInfo integerValue];
    if (self.streamActive || !self.isConnected || self.currentDirection != dir) {
        return;
    }
    [self dispatchDirection:(FHGamepadDirection)dir];

    NSTimer *repeatTimer = [NSTimer timerWithTimeInterval:kFHRepeatInterval
                                                   target:self
                                                 selector:@selector(handleContinuousDirectionRepeat:)
                                                 userInfo:@(dir)
                                                  repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:repeatTimer forMode:NSRunLoopCommonModes];
    self.directionRepeatTimer = repeatTimer;
}

- (void)handleContinuousDirectionRepeat:(NSTimer *)timer {
    NSInteger dir = [timer.userInfo integerValue];
    if (self.streamActive || !self.isConnected || self.currentDirection != dir) {
        [timer invalidate];
        if (self.directionRepeatTimer == timer) {
            self.directionRepeatTimer = nil;
        }
        return;
    }
    [self dispatchDirection:(FHGamepadDirection)dir];
}

- (void)updateRightStickScrollFromGamepad:(GCExtendedGamepad *)gamepad {
    float ry = gamepad.rightThumbstick.yAxis.value;
    if (fabsf(ry) > kFHRightStickDeadzone && !self.streamActive) {
        self.rightStickY = ry;
        if (self.scrollDisplayLink == nil) {
            FHGamepadDisplayLinkProxy *proxy = [[FHGamepadDisplayLinkProxy alloc] initWithOwner:self];
            CADisplayLink *link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleScrollDisplayLink:)];
            [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            self.scrollDisplayLink = link;
        }
    } else {
        self.rightStickY = 0.0;
        if (self.scrollDisplayLink != nil) {
            [self.scrollDisplayLink invalidate];
            self.scrollDisplayLink = nil;
        }
    }
}

- (void)handleScrollDisplayLink:(CADisplayLink *)link {
    if (self.streamActive || !self.isConnected || fabs(self.rightStickY) <= kFHRightStickDeadzone) {
        [link invalidate];
        if (self.scrollDisplayLink == link) {
            self.scrollDisplayLink = nil;
        }
        return;
    }

    UIViewController *topVC = [self activeTopViewController];
    if (topVC == nil || [topVC isKindOfClass:[UIAlertController class]]) {
        return;
    }

    UIScrollView *scrollView = [self primaryScrollViewForViewController:topVC];
    if (scrollView == nil) {
        return;
    }

    UIEdgeInsets insets = scrollView.adjustedContentInset;
    CGFloat minY = -insets.top;
    CGFloat maxY = MAX(minY, scrollView.contentSize.height + insets.bottom - scrollView.bounds.size.height);
    if (maxY <= minY + 0.5) {
        return;
    }

    CFTimeInterval dt = link.targetTimestamp - link.timestamp;
    if (dt <= 0.0 || dt > 0.05) {
        dt = 1.0 / 60.0;
    }

    CGFloat norm = (fabs(self.rightStickY) - kFHRightStickDeadzone) / (1.0 - kFHRightStickDeadzone);
    norm = MIN(1.0, MAX(0.0, norm));
    // Положительный Y на стике направлен вверх, значит contentOffset.y уменьшается.
    CGFloat directionSign = (self.rightStickY > 0.0) ? -1.0 : 1.0;
    CGFloat deltaY = directionSign * norm * kFHRightStickScrollSpeed * dt;

    CGFloat nextY = MIN(maxY, MAX(minY, scrollView.contentOffset.y + deltaY));
    scrollView.contentOffset = CGPointMake(scrollView.contentOffset.x, nextY);
}

#pragma mark - Иконки и цвета кнопок

+ (nullable GCControllerButtonInput *)buttonInputForAction:(FHGamepadAction)action
                                                controller:(nullable GCController *)controller
                                                     style:(FHGamepadStyle)style {
    GCExtendedGamepad *ext = controller.extendedGamepad;
    if (ext == nil) return nil;

    switch (action) {
        case FHGamepadActionConfirm:
            return (style == FHGamepadStyleNintendo) ? ext.buttonB : ext.buttonA;
        case FHGamepadActionBack:
            return (style == FHGamepadStyleNintendo) ? ext.buttonA : ext.buttonB;
        case FHGamepadActionSecondary:
            return ext.buttonX;
        case FHGamepadActionRefresh:
            return ext.buttonY;
        case FHGamepadActionPrevTab:
            return ext.leftShoulder;
        case FHGamepadActionNextTab:
            return ext.rightShoulder;
        case FHGamepadActionMenu:
            return ext.buttonMenu;
    }
    return nil;
}

+ (NSArray<NSString *> *)fallbackSymbolNamesForAction:(FHGamepadAction)action style:(FHGamepadStyle)style {
    switch (action) {
        case FHGamepadActionConfirm:
            if (style == FHGamepadStylePlayStation) return @[@"xmark.circle.fill"];
            return @[@"a.circle.fill"];
        case FHGamepadActionBack:
            if (style == FHGamepadStylePlayStation) return @[@"circle.circle.fill"];
            return @[@"b.circle.fill"];
        case FHGamepadActionSecondary:
            if (style == FHGamepadStylePlayStation) return @[@"square.circle.fill"];
            if (style == FHGamepadStyleNintendo) return @[@"y.circle.fill"];
            return @[@"x.circle.fill"];
        case FHGamepadActionRefresh:
            if (style == FHGamepadStylePlayStation) return @[@"triangle.circle.fill"];
            if (style == FHGamepadStyleNintendo) return @[@"x.circle.fill"];
            return @[@"y.circle.fill"];
        case FHGamepadActionPrevTab:
            if (style == FHGamepadStylePlayStation || style == FHGamepadStyleNintendo) {
                return @[@"l1.rectangle.roundedbottom.fill", @"lb.rectangle.roundedbottom.fill"];
            }
            return @[@"lb.rectangle.roundedbottom.fill", @"l1.rectangle.roundedbottom.fill"];
        case FHGamepadActionNextTab:
            if (style == FHGamepadStylePlayStation || style == FHGamepadStyleNintendo) {
                return @[@"r1.rectangle.roundedbottom.fill", @"rb.rectangle.roundedbottom.fill"];
            }
            return @[@"rb.rectangle.roundedbottom.fill", @"r1.rectangle.roundedbottom.fill"];
        case FHGamepadActionMenu:
            return @[@"line.3.horizontal.circle.fill"];
    }
    return @[];
}

+ (NSString *)badgeFallbackTitleForAction:(FHGamepadAction)action style:(FHGamepadStyle)style {
    switch (action) {
        case FHGamepadActionConfirm:
            return (style == FHGamepadStylePlayStation) ? @"X" : @"A";
        case FHGamepadActionBack:
            return (style == FHGamepadStylePlayStation) ? @"O" : @"B";
        case FHGamepadActionSecondary:
            if (style == FHGamepadStylePlayStation) return @"□";
            return (style == FHGamepadStyleNintendo) ? @"Y" : @"X";
        case FHGamepadActionRefresh:
            if (style == FHGamepadStylePlayStation) return @"△";
            return (style == FHGamepadStyleNintendo) ? @"X" : @"Y";
        case FHGamepadActionPrevTab:
            return (style == FHGamepadStylePlayStation || style == FHGamepadStyleNintendo) ? @"L1" : @"LB";
        case FHGamepadActionNextTab:
            return (style == FHGamepadStylePlayStation || style == FHGamepadStyleNintendo) ? @"R1" : @"RB";
        case FHGamepadActionMenu:
            return @"≡";
    }
    return @"?";
}

+ (BOOL)nintendoSymbolName:(NSString *)symbolName matchesAction:(FHGamepadAction)action {
    NSString *lower = symbolName.lowercaseString;
    switch (action) {
        case FHGamepadActionConfirm:
            return [lower hasPrefix:@"a."];
        case FHGamepadActionBack:
            return [lower hasPrefix:@"b."];
        case FHGamepadActionSecondary:
            return [lower hasPrefix:@"y."];
        case FHGamepadActionRefresh:
            return [lower hasPrefix:@"x."];
        default:
            return YES;
    }
}

+ (UIImage *)renderedBadgeImageWithText:(NSString *)text pointSize:(CGFloat)pointSize {
    CGFloat side = MAX(14.0, ceil(pointSize + 2.0));
    CGSize size = CGSizeMake(text.length > 1 ? ceil(side * 1.35) : side, side);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGRect rect = CGRectMake(0, 0, size.width, size.height);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:(side * 0.5)];
        [[UIColor blackColor] setFill];
        [path fill];

        UIFont *font = [UIFont systemFontOfSize:MAX(9.0, pointSize * 0.62) weight:UIFontWeightBold];
        NSDictionary *attrs = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor whiteColor]
        };
        CGSize textSize = [text sizeWithAttributes:attrs];
        CGRect textRect = CGRectMake((size.width - textSize.width) * 0.5,
                                     (size.height - textSize.height) * 0.5,
                                     textSize.width,
                                     textSize.height);
        CGContextSetBlendMode(ctx.CGContext, kCGBlendModeDestinationOut);
        [text drawInRect:textRect withAttributes:attrs];
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

+ (nullable UIImage *)imageForAction:(FHGamepadAction)action pointSize:(CGFloat)pointSize {
    FHGamepadService *service = [FHGamepadService shared];
    FHGamepadStyle style = service.style;
    if (style == FHGamepadStyleNone) {
        style = FHGamepadStyleGeneric;
    }

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pointSize
                                                                                      weight:UIImageSymbolWeightSemibold];
    GCControllerButtonInput *input = [self buttonInputForAction:action controller:service.activeController style:style];

    if (input != nil && input.sfSymbolsName.length > 0) {
        NSString *symbolName = input.sfSymbolsName;
        // На Nintendo подписи на физических кнопках переставлены относительно позиции, не подставляем чужую букву.
        BOOL allowed = (style != FHGamepadStyleNintendo) || [self nintendoSymbolName:symbolName matchesAction:action];
        if (allowed && action != FHGamepadActionMenu) {
            UIImage *img = [UIImage systemImageNamed:symbolName withConfiguration:cfg];
            if (img != nil) {
                return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            }
        }
    }

    for (NSString *candidate in [self fallbackSymbolNamesForAction:action style:style]) {
        UIImage *img = [UIImage systemImageNamed:candidate withConfiguration:cfg];
        if (img != nil) {
            return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    }

    NSString *badge = [self badgeFallbackTitleForAction:action style:style];
    return [self renderedBadgeImageWithText:badge pointSize:pointSize];
}

+ (UIColor *)tintColorForAction:(FHGamepadAction)action {
    return [[FHGamepadService shared] tintColorForAction:action];
}

- (UIColor *)tintColorForAction:(FHGamepadAction)action {
    FHGamepadStyle style = self.style;
    if (style == FHGamepadStyleNone) {
        style = FHGamepadStyleGeneric;
    }

    if (action == FHGamepadActionMenu) {
        return [UIColor systemTealColor];
    }

    switch (style) {
        case FHGamepadStyleXbox:
            switch (action) {
                case FHGamepadActionConfirm:   return [UIColor systemGreenColor];
                case FHGamepadActionBack:      return [UIColor systemRedColor];
                case FHGamepadActionSecondary: return [UIColor systemBlueColor];
                case FHGamepadActionRefresh:
                    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
                        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
                            ? [UIColor systemYellowColor]
                            : [UIColor colorWithRed:0.82 green:0.56 blue:0.0 alpha:1.0];
                    }];
                case FHGamepadActionPrevTab:
                case FHGamepadActionNextTab:   return [UIColor systemBlueColor];
                case FHGamepadActionMenu:      return [UIColor systemTealColor];
            }
            break;

        case FHGamepadStylePlayStation:
            switch (action) {
                case FHGamepadActionConfirm:   return [UIColor systemBlueColor];
                case FHGamepadActionBack:      return [UIColor systemRedColor];
                case FHGamepadActionSecondary: return [UIColor systemPinkColor];
                case FHGamepadActionRefresh:   return [UIColor systemGreenColor];
                case FHGamepadActionPrevTab:
                case FHGamepadActionNextTab:   return [UIColor systemBlueColor];
                case FHGamepadActionMenu:      return [UIColor systemTealColor];
            }
            break;

        case FHGamepadStyleNintendo:
            switch (action) {
                case FHGamepadActionConfirm:   return [UIColor systemRedColor];
                case FHGamepadActionBack:      return [UIColor systemOrangeColor];
                case FHGamepadActionSecondary: return [UIColor systemGreenColor];
                case FHGamepadActionRefresh:   return [UIColor systemBlueColor];
                case FHGamepadActionPrevTab:
                case FHGamepadActionNextTab:   return [UIColor systemTealColor];
                case FHGamepadActionMenu:      return [UIColor systemTealColor];
            }
            break;

        case FHGamepadStyleGeneric:
        case FHGamepadStyleNone:
            switch (action) {
                case FHGamepadActionConfirm:   return [UIColor systemTealColor];
                case FHGamepadActionBack:      return [UIColor systemRedColor];
                case FHGamepadActionSecondary: return [UIColor systemIndigoColor];
                case FHGamepadActionRefresh:   return [UIColor systemOrangeColor];
                case FHGamepadActionPrevTab:
                case FHGamepadActionNextTab:   return [UIColor systemGrayColor];
                case FHGamepadActionMenu:      return [UIColor systemTealColor];
            }
            break;
    }

    return [UIColor labelColor];
}

#pragma mark - Подсветка фокуса

+ (void)applyFocusHighlight:(BOOL)focused toView:(UIView *)view cornerRadius:(CGFloat)radius {
    if (view == nil) return;

    BOOL alreadyFocused = [objc_getAssociatedObject(view, kFHFocusActiveKey) boolValue];
    if (focused) {
        if (!alreadyFocused) {
            objc_setAssociatedObject(view, kFHFocusOrigWidthKey, @(view.layer.borderWidth), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UIColor *origColor = (view.layer.borderColor != NULL) ? [UIColor colorWithCGColor:view.layer.borderColor] : nil;
            objc_setAssociatedObject(view, kFHFocusOrigColorKey, origColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(view, kFHFocusOrigRadiusKey, @(view.layer.cornerRadius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(view, kFHFocusActiveKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.layer.borderWidth = 2.5;
        view.layer.borderColor = [UIColor systemBlueColor].CGColor;
        if (view.layer.cornerRadius <= 0.1 && radius > 0.0) {
            view.layer.cornerRadius = radius;
        }
    } else if (alreadyFocused) {
        NSNumber *origWidth = objc_getAssociatedObject(view, kFHFocusOrigWidthKey);
        UIColor *origColor = objc_getAssociatedObject(view, kFHFocusOrigColorKey);
        NSNumber *origRadius = objc_getAssociatedObject(view, kFHFocusOrigRadiusKey);

        view.layer.borderWidth = origWidth ? origWidth.doubleValue : 0.0;
        view.layer.borderColor = origColor ? origColor.CGColor : NULL;
        view.layer.cornerRadius = origRadius ? origRadius.doubleValue : 0.0;

        objc_setAssociatedObject(view, kFHFocusActiveKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kFHFocusOrigWidthKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kFHFocusOrigColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kFHFocusOrigRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

#pragma mark - Поиск активного ViewController и скролла

- (nullable UIWindow *)activeKeyWindow {
    if (@available(iOS 15.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.activationState != UISceneActivationStateForegroundActive &&
                windowScene.activationState != UISceneActivationStateForegroundInactive) {
                continue;
            }
            if (windowScene.keyWindow != nil) {
                return windowScene.keyWindow;
            }
            for (UIWindow *w in windowScene.windows) {
                if (w.isKeyWindow) return w;
            }
            if (windowScene.windows.firstObject != nil) {
                return windowScene.windows.firstObject;
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIWindow *keyWindow = [UIApplication sharedApplication].keyWindow;
    if (keyWindow != nil) return keyWindow;
    return [UIApplication sharedApplication].windows.firstObject;
#pragma clang diagnostic pop
}

- (nullable UIViewController *)activeTopViewController {
    UIWindow *window = [self activeKeyWindow];
    UIViewController *vc = window.rootViewController;
    for (NSInteger depth = 0; depth < 32 && vc != nil; depth++) {
        UIViewController *presented = vc.presentedViewController;
        if (presented != nil && !presented.isBeingDismissed) {
            if ([presented isKindOfClass:[UISearchController class]]) {
                UISearchController *searchVC = (UISearchController *)presented;
                if (searchVC.searchResultsController != nil) {
                    vc = searchVC.searchResultsController;
                    continue;
                }
                // Встроенный UISearchController использует таблицу родительского контроллера.
            } else {
                vc = presented;
                continue;
            }
        }
        if ([vc respondsToSelector:NSSelectorFromString(@"fh_activeChildViewController")]) {
            UIViewController *activeChild = ((UIViewController *(*)(id, SEL))[vc methodForSelector:NSSelectorFromString(@"fh_activeChildViewController")])(vc, NSSelectorFromString(@"fh_activeChildViewController"));
            if (activeChild != nil && activeChild != vc) {
                vc = activeChild;
                continue;
            }
        }
        if ([vc isKindOfClass:[UISplitViewController class]]) {
            UISplitViewController *split = (UISplitViewController *)vc;
            UIViewController *target = split.collapsed
                ? split.viewControllers.firstObject
                : ([split viewControllerForColumn:UISplitViewControllerColumnSecondary] ?: split.viewControllers.lastObject);
            if (target != nil && target != vc) {
                vc = target;
                continue;
            }
        }
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UIViewController *top = ((UINavigationController *)vc).topViewController;
            if (top != nil) {
                vc = top;
                continue;
            }
        }
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UIViewController *selected = ((UITabBarController *)vc).selectedViewController;
            if (selected != nil) {
                vc = selected;
                continue;
            }
        }
        if ([vc isKindOfClass:[SWRevealViewController class]]) {
            SWRevealViewController *reveal = (SWRevealViewController *)vc;
            BOOL rearVisible = (reveal.frontViewPosition == FrontViewPositionRight ||
                                reveal.frontViewPosition == FrontViewPositionRightMost);
            UIViewController *child = rearVisible ? reveal.rearViewController : reveal.frontViewController;
            if (child != nil) {
                vc = child;
                continue;
            }
        }
        break;
    }
    return vc;
}

- (nullable UITableView *)primaryTableViewForViewController:(UIViewController *)vc {
    if (vc == nil || !vc.isViewLoaded) return nil;
    if ([vc isKindOfClass:[UITableViewController class]]) {
        UITableView *tv = ((UITableViewController *)vc).tableView;
        if (!tv.hidden && tv.alpha > 0.01) {
            return tv;
        }
    }
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:vc.view];
    while (queue.count > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view.hidden || view.alpha <= 0.01) continue;
        if ([view isKindOfClass:[UITableView class]]) {
            return (UITableView *)view;
        }
        if ([view isKindOfClass:[UISearchBar class]]) continue;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

- (nullable UIScrollView *)primaryScrollViewForViewController:(UIViewController *)vc {
    if (vc == nil || !vc.isViewLoaded) return nil;
    if ([vc isKindOfClass:[UITableViewController class]]) {
        UITableView *tv = ((UITableViewController *)vc).tableView;
        if (!tv.hidden && tv.alpha > 0.01) {
            return tv;
        }
    }

    UIScrollView *best = nil;
    CGFloat bestArea = 0.0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:vc.view];
    while (queue.count > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view.hidden || view.alpha <= 0.01) continue;
        if ([view isKindOfClass:[UITextField class]] || [view isKindOfClass:[UISearchBar class]]) continue;

        if ([view isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)view;
            UIEdgeInsets insets = sv.adjustedContentInset;
            CGFloat scrollableHeight = sv.contentSize.height + insets.top + insets.bottom - sv.bounds.size.height;
            CGFloat area = sv.bounds.size.width * sv.bounds.size.height;
            if (scrollableHeight > 1.0 && area > bestArea) {
                best = sv;
                bestArea = area;
            }
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return best;
}

#pragma mark - Диспетчеризация событий

- (void)dispatchDirection:(FHGamepadDirection)direction {
    if (self.streamActive) return;

    UIViewController *topVC = [self activeTopViewController];
    if (topVC == nil) return;

    if ([topVC isKindOfClass:[UIAlertController class]]) {
        [self handleAlert:(UIAlertController *)topVC direction:direction];
        return;
    }

    if ([topVC conformsToProtocol:@protocol(FHGamepadNavigable)] &&
        [topVC respondsToSelector:@selector(fh_handleGamepadDirection:)]) {
        if ([(id<FHGamepadNavigable>)topVC fh_handleGamepadDirection:direction]) {
            return;
        }
    }

    UITableView *tableView = [self primaryTableViewForViewController:topVC];
    if (tableView != nil) {
        [self handleTableView:tableView direction:direction];
    }
}

- (void)dispatchAction:(FHGamepadAction)action {
    if (self.streamActive) return;

    UIViewController *topVC = [self activeTopViewController];
    if (topVC == nil) return;

    if ([topVC isKindOfClass:[UIAlertController class]]) {
        [self handleAlert:(UIAlertController *)topVC action:action];
        return;
    }

    if ([topVC conformsToProtocol:@protocol(FHGamepadNavigable)] &&
        [topVC respondsToSelector:@selector(fh_handleGamepadAction:)]) {
        if ([(id<FHGamepadNavigable>)topVC fh_handleGamepadAction:action]) {
            return;
        }
    }

    UITableView *tableView = [self primaryTableViewForViewController:topVC];
    if (tableView != nil && [self handleTableView:tableView action:action]) {
        return;
    }

    if (action == FHGamepadActionBack) {
        [self performGenericBackFromViewController:topVC];
    }
}

#pragma mark - Навигация по UIAlertController

- (NSInteger)initialFocusIndexForAlert:(UIAlertController *)alert {
    NSInteger tfCount = (NSInteger)alert.textFields.count;
    NSArray<UIAlertAction *> *actions = alert.actions;
    if (alert.preferredAction != nil) {
        NSUInteger idx = [actions indexOfObject:alert.preferredAction];
        if (idx != NSNotFound) {
            return tfCount + (NSInteger)idx;
        }
    }
    for (NSUInteger i = 0; i < actions.count; i++) {
        if (actions[i].style != UIAlertActionStyleCancel) {
            return tfCount + (NSInteger)i;
        }
    }
    if (actions.count > 0) {
        return tfCount;
    }
    return (tfCount > 0) ? 0 : NSNotFound;
}

- (void)applyFocusIndex:(NSInteger)index toAlert:(UIAlertController *)alert {
    FHWeakViewBox *box = objc_getAssociatedObject(alert, kFHAlertHighlightedViewKey);
    if (box.view != nil) {
        [FHGamepadService applyFocusHighlight:NO toView:box.view cornerRadius:0.0];
        box.view = nil;
    }

    NSInteger tfCount = (NSInteger)alert.textFields.count;
    if (index >= 0 && index < tfCount) {
        UITextField *tf = alert.textFields[(NSUInteger)index];
        [FHGamepadService applyFocusHighlight:YES toView:tf cornerRadius:6.0];
        if (box == nil) {
            box = [[FHWeakViewBox alloc] init];
            objc_setAssociatedObject(alert, kFHAlertHighlightedViewKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        box.view = tf;
        alert.preferredAction = nil;
    } else if (index >= tfCount) {
        NSInteger actionIdx = index - tfCount;
        if (actionIdx >= 0 && actionIdx < (NSInteger)alert.actions.count) {
            alert.preferredAction = alert.actions[(NSUInteger)actionIdx];
        }
    }

    objc_setAssociatedObject(alert, kFHAlertFocusIndexKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)handleAlert:(UIAlertController *)alert direction:(FHGamepadDirection)direction {
    NSInteger total = (NSInteger)alert.textFields.count + (NSInteger)alert.actions.count;
    if (total <= 0) return;

    NSNumber *stored = objc_getAssociatedObject(alert, kFHAlertFocusIndexKey);
    NSInteger current = (stored != nil) ? stored.integerValue : [self initialFocusIndexForAlert:alert];
    if (current == NSNotFound || current < 0 || current >= total) {
        current = 0;
    }

    NSInteger next = current;
    BOOL alreadyHighlighted = (stored != nil) || (alert.preferredAction != nil);
    if (!alreadyHighlighted) {
        next = current;
    } else if (direction == FHGamepadDirectionUp || direction == FHGamepadDirectionLeft) {
        next = (current > 0) ? (current - 1) : (total - 1);
    } else {
        next = (current + 1) % total;
    }

    [self applyFocusIndex:next toAlert:alert];
}

- (void)handleAlert:(UIAlertController *)alert action:(FHGamepadAction)action {
    if (action == FHGamepadActionConfirm) {
        NSNumber *stored = objc_getAssociatedObject(alert, kFHAlertFocusIndexKey);
        NSInteger index = (stored != nil) ? stored.integerValue : [self initialFocusIndexForAlert:alert];
        if (index == NSNotFound) return;

        NSInteger tfCount = (NSInteger)alert.textFields.count;
        if (index >= 0 && index < tfCount) {
            [alert.textFields[(NSUInteger)index] becomeFirstResponder];
            return;
        }

        NSInteger actionIdx = index - tfCount;
        if (actionIdx >= 0 && actionIdx < (NSInteger)alert.actions.count) {
            UIAlertAction *selectedAction = alert.actions[(NSUInteger)actionIdx];
            if (!selectedAction.isEnabled) return;
            void (^handler)(UIAlertAction *) = objc_getAssociatedObject(selectedAction, kFHAlertActionHandlerKey);
            [alert dismissViewControllerAnimated:YES completion:^{
                if (handler != nil) {
                    handler(selectedAction);
                }
            }];
        }
        return;
    }

    if (action == FHGamepadActionBack) {
        UIAlertAction *cancelAction = nil;
        for (UIAlertAction *item in alert.actions) {
            if (item.style == UIAlertActionStyleCancel) {
                cancelAction = item;
                break;
            }
        }
        if (cancelAction == nil) {
            cancelAction = alert.actions.lastObject;
        }
        void (^handler)(UIAlertAction *) = cancelAction ? objc_getAssociatedObject(cancelAction, kFHAlertActionHandlerKey) : nil;
        [alert dismissViewControllerAnimated:YES completion:^{
            if (handler != nil && cancelAction != nil) {
                handler(cancelAction);
            }
        }];
    }
}

#pragma mark - Универсальная навигация по UITableView

- (BOOL)isIndexPath:(NSIndexPath *)ip validInTableView:(UITableView *)tableView {
    if (ip == nil) return NO;
    NSInteger sections = [tableView numberOfSections];
    if (ip.section < 0 || ip.section >= sections) return NO;
    NSInteger rows = [tableView numberOfRowsInSection:ip.section];
    if (ip.row < 0 || ip.row >= rows) return NO;

    if ([tableView.delegate respondsToSelector:@selector(tableView:heightForRowAtIndexPath:)]) {
        CGFloat height = [tableView.delegate tableView:tableView heightForRowAtIndexPath:ip];
        // UITableViewAutomaticDimension равен -1, пропускаем только явно нулевые строки.
        if (height >= 0.0 && height < 1.0) {
            return NO;
        }
    }
    return YES;
}

- (nullable NSIndexPath *)firstValidIndexPathInTableView:(UITableView *)tableView {
    NSInteger sections = [tableView numberOfSections];
    for (NSInteger s = 0; s < sections; s++) {
        NSInteger rows = [tableView numberOfRowsInSection:s];
        for (NSInteger r = 0; r < rows; r++) {
            NSIndexPath *ip = [NSIndexPath indexPathForRow:r inSection:s];
            if ([self isIndexPath:ip validInTableView:tableView]) {
                return ip;
            }
        }
    }
    return nil;
}

- (nullable NSIndexPath *)nextValidIndexPathFrom:(NSIndexPath *)current
                                     inTableView:(UITableView *)tableView
                                         forward:(BOOL)forward {
    NSInteger sections = [tableView numberOfSections];
    if (sections <= 0) return nil;

    NSInteger s = current.section;
    NSInteger r = current.row;

    if (forward) {
        for (NSInteger sec = s; sec < sections; sec++) {
            NSInteger rows = [tableView numberOfRowsInSection:sec];
            NSInteger startRow = (sec == s) ? (r + 1) : 0;
            for (NSInteger row = startRow; row < rows; row++) {
                NSIndexPath *ip = [NSIndexPath indexPathForRow:row inSection:sec];
                if ([self isIndexPath:ip validInTableView:tableView]) {
                    return ip;
                }
            }
        }
    } else {
        for (NSInteger sec = s; sec >= 0; sec--) {
            NSInteger rows = [tableView numberOfRowsInSection:sec];
            if (rows <= 0) continue;
            NSInteger startRow = (sec == s) ? (r - 1) : (rows - 1);
            for (NSInteger row = startRow; row >= 0; row--) {
                NSIndexPath *ip = [NSIndexPath indexPathForRow:row inSection:sec];
                if ([self isIndexPath:ip validInTableView:tableView]) {
                    return ip;
                }
            }
        }
    }
    return nil;
}

- (NSArray<UIButton *> *)focusableButtonsInCell:(UITableViewCell *)cell {
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:cell.contentView];
    while (queue.count > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view.hidden || view.alpha <= 0.01) continue;

        if ([view isKindOfClass:[UIButton class]]) {
            [buttons addObject:(UIButton *)view];
            continue;
        }
        // Не заходим внутрь составных контролов вроде UIStepper или UITextField.
        if ([view isKindOfClass:[UIControl class]] || [view isKindOfClass:[UISearchBar class]]) {
            continue;
        }
        [queue addObjectsFromArray:view.subviews];
    }

    [buttons sortUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
        CGRect ra = [a convertRect:a.bounds toView:cell.contentView];
        CGRect rb = [b convertRect:b.bounds toView:cell.contentView];
        if (fabs(ra.origin.y - rb.origin.y) > 4.0) {
            return (ra.origin.y < rb.origin.y) ? NSOrderedAscending : NSOrderedDescending;
        }
        if (ra.origin.x < rb.origin.x) return NSOrderedAscending;
        if (ra.origin.x > rb.origin.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return buttons;
}

- (nullable __kindof UIView *)findControlOfClass:(Class)cls inCell:(UITableViewCell *)cell {
    if ([cell.accessoryView isKindOfClass:cls]) {
        return cell.accessoryView;
    }
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:cell.contentView];
    while (queue.count > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view.hidden || view.alpha <= 0.01) continue;
        if ([view isKindOfClass:cls]) {
            return view;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

- (void)clearHighlightOnTableView:(UITableView *)tableView {
    FHWeakViewBox *box = objc_getAssociatedObject(tableView, kFHTableHighlightedViewKey);
    if (box.view != nil) {
        [FHGamepadService applyFocusHighlight:NO toView:box.view cornerRadius:0.0];
        box.view = nil;
    }
}

- (void)applyFocusHighlightForTableView:(UITableView *)tableView
                              indexPath:(NSIndexPath *)ip
                          subFocusIndex:(NSInteger)subIndex {
    [self clearHighlightOnTableView:tableView];

    UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
    if (cell == nil) return;

    NSArray<UIButton *> *buttons = [self focusableButtonsInCell:cell];
    UIView *targetView = cell;
    if (buttons.count >= 2) {
        NSInteger clamped = MAX(0, MIN((NSInteger)buttons.count - 1, subIndex));
        objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(clamped), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        targetView = buttons[(NSUInteger)clamped];
    } else {
        UICollectionView *cv = [self findControlOfClass:[UICollectionView class] inCell:cell];
        if (cv != nil && [cv numberOfSections] > 0 && [cv numberOfItemsInSection:0] > 0) {
            NSInteger count = [cv numberOfItemsInSection:0];
            NSInteger clamped = MAX(0, MIN(count - 1, subIndex));
            objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(clamped), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSIndexPath *cip = [NSIndexPath indexPathForItem:clamped inSection:0];
            [cv scrollToItemAtIndexPath:cip atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally animated:YES];
            UICollectionViewCell *cvCell = [cv cellForItemAtIndexPath:cip];
            if (cvCell != nil) {
                targetView = cvCell;
            }
        }
    }

    [FHGamepadService applyFocusHighlight:YES toView:targetView cornerRadius:8.0];
    FHWeakViewBox *box = objc_getAssociatedObject(tableView, kFHTableHighlightedViewKey);
    if (box == nil) {
        box = [[FHWeakViewBox alloc] init];
        objc_setAssociatedObject(tableView, kFHTableHighlightedViewKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.view = targetView;
}

- (void)handleTableView:(UITableView *)tableView direction:(FHGamepadDirection)direction {
    if (@available(iOS 15.0, *)) {
        if (!tableView.allowsFocus) {
            tableView.allowsFocus = YES;
        }
    }

    NSIndexPath *currentIP = objc_getAssociatedObject(tableView, kFHTableFocusedIndexPathKey);
    BOOL hadValidFocus = [self isIndexPath:currentIP validInTableView:tableView];
    if (!hadValidFocus) {
        currentIP = nil;
    }

    if (direction == FHGamepadDirectionUp || direction == FHGamepadDirectionDown) {
        NSIndexPath *nextIP = nil;
        if (currentIP == nil) {
            nextIP = [self firstValidIndexPathInTableView:tableView];
        } else {
            nextIP = [self nextValidIndexPathFrom:currentIP
                                      inTableView:tableView
                                          forward:(direction == FHGamepadDirectionDown)];
        }
        if (nextIP == nil) {
            if (currentIP != nil) {
                NSInteger sub = [objc_getAssociatedObject(tableView, kFHTableSubFocusIndexKey) integerValue];
                [self applyFocusHighlightForTableView:tableView indexPath:currentIP subFocusIndex:sub];
            }
            return;
        }

        objc_setAssociatedObject(tableView, kFHTableFocusedIndexPathKey, nextIP, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        [tableView scrollToRowAtIndexPath:nextIP atScrollPosition:UITableViewScrollPositionNone animated:YES];
        [self applyFocusHighlightForTableView:tableView indexPath:nextIP subFocusIndex:0];

        if ([tableView cellForRowAtIndexPath:nextIP] == nil) {
            __weak typeof(self) weakSelf = self;
            __weak typeof(tableView) weakTable = tableView;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                __strong typeof(weakTable) strongTable = weakTable;
                if (!strongSelf || !strongTable) return;
                NSIndexPath *latest = objc_getAssociatedObject(strongTable, kFHTableFocusedIndexPathKey);
                if ([latest isEqual:nextIP]) {
                    NSInteger sub = [objc_getAssociatedObject(strongTable, kFHTableSubFocusIndexKey) integerValue];
                    [strongSelf applyFocusHighlightForTableView:strongTable indexPath:nextIP subFocusIndex:sub];
                }
            });
        }
        return;
    }

    // Влево/Вправо работают только на уже сфокусированной строке.
    if (currentIP == nil) {
        currentIP = [self firstValidIndexPathInTableView:tableView];
        if (currentIP == nil) return;
        objc_setAssociatedObject(tableView, kFHTableFocusedIndexPathKey, currentIP, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tableView scrollToRowAtIndexPath:currentIP atScrollPosition:UITableViewScrollPositionNone animated:YES];
        [self applyFocusHighlightForTableView:tableView indexPath:currentIP subFocusIndex:0];
        return;
    }

    UITableViewCell *cell = [tableView cellForRowAtIndexPath:currentIP];
    if (cell == nil) return;

    NSArray<UIButton *> *buttons = [self focusableButtonsInCell:cell];
    if (buttons.count >= 2) {
        NSInteger sub = [objc_getAssociatedObject(tableView, kFHTableSubFocusIndexKey) integerValue];
        if (direction == FHGamepadDirectionLeft) {
            sub = MAX(0, sub - 1);
        } else {
            sub = MIN((NSInteger)buttons.count - 1, sub + 1);
        }
        objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(sub), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self applyFocusHighlightForTableView:tableView indexPath:currentIP subFocusIndex:sub];
        return;
    }

    UISwitch *sw = [cell.accessoryView isKindOfClass:[UISwitch class]]
        ? (UISwitch *)cell.accessoryView
        : [self findControlOfClass:[UISwitch class] inCell:cell];
    if (sw != nil && sw.enabled) {
        [sw setOn:!sw.isOn animated:YES];
        [sw sendActionsForControlEvents:UIControlEventValueChanged];
        return;
    }

    UIStepper *stepper = [cell.accessoryView isKindOfClass:[UIStepper class]]
        ? (UIStepper *)cell.accessoryView
        : [self findControlOfClass:[UIStepper class] inCell:cell];
    if (stepper != nil && stepper.enabled) {
        if (direction == FHGamepadDirectionLeft) {
            stepper.value = MAX(stepper.minimumValue, stepper.value - stepper.stepValue);
        } else {
            stepper.value = MIN(stepper.maximumValue, stepper.value + stepper.stepValue);
        }
        [stepper sendActionsForControlEvents:UIControlEventValueChanged];
        return;
    }

    UISlider *slider = [self findControlOfClass:[UISlider class] inCell:cell];
    if (slider != nil && slider.enabled) {
        float range = slider.maximumValue - slider.minimumValue;
        float step = (range >= 10.0f) ? 1.0f : MAX(range / 10.0f, 0.05f);
        float nextVal = (direction == FHGamepadDirectionLeft)
            ? MAX(slider.minimumValue, slider.value - step)
            : MIN(slider.maximumValue, slider.value + step);
        [slider setValue:nextVal animated:YES];
        [slider sendActionsForControlEvents:UIControlEventValueChanged];
        return;
    }

    UICollectionView *cv = [self findControlOfClass:[UICollectionView class] inCell:cell];
    if (cv != nil && [cv numberOfSections] > 0 && [cv numberOfItemsInSection:0] > 0) {
        NSInteger count = [cv numberOfItemsInSection:0];
        NSInteger sub = [objc_getAssociatedObject(tableView, kFHTableSubFocusIndexKey) integerValue];
        if (direction == FHGamepadDirectionLeft) {
            sub = MAX(0, sub - 1);
        } else {
            sub = MIN(count - 1, sub + 1);
        }
        objc_setAssociatedObject(tableView, kFHTableSubFocusIndexKey, @(sub), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self applyFocusHighlightForTableView:tableView indexPath:currentIP subFocusIndex:sub];
        NSIndexPath *cip = [NSIndexPath indexPathForItem:sub inSection:0];
        if ([cv cellForItemAtIndexPath:cip] == nil) {
            __weak typeof(self) weakSelf = self;
            __weak typeof(tableView) weakTable = tableView;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                __strong typeof(weakTable) tv = weakTable;
                if (!s || !tv) return;
                NSIndexPath *latest = objc_getAssociatedObject(tv, kFHTableFocusedIndexPathKey);
                if ([latest isEqual:currentIP]) {
                    [s applyFocusHighlightForTableView:tv indexPath:currentIP subFocusIndex:sub];
                }
            });
        }
    }
}

- (BOOL)handleTableView:(UITableView *)tableView action:(FHGamepadAction)action {
    if (action != FHGamepadActionConfirm && action != FHGamepadActionSecondary) {
        return NO;
    }

    NSIndexPath *ip = objc_getAssociatedObject(tableView, kFHTableFocusedIndexPathKey);
    if (![self isIndexPath:ip validInTableView:tableView]) {
        return NO;
    }

    UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
    if (cell == nil) {
        [tableView scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionNone animated:NO];
        [tableView layoutIfNeeded];
        cell = [tableView cellForRowAtIndexPath:ip];
    }
    if (cell == nil) return NO;

    if (action == FHGamepadActionSecondary) {
        if ([cell.accessoryView isKindOfClass:[UIButton class]]) {
            UIButton *accBtn = (UIButton *)cell.accessoryView;
            if (accBtn.enabled) {
                [accBtn sendActionsForControlEvents:UIControlEventTouchUpInside];
                return YES;
            }
        }
        if ((cell.accessoryType == UITableViewCellAccessoryDetailDisclosureButton ||
             cell.accessoryType == UITableViewCellAccessoryDetailButton) &&
            [tableView.delegate respondsToSelector:@selector(tableView:accessoryButtonTappedForRowWithIndexPath:)]) {
            [tableView.delegate tableView:tableView accessoryButtonTappedForRowWithIndexPath:ip];
            return YES;
        }
        return NO;
    }

    // FHGamepadActionConfirm
    NSArray<UIButton *> *buttons = [self focusableButtonsInCell:cell];
    if (buttons.count >= 2) {
        NSInteger sub = [objc_getAssociatedObject(tableView, kFHTableSubFocusIndexKey) integerValue];
        NSInteger clamped = MAX(0, MIN((NSInteger)buttons.count - 1, sub));
        UIButton *btn = buttons[(NSUInteger)clamped];
        if (btn.enabled) {
            [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
        return YES;
    }

    UISwitch *sw = [cell.accessoryView isKindOfClass:[UISwitch class]]
        ? (UISwitch *)cell.accessoryView
        : [self findControlOfClass:[UISwitch class] inCell:cell];
    if (sw != nil && sw.enabled) {
        [sw setOn:!sw.isOn animated:YES];
        [sw sendActionsForControlEvents:UIControlEventValueChanged];
        return YES;
    }

    UIStepper *stepper = [cell.accessoryView isKindOfClass:[UIStepper class]]
        ? (UIStepper *)cell.accessoryView
        : [self findControlOfClass:[UIStepper class] inCell:cell];
    if (stepper != nil && stepper.enabled) {
        stepper.value = MIN(stepper.maximumValue, stepper.value + stepper.stepValue);
        [stepper sendActionsForControlEvents:UIControlEventValueChanged];
        return YES;
    }

    UICollectionView *cv = [self findControlOfClass:[UICollectionView class] inCell:cell];
    if (cv != nil && [cv numberOfSections] > 0 && [cv numberOfItemsInSection:0] > 0) {
        NSInteger count = [cv numberOfItemsInSection:0];
        NSInteger sub = MAX(0, MIN(count - 1, [objc_getAssociatedObject(tableView, kFHTableSubFocusIndexKey) integerValue]));
        NSIndexPath *cip = [NSIndexPath indexPathForItem:sub inSection:0];
        if ([cv.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
            [cv.delegate collectionView:cv didSelectItemAtIndexPath:cip];
            return YES;
        }
    }

    UITextField *tf = [self findControlOfClass:[UITextField class] inCell:cell];
    if (tf != nil && tf.enabled && [tf canBecomeFirstResponder]) {
        [tf becomeFirstResponder];
        return YES;
    }

    UITextView *tv = [self findControlOfClass:[UITextView class] inCell:cell];
    if (tv != nil && tv.isEditable && [tv canBecomeFirstResponder]) {
        [tv becomeFirstResponder];
        return YES;
    }

    if (buttons.count == 1 && cell.selectionStyle == UITableViewCellSelectionStyleNone) {
        UIButton *btn = buttons.firstObject;
        if (btn.enabled) {
            [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
        return YES;
    }

    NSIndexPath *selectedIP = ip;
    if ([tableView.delegate respondsToSelector:@selector(tableView:willSelectRowAtIndexPath:)]) {
        selectedIP = [tableView.delegate tableView:tableView willSelectRowAtIndexPath:ip];
    }
    if (selectedIP != nil && [tableView.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
        [tableView selectRowAtIndexPath:selectedIP animated:YES scrollPosition:UITableViewScrollPositionNone];
        [tableView.delegate tableView:tableView didSelectRowAtIndexPath:selectedIP];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [tableView deselectRowAtIndexPath:selectedIP animated:YES];
        });
        return YES;
    }
    return NO;
}

#pragma mark - Общий возврат (Back)

- (nullable UIView *)findFirstResponderInView:(UIView *)root {
    if (root == nil) return nil;
    if (root.isFirstResponder) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = [self findFirstResponderInView:sub];
        if (found != nil) return found;
    }
    return nil;
}

- (void)performGenericBackFromViewController:(UIViewController *)topVC {
    UIWindow *window = [self activeKeyWindow];
    UIView *firstResponder = [self findFirstResponderInView:window];
    Class searchFieldClass = NSClassFromString(@"UISearchBarTextField");
    if (firstResponder != nil &&
        ([firstResponder isKindOfClass:[UITextField class]] ||
         [firstResponder isKindOfClass:[UITextView class]] ||
         [firstResponder isKindOfClass:[UISearchBar class]] ||
         (searchFieldClass != Nil && [firstResponder isKindOfClass:searchFieldClass]))) {
        [firstResponder resignFirstResponder];
        return;
    }

    UISearchController *searchController = topVC.navigationItem.searchController;
    if (searchController != nil && searchController.isActive) {
        searchController.active = NO;
        return;
    }

    if (topVC.navigationController != nil && topVC.navigationController.viewControllers.count > 1) {
        [topVC.navigationController popViewControllerAnimated:YES];
        return;
    }

    if (topVC.presentingViewController != nil) {
        [topVC dismissViewControllerAnimated:YES completion:nil];
    }
}

@end
