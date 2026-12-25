//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "AppDelegate.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#else
#import "FHGamepadService.h"
#import "FHLowBalanceWarningView.h"
#import "FHStreamBalanceMonitor.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHAutoPair.h"
#import <Network/Network.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
static NSTimeInterval FHReconnectDelayForAttempt(NSUInteger attempt) {
    return attempt == 1 ? 2.0 : (attempt == 2 ? 4.0 : 8.0);
}

static BOOL FHShouldReconnectForPathChange(BOOL satisfied, NSInteger primaryInterface, BOOL lastSatisfied, NSInteger lastPrimaryInterface) {
    // Переподключаемся только когда сеть снова доступна: при смене основного
    // интерфейса или при восстановлении после потери связи.
    return satisfied && (primaryInterface != lastPrimaryInterface || !lastSatisfied);
}

static NSString *FHLocalizedStageName(const char *rawStage) {
    if (rawStage == NULL) return @"подключение";
    NSString *s = [[NSString stringWithUTF8String:rawStage] lowercaseString] ?: @"";
    if ([s containsString:@"platform"]) return @"подготовка клиента";
    if ([s containsString:@"name resolution"]) return @"поиск адреса ПК";
    if ([s containsString:@"rtsp"]) return @"настройка сеанса (RTSP)";
    if ([s containsString:@"control stream"]) return @"канал управления";
    if ([s containsString:@"video stream"]) return @"видеопоток";
    if ([s containsString:@"audio stream"]) return @"аудиопоток";
    if ([s containsString:@"input stream"]) return @"канал ввода";
    return [NSString stringWithUTF8String:rawStage] ?: @"подключение";
}
#endif

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
    FHLowBalanceWarningView *_lowBalanceWarningView;
    FHStreamBalanceMonitor *_balanceMonitor;
    nw_path_monitor_t _pathMonitor;
    dispatch_queue_t _pathMonitorQueue;
    BOOL _pathMonitorActive;
    BOOL _pathMonitorFirstEvent;
    BOOL _lastPathSatisfied;
    NSInteger _lastPrimaryInterfaceType;
    BOOL _reconnecting;
    NSUInteger _reconnectAttempts;
    NSUInteger _reconnectGeneration;
    BOOL _startedFromPortrait;
    BOOL _landscapeLockApplied;
#endif
}

#if !TARGET_OS_TV
- (UIWindowScene *)activeWindowScene API_AVAILABLE(ios(13.0))
{
    if (self.view.window.windowScene != nil) {
        return self.view.window.windowScene;
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (BOOL)isCurrentInterfacePortrait
{
    if (@available(iOS 13.0, *)) {
        UIWindowScene *scene = [self activeWindowScene];
        if (scene != nil && scene.interfaceOrientation != UIInterfaceOrientationUnknown) {
            return UIInterfaceOrientationIsPortrait(scene.interfaceOrientation);
        }
    }
    CGRect bounds = self.view.window != nil ? self.view.window.bounds : [UIScreen mainScreen].bounds;
    return bounds.size.height > bounds.size.width;
}

- (void)setStreamLandscapeLock:(BOOL)locked
{
    AppDelegate *appDelegate = (AppDelegate *)[UIApplication sharedApplication].delegate;
    if (!locked) {
        if (!appDelegate.lockLandscapeForStream && !_landscapeLockApplied) {
            return;
        }
        appDelegate.lockLandscapeForStream = NO;
        _landscapeLockApplied = NO;
    } else {
        if (!_landscapeLockApplied) {
            // Запоминаем, был ли портрет до стрима, чтобы вернуть его после.
            _startedFromPortrait = [self isCurrentInterfacePortrait];
        }
        appDelegate.lockLandscapeForStream = YES;
        _landscapeLockApplied = YES;
    }

    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.navigationController setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.revealViewController setNeedsUpdateOfSupportedInterfaceOrientations];

        UIWindowScene *windowScene = [self activeWindowScene];
        if (windowScene != nil) {
            if (locked) {
                if (UIInterfaceOrientationIsPortrait(windowScene.interfaceOrientation)) {
                    UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
                    [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
                        Log(LOG_W, @"Failed to lock stream landscape orientation: %@", error);
                    }];
                }
            } else if (_startedFromPortrait && UIInterfaceOrientationIsLandscape(windowScene.interfaceOrientation)) {
                UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait];
                [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
                    Log(LOG_W, @"Failed to restore portrait orientation: %@", error);
                }];
            }
        }
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [UIViewController attemptRotationToDeviceOrientation];
#pragma clang diagnostic pop
        if (locked) {
            if ([self isCurrentInterfacePortrait]) {
                [[UIDevice currentDevice] setValue:@(UIInterfaceOrientationLandscapeRight) forKey:@"orientation"];
            }
        } else if (_startedFromPortrait && ![self isCurrentInterfacePortrait]) {
            [[UIDevice currentDevice] setValue:@(UIInterfaceOrientationPortrait) forKey:@"orientation"];
        }
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self setStreamLandscapeLock:YES];
}
#endif

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
#if !TARGET_OS_TV
    _startedFromPortrait = [self isCurrentInterfacePortrait];
#endif
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Запуск %@…", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhite];
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
#if !TARGET_OS_TV
    [[FHGamepadService shared] setStreamActive:YES];
#endif
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    CGRect initialStreamFrame = self.view.bounds;
#if !TARGET_OS_TV
    initialStreamFrame = CGRectMake(0, 0, MAX(self.view.bounds.size.width, self.view.bounds.size.height), MIN(self.view.bounds.size.width, self.view.bounds.size.height));
#endif
    _streamView = [[StreamView alloc] initWithFrame:initialStreamFrame];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Подсказка: нажмите Play/Pause на пульте Apple TV для отключения"];
#else
    [_tipLabel setText:@"Подсказка: свайп от левого края откроет меню паузы"];
#endif
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    [self startStreamManager];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
}

- (void)startStreamManager {
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

#if !TARGET_OS_TV
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self layoutLowBalanceWarningView];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    if (_scrollView != nil) {
        _scrollView.frame = bounds;
        if (fabs(_scrollView.zoomScale - 1.0) < 0.001) {
            _streamView.frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
            _scrollView.contentSize = bounds.size;
        }
    } else {
        _streamView.frame = bounds;
    }
    if (_stageLabel != nil) {
        [_stageLabel sizeToFit];
        _stageLabel.center = CGPointMake(bounds.size.width / 2.0, bounds.size.height / 2.0);
    }
    if (_spinner != nil) {
        _spinner.center = CGPointMake(bounds.size.width / 2.0, bounds.size.height / 2.0 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    }
    if (_tipLabel != nil) {
        [_tipLabel sizeToFit];
        _tipLabel.center = CGPointMake(bounds.size.width / 2.0, bounds.size.height * 0.9);
    }
    if (_overlayView != nil && !_overlayView.hidden && _overlayView.text.length > 0) {
        [_overlayView setBounds:CGRectMake(0, _overlayView.frame.origin.y, bounds.size.width, _overlayView.frame.size.height)];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(bounds.size.width / 2.0, _overlayView.frame.size.height / 2.0)];
    }
    [self layoutLowBalanceWarningView];
}

- (void)layoutLowBalanceWarningView {
    if (_lowBalanceWarningView == nil) {
        return;
    }
    CGRect bounds = self.view.bounds;
    if (CGRectIsEmpty(bounds)) {
        return;
    }
    UIEdgeInsets safe = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        safe = self.view.safeAreaInsets;
    }
    CGFloat left = safe.left + 16.0;
    CGFloat top = safe.top + 16.0;
    CGFloat rightLimit = bounds.size.width - safe.right - 16.0;

    if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        OnScreenControlsLevel oscLevel = _streamView ? [_streamView getCurrentOscState] : OnScreenControlsLevelOff;
        if (oscLevel == OnScreenControlsLevelFull) {
            CGFloat shiftedLeft = MAX(left, bounds.size.width * 0.1 + 40.0);
            if (rightLimit - shiftedLeft >= 220.0) {
                left = shiftedLeft;
            }
        }
    }

    CGFloat maxWidth = MAX(0.0, rightLimit - left);
    CGSize size = [FHLowBalanceWarningView preferredSizeForMaxWidth:maxWidth];
    CGRect frame = CGRectMake(left, top, size.width, size.height);
    if (_overlayView != nil && !_overlayView.hidden && _overlayView.text.length > 0 && CGRectIntersectsRect(frame, _overlayView.frame)) {
        frame.origin.y = MAX(frame.origin.y, CGRectGetMaxY(_overlayView.frame) + 8.0);
    }
    _lowBalanceWarningView.frame = frame;
    if (!_lowBalanceWarningView.hidden && self.view.subviews.lastObject != _lowBalanceWarningView) {
        [self.view bringSubviewToFront:_lowBalanceWarningView];
    }
}

- (void)startBalanceMonitor {
    [self stopBalanceMonitorAndDismissWarning];
    __weak typeof(self) weakSelf = self;
    _balanceMonitor = [[FHStreamBalanceMonitor alloc] initWithHostAddress:self.streamConfig.host
                                                                httpsPort:self.streamConfig.httpsPort
                                                           warningHandler:^(NSInteger remainingMinutes) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s showLowBalanceWarningForMinutes:remainingMinutes];
    }];
    [_balanceMonitor start];
}

- (void)stopBalanceMonitorAndDismissWarning {
    [_balanceMonitor stop];
    _balanceMonitor = nil;
    [_lowBalanceWarningView dismissImmediately];
}

- (void)showLowBalanceWarningForMinutes:(NSInteger)minutes {
    if (_lowBalanceWarningView == nil) {
        _lowBalanceWarningView = [[FHLowBalanceWarningView alloc] initWithFrame:CGRectZero];
        _lowBalanceWarningView.userInteractionEnabled = NO;
        [self.view addSubview:_lowBalanceWarningView];
    }
    [self layoutLowBalanceWarningView];
    [_lowBalanceWarningView showWithRemainingMinutes:minutes];
    [self.view bringSubviewToFront:_lowBalanceWarningView];
}
#endif

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
#if !TARGET_OS_TV
        [self cancelPathMonitoringAndReconnect];
        [self stopBalanceMonitorAndDismissWarning];
        [self setStreamLandscapeLock:NO];
#endif
        [_controllerSupport cleanup];
#if !TARGET_OS_TV
        [[FHGamepadService shared] setStreamActive:NO];
#endif
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
#if !TARGET_OS_TV
    [self layoutLowBalanceWarningView];
#endif
}

- (void) returnToMainFrame {
#if !TARGET_OS_TV
    [self cancelPathMonitoringAndReconnect];
    [self stopBalanceMonitorAndDismissWarning];
    [self setStreamLandscapeLock:NO];
#endif
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [_balanceMonitor appWillResignActive];
#endif
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
#if !TARGET_OS_TV
    [_balanceMonitor appDidBecomeActive];
#endif
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

#if !TARGET_OS_TV
    [self cancelPathMonitoringAndReconnect];
    [self stopBalanceMonitorAndDismissWarning];
#endif
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
}

- (void)edgeSwiped {
    Log(LOG_I, @"User swiped to open stream menu");
#if !TARGET_OS_TV
    [self presentStreamPauseMenu];
#else
    [self returnToMainFrame];
#endif
}

#if !TARGET_OS_TV
- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (void)toggleStatsOverlayLive {
    if (_statsUpdateTimer != nil) {
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        [self updateOverlayText:nil];
    } else {
        _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                             target:self
                                                           selector:@selector(updateStatsOverlay)
                                                           userInfo:nil
                                                            repeats:YES];
        [self updateStatsOverlay];
    }
}

- (void)endActiveFogHubSessionAndExit {
    [[FHGamepadService shared] setStreamActive:NO];
    UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"Завершение сессии"
                                                                      message:@"Закрываю платную сессию на FogHub…"
                                                               preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    void (^closeWithId)(NSInteger) = ^(NSInteger targetSessionId) {
        [[FHClient shared] closeSession:targetSessionId completion:^(BOOL ok, NSString *message) {
            [progress dismissViewControllerAnimated:YES completion:^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s) return;
                if (!ok) {
                    UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"Не удалось завершить сессию"
                                                                                  message:(message.length ? message : @"Проверьте раздел «Сессии» в FogHub.")
                                                                           preferredStyle:UIAlertControllerStyleAlert];
                    [fail addAction:[UIAlertAction fh_actionWithTitle:@"Выйти в FogHub" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                        [s returnToMainFrame];
                        if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
                    }]];
                    [fail addAction:[UIAlertAction fh_actionWithTitle:@"Продолжить игру" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
                        [[FHGamepadService shared] setStreamActive:YES];
                    }]];
                    [s presentViewController:fail animated:YES completion:nil];
                    return;
                }
                [s returnToMainFrame];
                if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
            }];
        }];
    };
    [self presentViewController:progress animated:YES completion:^{
        __strong typeof(weakSelf) s0 = weakSelf;
        if (!s0) return;
        NSInteger knownSessionId = s0->_balanceMonitor ? s0->_balanceMonitor.resolvedSessionId : 0;
        if (knownSessionId > 0) {
            closeWithId(knownSessionId);
            return;
        }
        [[FHClient shared] fetchSessionsWithStatus:@1 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:10 expandReview:NO forceRefresh:YES completion:^(FHSessionListPage *pageResult, NSError *err) {
            FHSession *target = nil;
            NSString *hostAddr = [FHActions plainAddress:weakSelf.streamConfig.host];
            for (FHSession *ses in pageResult.items) {
                if (ses.active) {
                    NSString *cachedAddr = [FHActions plainAddress:[[FHClient shared] bestMoonlightAddress:ses.pcId]];
                    if (hostAddr.length > 0 && cachedAddr.length > 0 && [cachedAddr isEqualToString:hostAddr]) {
                        target = ses;
                        break;
                    }
                    if (!target) target = ses;
                }
            }
            if (!target) {
                [progress dismissViewControllerAnimated:YES completion:^{
                    __strong typeof(weakSelf) s = weakSelf;
                    if (!s) return;
                    [s returnToMainFrame];
                    if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
                }];
                return;
            }
            closeWithId(target.sessionId);
        }];
    }];
}

- (void)presentStreamPauseMenu {
    if (self.presentedViewController != nil) {
        return;
    }
    [[FHGamepadService shared] setStreamActive:NO];

    NSMutableArray<NSString *> *statusParts = [NSMutableArray array];
    if (_balanceMonitor != nil && _balanceMonitor.hasKnownRemaining) {
        NSInteger mins = _balanceMonitor.currentRemainingMinutes;
        if (mins >= 60) {
            [statusParts addObject:[NSString stringWithFormat:@"Осталось ~%ld ч %ld мин", (long)(mins / 60), (long)(mins % 60)]];
        } else {
            [statusParts addObject:[NSString stringWithFormat:@"Осталось ~%ld мин", (long)mins]];
        }
    }
    if ([FHClient shared].lastBalance.length > 0) {
        [statusParts addObject:[NSString stringWithFormat:@"баланс %@ ₽", [FHClient shared].lastBalance]];
    }
    NSString *msg = statusParts.count > 0
        ? [NSString stringWithFormat:@"%@\nОтключение видео не останавливает платную сессию.", [statusParts componentsJoinedByString:@" · "]]
        : @"Отключение видео не останавливает платную сессию на FogHub.";

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Пауза стрима"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Выйти в FogHub"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
        [weakSelf returnToMainFrame];
        if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Сменить игру на этом ПК"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
        [weakSelf returnToMainFrame];
    }]];
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Переподключить видео"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[FHGamepadService shared] setStreamActive:YES];
        [s scheduleReconnectAttempts];
    }]];

    NSInteger resolvedSessionId = _balanceMonitor ? _balanceMonitor.resolvedSessionId : 0;
    NSInteger resolvedPcId = _balanceMonitor ? _balanceMonitor.resolvedPcId : 0;
    if (resolvedPcId <= 0 && self.streamConfig.host.length > 0) {
        resolvedPcId = [[FHClient shared] pcIdForMoonlightAddress:self.streamConfig.host];
    }
    NSString *micURL = (resolvedSessionId > 0 ? [[FHClient shared] cachedMicrophoneURLForSession:resolvedSessionId] : nil)
        ?: (resolvedPcId > 0 ? [[FHClient shared] cachedMicrophoneURLForPc:resolvedPcId] : nil);
    if ([FHActions isValidMicrophoneURLString:micURL]) {
        [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Подключить микрофон"
                                                     style:UIAlertActionStyleDefault
                                                   handler:^(UIAlertAction *action) {
            __strong typeof(weakSelf) s = weakSelf;
            [[FHGamepadService shared] setStreamActive:YES];
            if (s) [FHActions openMicrophoneURLString:micURL from:s];
        }]];
    }

    NSString *statsTitle = (_statsUpdateTimer != nil) ? @"Скрыть статистику" : @"Показать статистику";
    [sheet addAction:[UIAlertAction fh_actionWithTitle:statsTitle
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
        [[FHGamepadService shared] setStreamActive:YES];
        [weakSelf toggleStatsOverlayLive];
    }]];
    if ([FHClient shared].hasStoredAuth) {
        [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Завершить платную сессию"
                                                     style:UIAlertActionStyleDestructive
                                                   handler:^(UIAlertAction *action) {
            [weakSelf endActiveFogHubSessionAndExit];
        }]];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Продолжить игру"
                                                 style:UIAlertActionStyleCancel
                                               handler:^(UIAlertAction *action) {
        [[FHGamepadService shared] setStreamActive:YES];
    }]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), 24.0, 1.0, 1.0);
    sheet.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionUp;
    [self presentViewController:sheet animated:YES completion:nil];
}
#endif

#if !TARGET_OS_TV
- (NSInteger)primaryInterfaceTypeForPath:(nw_path_t)path {
    if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) {
        return nw_interface_type_cellular;
    }
    if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) {
        return nw_interface_type_wifi;
    }
    if (nw_path_uses_interface_type(path, nw_interface_type_wired)) {
        return nw_interface_type_wired;
    }
    return nw_interface_type_other;
}

- (void)startPathMonitor {
    if (@available(iOS 12.0, *)) {
        if (_pathMonitor != nil) {
            return;
        }
        _pathMonitorFirstEvent = YES;
        _lastPathSatisfied = YES;
        _lastPrimaryInterfaceType = -1;
        _pathMonitorActive = YES;
        _pathMonitorQueue = dispatch_queue_create("org.moonlight.stream.pathmonitor", DISPATCH_QUEUE_SERIAL);
        nw_path_monitor_t monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, _pathMonitorQueue);
        __weak typeof(self) weakSelf = self;
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            __strong typeof(weakSelf) s = weakSelf;
            if (s == nil) {
                return;
            }
            BOOL satisfied = nw_path_get_status(path) == nw_path_status_satisfied;
            NSInteger primary = [s primaryInterfaceTypeForPath:path];
            if (s->_pathMonitorFirstEvent) {
                s->_pathMonitorFirstEvent = NO;
                s->_lastPathSatisfied = satisfied;
                s->_lastPrimaryInterfaceType = primary;
                return;
            }
            BOOL shouldReconnect = FHShouldReconnectForPathChange(satisfied, primary, s->_lastPathSatisfied, s->_lastPrimaryInterfaceType);
            s->_lastPathSatisfied = satisfied;
            s->_lastPrimaryInterfaceType = primary;
            if (!shouldReconnect) {
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf == nil || !strongSelf->_pathMonitorActive || strongSelf->_reconnecting || strongSelf->_streamMan == nil) {
                    return;
                }
                [strongSelf scheduleReconnectAttempts];
            });
        });
        _pathMonitor = monitor;
        nw_path_monitor_start(monitor);
    }
}

- (void)stopPathMonitor {
    if (@available(iOS 12.0, *)) {
        if (_pathMonitor != nil) {
            nw_path_monitor_cancel(_pathMonitor);
            _pathMonitor = nil;
        }
    }
    _pathMonitorActive = NO;
    _pathMonitorQueue = nil;
    _pathMonitorFirstEvent = NO;
}

- (void)cancelPathMonitoringAndReconnect {
    _reconnectGeneration++;
    _reconnecting = NO;
    [self stopPathMonitor];
}

- (void)scheduleReconnectAttempts {
    _reconnectGeneration++;
    _reconnecting = YES;
    _reconnectAttempts = 0;
    [self scheduleNextReconnectAttempt];
}

- (void)scheduleNextReconnectAttempt {
    NSTimeInterval delay = FHReconnectDelayForAttempt(_reconnectAttempts + 1);
    NSUInteger generation = _reconnectGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s == nil || generation != s->_reconnectGeneration || !s->_reconnecting) {
            return;
        }
        [s performReconnectAttempt];
    });
}

- (void)showReconnectingOverlay {
    [_stageLabel setText:@"Переподключение…"];
    [_stageLabel sizeToFit];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    _stageLabel.hidden = NO;
    [_spinner setHidden:NO];
    [_spinner startAnimating];
    [_overlayView setHidden:YES];
    [self.view bringSubviewToFront:_stageLabel];
    [self.view bringSubviewToFront:_spinner];
}

- (void)performReconnectAttempt {
    if (!_reconnecting) {
        return;
    }
    _reconnectAttempts++;
    [self showReconnectingOverlay];
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [_streamMan stopStream];
    NSUInteger generation = _reconnectGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s == nil || generation != s->_reconnectGeneration || !s->_reconnecting) {
            return;
        }
        [s startStreamManager];
    });
}

- (void)handleReconnectFailure {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleReconnectFailure];
        });
        return;
    }
    if (!_reconnecting) {
        return;
    }
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [self stopBalanceMonitorAndDismissWarning];
    if (_reconnectAttempts >= 3) {
        [self reconnectFailed];
        return;
    }
    [self scheduleNextReconnectAttempt];
}

- (void)reconnectFailed {
    [self cancelPathMonitoringAndReconnect];
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    __weak typeof(self) weakSelf = self;
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Ошибка подключения"
                                                                  message:@"Не удалось переподключиться после смены сети."
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        __strong typeof(weakSelf) s = weakSelf;
        [s returnToMainFrame];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
#endif

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        self->_reconnectAttempts = 0;
        self->_reconnectGeneration++;
        self->_reconnecting = NO;
        [self startPathMonitor];
#endif
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
#if !TARGET_OS_TV
        [self startBalanceMonitor];
#endif
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
#if !TARGET_OS_TV
    if (_reconnecting) {
        [self handleReconnectFailure];
        return;
    }
#endif
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        [self stopBalanceMonitorAndDismissWarning];
#endif
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Ошибка подключения";
            message = @"Текущая сеть блокирует порты для стрима. Попробуйте Wi-Fi или другую сеть.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Ошибка подключения";
                    message = @"Видеопоток от ПК не поступил.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nПроверьте сеть и порты:\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Ошибка подключения";
                    message = @"Сеть не справляется с потоком. Снизьте битрейт в настройках стрима или смените подключение.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Ошибка подключения";
                    message = @"Удалённый ПК прервал запуск стрима. Попробуйте подключиться ещё раз или выберите другой ПК.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Ошибка видеопотока";
                    message = @"ПК сообщил об ошибке кодирования видео. Попробуйте отключить HDR или изменить разрешение в настройках стрима.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Соединение разорвано";
                    message = [NSString stringWithFormat: @"Поток остановлен.\n\nКод ошибки: %@", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        NSString *ruStage = FHLocalizedStageName(stageName);
        NSString *text = [NSString stringWithFormat:@"Подключение: %@…", ruStage];
#else
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* text = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
#endif
        [self->_stageLabel setText:text];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
#if !TARGET_OS_TV
    if (_reconnecting) {
        [self handleReconnectFailure];
        return;
    }
#endif
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        [self stopBalanceMonitorAndDismissWarning];
#endif
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
#if !TARGET_OS_TV
        NSString* message = [NSString stringWithFormat:@"Этап «%@» завершился ошибкой %d", FHLocalizedStageName(stageName), errorCode];
#else
        NSString* message = [NSString stringWithFormat:@"Этап %s завершился ошибкой %d", stageName, errorCode];
#endif
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nПроверьте сеть и порты:\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nТекущая сеть блокирует подключение к игровому ПК."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Не удалось подключиться"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
#if !TARGET_OS_TV
    if (_reconnecting) {
        [self handleReconnectFailure];
        return;
    }
#endif
    
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        [self stopBalanceMonitorAndDismissWarning];
#endif
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Ошибка запуска"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Медленное соединение с ПК\nСнизьте битрейт в настройках"];
                }
                else {
                    [self updateOverlayText:@"Плохое соединение с ПК"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    [_spinner stopAnimating];
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
    [self layoutLowBalanceWarningView];
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
    [self layoutLowBalanceWarningView];
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
#if !TARGET_OS_TV
    [self presentStreamPauseMenu];
#else
    [self returnToMainFrame];
#endif
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

- (void)dealloc {
#if !TARGET_OS_TV
    [[FHGamepadService shared] setStreamActive:NO];
    [self cancelPathMonitoringAndReconnect];
    [_balanceMonitor stop];
    _balanceMonitor = nil;
    FHLowBalanceWarningView *warningView = _lowBalanceWarningView;
    _lowBalanceWarningView = nil;
    if (warningView != nil) {
        if ([NSThread isMainThread]) {
            [warningView dismissImmediately];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [warningView dismissImmediately];
            });
        }
    }
#endif
}

@end
