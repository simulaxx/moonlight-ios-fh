// FHViewController.m — GPLv3

#import "FHViewController.h"
#import "FHPcListViewController.h"
#import "FHPcViewController.h"
#import "FHProfileViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamesViewController.h"
#import "FHAutoPair.h"
#import "FHLogViewController.h"
#import "FHSessionsViewController.h"
#import "FHMyBookingsViewController.h"
#import "FHBalanceViewController.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import "FHImageCache.h"
#import "FHPcSorter.h"
#import "FHPingService.h"
#import "AppDelegate.h"
#import "SWRevealViewController.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import <VideoToolbox/VideoToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>
#import <math.h>

static NSString *const FHAppUpdateCheckerDidUpdateNotification = @"FHAppUpdateCheckerDidUpdateNotification";
static NSString *const FHPublicReleasesAPIURLString = @"https://api.github.com/repos/simulaxx/moonlight-ios-fh/releases/latest";
static NSString *const FHPublicReleasesFallbackURLString = @"https://github.com/simulaxx/moonlight-ios-fh/releases/latest";
static NSString *const FHInstallerRepoURLString = @"https://github.com/simulaxx/moonlight-fh-install";
static NSString *const FHPublicRepoURLString = @"https://github.com/simulaxx/moonlight-ios-fh";
static NSString *const FHUpstreamMoonlightRepoURLString = @"https://github.com/moonlight-stream/moonlight-ios";
static NSString *const FHFogHubSiteURLString = @"https://foghub.ru";
static NSString *const FHAuthorGitHubURLString = @"https://github.com/simulaxx";
static NSString *const FHAuthorTelegramURLString = @"https://t.me/simulaxx";
static NSString *const FHOnboardingCompletedKey = @"FHOnboardingCompleted_v1";

static NSString *FHCurrentAppVersion(void) {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return (ver.length > 0) ? ver : @"0";
}

static NSArray<NSNumber *> *FHVersionComponents(NSString *raw) {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    NSRange dash = [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"-+"]];
    if (dash.location != NSNotFound) s = [s substringToIndex:dash.location];
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@"."];
    NSMutableArray<NSNumber *> *nums = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *p in parts) {
        NSString *t = [p stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [nums addObject:@(t.length > 0 ? [t integerValue] : 0)];
    }
    if (nums.count == 0) [nums addObject:@0];
    return nums;
}

static NSComparisonResult FHCompareVersions(NSString *a, NSString *b) {
    NSArray<NSNumber *> *pa = FHVersionComponents(a);
    NSArray<NSNumber *> *pb = FHVersionComponents(b);
    NSUInteger count = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSInteger va = (i < pa.count) ? pa[i].integerValue : 0;
        NSInteger vb = (i < pb.count) ? pb[i].integerValue : 0;
        if (va < vb) return NSOrderedAscending;
        if (va > vb) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

static UIImage *FHRenderEmblemImage(CGFloat size, UIColor *color) {
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGFloat sc = size / 128.0;
        [color setFill];
        NSArray<NSArray<NSNumber *> *> *rects = @[
            @[@23, @40, @13, @48],
            @[@23, @40, @36, @12],
            @[@23, @59, @29, @11],
            @[@66, @40, @13, @48],
            @[@92, @40, @13, @48],
            @[@66, @58, @39, @12],
        ];
        for (NSArray<NSNumber *> *rc in rects) {
            CGRect f = CGRectMake(rc[0].doubleValue * sc, rc[1].doubleValue * sc, rc[2].doubleValue * sc, rc[3].doubleValue * sc);
            [[UIBezierPath bezierPathWithRoundedRect:f cornerRadius:2.0 * sc] fill];
        }
    }];
}

static void FHConfigureBackGlyph(UIViewController *vc) {
    if (vc.navigationController && vc.navigationController.viewControllers.firstObject != vc) {
        if ([FHGamepadService shared].isConnected) {
            vc.navigationItem.leftItemsSupplementBackButton = YES;
            if (!vc.navigationItem.leftBarButtonItem) {
                vc.navigationItem.leftBarButtonItem = [FHGamepadGlyphView backGlyphBarButtonItemWithTarget:nil selector:nil];
            }
        } else {
            vc.navigationItem.leftBarButtonItem = nil;
        }
    }
}

#pragma mark - FHAppUpdateChecker

@interface FHAppUpdateInfo : NSObject
@property (nonatomic, copy) NSString *currentVersion;
@property (nonatomic, copy) NSString *latestTag;
@property (nonatomic, copy, nullable) NSString *releaseTitle;
@property (nonatomic, copy, nullable) NSString *releaseNotes;
@property (nonatomic, strong) NSURL *releaseURL;
@property (nonatomic) BOOL hasUpdate;
@end

@implementation FHAppUpdateInfo
@end

@interface FHAppUpdateChecker : NSObject
@property (nonatomic, strong, nullable) FHAppUpdateInfo *latestInfo;
@property (nonatomic, strong, nullable) NSError *lastError;
@property (nonatomic, strong, nullable) NSDate *lastCheckedAt;
@property (nonatomic) BOOL checking;
+ (instancetype)shared;
- (void)checkForUpdatesForce:(BOOL)force
                  completion:(nullable void (^)(FHAppUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
@end

@implementation FHAppUpdateChecker

+ (instancetype)shared {
    static FHAppUpdateChecker *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [FHAppUpdateChecker new]; });
    return instance;
}

- (void)checkForUpdatesForce:(BOOL)force
                  completion:(nullable void (^)(FHAppUpdateInfo * _Nullable info, NSError * _Nullable error))completion {
    if (self.checking) {
        if (completion) completion(self.latestInfo, self.lastError);
        return;
    }
    if (!force && self.lastCheckedAt && [[NSDate date] timeIntervalSinceDate:self.lastCheckedAt] < 600.0) {
        if (completion) completion(self.latestInfo, self.lastError);
        return;
    }
    NSURL *url = [NSURL URLWithString:FHPublicReleasesAPIURLString];
    if (!url) {
        if (completion) completion(nil, nil);
        return;
    }
    self.checking = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:FHAppUpdateCheckerDidUpdateNotification object:self];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:10.0];
    req.HTTPMethod = @"GET";
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"FogHub-iOS" forHTTPHeaderField:@"User-Agent"];

    __weak FHAppUpdateChecker *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        FHAppUpdateInfo *parsed = nil;
        NSError *finalErr = error;
        if (!finalErr && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSInteger code = ((NSHTTPURLResponse *)response).statusCode;
            if (code < 200 || code >= 300) {
                finalErr = [NSError errorWithDomain:@"FHAppUpdateChecker"
                                               code:code
                                           userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld", (long)code]}];
            }
        }
        if (!finalErr && data.length > 0) {
            NSError *jsonErr = nil;
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
            if (jsonErr || ![json isKindOfClass:[NSDictionary class]]) {
                finalErr = jsonErr ?: [NSError errorWithDomain:@"FHAppUpdateChecker"
                                                          code:-1
                                                      userInfo:@{NSLocalizedDescriptionKey: @"Некорректный ответ GitHub"}];
            } else {
                NSDictionary *dict = (NSDictionary *)json;
                BOOL draft = [dict[@"draft"] isKindOfClass:[NSNumber class]] && [dict[@"draft"] boolValue];
                BOOL pre = [dict[@"prerelease"] isKindOfClass:[NSNumber class]] && [dict[@"prerelease"] boolValue];
                if (!draft && !pre) {
                    NSString *tag = [dict[@"tag_name"] isKindOfClass:[NSString class]] ? dict[@"tag_name"] : nil;
                    if (tag.length > 0) {
                        FHAppUpdateInfo *info = [FHAppUpdateInfo new];
                        info.currentVersion = FHCurrentAppVersion();
                        info.latestTag = tag;
                        info.releaseTitle = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : tag;
                        info.releaseNotes = [dict[@"body"] isKindOfClass:[NSString class]] ? dict[@"body"] : nil;
                        NSString *htmlURL = [dict[@"html_url"] isKindOfClass:[NSString class]] ? dict[@"html_url"] : FHPublicReleasesFallbackURLString;
                        info.releaseURL = [NSURL URLWithString:htmlURL] ?: [NSURL URLWithString:FHPublicReleasesFallbackURLString];
                        info.hasUpdate = (FHCompareVersions(tag, info.currentVersion) == NSOrderedDescending);
                        parsed = info;
                    }
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            FHAppUpdateChecker *s = weakSelf;
            if (!s) return;
            s.checking = NO;
            s.lastCheckedAt = [NSDate date];
            if (!finalErr && parsed) {
                s.latestInfo = parsed;
                s.lastError = nil;
            } else if (!finalErr) {
                s.lastError = nil;
            } else {
                s.lastError = finalErr;
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:FHAppUpdateCheckerDidUpdateNotification object:s];
            if (completion) completion(s.latestInfo, s.lastError);
        });
    }] resume];
}

@end

#pragma mark - FHStreamSettingsViewController

static const int kFHBitrateTable[] = {
    500, 1000, 1500, 2000, 2500, 3000, 4000, 5000, 6000, 7000,
    8000, 9000, 10000, 12000, 15000, 18000, 20000, 30000, 40000,
    50000, 60000, 70000, 80000, 100000, 120000, 150000,
};
static const NSInteger kFHBitrateCount = (NSInteger)(sizeof(kFHBitrateTable) / sizeof(*kFHBitrateTable));

typedef NS_ENUM(NSInteger, FHStreamSettingsSection) {
    FHStreamSettingsSectionPresets = 0,
    FHStreamSettingsSectionVideo,
    FHStreamSettingsSectionPacing,
    FHStreamSettingsSectionControls,
    FHStreamSettingsSectionCount,
};

@interface FHStreamSettingsViewController () <FHGamepadNavigable>
@property (nonatomic) NSInteger bitrate;
@property (nonatomic) NSInteger framerate;
@property (nonatomic) NSInteger resolutionIndex;
@property (nonatomic) NSInteger lastNonCustomResolutionIndex;
@property (nonatomic) CGSize customResolution;
@property (nonatomic) CGSize safeAreaRes;
@property (nonatomic) CGSize fullScreenRes;
@property (nonatomic) uint32_t preferredCodec;
@property (nonatomic) BOOL supports120Fps;
@property (nonatomic) BOOL supportsHEVC;
@property (nonatomic) BOOL supportsAV1;
@property (nonatomic) BOOL supportsHDR;
@property (nonatomic) BOOL enableHdr;
@property (nonatomic) BOOL useFramePacing;
@property (nonatomic) NSInteger frameBufferDepth;
@property (nonatomic) BOOL statsOverlay;
@property (nonatomic) BOOL audioOnPC;
@property (nonatomic) BOOL absoluteTouchMode;
@property (nonatomic) NSInteger onscreenControls;
@property (nonatomic) BOOL multiController;
@property (nonatomic) BOOL swapABXYButtons;
@property (nonatomic) BOOL btMouseSupport;
@property (nonatomic) BOOL optimizeGames;
@property (nonatomic, weak, nullable) UILabel *bitrateValueLabel;
@property (nonatomic, weak, nullable) UISlider *bitrateSlider;
@end

@implementation FHStreamSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (int)sliderIndexForBitrate:(NSInteger)bitrate {
    for (int i = 0; i < (int)kFHBitrateCount; i++) {
        if (bitrate <= kFHBitrateTable[i]) return i;
    }
    return (int)kFHBitrateCount - 1;
}

- (CGSize)resolutionForIndex:(NSInteger)idx {
    switch (idx) {
        case 0: return CGSizeMake(640, 360);
        case 1: return CGSizeMake(1280, 720);
        case 2: return CGSizeMake(1920, 1080);
        case 3: return CGSizeMake(3840, 2160);
        case 4: return self.safeAreaRes;
        case 5: return self.fullScreenRes;
        case 6: return self.customResolution;
        default: return CGSizeMake(1920, 1080);
    }
}

- (NSString *)resolutionTitleForIndex:(NSInteger)idx {
    switch (idx) {
        case 0: return @"360p (640×360)";
        case 1: return @"720p (1280×720)";
        case 2: return @"1080p (1920×1080)";
        case 3: return @"4K (3840×2160)";
        case 4: return [NSString stringWithFormat:@"С учётом выреза (%.0f×%.0f)", self.safeAreaRes.width, self.safeAreaRes.height];
        case 5: return [NSString stringWithFormat:@"Весь экран (%.0f×%.0f)", self.fullScreenRes.width, self.fullScreenRes.height];
        case 6:
            return (self.customResolution.width > 0 && self.customResolution.height > 0)
                ? [NSString stringWithFormat:@"Своё (%.0f×%.0f)", self.customResolution.width, self.customResolution.height]
                : @"Своё разрешение…";
        default: return @"1080p";
    }
}

- (NSString *)codecTitleForPref:(uint32_t)codec {
    switch (codec) {
        case CODEC_PREF_H264: return @"H.264";
        case CODEC_PREF_HEVC: return @"HEVC (H.265)";
        case CODEC_PREF_AV1: return @"AV1";
        default: return @"Авто";
    }
}

- (NSString *)onscreenControlsTitle:(NSInteger)val {
    switch (val) {
        case 0: return @"Выкл";
        case 1: return @"Авто";
        case 2: return @"Простые";
        case 3: return @"Полные";
        default: return @"Авто";
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Настройки стрима";
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Готово"
                                                                                  style:UIBarButtonItemStyleDone
                                                                                 target:self
                                                                                 action:@selector(closeTapped)];
    }

    UIWindow *window = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            window = ((UIWindowScene *)scene).windows.firstObject;
            break;
        }
    }
    CGRect wb = window ? window.bounds : [UIScreen mainScreen].bounds;
    CGFloat scale = window ? window.screen.scale : [UIScreen mainScreen].scale;
    CGFloat landW = MAX(wb.size.width, wb.size.height);
    CGFloat landH = MIN(wb.size.width, wb.size.height);
    CGFloat safeH = 0;
    if (window) {
        if (wb.size.width >= wb.size.height) {
            safeH = window.safeAreaInsets.left + window.safeAreaInsets.right;
        } else if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPhone && window.safeAreaInsets.bottom > 0) {
            safeH = 2.0 * window.safeAreaInsets.top;
        }
    }
    self.safeAreaRes = CGSizeMake(round((landW - safeH) * scale), round(landH * scale));
    self.fullScreenRes = CGSizeMake(round(landW * scale), round(landH * scale));

    self.supports120Fps = ([UIScreen mainScreen].maximumFramesPerSecond > 62);
    self.supportsHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC);
    self.supportsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1);
    self.supportsHDR = self.supportsHEVC && ((AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0);

    DataManager *dm = [[DataManager alloc] init];
    TemporarySettings *s = [dm getSettings];
    self.bitrate = kFHBitrateTable[[self sliderIndexForBitrate:[s.bitrate integerValue]]];
    self.framerate = [s.framerate integerValue];
    if (self.framerate != 30 && self.framerate != 60 && self.framerate != 120) self.framerate = 60;
    if (self.framerate == 120 && !self.supports120Fps) self.framerate = 60;

    NSInteger curW = [s.width integerValue];
    NSInteger curH = [s.height integerValue];
    self.resolutionIndex = 6;
    self.customResolution = CGSizeMake(curW, curH);
    for (NSInteger i = 0; i < 6; i++) {
        CGSize r = [self resolutionForIndex:i];
        if ((NSInteger)r.width == curW && (NSInteger)r.height == curH) {
            self.resolutionIndex = i;
            self.customResolution = CGSizeZero;
            break;
        }
    }
    self.lastNonCustomResolutionIndex = (self.resolutionIndex == 6) ? 2 : self.resolutionIndex;

    self.preferredCodec = s.preferredCodec;
    if (self.preferredCodec == CODEC_PREF_AV1 && !self.supportsAV1) self.preferredCodec = CODEC_PREF_AUTO;
    if (self.preferredCodec == CODEC_PREF_HEVC && !self.supportsHEVC) self.preferredCodec = CODEC_PREF_AUTO;

    self.enableHdr = self.supportsHDR && s.enableHdr;
    self.useFramePacing = s.useFramePacing;
    self.frameBufferDepth = s.frameBufferDepth;
    if (self.frameBufferDepth < 0 || self.frameBufferDepth > 3) self.frameBufferDepth = s.useFramePacing ? 1 : 0;
    self.statsOverlay = s.statsOverlay;
    self.audioOnPC = s.playAudioOnPC;
    self.absoluteTouchMode = s.absoluteTouchMode;
    self.onscreenControls = MAX(0, MIN(3, [s.onscreenControls integerValue]));
    self.multiController = s.multiController;
    self.swapABXYButtons = s.swapABXYButtons;
    self.btMouseSupport = s.btMouseSupport;
    self.optimizeGames = s.optimizeGames;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    FHConfigureBackGlyph(self);
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self saveSettings];
}

- (void)closeTapped {
    [self saveSettings];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)recalculateRecommendedBitrate {
    CGSize res = [self resolutionForIndex:self.resolutionIndex];
    NSInteger fps = self.framerate;
    float fpsFactor = (fps <= 60 ? (float)fps : (sqrtf((float)fps / 60.f) * 60.f)) / 30.f;
    struct { NSInteger pixels; int factor; } table[] = {
        { 640 * 360, 1 },
        { 854 * 480, 2 },
        { 1280 * 720, 5 },
        { 1920 * 1080, 10 },
        { 2560 * 1440, 20 },
        { 3840 * 2160, 40 },
        { -1, -1 },
    };
    float resFactor = 10.f;
    NSInteger pixels = (NSInteger)(res.width * res.height);
    for (int i = 0;; i++) {
        if (pixels == table[i].pixels) { resFactor = table[i].factor; break; }
        if (pixels < table[i].pixels) {
            if (i == 0) { resFactor = table[0].factor; }
            else {
                resFactor = ((float)(pixels - table[i - 1].pixels) / (table[i].pixels - table[i - 1].pixels))
                    * (table[i].factor - table[i - 1].factor) + table[i - 1].factor;
            }
            break;
        }
        if (table[i].pixels == -1) { resFactor = table[i - 1].factor; break; }
    }
    NSInteger rec = (NSInteger)round(resFactor * fpsFactor) * 1000;
    self.bitrate = kFHBitrateTable[[self sliderIndexForBitrate:MIN(rec, 100000)]];
    [self updateBitrateLabel];
    [self.bitrateSlider setValue:[self sliderIndexForBitrate:self.bitrate] animated:YES];
}

- (void)updateBitrateLabel {
    self.bitrateValueLabel.text = [NSString stringWithFormat:@"%.1f Мбит/с", self.bitrate / 1000.0];
}

- (void)saveSettings {
    CGSize res = [self resolutionForIndex:self.resolutionIndex];
    if (res.width <= 0 || res.height <= 0) res = CGSizeMake(1920, 1080);
    DataManager *dm = [[DataManager alloc] init];
    [dm saveSettingsWithBitrate:self.bitrate
                      framerate:self.framerate
                         height:(NSInteger)res.height
                          width:(NSInteger)res.width
                    audioConfig:2
               onscreenControls:self.onscreenControls
                  optimizeGames:self.optimizeGames
                multiController:self.multiController
                swapABXYButtons:self.swapABXYButtons
                      audioOnPC:self.audioOnPC
                 preferredCodec:self.preferredCodec
                 useFramePacing:self.useFramePacing
               frameBufferDepth:self.frameBufferDepth
                      enableHdr:self.enableHdr
                 btMouseSupport:self.btMouseSupport
              absoluteTouchMode:self.absoluteTouchMode
                   statsOverlay:self.statsOverlay];
}

- (void)bitrateSliderChanged:(UISlider *)slider {
    NSInteger idx = MAX(0, MIN(kFHBitrateCount - 1, (NSInteger)llroundf(slider.value)));
    self.bitrate = kFHBitrateTable[idx];
    [self updateBitrateLabel];
    [self saveSettings];
}

- (void)switchChanged:(UISwitch *)sw {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    switch (sw.tag) {
        case 1: self.enableHdr = sw.on; break;
        case 2: self.statsOverlay = sw.on; break;
        case 3: self.audioOnPC = sw.on; break;
        case 4: self.multiController = sw.on; break;
        case 5: self.swapABXYButtons = sw.on; break;
        case 6: self.btMouseSupport = sw.on; break;
        case 7: self.optimizeGames = sw.on; break;
        default: break;
    }
    [self saveSettings];
}

- (void)promptCustomResolution {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Своё разрешение"
                                                               message:@"Укажите ширину и высоту в пикселях (от 256 до 8192)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Ширина";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        if (self.customResolution.width > 0) tf.text = [NSString stringWithFormat:@"%.0f", self.customResolution.width];
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Высота";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        if (self.customResolution.height > 0) tf.text = [NSString stringWithFormat:@"%.0f", self.customResolution.height];
    }];
    __weak FHStreamSettingsViewController *weakSelf = self;
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Применить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        FHStreamSettingsViewController *s = weakSelf;
        if (!s || wa.textFields.count < 2) return;
        NSInteger w = [wa.textFields[0].text integerValue];
        NSInteger h = [wa.textFields[1].text integerValue];
        if (w <= 0 || h <= 0) return;
        NSInteger maxDim = s.supportsHEVC ? 8192 : 4096;
        w = MAX(256, MIN(maxDim, w));
        h = MAX(256, MIN(maxDim, h));
        s.customResolution = CGSizeMake(w, h);
        s.resolutionIndex = 6;
        [s recalculateRecommendedBitrate];
        [s saveSettings];
        [s.tableView reloadData];
    }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)showOptionSheetWithTitle:(NSString *)title
                         options:(NSArray<NSString *> *)options
                   disabledIndex:(NSInteger)disabledIndex
                        selected:(NSInteger)selected
                      sourceCell:(nullable UITableViewCell *)cell
                          onPick:(void (^)(NSInteger idx))onPick {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSInteger i = 0; i < (NSInteger)options.count; i++) {
        NSString *label = (i == selected) ? [NSString stringWithFormat:@"✓ %@", options[i]] : options[i];
        UIAlertAction *act = [UIAlertAction fh_actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            if (onPick) onPick(i);
        }];
        if (i == disabledIndex) act.enabled = NO;
        [sheet addAction:act];
    }
    [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)applyPresetIndex:(NSInteger)idx {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    if (idx == 0) {
        self.resolutionIndex = 1; // 720p
        self.framerate = 60;
        self.preferredCodec = CODEC_PREF_AUTO;
        self.enableHdr = NO;
        self.useFramePacing = NO;
        self.frameBufferDepth = 0;
        [self recalculateRecommendedBitrate];
        self.bitrate = kFHBitrateTable[[self sliderIndexForBitrate:10000]];
    } else if (idx == 1) {
        self.resolutionIndex = 2; // 1080p
        self.framerate = 60;
        self.preferredCodec = CODEC_PREF_AUTO;
        self.enableHdr = NO;
        self.useFramePacing = YES;
        self.frameBufferDepth = 1;
        [self recalculateRecommendedBitrate];
    } else {
        self.resolutionIndex = 4; // Safe area native
        self.framerate = self.supports120Fps ? 120 : 60;
        self.preferredCodec = self.supportsHEVC ? CODEC_PREF_HEVC : CODEC_PREF_AUTO;
        self.enableHdr = self.supportsHDR;
        self.useFramePacing = YES;
        self.frameBufferDepth = 1;
        [self recalculateRecommendedBitrate];
    }
    [self saveSettings];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHStreamSettingsSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHStreamSettingsSectionPresets: return 3;
        case FHStreamSettingsSectionVideo: return 5;
        case FHStreamSettingsSectionPacing: return 3;
        case FHStreamSettingsSectionControls: return 7;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHStreamSettingsSectionPresets: return @"Быстрые пресеты";
        case FHStreamSettingsSectionVideo: return @"Видео";
        case FHStreamSettingsSectionPacing: return @"Плавность и сеть";
        case FHStreamSettingsSectionControls: return @"Звук и управление";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == FHStreamSettingsSectionVideo) {
        CGSize r = [self resolutionForIndex:self.resolutionIndex];
        return [NSString stringWithFormat:@"Разрешение в игре: %.0f×%.0f. При смене разрешения или FPS битрейт подбирается автоматически.", r.width, r.height];
    }
    if (section == FHStreamSettingsSectionPacing) {
        return @"Буфер кадров 0 даёт минимальную задержку, а значения 1–3 сглаживают рывки при нестабильной сети.";
    }
    if (section == FHStreamSettingsSectionControls) {
        return @"Трекпад управляет курсором как на ноутбуке, прямой ввод переносит касание точно в точку нажатия.";
    }
    return nil;
}

- (UITableViewCell *)switchCellWithTitle:(NSString *)title subtitle:(nullable NSString *)subtitle tag:(NSInteger)tag on:(BOOL)on enabled:(BOOL)enabled {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"stSw"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"stSw"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = title;
    cfg.secondaryText = subtitle;
    cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
    cfg.textProperties.color = enabled ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    cell.contentConfiguration = cfg;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *sw = [UISwitch new];
    sw.on = on;
    sw.enabled = enabled;
    sw.tag = tag;
    sw.onTintColor = self.view.tintColor;
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}

- (UITableViewCell *)valueCellWithTitle:(NSString *)title value:(NSString *)value enabled:(BOOL)enabled {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"stVal"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"stVal"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
    cfg.text = title;
    cfg.secondaryText = value;
    cfg.textProperties.color = enabled ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    cell.contentConfiguration = cfg;
    cell.accessoryView = nil;
    cell.accessoryType = enabled ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.selectionStyle = enabled ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHStreamSettingsSectionPresets) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"stPre"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"stPre"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        if (ip.row == 0) {
            cfg.text = @"Мобильная сеть";
            cfg.secondaryText = @"720p · 60 FPS · 10 Мбит/с · минимальная задержка";
            cfg.image = [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"];
        } else if (ip.row == 1) {
            cfg.text = @"Сбалансированный";
            cfg.secondaryText = @"1080p · 60 FPS · плавное видео";
            cfg.image = [UIImage systemImageNamed:@"gauge.medium"];
        } else {
            cfg.text = @"Максимум качества";
            cfg.secondaryText = self.supports120Fps ? @"Экран устройства · 120 FPS · HEVC" : @"Экран устройства · 60 FPS · HEVC";
            cfg.image = [UIImage systemImageNamed:@"display"];
        }
        cfg.imageProperties.tintColor = self.view.tintColor;
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    if (ip.section == FHStreamSettingsSectionVideo) {
        if (ip.row == 0) return [self valueCellWithTitle:@"Разрешение" value:[self resolutionTitleForIndex:self.resolutionIndex] enabled:YES];
        if (ip.row == 1) return [self valueCellWithTitle:@"Частота кадров" value:[NSString stringWithFormat:@"%ld FPS", (long)self.framerate] enabled:YES];
        if (ip.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"stBit"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"stBit"];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                UILabel *titleLbl = [UILabel new];
                titleLbl.text = @"Битрейт";
                titleLbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
                UILabel *valLbl = [UILabel new];
                valLbl.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightMedium];
                valLbl.textColor = [UIColor secondaryLabelColor];
                valLbl.tag = 701;
                UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, valLbl]];
                top.distribution = UIStackViewDistributionEqualSpacing;
                UISlider *slider = [UISlider new];
                slider.minimumValue = 0;
                slider.maximumValue = (float)(kFHBitrateCount - 1);
                slider.minimumTrackTintColor = self.view.tintColor;
                slider.tag = 702;
                [slider addTarget:self action:@selector(bitrateSliderChanged:) forControlEvents:UIControlEventValueChanged];
                UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[top, slider]];
                stack.axis = UILayoutConstraintAxisVertical;
                stack.spacing = 8;
                stack.translatesAutoresizingMaskIntoConstraints = NO;
                [cell.contentView addSubview:stack];
                [NSLayoutConstraint activateConstraints:@[
                    [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
                    [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
                    [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                    [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                ]];
            }
            UILabel *valLbl = (UILabel *)[cell.contentView viewWithTag:701];
            UISlider *slider = (UISlider *)[cell.contentView viewWithTag:702];
            self.bitrateValueLabel = valLbl;
            self.bitrateSlider = slider;
            slider.value = (float)[self sliderIndexForBitrate:self.bitrate];
            [self updateBitrateLabel];
            return cell;
        }
        if (ip.row == 3) return [self valueCellWithTitle:@"Видеокодек" value:[self codecTitleForPref:self.preferredCodec] enabled:YES];
        return [self switchCellWithTitle:@"HDR"
                                subtitle:self.supportsHDR ? @"Расширенный динамический диапазон" : @"Не поддерживается экраном"
                                     tag:1
                                      on:self.enableHdr
                                 enabled:self.supportsHDR];
    }

    if (ip.section == FHStreamSettingsSectionPacing) {
        if (ip.row == 0) {
            return [self valueCellWithTitle:@"Режим кадров" value:(self.useFramePacing ? @"Плавное видео" : @"Низкая задержка") enabled:YES];
        }
        if (ip.row == 1) {
            return [self valueCellWithTitle:@"Буфер кадров" value:[NSString stringWithFormat:@"%ld", (long)self.frameBufferDepth] enabled:YES];
        }
        return [self switchCellWithTitle:@"Статистика поверх видео" subtitle:@"FPS, задержка и потери пакетов" tag:2 on:self.statsOverlay enabled:YES];
    }

    switch (ip.row) {
        case 0: return [self switchCellWithTitle:@"Звук на ПК" subtitle:@"Выводить звук еще и на хосте" tag:3 on:self.audioOnPC enabled:YES];
        case 1: return [self valueCellWithTitle:@"Режим касаний" value:(self.absoluteTouchMode ? @"Прямой ввод" : @"Трекпад") enabled:YES];
        case 2: return [self valueCellWithTitle:@"Экранные кнопки" value:[self onscreenControlsTitle:self.onscreenControls] enabled:!self.absoluteTouchMode];
        case 3: return [self switchCellWithTitle:@"Несколько геймпадов" subtitle:nil tag:4 on:self.multiController enabled:YES];
        case 4: return [self switchCellWithTitle:@"Поменять A/B и X/Y" subtitle:@"Раскладка Nintendo" tag:5 on:self.swapABXYButtons enabled:YES];
        case 5: return [self switchCellWithTitle:@"Мышь Bluetooth" subtitle:@"Поддержка Citrix X1" tag:6 on:self.btMouseSupport enabled:YES];
        default: return [self switchCellWithTitle:@"Оптимизация игр" subtitle:@"Подстраивать настройки под поток" tag:7 on:self.optimizeGames enabled:YES];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHStreamSettingsSectionPresets) {
        [self applyPresetIndex:ip.row];
        return;
    }
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
    __weak FHStreamSettingsViewController *weakSelf = self;

    if (ip.section == FHStreamSettingsSectionVideo) {
        if (ip.row == 0) {
            NSMutableArray<NSString *> *opts = [NSMutableArray array];
            for (NSInteger i = 0; i < 7; i++) [opts addObject:[self resolutionTitleForIndex:i]];
            [self showOptionSheetWithTitle:@"Разрешение" options:opts disabledIndex:(self.supportsHEVC ? -1 : 3) selected:self.resolutionIndex sourceCell:cell onPick:^(NSInteger idx) {
                FHStreamSettingsViewController *s = weakSelf;
                if (!s) return;
                if (idx == 6) {
                    [s promptCustomResolution];
                } else {
                    s.resolutionIndex = idx;
                    s.lastNonCustomResolutionIndex = idx;
                    [s recalculateRecommendedBitrate];
                    [s saveSettings];
                    [s.tableView reloadData];
                }
            }];
        } else if (ip.row == 1) {
            NSMutableArray<NSString *> *opts = [NSMutableArray arrayWithObjects:@"30 FPS", @"60 FPS", nil];
            NSMutableArray<NSNumber *> *vals = [NSMutableArray arrayWithObjects:@30, @60, nil];
            if (self.supports120Fps) { [opts addObject:@"120 FPS"]; [vals addObject:@120]; }
            NSInteger sel = [vals indexOfObject:@(self.framerate)];
            [self showOptionSheetWithTitle:@"Частота кадров" options:opts disabledIndex:-1 selected:(sel == NSNotFound ? 1 : sel) sourceCell:cell onPick:^(NSInteger idx) {
                FHStreamSettingsViewController *s = weakSelf;
                if (!s || (NSUInteger)idx >= vals.count) return;
                s.framerate = vals[idx].integerValue;
                [s recalculateRecommendedBitrate];
                [s saveSettings];
                [s.tableView reloadData];
            }];
        } else if (ip.row == 3) {
            NSMutableArray<NSString *> *opts = [NSMutableArray arrayWithObject:@"Авто"];
            NSMutableArray<NSNumber *> *vals = [NSMutableArray arrayWithObject:@(CODEC_PREF_AUTO)];
            [opts addObject:@"H.264"]; [vals addObject:@(CODEC_PREF_H264)];
            if (self.supportsHEVC) { [opts addObject:@"HEVC (H.265)"]; [vals addObject:@(CODEC_PREF_HEVC)]; }
            if (self.supportsAV1) { [opts addObject:@"AV1"]; [vals addObject:@(CODEC_PREF_AV1)]; }
            NSInteger sel = [vals indexOfObject:@(self.preferredCodec)];
            [self showOptionSheetWithTitle:@"Видеокодек" options:opts disabledIndex:-1 selected:(sel == NSNotFound ? 0 : sel) sourceCell:cell onPick:^(NSInteger idx) {
                FHStreamSettingsViewController *s = weakSelf;
                if (!s || (NSUInteger)idx >= vals.count) return;
                s.preferredCodec = (uint32_t)vals[idx].unsignedIntValue;
                [s saveSettings];
                [s.tableView reloadData];
            }];
        }
        return;
    }

    if (ip.section == FHStreamSettingsSectionPacing) {
        if (ip.row == 0) {
            [self showOptionSheetWithTitle:@"Режим кадров"
                                   options:@[@"Низкая задержка", @"Плавное видео"]
                             disabledIndex:-1
                                  selected:(self.useFramePacing ? 1 : 0)
                                sourceCell:cell
                                    onPick:^(NSInteger idx) {
                FHStreamSettingsViewController *s = weakSelf;
                if (!s) return;
                s.useFramePacing = (idx == 1);
                if (s.frameBufferDepth == 0 || s.frameBufferDepth == 1) {
                    s.frameBufferDepth = s.useFramePacing ? 1 : 0;
                }
                [s saveSettings];
                [s.tableView reloadData];
            }];
        } else if (ip.row == 1) {
            [self showOptionSheetWithTitle:@"Буфер кадров"
                                   options:@[@"0 (без буфера)", @"1 кадр", @"2 кадра", @"3 кадра"]
                             disabledIndex:-1
                                  selected:self.frameBufferDepth
                                sourceCell:cell
                                    onPick:^(NSInteger idx) {
                FHStreamSettingsViewController *s = weakSelf;
                if (!s) return;
                s.frameBufferDepth = idx;
                [s saveSettings];
                [s.tableView reloadData];
            }];
        }
        return;
    }

    if (ip.row == 1) {
        [self showOptionSheetWithTitle:@"Режим касаний"
                               options:@[@"Трекпад", @"Прямой ввод"]
                         disabledIndex:-1
                              selected:(self.absoluteTouchMode ? 1 : 0)
                            sourceCell:cell
                                onPick:^(NSInteger idx) {
            FHStreamSettingsViewController *s = weakSelf;
            if (!s) return;
            s.absoluteTouchMode = (idx == 1);
            [s saveSettings];
            [s.tableView reloadData];
        }];
    } else if (ip.row == 2 && !self.absoluteTouchMode) {
        [self showOptionSheetWithTitle:@"Экранные кнопки"
                               options:@[@"Выкл", @"Авто", @"Простые", @"Полные"]
                         disabledIndex:-1
                              selected:self.onscreenControls
                            sourceCell:cell
                                onPick:^(NSInteger idx) {
            FHStreamSettingsViewController *s = weakSelf;
            if (!s) return;
            s.onscreenControls = idx;
            [s saveSettings];
            [s.tableView reloadData];
        }];
    }
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionBack && self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        [self closeTapped];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    FHConfigureBackGlyph(self);
}

@end

#pragma mark - FHOnboardingViewController

@interface FHOnboardingViewController () <UIScrollViewDelegate, FHGamepadNavigable>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIPageControl *pageControl;
@property (nonatomic, strong) UIButton *skipButton;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *secondaryButton;
@property (nonatomic, strong) UIImageView *authIconView;
@property (nonatomic, strong) UILabel *authTitleLabel;
@property (nonatomic, strong) UILabel *authSubtitleLabel;
@property (nonatomic, weak, nullable) UIView *emblemBoxView;
@property (nonatomic, weak, nullable) UIView *previewBoxView;
@property (nonatomic, strong) NSArray<UIView *> *entranceViews;
@property (nonatomic, strong) NSArray<UIView *> *pageContainers;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) BOOL didAnimateEntrance;
@property (nonatomic) BOOL authCompleted;
@end

@implementation FHOnboardingViewController

+ (BOOL)shouldPresentOnLaunch {
    return ![[NSUserDefaults standardUserDefaults] boolForKey:FHOnboardingCompletedKey];
}

+ (void)markCompleted {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:FHOnboardingCompletedKey];
}

- (instancetype)init {
    if ((self = [super init])) {
        self.preferredContentSize = CGSizeMake(540.0, 640.0);
    }
    return self;
}

- (UIView *)makeFeatureRowWithSymbol:(NSString *)symbol title:(NSString *)title body:(NSString *)body {
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:26.0 weight:UIImageSymbolWeightMedium];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:symCfg]];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon.widthAnchor constraintEqualToConstant:34.0].active = YES;
    [icon.heightAnchor constraintEqualToConstant:34.0].active = YES;

    UILabel *t = [UILabel new];
    t.text = title;
    t.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleHeadline]
              scaledFontForFont:[UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold]];
    t.adjustsFontForContentSizeCategory = YES;
    t.textColor = [UIColor labelColor];
    t.numberOfLines = 0;

    UILabel *b = [UILabel new];
    b.text = body;
    b.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
              scaledFontForFont:[UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular]];
    b.adjustsFontForContentSizeCategory = YES;
    b.textColor = [UIColor secondaryLabelColor];
    b.numberOfLines = 0;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[t, b]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentTop;
    row.spacing = 16.0;
    return row;
}

- (UIView *)makePreviewContainer {
    UIView *box = [UIView new];
    box.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    box.layer.cornerRadius = 18.0;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.layer.borderWidth = 0.5;
    box.layer.borderColor = [UIColor separatorColor].CGColor;
    box.clipsToBounds = YES;

    UIView *dot = [UIView new];
    dot.backgroundColor = [UIColor systemGreenColor];
    dot.layer.cornerRadius = 4.0;
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    [dot.widthAnchor constraintEqualToConstant:8.0].active = YES;
    [dot.heightAnchor constraintEqualToConstant:8.0].active = YES;

    UILabel *pcTitle = [UILabel new];
    pcTitle.text = @"RTX 4080 · Москва";
    pcTitle.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    pcTitle.textColor = [UIColor labelColor];

    UILabel *pcPrice = [UILabel new];
    pcPrice.text = @"59 ₽/ч";
    pcPrice.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightSemibold];
    pcPrice.textColor = [UIColor labelColor];
    [pcPrice setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *pcTop = [[UIStackView alloc] initWithArrangedSubviews:@[dot, pcTitle, pcPrice]];
    pcTop.alignment = UIStackViewAlignmentCenter;
    pcTop.spacing = 8.0;

    UILabel *pcSub = [UILabel new];
    pcSub.text = @"Intel Core i7 · 14 мс · 30 мин бонус";
    pcSub.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightRegular];
    pcSub.textColor = [UIColor secondaryLabelColor];
    pcSub.numberOfLines = 0;

    UIStackView *row1 = [[UIStackView alloc] initWithArrangedSubviews:@[pcTop, pcSub]];
    row1.axis = UILayoutConstraintAxisVertical;
    row1.spacing = 4.0;
    row1.layoutMargins = UIEdgeInsetsMake(16.0, 16.0, 16.0, 16.0);
    row1.layoutMarginsRelativeArrangement = YES;

    UIView *divider = [UIView new];
    divider.backgroundColor = [UIColor separatorColor];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    [divider.heightAnchor constraintEqualToConstant:0.5].active = YES;

    UIImageView *slIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"slider.horizontal.3"]];
    slIcon.tintColor = [UIColor secondaryLabelColor];
    slIcon.contentMode = UIViewContentModeScaleAspectFit;
    slIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [slIcon.widthAnchor constraintEqualToConstant:18.0].active = YES;
    [slIcon.heightAnchor constraintEqualToConstant:18.0].active = YES;

    UILabel *stTitle = [UILabel new];
    stTitle.text = @"1080p · 120 FPS · HEVC";
    stTitle.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    stTitle.textColor = [UIColor labelColor];

    UILabel *stMode = [UILabel new];
    stMode.text = @"Низкая задержка";
    stMode.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    stMode.textColor = [UIColor secondaryLabelColor];
    [stMode setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *stTop = [[UIStackView alloc] initWithArrangedSubviews:@[slIcon, stTitle, stMode]];
    stTop.alignment = UIStackViewAlignmentCenter;
    stTop.spacing = 8.0;

    UILabel *stSub = [UILabel new];
    stSub.text = @"Контроль баланса работает прямо во время игры";
    stSub.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    stSub.textColor = [UIColor secondaryLabelColor];
    stSub.numberOfLines = 0;

    UIStackView *row2 = [[UIStackView alloc] initWithArrangedSubviews:@[stTop, stSub]];
    row2.axis = UILayoutConstraintAxisVertical;
    row2.spacing = 4.0;
    row2.layoutMargins = UIEdgeInsetsMake(16.0, 16.0, 16.0, 16.0);
    row2.layoutMarginsRelativeArrangement = YES;

    UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[row1, divider, row2]];
    col.axis = UILayoutConstraintAxisVertical;
    col.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:col];
    [NSLayoutConstraint activateConstraints:@[
        [col.topAnchor constraintEqualToAnchor:box.topAnchor],
        [col.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
        [col.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [col.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
    ]];
    return box;
}

- (UIView *)wrapPageColumn:(UIView *)content {
    UIView *page = [UIView new];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:content];
    NSLayoutConstraint *widthPref = [content.widthAnchor constraintEqualToAnchor:page.widthAnchor constant:-48.0];
    widthPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [content.centerXAnchor constraintEqualToAnchor:page.centerXAnchor],
        [content.centerYAnchor constraintEqualToAnchor:page.centerYAnchor],
        [content.leadingAnchor constraintGreaterThanOrEqualToAnchor:page.leadingAnchor constant:24.0],
        [content.trailingAnchor constraintLessThanOrEqualToAnchor:page.trailingAnchor constant:-24.0],
        [content.widthAnchor constraintLessThanOrEqualToConstant:440.0],
        widthPref,
        [content.topAnchor constraintGreaterThanOrEqualToAnchor:page.topAnchor constant:8.0],
        [content.bottomAnchor constraintLessThanOrEqualToAnchor:page.bottomAnchor constant:-8.0],
    ]];
    return page;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.skipButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *skipCfg = [UIButtonConfiguration plainButtonConfiguration];
    skipCfg.title = @"Пропустить";
    skipCfg.baseForegroundColor = [UIColor secondaryLabelColor];
    self.skipButton.configuration = skipCfg;
    self.skipButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.skipButton addTarget:self action:@selector(skipTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.skipButton];

    self.scrollView = [UIScrollView new];
    self.scrollView.pagingEnabled = YES;
    self.scrollView.showsHorizontalScrollIndicator = NO;
    self.scrollView.bounces = YES;
    self.scrollView.delegate = self;
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.scrollView];

    UIStackView *pagesStack = [UIStackView new];
    pagesStack.axis = UILayoutConstraintAxisHorizontal;
    pagesStack.distribution = UIStackViewDistributionFillEqually;
    pagesStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scrollView addSubview:pagesStack];

    // Страница 1
    UIView *emblemBox = [UIView new];
    self.emblemBoxView = emblemBox;
    emblemBox.backgroundColor = [UIColor colorWithRed:0.173 green:0.173 blue:0.180 alpha:1.0];
    emblemBox.layer.cornerRadius = 17.0;
    emblemBox.layer.cornerCurve = kCACornerCurveContinuous;
    emblemBox.layer.borderWidth = 0.5;
    emblemBox.layer.borderColor = [UIColor separatorColor].CGColor;
    emblemBox.translatesAutoresizingMaskIntoConstraints = NO;
    [emblemBox.widthAnchor constraintEqualToConstant:76.0].active = YES;
    [emblemBox.heightAnchor constraintEqualToConstant:76.0].active = YES;
    UIImageView *emblemIV = [[UIImageView alloc] initWithImage:FHRenderEmblemImage(56.0, [UIColor whiteColor])];
    emblemIV.translatesAutoresizingMaskIntoConstraints = NO;
    [emblemBox addSubview:emblemIV];
    [emblemIV.centerXAnchor constraintEqualToAnchor:emblemBox.centerXAnchor].active = YES;
    [emblemIV.centerYAnchor constraintEqualToAnchor:emblemBox.centerYAnchor].active = YES;

    UILabel *p1Title = [UILabel new];
    p1Title.text = @"FogHub";
    p1Title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle]
                    scaledFontForFont:[UIFont systemFontOfSize:32.0 weight:UIFontWeightBold]];
    p1Title.adjustsFontForContentSizeCategory = YES;
    p1Title.textColor = [UIColor labelColor];
    p1Title.textAlignment = NSTextAlignmentCenter;

    UILabel *p1Sub = [UILabel new];
    p1Sub.text = @"Игровые ПК в облаке на iPhone и iPad";
    p1Sub.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                  scaledFontForFont:[UIFont systemFontOfSize:16.0 weight:UIFontWeightRegular]];
    p1Sub.adjustsFontForContentSizeCategory = YES;
    p1Sub.textColor = [UIColor secondaryLabelColor];
    p1Sub.textAlignment = NSTextAlignmentCenter;
    p1Sub.numberOfLines = 0;

    UIStackView *p1Header = [[UIStackView alloc] initWithArrangedSubviews:@[emblemBox, p1Title, p1Sub]];
    p1Header.axis = UILayoutConstraintAxisVertical;
    p1Header.alignment = UIStackViewAlignmentCenter;
    p1Header.spacing = 10.0;
    [p1Header setCustomSpacing:18.0 afterView:emblemBox];

    UIView *f1 = [self makeFeatureRowWithSymbol:@"gamecontroller.fill"
                                          title:@"Каталог игр и ПК"
                                           body:@"Выбирайте игру, сравнивайте железо, мерчанта и бонусные минуты."];
    UIView *f2 = [self makeFeatureRowWithSymbol:@"speedometer"
                                          title:@"Пинг с устройства"
                                           body:@"Замер задержки идёт напрямую с вашего iPhone или iPad до каждого ПК."];
    UIView *f3 = [self makeFeatureRowWithSymbol:@"slider.horizontal.3"
                                          title:@"Настройки стрима"
                                           body:@"Разрешение до 4K, 120 FPS, HDR, битрейт и поддержка геймпада."];

    UIStackView *features = [[UIStackView alloc] initWithArrangedSubviews:@[f1, f2, f3]];
    features.axis = UILayoutConstraintAxisVertical;
    features.spacing = 20.0;

    UIStackView *p1Col = [[UIStackView alloc] initWithArrangedSubviews:@[p1Header, features]];
    p1Col.axis = UILayoutConstraintAxisVertical;
    p1Col.spacing = 36.0;
    self.entranceViews = @[p1Header, f1, f2, f3];

    // Страница 2
    UILabel *p2Title = [UILabel new];
    p2Title.text = @"Понятный запуск";
    p2Title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1]
                    scaledFontForFont:[UIFont systemFontOfSize:28.0 weight:UIFontWeightBold]];
    p2Title.adjustsFontForContentSizeCategory = YES;
    p2Title.textColor = [UIColor labelColor];
    p2Title.numberOfLines = 0;

    UILabel *p2Sub = [UILabel new];
    p2Sub.text = @"Сначала выберите игру или компьютер, затем подтвердите старт. Без вашего согласия списаний нет.";
    p2Sub.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
                  scaledFontForFont:[UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular]];
    p2Sub.adjustsFontForContentSizeCategory = YES;
    p2Sub.textColor = [UIColor secondaryLabelColor];
    p2Sub.numberOfLines = 0;

    UIStackView *p2Header = [[UIStackView alloc] initWithArrangedSubviews:@[p2Title, p2Sub]];
    p2Header.axis = UILayoutConstraintAxisVertical;
    p2Header.spacing = 8.0;

    UIView *previewBox = [self makePreviewContainer];
    self.previewBoxView = previewBox;
    UIStackView *p2Col = [[UIStackView alloc] initWithArrangedSubviews:@[p2Header, previewBox]];
    p2Col.axis = UILayoutConstraintAxisVertical;
    p2Col.spacing = 28.0;

    // Страница 3
    UIImageSymbolConfiguration *authSym = [UIImageSymbolConfiguration configurationWithPointSize:52.0 weight:UIImageSymbolWeightRegular];
    self.authIconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.crop.circle" withConfiguration:authSym]];
    self.authIconView.tintColor = self.view.tintColor;
    self.authIconView.contentMode = UIViewContentModeScaleAspectFit;
    self.authIconView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.authIconView.widthAnchor constraintEqualToConstant:64.0].active = YES;
    [self.authIconView.heightAnchor constraintEqualToConstant:64.0].active = YES;

    self.authTitleLabel = [UILabel new];
    self.authTitleLabel.text = @"Аккаунт FogHub";
    self.authTitleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle1]
                                scaledFontForFont:[UIFont systemFontOfSize:28.0 weight:UIFontWeightBold]];
    self.authTitleLabel.adjustsFontForContentSizeCategory = YES;
    self.authTitleLabel.textColor = [UIColor labelColor];
    self.authTitleLabel.textAlignment = NSTextAlignmentCenter;

    self.authSubtitleLabel = [UILabel new];
    self.authSubtitleLabel.text = @"Войдите, чтобы запускать компьютеры, видеть баланс и историю сессий. Войти можно и позже.";
    self.authSubtitleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
                                   scaledFontForFont:[UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular]];
    self.authSubtitleLabel.adjustsFontForContentSizeCategory = YES;
    self.authSubtitleLabel.textColor = [UIColor secondaryLabelColor];
    self.authSubtitleLabel.textAlignment = NSTextAlignmentCenter;
    self.authSubtitleLabel.numberOfLines = 0;

    UIStackView *p3Col = [[UIStackView alloc] initWithArrangedSubviews:@[self.authIconView, self.authTitleLabel, self.authSubtitleLabel]];
    p3Col.axis = UILayoutConstraintAxisVertical;
    p3Col.alignment = UIStackViewAlignmentCenter;
    p3Col.spacing = 12.0;
    [p3Col setCustomSpacing:18.0 afterView:self.authIconView];

    self.pageContainers = @[p1Col, p2Col, p3Col];
    [pagesStack addArrangedSubview:[self wrapPageColumn:p1Col]];
    [pagesStack addArrangedSubview:[self wrapPageColumn:p2Col]];
    [pagesStack addArrangedSubview:[self wrapPageColumn:p3Col]];

    UIView *footerTray = [UIView new];
    footerTray.backgroundColor = [UIColor systemBackgroundColor];
    footerTray.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:footerTray];

    UIView *trayLine = [UIView new];
    trayLine.backgroundColor = [UIColor separatorColor];
    trayLine.translatesAutoresizingMaskIntoConstraints = NO;
    [footerTray addSubview:trayLine];

    self.pageControl = [UIPageControl new];
    self.pageControl.numberOfPages = 3;
    self.pageControl.currentPage = 0;
    self.pageControl.currentPageIndicatorTintColor = [UIColor labelColor];
    self.pageControl.pageIndicatorTintColor = [UIColor quaternaryLabelColor];
    self.pageControl.userInteractionEnabled = NO;
    self.pageControl.translatesAutoresizingMaskIntoConstraints = NO;
    [footerTray addSubview:self.pageControl];

    UIButtonConfiguration *pCfg = [UIButtonConfiguration filledButtonConfiguration];
    pCfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    pCfg.buttonSize = UIButtonConfigurationSizeLarge;
    pCfg.title = @"Далее";
    self.primaryButton = [UIButton buttonWithConfiguration:pCfg primaryAction:nil];
    [self.primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:52.0].active = YES;
    [self.primaryButton addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *sCfg = [UIButtonConfiguration grayButtonConfiguration];
    sCfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    sCfg.buttonSize = UIButtonConfigurationSizeLarge;
    sCfg.title = @"Создать аккаунт";
    self.secondaryButton = [UIButton buttonWithConfiguration:sCfg primaryAction:nil];
    [self.secondaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:48.0].active = YES;
    [self.secondaryButton addTarget:self action:@selector(registerTapped) forControlEvents:UIControlEventTouchUpInside];
    self.secondaryButton.hidden = YES;

    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[self.primaryButton, self.secondaryButton]];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 10.0;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [footerTray addSubview:buttons];

    NSLayoutConstraint *btnWidthPref = [buttons.widthAnchor constraintEqualToAnchor:footerTray.widthAnchor constant:-48.0];
    btnWidthPref.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [self.skipButton.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8.0],
        [self.skipButton.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12.0],
        [self.skipButton.heightAnchor constraintGreaterThanOrEqualToConstant:44.0],

        [self.scrollView.topAnchor constraintEqualToAnchor:self.skipButton.bottomAnchor constant:4.0],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:footerTray.topAnchor],

        [pagesStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor],
        [pagesStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor],
        [pagesStack.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor],
        [pagesStack.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor],
        [pagesStack.heightAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.heightAnchor],
        [pagesStack.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor multiplier:3.0],

        [footerTray.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [footerTray.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [footerTray.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [trayLine.topAnchor constraintEqualToAnchor:footerTray.topAnchor],
        [trayLine.leadingAnchor constraintEqualToAnchor:footerTray.leadingAnchor],
        [trayLine.trailingAnchor constraintEqualToAnchor:footerTray.trailingAnchor],
        [trayLine.heightAnchor constraintEqualToConstant:0.5],

        [self.pageControl.topAnchor constraintEqualToAnchor:footerTray.topAnchor constant:12.0],
        [self.pageControl.centerXAnchor constraintEqualToAnchor:footerTray.centerXAnchor],

        [buttons.topAnchor constraintEqualToAnchor:self.pageControl.bottomAnchor constant:10.0],
        [buttons.centerXAnchor constraintEqualToAnchor:footerTray.centerXAnchor],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:footerTray.leadingAnchor constant:24.0],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:footerTray.trailingAnchor constant:-24.0],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:440.0],
        btnWidthPref,
        [buttons.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-16.0],
    ]];

    if (!UIAccessibilityIsReduceMotionEnabled()) {
        for (UIView *v in self.entranceViews) {
            v.alpha = 0.0;
            v.transform = CGAffineTransformMakeTranslation(0.0, 12.0);
        }
    }
    [self refreshControlsForPage:0];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.didAnimateEntrance) return;
    self.didAnimateEntrance = YES;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        for (UIView *v in self.entranceViews) {
            v.alpha = 1.0;
            v.transform = CGAffineTransformIdentity;
        }
        return;
    }
    for (NSUInteger i = 0; i < self.entranceViews.count; i++) {
        UIView *v = self.entranceViews[i];
        UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:0.42
                                                                           dampingRatio:0.88
                                                                             animations:^{
            v.alpha = 1.0;
            v.transform = CGAffineTransformIdentity;
        }];
        [anim startAnimationAfterDelay:0.05 * (NSTimeInterval)i];
    }
}

- (void)refreshControlsForPage:(NSInteger)page {
    self.currentPage = page;
    self.pageControl.currentPage = page;
    BOOL onLast = (page == 2);
    BOOL authed = [FHClient shared].hasStoredAuth;

    UIButtonConfiguration *pCfg = [self.primaryButton.configuration copy];
    UIButtonConfiguration *skipCfg = [self.skipButton.configuration copy];
    if (onLast) {
        if (authed) {
            pCfg.title = @"Начать";
            self.secondaryButton.hidden = YES;
            self.skipButton.hidden = YES;
            UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:52.0 weight:UIImageSymbolWeightRegular];
            self.authIconView.image = [UIImage systemImageNamed:@"checkmark.circle.fill" withConfiguration:sym];
            self.authIconView.tintColor = [UIColor systemGreenColor];
            NSString *login = [FHClient shared].currentUser.login;
            self.authTitleLabel.text = login.length > 0 ? [NSString stringWithFormat:@"Готово, %@", login] : @"Аккаунт подключён";
            self.authSubtitleLabel.text = @"Можно выбирать игру или компьютер и запускать стрим.";
        } else {
            pCfg.title = @"Войти";
            self.secondaryButton.hidden = NO;
            skipCfg.title = @"Позже";
            self.skipButton.hidden = NO;
            UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:52.0 weight:UIImageSymbolWeightRegular];
            self.authIconView.image = [UIImage systemImageNamed:@"person.crop.circle" withConfiguration:sym];
            self.authIconView.tintColor = self.view.tintColor;
            self.authTitleLabel.text = @"Аккаунт FogHub";
            self.authSubtitleLabel.text = @"Войдите, чтобы запускать компьютеры, видеть баланс и историю сессий. Войти можно и позже.";
        }
    } else {
        pCfg.title = @"Далее";
        self.secondaryButton.hidden = YES;
        skipCfg.title = @"Пропустить";
        self.skipButton.hidden = NO;
    }
    self.primaryButton.configuration = pCfg;
    self.skipButton.configuration = skipCfg;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    CGFloat w = scrollView.bounds.size.width;
    if (w <= 0) return;
    CGFloat pageFloat = scrollView.contentOffset.x / w;
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        for (NSUInteger i = 0; i < self.pageContainers.count; i++) {
            CGFloat dist = MIN(1.0, fabs((CGFloat)i - pageFloat));
            UIView *c = self.pageContainers[i];
            c.alpha = 1.0 - 0.35 * dist;
            c.transform = CGAffineTransformMakeTranslation(0.0, 8.0 * dist);
        }
    }
    NSInteger rounded = MAX(0, MIN(2, (NSInteger)llround(pageFloat)));
    if (rounded != self.currentPage) [self refreshControlsForPage:rounded];
}

- (void)finishOnboarding {
    [FHOnboardingViewController markCompleted];
    void (^cb)(BOOL) = self.onFinish;
    BOOL authed = self.authCompleted || [FHClient shared].hasStoredAuth;
    [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(authed); }];
}

- (void)skipTapped {
    [self finishOnboarding];
}

- (void)primaryTapped {
    if (self.currentPage < 2) {
        CGFloat nextX = self.scrollView.bounds.size.width * (CGFloat)(self.currentPage + 1);
        [self.scrollView setContentOffset:CGPointMake(nextX, 0) animated:YES];
        return;
    }
    if ([FHClient shared].hasStoredAuth) {
        [self finishOnboarding];
        return;
    }
    __weak FHOnboardingViewController *weakSelf = self;
    [FHActions presentLoginFrom:self completion:^(BOOL ok) {
        FHOnboardingViewController *s = weakSelf;
        if (!s || !ok) return;
        s.authCompleted = YES;
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        [s refreshControlsForPage:2];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf finishOnboarding];
        });
    }];
}

- (void)registerTapped {
    __weak FHOnboardingViewController *weakSelf = self;
    [FHActions presentRegistrationFrom:self completion:^(BOOL ok) {
        FHOnboardingViewController *s = weakSelf;
        if (!s || !ok) return;
        s.authCompleted = YES;
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        [s refreshControlsForPage:2];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf finishOnboarding];
        });
    }];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.emblemBoxView.layer.borderColor = [UIColor separatorColor].CGColor;
    self.previewBoxView.layer.borderColor = [UIColor separatorColor].CGColor;
}

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    if (direction == FHGamepadDirectionLeft && self.currentPage > 0) {
        CGFloat x = self.scrollView.bounds.size.width * (CGFloat)(self.currentPage - 1);
        [self.scrollView setContentOffset:CGPointMake(x, 0) animated:YES];
        return YES;
    }
    if (direction == FHGamepadDirectionRight && self.currentPage < 2) {
        CGFloat x = self.scrollView.bounds.size.width * (CGFloat)(self.currentPage + 1);
        [self.scrollView setContentOffset:CGPointMake(x, 0) animated:YES];
        return YES;
    }
    return NO;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionConfirm) {
        [self primaryTapped];
        return YES;
    }
    if (action == FHGamepadActionBack) {
        [self skipTapped];
        return YES;
    }
    if (action == FHGamepadActionSecondary && self.currentPage == 2 && !self.secondaryButton.hidden) {
        [self registerTapped];
        return YES;
    }
    return NO;
}

@end

#pragma mark - Home Helpers & Carousel

static UIFont *FHTabularRoundedFont(CGFloat size, UIFontWeight weight) {
    UIFont *sys = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor *rounded = [sys.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded] ?: sys.fontDescriptor;
    UIFontDescriptor *tabular = [rounded fontDescriptorByAddingAttributes:@{
        UIFontDescriptorFeatureSettingsAttribute: @[@{
            UIFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
            UIFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector),
        }]
    }];
    return [UIFont fontWithDescriptor:tabular size:size];
}

static UIImage *FHMakeSettingsIcon(NSString *symbolName, UIColor *bgColor) {
    CGSize sz = CGSizeMake(29.0, 29.0);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [bgColor setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, sz.width, sz.height) cornerRadius:7.0] fill];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium];
        UIImage *sym = [[UIImage systemImageNamed:symbolName withConfiguration:cfg] imageWithTintColor:[UIColor whiteColor] renderingMode:UIImageRenderingModeAlwaysOriginal];
        if (sym) {
            CGSize isz = sym.size;
            CGFloat maxSide = 18.0;
            CGFloat ratio = MIN(maxSide / MAX(isz.width, 1.0), maxSide / MAX(isz.height, 1.0));
            CGSize draw = CGSizeMake(isz.width * ratio, isz.height * ratio);
            [sym drawInRect:CGRectMake((sz.width - draw.width) / 2.0, (sz.height - draw.height) / 2.0, draw.width, draw.height)];
        }
    }];
}

static NSString *FHHomeGameMeta(FHGame *g) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (g.pcCount > 0) [parts addObject:[NSString stringWithFormat:@"%ld ПК", (long)g.pcCount]];
    if (g.launcherType.length > 0) [parts addObject:g.launcherType];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : @"Каталог";
}

@interface FHHomeGameCarouselCell : UICollectionViewCell
@property (nonatomic) NSInteger gameId;
@property (nonatomic) uint64_t artworkToken;
@property (nonatomic) BOOL hasLogoOverlay;
@property (nonatomic, strong, nullable) FHGame *boundGame;
@property (nonatomic, strong) UIView *artBox;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UIView *logoScrim;
@property (nonatomic, strong) UIImageView *logoView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
- (void)configureWithGame:(FHGame *)game;
- (void)refreshArtworkIfNeeded;
@end

@implementation FHHomeGameCarouselCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _artBox = [UIView new];
        _artBox.translatesAutoresizingMaskIntoConstraints = NO;
        _artBox.backgroundColor = [UIColor tertiarySystemFillColor];
        _artBox.layer.cornerRadius = 14.0;
        _artBox.layer.cornerCurve = kCACornerCurveContinuous;
        _artBox.layer.borderWidth = 0.5;
        _artBox.layer.borderColor = [UIColor separatorColor].CGColor;
        _artBox.clipsToBounds = YES;

        _coverView = [UIImageView new];
        _coverView.translatesAutoresizingMaskIntoConstraints = NO;
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        [_artBox addSubview:_coverView];

        _logoScrim = [UIView new];
        _logoScrim.translatesAutoresizingMaskIntoConstraints = NO;
        _logoScrim.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.26];
        _logoScrim.hidden = YES;
        [_artBox addSubview:_logoScrim];

        _logoView = [UIImageView new];
        _logoView.translatesAutoresizingMaskIntoConstraints = NO;
        _logoView.contentMode = UIViewContentModeScaleAspectFit;
        _logoView.layer.shadowColor = [UIColor blackColor].CGColor;
        _logoView.layer.shadowOpacity = 0.45;
        _logoView.layer.shadowRadius = 4.0;
        _logoView.layer.shadowOffset = CGSizeMake(0.0, 1.0);
        _logoView.hidden = YES;
        [_artBox addSubview:_logoView];

        _titleLabel = [UILabel new];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
                            scaledFontForFont:[UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold]];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        _subtitleLabel = [UILabel new];
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
                               scaledFontForFont:[UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular]];
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        [self.contentView addSubview:_artBox];
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_subtitleLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_artBox.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_artBox.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_artBox.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_artBox.heightAnchor constraintEqualToConstant:106.0],

            [_coverView.topAnchor constraintEqualToAnchor:_artBox.topAnchor],
            [_coverView.bottomAnchor constraintEqualToAnchor:_artBox.bottomAnchor],
            [_coverView.leadingAnchor constraintEqualToAnchor:_artBox.leadingAnchor],
            [_coverView.trailingAnchor constraintEqualToAnchor:_artBox.trailingAnchor],

            [_logoScrim.topAnchor constraintEqualToAnchor:_artBox.topAnchor],
            [_logoScrim.bottomAnchor constraintEqualToAnchor:_artBox.bottomAnchor],
            [_logoScrim.leadingAnchor constraintEqualToAnchor:_artBox.leadingAnchor],
            [_logoScrim.trailingAnchor constraintEqualToAnchor:_artBox.trailingAnchor],

            [_logoView.topAnchor constraintEqualToAnchor:_artBox.topAnchor constant:12.0],
            [_logoView.bottomAnchor constraintEqualToAnchor:_artBox.bottomAnchor constant:-12.0],
            [_logoView.leadingAnchor constraintEqualToAnchor:_artBox.leadingAnchor constant:16.0],
            [_logoView.trailingAnchor constraintEqualToAnchor:_artBox.trailingAnchor constant:-16.0],

            [_titleLabel.topAnchor constraintEqualToAnchor:_artBox.bottomAnchor constant:7.0],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2.0],

            [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2.0],
            [_subtitleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
            [_subtitleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2.0],
        ]];
    }
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    self.artBox.layer.borderColor = [UIColor separatorColor].CGColor;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.artworkToken++;
    self.gameId = 0;
    self.boundGame = nil;
    self.hasLogoOverlay = NO;
    self.coverView.image = nil;
    self.logoView.image = nil;
    self.logoView.hidden = YES;
    self.logoScrim.hidden = YES;
    self.titleLabel.text = nil;
    self.subtitleLabel.text = nil;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self fh_animateSpringPress:highlighted];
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

    __weak FHHomeGameCarouselCell *weakSelf = self;
    [[FHSteamMediaResolver shared] loadCardArtworkForGame:g completion:^(UIImage * _Nullable bg, UIImage * _Nullable logo) {
        FHHomeGameCarouselCell *c = weakSelf;
        if (!c || c.artworkToken != token || c.gameId != gid) return;
        if (!bg && c.coverView.image != nil) return;
        BOOL animate = (c.coverView.image == nil || (logo != nil && !c.hasLogoOverlay));
        [c applyBackground:bg logo:logo animated:animate];
    }];
}

- (void)configureWithGame:(FHGame *)g {
    self.boundGame = g;
    self.gameId = g.gameId;
    self.titleLabel.text = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
    self.subtitleLabel.text = FHHomeGameMeta(g);
    [self loadArtworkForGame:g forceReload:NO];
}

- (void)refreshArtworkIfNeeded {
    if (!self.boundGame || self.hasLogoOverlay) return;
    [self loadArtworkForGame:self.boundGame forceReload:YES];
}

@end

@interface FHHomeGameSkeletonCell : UICollectionViewCell
@property (nonatomic, strong) FHSkeletonBlockView *art;
@property (nonatomic, strong) FHSkeletonBlockView *t1;
@property (nonatomic, strong) FHSkeletonBlockView *t2;
@end

@implementation FHHomeGameSkeletonCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _art = [[FHSkeletonBlockView alloc] initWithCornerRadius:14.0];
        _t1 = [[FHSkeletonBlockView alloc] initWithCornerRadius:5.0];
        _t2 = [[FHSkeletonBlockView alloc] initWithCornerRadius:4.0];
        _art.translatesAutoresizingMaskIntoConstraints = NO;
        _t1.translatesAutoresizingMaskIntoConstraints = NO;
        _t2.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_art];
        [self.contentView addSubview:_t1];
        [self.contentView addSubview:_t2];
        [NSLayoutConstraint activateConstraints:@[
            [_art.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_art.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_art.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_art.heightAnchor constraintEqualToConstant:106.0],
            [_t1.topAnchor constraintEqualToAnchor:_art.bottomAnchor constant:8.0],
            [_t1.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
            [_t1.widthAnchor constraintEqualToConstant:148.0],
            [_t1.heightAnchor constraintEqualToConstant:14.0],
            [_t2.topAnchor constraintEqualToAnchor:_t1.bottomAnchor constant:6.0],
            [_t2.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2.0],
            [_t2.widthAnchor constraintEqualToConstant:92.0],
            [_t2.heightAnchor constraintEqualToConstant:11.0],
        ]];
    }
    return self;
}

- (void)restartShimmer {
    [self.art startShimmerIfNeeded];
    [self.t1 startShimmerIfNeeded];
    [self.t2 startShimmerIfNeeded];
}

@end

@interface FHHomeGamesCarouselRowCell : UITableViewCell <UICollectionViewDataSource, UICollectionViewDelegate>
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UICollectionViewFlowLayout *flowLayout;
@property (nonatomic, copy) NSArray<FHGame *> *games;
@property (nonatomic, copy) NSArray<NSNumber *> *appliedGameIds;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL appliedSkeleton;
@property (nonatomic, copy, nullable) void (^onSelectGame)(FHGame *game);
@property (nonatomic, copy, nullable) void (^onFindPcsForGame)(FHGame *game);
- (void)configureWithGames:(NSArray<FHGame *> *)games loading:(BOOL)loading;
- (void)refreshArtworkForVisibleCells;
@end

@implementation FHHomeGamesCarouselRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.separatorInset = UIEdgeInsetsMake(0.0, CGFLOAT_MAX, 0.0, 0.0);
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;

        _flowLayout = [UICollectionViewFlowLayout new];
        _flowLayout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
        _flowLayout.itemSize = CGSizeMake(224.0, 156.0);
        _flowLayout.minimumLineSpacing = 12.0;
        _flowLayout.sectionInset = UIEdgeInsetsMake(2.0, 0.0, 2.0, 0.0);

        _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_flowLayout];
        _collectionView.backgroundColor = [UIColor clearColor];
        _collectionView.showsHorizontalScrollIndicator = NO;
        _collectionView.alwaysBounceHorizontal = YES;
        _collectionView.decelerationRate = UIScrollViewDecelerationRateNormal;
        _collectionView.clipsToBounds = YES;
        _collectionView.dataSource = self;
        _collectionView.delegate = self;
        [_collectionView registerClass:[FHHomeGameCarouselCell class] forCellWithReuseIdentifier:@"game"];
        [_collectionView registerClass:[FHHomeGameSkeletonCell class] forCellWithReuseIdentifier:@"skel"];
        [self.contentView addSubview:_collectionView];

        _games = @[];
        _appliedGameIds = @[];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.clipsToBounds = NO;
    self.layer.masksToBounds = NO;
    self.layer.cornerRadius = 0.0;
    self.layer.mask = nil;
    self.contentView.clipsToBounds = NO;
    self.contentView.layer.masksToBounds = NO;
    self.contentView.layer.cornerRadius = 0.0;
    self.contentView.layer.mask = nil;

    CGFloat leftInset = 0.0;
    CGFloat rightInset = 0.0;
    if (self.superview && self.superview.bounds.size.width > self.bounds.size.width + 1.0) {
        leftInset = MAX(0.0, MIN(48.0, self.frame.origin.x));
        rightInset = MAX(0.0, MIN(48.0, self.superview.bounds.size.width - CGRectGetMaxX(self.frame)));
    }
    CGRect targetFrame = CGRectMake(-leftInset,
                                    0.0,
                                    self.contentView.bounds.size.width + leftInset + rightInset,
                                    self.contentView.bounds.size.height);
    if (!CGRectEqualToRect(self.collectionView.frame, targetFrame)) {
        self.collectionView.frame = targetFrame;
    }
    UIEdgeInsets targetInset = UIEdgeInsetsMake(2.0, leftInset, 2.0, rightInset);
    if (!UIEdgeInsetsEqualToEdgeInsets(self.flowLayout.sectionInset, targetInset)) {
        self.flowLayout.sectionInset = targetInset;
        [self.flowLayout invalidateLayout];
    }
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if ([super pointInside:point withEvent:event]) return YES;
    CGPoint ptInCV = [self convertPoint:point toView:self.collectionView];
    return CGRectContainsPoint(self.collectionView.bounds, ptInCV);
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) return nil;
    CGPoint ptInCV = [self convertPoint:point toView:self.collectionView];
    if (CGRectContainsPoint(self.collectionView.bounds, ptInCV)) {
        return [self.collectionView hitTest:ptInCV withEvent:event] ?: self.collectionView;
    }
    return [super hitTest:point withEvent:event];
}

- (void)configureWithGames:(NSArray<FHGame *> *)games loading:(BOOL)loading {
    NSArray<FHGame *> *list = games ?: @[];
    BOOL showSkeleton = (loading && list.count == 0);
    NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:list.count];
    for (FHGame *g in list) [ids addObject:@(g.gameId)];

    BOOL sameDataset = (self.appliedSkeleton == showSkeleton && [self.appliedGameIds isEqualToArray:ids]);
    self.games = list;
    self.loading = loading;
    if (sameDataset) return;

    self.appliedSkeleton = showSkeleton;
    self.appliedGameIds = ids;
    [self.collectionView reloadData];
}

- (void)refreshArtworkForVisibleCells {
    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if ([cell isKindOfClass:[FHHomeGameCarouselCell class]]) {
            [(FHHomeGameCarouselCell *)cell refreshArtworkIfNeeded];
        }
    }
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (self.loading && self.games.count == 0) return 3;
    return (NSInteger)self.games.count;
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)ip {
    if (self.loading && self.games.count == 0) {
        FHHomeGameSkeletonCell *sc = [collectionView dequeueReusableCellWithReuseIdentifier:@"skel" forIndexPath:ip];
        [sc restartShimmer];
        return sc;
    }
    FHHomeGameCarouselCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"game" forIndexPath:ip];
    [cell configureWithGame:self.games[ip.item]];
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)ip {
    if (self.loading && self.games.count == 0) return;
    if ((NSUInteger)ip.item < self.games.count && self.onSelectGame) {
        self.onSelectGame(self.games[ip.item]);
    }
}

- (nullable UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
              contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)ip
                                                   point:(CGPoint)point {
    if ((self.loading && self.games.count == 0) || (NSUInteger)ip.item >= self.games.count) return nil;
    FHGame *game = self.games[ip.item];
    __weak FHHomeGamesCarouselRowCell *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        if (weakSelf.onFindPcsForGame) {
            [actions addObject:[UIAction actionWithTitle:@"Найти ПК с этой игрой"
                                                   image:[UIImage systemImageNamed:@"desktopcomputer"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                if (weakSelf.onFindPcsForGame) weakSelf.onFindPcsForGame(game);
            }]];
        }
        [actions addObject:[UIAction actionWithTitle:@"Карточка игры"
                                               image:[UIImage systemImageNamed:@"info.circle"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            if (weakSelf.onSelectGame) weakSelf.onSelectGame(game);
        }]];
        return [UIMenu menuWithTitle:(game.name.length ? game.name : @"Игра") children:actions];
    }];
}

@end

@interface FHHomeSectionHeaderView : UITableViewHeaderFooterView
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy, nullable) void (^onAction)(void);
- (void)configureTitle:(NSString *)title actionTitle:(nullable NSString *)actionTitle onAction:(nullable void (^)(void))onAction;
@end

@implementation FHHomeSectionHeaderView

- (instancetype)initWithReuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithReuseIdentifier:reuseIdentifier])) {
        self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];

        _titleLabel = [UILabel new];
        _titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3]
                            scaledFontForFont:[UIFont systemFontOfSize:20.0 weight:UIFontWeightBold]];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];

        _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _actionButton.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
        [_actionButton addTarget:self action:@selector(actionTapped) forControlEvents:UIControlEventTouchUpInside];
        [_actionButton setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [_actionButton.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _actionButton]];
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 8.0;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:2.0],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-2.0],
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
        ]];
    }
    return self;
}

- (void)actionTapped {
    if (self.onAction) self.onAction();
}

- (void)configureTitle:(NSString *)title actionTitle:(nullable NSString *)actionTitle onAction:(nullable void (^)(void))onAction {
    self.titleLabel.text = title;
    self.onAction = onAction;
    if (actionTitle.length > 0 && onAction) {
        [self.actionButton setTitle:actionTitle forState:UIControlStateNormal];
        self.actionButton.hidden = NO;
    } else {
        self.actionButton.hidden = YES;
    }
}

@end

#pragma mark - FHViewController

static NSString * _Nullable FHSessionIncomeText(FHSession *s) {
    return [s formattedIncomeGamer];
}

static NSString *FHSessionPcLabel(FHSession *s) {
    if (s.pcName.length > 0) return s.pcName;
    if (s.pcId > 0) return [NSString stringWithFormat:@"ПК #%ld", (long)s.pcId];
    return [NSString stringWithFormat:@"Сессия #%ld", (long)s.sessionId];
}

typedef NS_ENUM(NSInteger, FHSection) {
    FHSectionUpdate = 0,
    FHSectionAccount,
    FHSectionActiveSession,
    FHSectionRecentPc,
    FHSectionMessages,
    FHSectionFeedError,
    FHSectionPopularGames,
    FHSectionAvailablePcs,
    FHSectionUnreviewed,
    FHSectionApp,
    FHSectionLogout,
    FHSectionCount,
};

@interface FHViewController () <FHGamepadNavigable>
@property (nonatomic) BOOL rootMode;
@property (nonatomic) BOOL hasStartedInitialLoad;
@property (nonatomic) BOOL updateBannerDismissed;
@property (nonatomic) BOOL loadingAccount;
@property (nonatomic) BOOL loadingGames;
@property (nonatomic) BOOL loadingPcs;
@property (nonatomic, strong) NSArray<NSNumber *> *visibleSections;
@property (nonatomic, strong) NSMutableArray<FHUserMessage *> *userMessages;
@property (nonatomic, strong) NSArray<FHSession *> *activeSessions;
@property (nonatomic, strong, nullable) FHSession *lastFinishedSession;
@property (nonatomic, strong) NSArray<FHSession *> *unreviewedSessions;
@property (nonatomic, strong) NSArray<FHGame *> *popularGames;
@property (nonatomic, strong) NSArray<FHPc *> *availablePcs;
@property (nonatomic, copy, nullable) NSString *feedError;
@property (nonatomic) NSInteger sessionsTotalCount;
@property (nonatomic, copy, nullable) NSString *sessionsError;
@property (nonatomic) BOOL needsManual2FA;
@property (nonatomic) NSUInteger accountRequestToken;
@property (nonatomic) NSUInteger feedRequestToken;
@property (nonatomic) NSInteger pendingBookPcId;
@property (nonatomic, copy, nullable) NSString *pendingBookPin;
@property (nonatomic) BOOL pendingPairActive;
@property (nonatomic) BOOL pendingPairBooked;
@end

@implementation FHViewController

+ (void)presentFrom:(UIViewController *)presenter {
    [self presentFrom:presenter bookPcId:0 pin:nil];
}

+ (void)presentFrom:(UIViewController *)presenter bookPcId:(NSInteger)pcId pin:(nullable NSString *)pin {
    FHViewController *vc = [[FHViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    vc.pendingBookPcId = pcId;
    vc.pendingBookPin = pin;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (instancetype)initAsRoot {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _rootMode = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"FogHub";
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.sectionHeaderTopPadding = 0.0;
    self.tableView.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, CGFLOAT_MIN)];
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 16.0)];
    [self.tableView registerClass:[FHHomeSectionHeaderView class] forHeaderFooterViewReuseIdentifier:@"fhHdr"];
    [self.tableView registerClass:[FHHomeGamesCarouselRowCell class] forCellReuseIdentifier:@"fhGamesRow"];

    self.visibleSections = @[];
    self.userMessages = [NSMutableArray array];
    self.activeSessions = @[];
    self.unreviewedSessions = @[];
    self.popularGames = @[];
    self.availablePcs = @[];
    self.sessionsTotalCount = -1;
    [self rebuildVisibleSections];

    if (self.rootMode) {
        self.navigationController.navigationBar.prefersLargeTitles = YES;
        UIBarButtonItem *settingsItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                                                         style:UIBarButtonItemStylePlain
                                                                        target:self
                                                                        action:@selector(openStreamSettingsTapped)];
        settingsItem.accessibilityLabel = @"Настройки стрима";
        self.navigationItem.leftBarButtonItem = settingsItem;
    } else {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemDone
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(close)];
    }
    [self updateRightBarButtons];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTapped) forControlEvents:UIControlEventValueChanged];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appUpdateDidChange:)
                                                 name:FHAppUpdateCheckerDidUpdateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(pingDidUpdate:)
                                                 name:FHPingUpdatedNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(authStateDidChange:)
                                                 name:FHAuthStateDidChangeNotification
                                               object:nil];
}

- (void)authStateDidChange:(NSNotification *)note {
    if (!self.hasStartedInitialLoad) return;
    [self reloadAccountForce:YES];
}

- (void)syncActiveSessionBadge {
    UIViewController *root = self.view.window.rootViewController;
    if ([root isKindOfClass:[FHRootContainerViewController class]]) {
        [(FHRootContainerViewController *)root updateActiveSessionBadgeCount:(NSInteger)self.activeSessions.count];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)rebuildVisibleSections {
    FHClient *c = [FHClient shared];
    NSMutableArray<NSNumber *> *secs = [NSMutableArray array];
    if (self.rootMode && [FHAppUpdateChecker shared].latestInfo.hasUpdate && !self.updateBannerDismissed) {
        [secs addObject:@(FHSectionUpdate)];
    }
    [secs addObject:@(FHSectionAccount)];
    if (c.hasStoredAuth && !self.needsManual2FA && self.activeSessions.count > 0) {
        [secs addObject:@(FHSectionActiveSession)];
    } else if (c.hasStoredAuth && !self.needsManual2FA && self.lastFinishedSession && self.lastFinishedSession.pcId > 0) {
        [secs addObject:@(FHSectionRecentPc)];
    }
    if (c.hasStoredAuth && self.userMessages.count > 0) {
        [secs addObject:@(FHSectionMessages)];
    }
    if (!self.loadingGames && !self.loadingPcs && self.popularGames.count == 0 && self.availablePcs.count == 0 && self.feedError.length > 0) {
        [secs addObject:@(FHSectionFeedError)];
    }
    if (self.loadingGames || self.popularGames.count > 0) {
        [secs addObject:@(FHSectionPopularGames)];
    }
    if (self.loadingPcs || self.availablePcs.count > 0) {
        [secs addObject:@(FHSectionAvailablePcs)];
    }
    if (c.hasStoredAuth && !self.needsManual2FA && (self.unreviewedSessions.count > 0 || self.sessionsError.length > 0)) {
        [secs addObject:@(FHSectionUnreviewed)];
    }
    [secs addObject:@(FHSectionApp)];
    if (c.hasStoredAuth) {
        [secs addObject:@(FHSectionLogout)];
    }
    self.visibleSections = secs;
}

- (FHSection)sectionKindAtIndex:(NSInteger)section {
    if (section < 0 || (NSUInteger)section >= self.visibleSections.count) return FHSectionCount;
    return (FHSection)self.visibleSections[(NSUInteger)section].integerValue;
}

- (NSInteger)indexForSectionKind:(FHSection)kind {
    NSUInteger idx = [self.visibleSections indexOfObject:@(kind)];
    return (idx == NSNotFound) ? NSNotFound : (NSInteger)idx;
}

- (void)reloadTableData {
    [self rebuildVisibleSections];
    [self.tableView reloadData];
}

- (void)refreshPopularGamesArtwork {
    NSInteger sec = [self indexForSectionKind:FHSectionPopularGames];
    if (sec == NSNotFound) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:sec]];
    if ([cell isKindOfClass:[FHHomeGamesCarouselRowCell class]]) {
        [(FHHomeGamesCarouselRowCell *)cell refreshArtworkForVisibleCells];
    }
}

- (void)appUpdateDidChange:(NSNotification *)note {
    [self reloadTableData];
}

- (void)pingDidUpdate:(NSNotification *)note {
    if (self.availablePcs.count == 0) return;
    NSInteger pcSec = [self indexForSectionKind:FHSectionAvailablePcs];
    if (pcSec == NSNotFound) return;
    NSNumber *pcIdNum = note.userInfo[@"pcId"];
    if (![pcIdNum isKindOfClass:[NSNumber class]]) return;
    NSInteger targetId = pcIdNum.integerValue;
    for (NSUInteger i = 0; i < self.availablePcs.count; i++) {
        if (self.availablePcs[i].pcId == targetId) {
            NSIndexPath *ip = [NSIndexPath indexPathForRow:(NSInteger)i inSection:pcSec];
            if ([self.tableView indexPathsForVisibleRows].count > 0 && [[self.tableView indexPathsForVisibleRows] containsObject:ip]) {
                [self.tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
            }
            break;
        }
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateRightBarButtons];
    if (!self.hasStartedInitialLoad) {
        self.hasStartedInitialLoad = YES;
        [self reloadAccountForce:NO];
        [self reloadFeedForce:NO];
    } else {
        [self reloadTableData];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.pendingBookPcId > 0) {
        NSInteger pcId = self.pendingBookPcId;
        NSString *pin = [self.pendingBookPin copy];
        self.pendingBookPcId = 0;
        self.pendingPairActive = YES;
        self.pendingPairBooked = NO;
        __weak FHViewController *weakSelf = self;
        [[FHClient shared] fetchPc:pcId completion:^(FHPc *pc, NSError *err) {
            FHViewController *s = weakSelf;
            if (!s) return;
            if (err || !pc || !s.view.window) {
                s.pendingPairActive = NO;
                if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
                if (s.view.window && err) {
                    [FHActions showError:err.localizedDescription ?: @"Не удалось загрузить карточку ПК для брони" from:s];
                }
                return;
            }
            [FHActions confirmBookPcId:pcId name:pc.name priceKopecks:pc.priceKopecks pin:pin from:s
                            completion:^(BOOL booked, NSString *address) {
                FHViewController *s2 = weakSelf;
                if (!s2) return;
                s2.pendingPairBooked = booked;
                s2.pendingPairActive = NO;
                if (!booked && [FHMoonlightBridge shared].cancelPendingPair) {
                    [FHMoonlightBridge shared].cancelPendingPair();
                }
                [s2 reloadAccountForce:YES];
            }];
        }];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.pendingPairActive && !self.pendingPairBooked &&
        self.navigationController.presentingViewController == nil && self.presentingViewController == nil) {
        self.pendingPairActive = NO;
        if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
    }
}

- (void)close {
    if (self.pendingPairActive && !self.pendingPairBooked) {
        self.pendingPairActive = NO;
        if ([FHMoonlightBridge shared].cancelPendingPair) [FHMoonlightBridge shared].cancelPendingPair();
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateRightBarButtons {
    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                 gamepadAction:FHGamepadActionRefresh
                                                                        target:self
                                                                      selector:@selector(refreshTapped)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItems = @[refresh];
}

- (void)openStreamSettingsTapped {
    FHStreamSettingsViewController *vc = [FHStreamSettingsViewController new];
    if (self.navigationController) {
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)openLogs {
    [FHLogViewController presentFrom:self];
}

- (void)openBalanceTapped {
    FHBalanceViewController *bal = [FHBalanceViewController new];
    __weak FHViewController *weakSelf = self;
    bal.onBalanceChange = ^{ [weakSelf reloadAccountForce:YES]; };
    [self.navigationController pushViewController:bal animated:YES];
}

- (void)openProfileTapped {
    FHProfileViewController *prof = [FHProfileViewController new];
    __weak FHViewController *weakSelf = self;
    prof.onUpdate = ^{ [weakSelf reloadAccountForce:YES]; };
    [self.navigationController pushViewController:prof animated:YES];
}

- (void)openBookingsTapped {
    FHMyBookingsViewController *vc = [FHMyBookingsViewController new];
    __weak FHViewController *weakSelf = self;
    vc.onChange = ^{ [weakSelf reloadAccountForce:YES]; };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openAllGamesTapped {
    if (self.onOpenAllGames) {
        self.onOpenAllGames();
        return;
    }
    FHGamesViewController *g = [[FHGamesViewController alloc] initForSearch];
    __weak FHViewController *weakSelf = self;
    g.onPick = ^(FHGame *game) {
        FHViewController *s = weakSelf;
        if (!s || !game) return;
        FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:game];
        listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccountForce:YES]; };
        [s.navigationController pushViewController:listVC animated:YES];
    };
    [self.navigationController pushViewController:g animated:YES];
}

- (void)openAllPcsTapped {
    if (self.onOpenAllPcs) {
        self.onOpenAllPcs();
        return;
    }
    FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:nil];
    __weak FHViewController *weakSelf = self;
    listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccountForce:YES]; };
    [self.navigationController pushViewController:listVC animated:YES];
}

- (void)openGameDetail:(FHGame *)game {
    FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:game];
    detail.pickButtonTitle = @"Найти ПК с этой игрой";
    __weak FHViewController *weakSelf = self;
    detail.onPick = ^(FHGame *picked) {
        FHViewController *s = weakSelf;
        if (!s || !picked) return;
        FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:picked];
        listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccountForce:YES]; };
        [s.navigationController pushViewController:listVC animated:YES];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)openPcDetail:(FHPc *)pc {
    FHPcViewController *vc = [[FHPcViewController alloc] initWithPc:pc];
    __weak FHViewController *weakSelf = self;
    vc.onChange = ^{
        [weakSelf reloadAccountForce:YES];
        [weakSelf reloadFeedForce:YES];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)loginTapped {
    __weak FHViewController *weakSelf = self;
    [FHActions presentLoginFrom:self completion:^(BOOL ok) {
        if (ok) [weakSelf reloadAccountForce:YES];
    }];
}

- (void)registerTapped {
    __weak FHViewController *weakSelf = self;
    [FHActions presentRegistrationFrom:self completion:^(BOOL ok) {
        if (ok) [weakSelf reloadAccountForce:YES];
    }];
}

- (void)restorePasswordTapped {
    [FHActions presentPasswordRestoreFrom:self initialLogin:nil completion:nil];
}

- (void)connectSessionButtonTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || (NSUInteger)idx >= self.activeSessions.count) return;
    FHSession *s = self.activeSessions[idx];
    if (s.pcId > 0) [FHActions openPcInMoonlight:s.pcId from:self completion:nil];
}

- (void)closeSessionAccessoryTapped:(UIButton *)sender {
    NSInteger tag = sender.tag;
    if (tag < 0 || (NSUInteger)tag >= self.activeSessions.count) return;
    FHSession *session = self.activeSessions[tag];
    __weak FHViewController *weakSelf = self;
    [FHActions confirmCloseSession:session from:self completion:^(BOOL ok) {
        if (ok) [weakSelf reloadAccountForce:YES];
    }];
}

- (void)refreshTapped {
    [self reloadAccountForce:YES];
    [self reloadFeedForce:YES];
}

- (void)reloadAll {
    [self reloadAccountForce:YES];
    [self reloadFeedForce:YES];
}

- (void)reloadAccount {
    [self reloadAccountForce:YES];
}

- (void)reloadFeedForce:(BOOL)force {
    NSUInteger token = ++self.feedRequestToken;
    self.loadingGames = (self.popularGames.count == 0 || force);
    self.loadingPcs = (self.availablePcs.count == 0 || force);
    if (force) self.feedError = nil;
    if (self.popularGames.count == 0 || self.availablePcs.count == 0) {
        [self reloadTableData];
    }

    __weak FHViewController *weakSelf = self;
    FHClient *c = [FHClient shared];

    [c fetchGamesWithMode:FHGameListModePopular name:nil page:1 perPage:12 forceRefresh:force
               completion:^(FHGameListPage * _Nullable pageResult, NSError * _Nullable error) {
        FHViewController *s = weakSelf;
        if (!s || s.feedRequestToken != token) return;
        s.loadingGames = NO;
        if (!error && pageResult.items.count > 0) {
            s.popularGames = pageResult.items;
            s.feedError = nil;
            [[FHSteamMediaResolver shared] resolveMediaForGames:s.popularGames completion:^{
                FHViewController *s2 = weakSelf;
                if (!s2 || s2.feedRequestToken != token) return;
                [s2 refreshPopularGamesArtwork];
            }];
        } else if (error && s.popularGames.count == 0) {
            s.feedError = error.localizedDescription ?: @"Не удалось загрузить каталог";
        }
        [s reloadTableData];
    }];

    [c fetchList:FHListModeAll page:1 perPage:12 search:nil regionId:nil gameId:nil expandGames:NO forceRefresh:force
      completion:^(FHPcListPage * _Nullable pageResult, NSError * _Nullable error) {
        FHViewController *s = weakSelf;
        if (!s || s.feedRequestToken != token) return;
        s.loadingPcs = NO;
        if (!error && pageResult.items.count > 0) {
            s.feedError = nil;
            NSMutableArray<FHPc *> *free = [NSMutableArray array];
            for (FHPc *pc in pageResult.items) {
                if (pc.bookable) [free addObject:pc];
            }
            NSArray<FHPc *> *pool = (free.count > 0) ? free : pageResult.items;
            NSArray<FHPc *> *sorted = [FHPcSorter sortPcs:pool sort:FHListSortDefault livePingByPcId:nil];
            NSUInteger limit = MIN(sorted.count, (NSUInteger)4);
            s.availablePcs = [sorted subarrayWithRange:NSMakeRange(0, limit)];
            NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:limit];
            for (FHPc *pc in s.availablePcs) [ids addObject:@(pc.pcId)];
            [[FHPingService shared] requestPcs:ids force:force];
        } else if (error && s.availablePcs.count == 0) {
            s.feedError = error.localizedDescription ?: @"Не удалось загрузить серверы";
        }
        [s reloadTableData];
    }];
}

- (void)reloadAccountForce:(BOOL)force {
    FHClient *c = [FHClient shared];
    NSUInteger token = ++self.accountRequestToken;
    [self updateRightBarButtons];
    if (!c.hasStoredAuth) {
        self.loadingAccount = NO;
        [self.userMessages removeAllObjects];
        self.activeSessions = @[];
        self.lastFinishedSession = nil;
        self.unreviewedSessions = @[];
        self.sessionsTotalCount = -1;
        self.sessionsError = nil;
        self.needsManual2FA = NO;
        [self syncActiveSessionBadge];
        [self.refreshControl endRefreshing];
        [self reloadTableData];
        return;
    }
    self.loadingAccount = (c.currentUser == nil);
    if (self.loadingAccount) [self reloadTableData];

    __weak FHViewController *weakSelf = self;
    [c fetchMeWithForceRefresh:force completion:^(FHUser *user, NSError *err) {
        FHViewController *s = weakSelf;
        if (!s || s.accountRequestToken != token) return;
        s.loadingAccount = NO;
        s.needsManual2FA = (err && [err.userInfo[FHRequires2FAErrorKey] boolValue] && c.pendingTwoFactorToken.length > 0);
        [s updateRightBarButtons];
        [s reloadTableData];
        if (err.code == 401 || s.needsManual2FA) {
            [s.refreshControl endRefreshing];
            return;
        }

        [c fetchUserMessagesWithCompletion:^(NSArray<FHUserMessage *> * _Nullable messages, NSError * _Nullable msgErr) {
            FHViewController *sm = weakSelf;
            if (!sm || sm.accountRequestToken != token || msgErr || messages.count == 0) return;
            BOOL added = NO;
            for (FHUserMessage *msg in messages) {
                BOOL exists = NO;
                for (FHUserMessage *existing in sm.userMessages) {
                    if ([existing.type isEqualToString:msg.type] && [existing.message isEqualToString:msg.message]) {
                        exists = YES;
                        break;
                    }
                }
                if (!exists) { [sm.userMessages addObject:msg]; added = YES; }
            }
            if (added) [sm reloadTableData];
        }];

        __block FHSessionListPage *activePage = nil;
        __block NSError *activeErr = nil;
        __block BOOL activeDone = NO;
        __block FHSessionListPage *finishedPage = nil;
        __block NSError *finishedErr = nil;
        __block BOOL finishedDone = NO;

        void (^applyResults)(void) = ^{
            FHViewController *s2 = weakSelf;
            if (!s2 || s2.accountRequestToken != token) return;
            if (activeDone && activePage) {
                s2.activeSessions = activePage.items ?: @[];
                [s2 syncActiveSessionBadge];
            }
            if (finishedDone && finishedPage) {
                s2.lastFinishedSession = finishedPage.items.firstObject;
                NSMutableArray<FHSession *> *unrev = [NSMutableArray array];
                for (FHSession *ses in finishedPage.items) {
                    if (!ses.active && !ses.hasReview && ses.review == nil) {
                        [unrev addObject:ses];
                        if (unrev.count >= 3) break;
                    }
                }
                s2.unreviewedSessions = unrev;
            }
            if (activePage && finishedPage && activePage.totalCount >= 0 && finishedPage.totalCount >= 0) {
                s2.sessionsTotalCount = activePage.totalCount + finishedPage.totalCount;
            }
            if (activePage && finishedPage) s2.sessionsError = nil;
            else if (activeErr || finishedErr) s2.sessionsError = (activeErr ?: finishedErr).localizedDescription ?: @"Не удалось загрузить сессии";
            if (activeDone && finishedDone) [s2.refreshControl endRefreshing];
            [s2 reloadTableData];
        };

        void (^onMain)(dispatch_block_t) = ^(dispatch_block_t blk) {
            if ([NSThread isMainThread]) blk();
            else dispatch_async(dispatch_get_main_queue(), blk);
        };

        [c fetchSessionsWithStatus:@1 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:20 expandReview:YES
                      forceRefresh:force completion:^(FHSessionListPage *pageResult, NSError *e1) {
            onMain(^{ activeDone = YES; activePage = pageResult; activeErr = e1; applyResults(); });
        }];
        [c fetchSessionsWithStatus:@2 pcId:nil gameId:nil dateStart:nil dateEnd:nil page:1 perPage:10 expandReview:YES
                      forceRefresh:force completion:^(FHSessionListPage *pageResult, NSError *e2) {
            onMain(^{ finishedDone = YES; finishedPage = pageResult; finishedErr = e2; applyResults(); });
        }];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.visibleSections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    FHClient *c = [FHClient shared];
    switch ([self sectionKindAtIndex:section]) {
        case FHSectionUpdate:
            return 1;
        case FHSectionAccount:
            return 1;
        case FHSectionActiveSession:
            return (NSInteger)self.activeSessions.count;
        case FHSectionRecentPc:
            return 1;
        case FHSectionMessages:
            return (NSInteger)self.userMessages.count + 1;
        case FHSectionFeedError:
            return 1;
        case FHSectionPopularGames:
            return 1;
        case FHSectionAvailablePcs:
            if (self.loadingPcs && self.availablePcs.count == 0) return 3;
            return (NSInteger)self.availablePcs.count;
        case FHSectionUnreviewed:
            return (NSInteger)self.unreviewedSessions.count + (self.sessionsError.length > 0 ? 1 : 0);
        case FHSectionApp:
            return (c.hasStoredAuth && !self.needsManual2FA) ? 4 : 3;
        case FHSectionLogout:
            return 1;
        default:
            return 0;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)ip {
    if ([self sectionKindAtIndex:ip.section] == FHSectionPopularGames) return 162.0;
    return UITableViewAutomaticDimension;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    FHSection kind = [self sectionKindAtIndex:section];
    if (kind == FHSectionPopularGames || kind == FHSectionAvailablePcs) return 40.0;
    if (kind == FHSectionMessages || kind == FHSectionUnreviewed || kind == FHSectionApp) return 32.0;
    if (section == 0) return 6.0;
    return CGFLOAT_MIN;
}

- (nullable UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    __weak FHViewController *weakSelf = self;
    FHSection kind = [self sectionKindAtIndex:section];
    if (kind == FHSectionPopularGames) {
        FHHomeSectionHeaderView *hdr = [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"fhHdr"];
        [hdr configureTitle:@"Популярные игры" actionTitle:@"Все ›" onAction:^{ [weakSelf openAllGamesTapped]; }];
        return hdr;
    }
    if (kind == FHSectionAvailablePcs) {
        FHHomeSectionHeaderView *hdr = [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"fhHdr"];
        [hdr configureTitle:@"Свободные ПК" actionTitle:@"Все ›" onAction:^{ [weakSelf openAllPcsTapped]; }];
        return hdr;
    }
    if (kind == FHSectionMessages || kind == FHSectionUnreviewed || kind == FHSectionApp) {
        return nil;
    }
    return [UIView new];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case FHSectionMessages: return @"Сообщения";
        case FHSectionUnreviewed: return @"Оцените игру";
        case FHSectionApp: return @"Приложение";
        default: return nil;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    FHSection kind = [self sectionKindAtIndex:section];
    if (kind == FHSectionAccount || kind == FHSectionLogout) return 12.0;
    return 14.0;
}

- (nullable UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    return [UIView new];
}

- (UITableViewCell *)accountCardCellForTableView:(UITableView *)tableView {
    FHClient *c = [FHClient shared];
    if (c.hasStoredAuth && self.loadingAccount && !c.currentUser) {
        return [FHSkeletonTableCell dequeueInTableView:tableView style:FHSkeletonStyleDetailRow];
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (!c.hasStoredAuth) {
        UILabel *title = [UILabel new];
        title.text = @"Войдите в FogHub";
        title.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        title.textColor = [UIColor labelColor];

        UILabel *sub = [UILabel new];
        sub.text = @"Баланс, брони и история сессий появятся после входа.";
        sub.font = [UIFont systemFontOfSize:14.0];
        sub.textColor = [UIColor secondaryLabelColor];
        sub.numberOfLines = 0;

        UIButtonConfiguration *inCfg = [UIButtonConfiguration filledButtonConfiguration];
        inCfg.title = @"Войти";
        inCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
        UIButton *inBtn = [UIButton buttonWithConfiguration:inCfg primaryAction:nil];
        [inBtn.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
        [inBtn addTarget:self action:@selector(loginTapped) forControlEvents:UIControlEventTouchUpInside];

        UIButtonConfiguration *regCfg = [UIButtonConfiguration grayButtonConfiguration];
        regCfg.title = @"Регистрация";
        regCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
        UIButton *regBtn = [UIButton buttonWithConfiguration:regCfg primaryAction:nil];
        [regBtn.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
        [regBtn addTarget:self action:@selector(registerTapped) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *btns = [[UIStackView alloc] initWithArrangedSubviews:@[inBtn, regBtn]];
        btns.spacing = 10.0;
        btns.distribution = UIStackViewDistributionFillEqually;

        UIButton *restoreBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [restoreBtn setTitle:@"Восстановить пароль" forState:UIControlStateNormal];
        restoreBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        restoreBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        [restoreBtn addTarget:self action:@selector(restorePasswordTapped) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub, btns, restoreBtn]];
        col.axis = UILayoutConstraintAxisVertical;
        col.spacing = 8.0;
        [col setCustomSpacing:3.0 afterView:title];
        col.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:col];
        [NSLayoutConstraint activateConstraints:@[
            [col.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12.0],
            [col.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8.0],
            [col.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [col.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
        ]];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (self.needsManual2FA) {
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"lock.shield.fill"];
        cfg.imageProperties.tintColor = self.view.tintColor;
        cfg.text = @"Подтвердите код 2FA";
        cfg.textProperties.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        cfg.secondaryText = @"Код отправлен в Telegram или VK";
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    FHUser *u = c.currentUser;
    UILabel *balLbl = [UILabel new];
    balLbl.text = c.lastBalance.length > 0 ? [NSString stringWithFormat:@"%@ ₽", c.lastBalance] : @"…";
    balLbl.font = FHTabularRoundedFont(22.0, UIFontWeightBold);
    balLbl.textColor = [UIColor labelColor];

    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (u.login.length > 0) [meta addObject:u.login];
    if (u.regionName.length > 0) [meta addObject:u.regionName];
    if (u && u.points > 0) [meta addObject:[NSString stringWithFormat:@"%ld очк.", (long)u.points]];
    UILabel *metaLbl = [UILabel new];
    metaLbl.text = meta.count > 0 ? [meta componentsJoinedByString:@" · "] : @"Открыть профиль";
    metaLbl.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    metaLbl.textColor = [UIColor secondaryLabelColor];
    metaLbl.lineBreakMode = NSLineBreakByTruncatingTail;

    UIStackView *leftCol = [[UIStackView alloc] initWithArrangedSubviews:@[balLbl, metaLbl]];
    leftCol.axis = UILayoutConstraintAxisVertical;
    leftCol.spacing = 2.0;

    UIButtonConfiguration *topupCfg = [UIButtonConfiguration tintedButtonConfiguration];
    topupCfg.title = @"Пополнить";
    topupCfg.buttonSize = UIButtonConfigurationSizeSmall;
    topupCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *topupBtn = [UIButton buttonWithConfiguration:topupCfg primaryAction:nil];
    [topupBtn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [topupBtn addTarget:self action:@selector(openBalanceTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[leftCol, topupBtn]];
    row.spacing = 12.0;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12.0],
        [row.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12.0],
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-8.0],
    ]];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (UITableViewCell *)activeSessionCellForSession:(FHSession *)s row:(NSInteger)row {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];

    UIView *dot = [UIView new];
    dot.backgroundColor = [UIColor systemGreenColor];
    dot.layer.cornerRadius = 4.0;
    dot.translatesAutoresizingMaskIntoConstraints = NO;
    [dot.widthAnchor constraintEqualToConstant:8.0].active = YES;
    [dot.heightAnchor constraintEqualToConstant:8.0].active = YES;

    UILabel *kicker = [UILabel new];
    kicker.text = @"АКТИВНАЯ СЕССИЯ";
    kicker.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    kicker.textColor = [UIColor systemGreenColor];

    UILabel *incomeLbl = [UILabel new];
    incomeLbl.text = FHSessionIncomeText(s) ?: (s.dateStart.length ? s.dateStart : @"");
    incomeLbl.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    incomeLbl.textColor = [UIColor secondaryLabelColor];
    [incomeLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[dot, kicker, incomeLbl]];
    topRow.alignment = UIStackViewAlignmentCenter;
    topRow.spacing = 6.0;

    NSString *pc = FHSessionPcLabel(s);
    UILabel *titleLbl = [UILabel new];
    titleLbl.text = s.gameName.length ? [NSString stringWithFormat:@"%@ · %@", s.gameName, pc] : pc;
    titleLbl.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
    titleLbl.textColor = [UIColor labelColor];
    titleLbl.numberOfLines = 2;

    NSMutableArray<NSString *> *subBits = [NSMutableArray array];
    if (s.statusText.length) [subBits addObject:s.statusText];
    if (s.dateStart.length) [subBits addObject:[NSString stringWithFormat:@"с %@", s.dateStart]];
    UILabel *subLbl = [UILabel new];
    subLbl.text = subBits.count ? [subBits componentsJoinedByString:@" · "] : @"Нажмите для деталей и действий";
    subLbl.font = [UIFont systemFontOfSize:14.0];
    subLbl.textColor = [UIColor secondaryLabelColor];

    UIButtonConfiguration *openCfg = [UIButtonConfiguration filledButtonConfiguration];
    openCfg.title = @"Подключиться";
    openCfg.image = [UIImage systemImageNamed:@"play.fill"];
    openCfg.imagePadding = 6.0;
    openCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    UIButton *openBtn = [UIButton buttonWithConfiguration:openCfg primaryAction:nil];
    [openBtn.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
    openBtn.tag = row;
    [openBtn addTarget:self action:@selector(connectSessionButtonTapped:) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *endCfg = [UIButtonConfiguration grayButtonConfiguration];
    endCfg.title = @"Завершить";
    endCfg.baseForegroundColor = [UIColor systemRedColor];
    endCfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    UIButton *endBtn = [UIButton buttonWithConfiguration:endCfg primaryAction:nil];
    [endBtn.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
    endBtn.tag = row;
    [endBtn addTarget:self action:@selector(closeSessionAccessoryTapped:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *btns = [[UIStackView alloc] initWithArrangedSubviews:@[openBtn, endBtn]];
    btns.spacing = 10.0;
    btns.distribution = UIStackViewDistributionFillEqually;

    UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[topRow, titleLbl, subLbl, btns]];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 6.0;
    [col setCustomSpacing:12.0 afterView:subLbl];
    col.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:col];
    [NSLayoutConstraint activateConstraints:@[
        [col.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:14.0],
        [col.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-14.0],
        [col.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [col.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
    ]];
    return cell;
}

- (UITableViewCell *)availablePcCellForPc:(FHPc *)pc tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fhHomePc"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"fhHomePc"];
        UIView *dot = [UIView new];
        dot.tag = 501;
        dot.layer.cornerRadius = 4.0;
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        [dot.widthAnchor constraintEqualToConstant:8.0].active = YES;
        [dot.heightAnchor constraintEqualToConstant:8.0].active = YES;

        UILabel *nameLbl = [UILabel new];
        nameLbl.tag = 502;
        nameLbl.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                        scaledFontForFont:[UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold]];
        nameLbl.adjustsFontForContentSizeCategory = YES;
        nameLbl.textColor = [UIColor labelColor];
        nameLbl.lineBreakMode = NSLineBreakByTruncatingTail;

        UILabel *metaLbl = [UILabel new];
        metaLbl.tag = 503;
        metaLbl.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
                        scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightRegular]];
        metaLbl.adjustsFontForContentSizeCategory = YES;
        metaLbl.textColor = [UIColor secondaryLabelColor];
        metaLbl.lineBreakMode = NSLineBreakByTruncatingTail;

        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[nameLbl, metaLbl]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 2.0;

        UILabel *priceLbl = [UILabel new];
        priceLbl.tag = 504;
        priceLbl.font = FHTabularRoundedFont(15.0, UIFontWeightSemibold);
        priceLbl.textColor = [UIColor labelColor];
        [priceLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [priceLbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dot, text, priceLbl]];
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 12.0;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12.0],
            [row.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12.0],
            [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-8.0],
        ]];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }

    UIView *dot = [cell.contentView viewWithTag:501];
    UILabel *nameLbl = (UILabel *)[cell.contentView viewWithTag:502];
    UILabel *metaLbl = (UILabel *)[cell.contentView viewWithTag:503];
    UILabel *priceLbl = (UILabel *)[cell.contentView viewWithTag:504];

    dot.backgroundColor = pc.bookable ? [UIColor systemGreenColor] : (pc.busy ? [UIColor systemRedColor] : [UIColor tertiaryLabelColor]);
    dot.isAccessibilityElement = YES;
    dot.accessibilityLabel = pc.bookable ? @"Свободен" : (pc.busy ? @"Занят" : @"Не в сети");
    nameLbl.text = pc.name.length > 0 ? pc.name : [NSString stringWithFormat:@"ПК #%ld", (long)pc.pcId];

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (pc.gpu.length > 0) [parts addObject:pc.gpu];
    if (pc.merchant.length > 0) [parts addObject:pc.merchant];
    FHPingResult *ping = [[FHPingService shared] resultForPc:pc.pcId];
    if (ping && ping.ms > 0) [parts addObject:[NSString stringWithFormat:@"%ld мс", (long)ping.ms]];
    else if (pc.siteLatencyMs > 0) [parts addObject:[NSString stringWithFormat:@"%ld мс", (long)pc.siteLatencyMs]];
    if (pc.bonusMinutes > 0) [parts addObject:[NSString stringWithFormat:@"+%ld мин", (long)pc.bonusMinutes]];
    metaLbl.text = parts.count > 0 ? [parts componentsJoinedByString:@" · "] : (pc.city ?: @"");
    priceLbl.text = (pc.priceKopecks > 0) ? [pc formattedPricePerHour] : @"-";
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    FHSection kind = [self sectionKindAtIndex:ip.section];
    if (kind == FHSectionUpdate) {
        FHAppUpdateInfo *info = [FHAppUpdateChecker shared].latestInfo;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"appUpdate"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"appUpdate"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
        cfg.imageProperties.tintColor = self.view.tintColor;
        cfg.text = [NSString stringWithFormat:@"Доступно обновление %@", info.latestTag ?: @""];
        cfg.textProperties.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        cfg.secondaryText = [NSString stringWithFormat:@"Установлена версия %@", info.currentVersion ?: FHCurrentAppVersion()];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (kind == FHSectionAccount) return [self accountCardCellForTableView:tableView];
    if (kind == FHSectionActiveSession) return [self activeSessionCellForSession:self.activeSessions[ip.row] row:ip.row];

    if (kind == FHSectionRecentPc) {
        FHSession *last = self.lastFinishedSession;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fhRecentPc"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"fhRecentPc"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"arrow.clockwise.circle.fill"];
        cfg.imageProperties.tintColor = self.view.tintColor;
        cfg.text = [NSString stringWithFormat:@"Снова на %@", FHSessionPcLabel(last)];
        cfg.textProperties.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                                   scaledFontForFont:[UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]];
        cfg.secondaryText = last.gameName.length ? [NSString stringWithFormat:@"Последняя игра: %@", last.gameName] : @"Быстрый возврат к недавнему ПК";
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (kind == FHSectionFeedError) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fhFeedErr"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"fhFeedErr"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.image = [UIImage systemImageNamed:@"wifi.exclamationmark"];
        cfg.imageProperties.tintColor = [UIColor systemOrangeColor];
        cfg.text = @"Нет связи с FogHub";
        cfg.secondaryText = [NSString stringWithFormat:@"%@ · нажмите, чтобы повторить", self.feedError ?: @"Проверьте интернет"];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cfg.secondaryTextProperties.numberOfLines = 0;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    if (kind == FHSectionPopularGames) {
        FHHomeGamesCarouselRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fhGamesRow" forIndexPath:ip];
        [cell configureWithGames:self.popularGames loading:self.loadingGames];
        __weak FHViewController *weakSelf = self;
        cell.onSelectGame = ^(FHGame *game) { [weakSelf openGameDetail:game]; };
        cell.onFindPcsForGame = ^(FHGame *game) {
            FHViewController *s = weakSelf;
            if (!s || !game) return;
            FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:game];
            listVC.onSessionOrBalanceChange = ^{ [weakSelf reloadAccountForce:YES]; };
            [s.navigationController pushViewController:listVC animated:YES];
        };
        return cell;
    }

    if (kind == FHSectionAvailablePcs) {
        if (self.loadingPcs && self.availablePcs.count == 0) {
            return [FHSkeletonTableCell dequeueInTableView:tableView style:FHSkeletonStylePcRow];
        }
        return [self availablePcCellForPc:self.availablePcs[ip.row] tableView:tableView];
    }

    if (kind == FHSectionMessages) {
        if ((NSUInteger)ip.row >= self.userMessages.count) {
            UITableViewCell *clearCell = [tableView dequeueReusableCellWithIdentifier:@"msgClear"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"msgClear"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = @"Скрыть сообщения";
            cfg.textProperties.color = [UIColor secondaryLabelColor];
            cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
            clearCell.contentConfiguration = cfg;
            clearCell.accessoryType = UITableViewCellAccessoryNone;
            return clearCell;
        }
        FHUserMessage *msg = self.userMessages[ip.row];
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"msgItem"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"msgItem"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.text = [msg localizedTypeTitle];
        cfg.secondaryText = msg.message;
        cfg.secondaryTextProperties.numberOfLines = 0;
        cfg.secondaryTextProperties.color = [UIColor labelColor];
        NSString *t = [msg.type lowercaseString];
        if ([t isEqualToString:@"balance"]) {
            cfg.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
            cfg.imageProperties.tintColor = [UIColor systemRedColor];
            cfg.textProperties.color = [UIColor systemRedColor];
        } else if ([t isEqualToString:@"saves"]) {
            cfg.image = [UIImage systemImageNamed:@"icloud"];
            cfg.imageProperties.tintColor = [UIColor systemOrangeColor];
            cfg.textProperties.color = [UIColor systemOrangeColor];
        } else {
            cfg.image = [UIImage systemImageNamed:@"bell.fill"];
            cfg.imageProperties.tintColor = self.view.tintColor;
        }
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    if (kind == FHSectionUnreviewed) {
        if ((NSUInteger)ip.row < self.unreviewedSessions.count) {
            FHSession *s = self.unreviewedSessions[ip.row];
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesReview"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesReview"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
            cfg.image = [UIImage systemImageNamed:@"star.fill"];
            cfg.imageProperties.tintColor = [UIColor systemOrangeColor];
            cfg.text = FHSessionPcLabel(s);
            NSMutableArray<NSString *> *bits = [NSMutableArray array];
            if (s.gameName.length) [bits addObject:s.gameName];
            if (s.dateStart.length) [bits addObject:s.dateStart];
            cfg.secondaryText = bits.count ? [bits componentsJoinedByString:@" · "] : @"Оставить отзыв";
            cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
            cell.contentConfiguration = cfg;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sesErr"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sesErr"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        cfg.text = @"Не удалось обновить сессии";
        cfg.textProperties.color = [UIColor systemRedColor];
        cfg.secondaryText = [NSString stringWithFormat:@"%@ · нажмите, чтобы повторить", self.sessionsError];
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    if (kind == FHSectionApp) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"appNav"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"appNav"];
        BOOL hasBookings = ([FHClient shared].hasStoredAuth && !self.needsManual2FA);
        NSInteger idx = hasBookings ? ip.row : (ip.row + 1);
        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        if (idx == 0) {
            cfg.text = @"Мои брони";
            cfg.secondaryText = nil;
            cfg.image = FHMakeSettingsIcon(@"calendar.badge.clock", [UIColor systemBlueColor]);
        } else if (idx == 1) {
            cfg.text = @"Настройки стрима";
            cfg.secondaryText = nil;
            cfg.image = FHMakeSettingsIcon(@"slider.horizontal.3", [UIColor systemGrayColor]);
        } else if (idx == 2) {
            FHAppUpdateInfo *info = [FHAppUpdateChecker shared].latestInfo;
            cfg.text = @"О приложении";
            cfg.secondaryText = info.hasUpdate ? info.latestTag : FHCurrentAppVersion();
            cfg.image = FHMakeSettingsIcon(@"info.circle", [UIColor systemBlueColor]);
        } else {
            cfg.text = @"Журнал диагностики";
            cfg.secondaryText = nil;
            cfg.image = FHMakeSettingsIcon(@"doc.text", [UIColor systemGray2Color]);
        }
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"logout"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"logout"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
    cfg.text = @"Выйти из аккаунта";
    cfg.textProperties.color = [UIColor systemRedColor];
    cfg.textProperties.alignment = UIListContentTextAlignmentCenter;
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHViewController *weakSelf = self;
    FHSection kind = [self sectionKindAtIndex:ip.section];

    if (kind == FHSectionUpdate) {
        FHAppUpdateInfo *info = [FHAppUpdateChecker shared].latestInfo;
        if (!info) return;
        NSString *title = info.releaseTitle.length > 0 ? info.releaseTitle : [NSString stringWithFormat:@"Обновление %@", info.latestTag];
        NSMutableString *msg = [NSMutableString stringWithFormat:@"Установлена версия %@, доступна %@.", info.currentVersion, info.latestTag];
        NSString *notes = [info.releaseNotes stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (notes.length > 0) {
            if (notes.length > 400) notes = [[notes substringToIndex:400] stringByAppendingString:@"…"];
            [msg appendFormat:@"\n\n%@", notes];
        }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Открыть релиз на GitHub" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            if (info.releaseURL) [[UIApplication sharedApplication] openURL:info.releaseURL options:@{} completionHandler:nil];
        }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Открыть установщик" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSURL *u = [NSURL URLWithString:FHInstallerRepoURLString];
            if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
        }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Скрыть" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHViewController *su = weakSelf;
            if (!su) return;
            su.updateBannerDismissed = YES;
            [su reloadTableData];
        }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    if (kind == FHSectionAccount) {
        FHClient *c = [FHClient shared];
        if (!c.hasStoredAuth || (self.loadingAccount && !c.currentUser)) return;
        if (self.needsManual2FA) {
            [FHActions present2FAFrom:self token:(c.pendingTwoFactorToken ?: @"") expiresIn:300
                              message:c.pendingTwoFactorMessage completion:^(BOOL ok) {
                if (ok) [weakSelf reloadAccountForce:YES];
            }];
        } else {
            [self openProfileTapped];
        }
        return;
    }

    if (kind == FHSectionActiveSession) {
        FHSession *s = self.activeSessions[ip.row];
        NSString *pc = FHSessionPcLabel(s);
        NSString *sheetMsg = s.gameName.length
            ? [NSString stringWithFormat:@"%@ · сессия #%ld", s.gameName, (long)s.sessionId]
            : [NSString stringWithFormat:@"Активная сессия #%ld", (long)s.sessionId];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:pc message:sheetMsg preferredStyle:UIAlertControllerStyleActionSheet];
        if (s.pcId > 0) {
            [a addAction:[UIAlertAction fh_actionWithTitle:@"Подключиться к ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                if (weakSelf) [FHActions openPcInMoonlight:s.pcId from:weakSelf completion:nil];
            }]];
            [a addAction:[UIAlertAction fh_actionWithTitle:@"Карточка ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                [[FHClient shared] fetchPcView:s.pcId expandGames:YES completion:^(FHPc *pcObj, NSError *pcErr) {
                    FHViewController *vc2 = weakSelf;
                    if (!vc2) return;
                    if (pcErr || !pcObj) { [FHActions showError:pcErr.localizedDescription ?: @"Не удалось загрузить карточку ПК" from:vc2]; return; }
                    [vc2 openPcDetail:pcObj];
                }];
            }]];
        }
        if (s.gameId && s.gameId.integerValue > 0) {
            NSInteger gameId = s.gameId.integerValue;
            [a addAction:[UIAlertAction fh_actionWithTitle:@"Карточка игры" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                [[FHClient shared] fetchGameView:gameId completion:^(FHGame *gameObj, NSError *gErr) {
                    FHViewController *vc2 = weakSelf;
                    if (!vc2) return;
                    if (gErr || !gameObj) { [FHActions showError:gErr.localizedDescription ?: @"Не удалось загрузить карточку игры" from:vc2]; return; }
                    [vc2 openGameDetail:gameObj];
                }];
            }]];
        }
        NSString *micURL = [[FHClient shared] cachedMicrophoneURLForSession:s.sessionId]
            ?: [[FHClient shared] cachedMicrophoneURLForPc:s.pcId];
        if ([FHActions isValidMicrophoneURLString:micURL]) {
            [a addAction:[UIAlertAction fh_actionWithTitle:@"Подключить микрофон" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                if (weakSelf) [FHActions openMicrophoneURLString:micURL from:weakSelf];
            }]];
        }
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Детали сессии" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            FHViewController *vc = weakSelf;
            if (!vc) return;
            FHSessionDetailViewController *detail = [[FHSessionDetailViewController alloc] initWithSession:s];
            detail.onChange = ^{ [weakSelf reloadAccountForce:YES]; };
            [vc.navigationController pushViewController:detail animated:YES];
        }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Завершить сессию" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            if (weakSelf) [FHActions confirmCloseSession:s from:weakSelf completion:^(BOOL ok) { if (ok) [weakSelf reloadAccountForce:YES]; }];
        }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
        a.popoverPresentationController.sourceView = cell ?: self.view;
        a.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
        [self presentViewController:a animated:YES completion:nil];
        return;
    }

    if (kind == FHSectionRecentPc) {
        FHSession *last = self.lastFinishedSession;
        if (last && last.pcId > 0) {
            NSNumber *gid = (last.gameId && last.gameId.integerValue > 0) ? last.gameId : nil;
            [FHAutoPair confirmAndRunForPcId:last.pcId name:FHSessionPcLabel(last) gameId:gid priceKopecks:0
                                        from:(self.navigationController ?: self) completion:^(BOOL booked) {
                if (booked) {
                    [weakSelf reloadAccountForce:YES];
                    [weakSelf reloadFeedForce:YES];
                }
            }];
        }
        return;
    }

    if (kind == FHSectionFeedError) {
        [self reloadFeedForce:YES];
        return;
    }

    if (kind == FHSectionAvailablePcs) {
        if ((NSUInteger)ip.row < self.availablePcs.count) {
            [self openPcDetail:self.availablePcs[ip.row]];
        }
        return;
    }

    if (kind == FHSectionMessages) {
        if ((NSUInteger)ip.row < self.userMessages.count) [self.userMessages removeObjectAtIndex:(NSUInteger)ip.row];
        else [self.userMessages removeAllObjects];
        [self reloadTableData];
        return;
    }

    if (kind == FHSectionUnreviewed) {
        if ((NSUInteger)ip.row < self.unreviewedSessions.count) {
            FHSession *s = self.unreviewedSessions[ip.row];
            [FHActions askRateSession:s.sessionId title:FHSessionPcLabel(s) from:self completion:^(BOOL ok) {
                if (ok) [weakSelf reloadAccountForce:YES];
            }];
        } else {
            [self reloadAccountForce:YES];
        }
        return;
    }

    if (kind == FHSectionApp) {
        BOOL hasBookings = ([FHClient shared].hasStoredAuth && !self.needsManual2FA);
        NSInteger idx = hasBookings ? ip.row : (ip.row + 1);
        if (idx == 0) [self openBookingsTapped];
        else if (idx == 1) [self openStreamSettingsTapped];
        else if (idx == 2) [self.navigationController pushViewController:[FHAboutViewController new] animated:YES];
        else [self openLogs];
        return;
    }

    if (kind == FHSectionLogout) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Выйти из аккаунта?" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Выйти" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHViewController *s = weakSelf;
            if (!s) return;
            s.accountRequestToken++;
            [[FHClient shared] logout];
            [s.userMessages removeAllObjects];
            s.activeSessions = @[];
            s.lastFinishedSession = nil;
            s.unreviewedSessions = @[];
            s.sessionsTotalCount = -1;
            s.sessionsError = nil;
            s.needsManual2FA = NO;
            [s updateRightBarButtons];
            [s reloadTableData];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    }
}

- (nullable UIContextMenuConfiguration *)tableView:(UITableView *)tableView
         contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                             point:(CGPoint)point {
    if ([self sectionKindAtIndex:indexPath.section] != FHSectionAvailablePcs) return nil;
    if ((NSUInteger)indexPath.row >= self.availablePcs.count) return nil;
    FHPc *pc = self.availablePcs[indexPath.row];
    __weak FHViewController *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        if (pc.bookable) {
            [actions addObject:[UIAction actionWithTitle:@"Забронировать и подключить"
                                                   image:[UIImage systemImageNamed:@"play.fill"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                FHViewController *s = weakSelf;
                if (!s) return;
                [FHAutoPair confirmAndRunForPcId:pc.pcId name:pc.name gameId:nil priceKopecks:pc.priceKopecks from:(s.navigationController ?: s) completion:^(BOOL booked) {
                    if (booked) {
                        [s reloadAccountForce:YES];
                        [s reloadFeedForce:YES];
                    }
                }];
            }]];
        }
        [actions addObject:[UIAction actionWithTitle:@"Замерить пинг"
                                               image:[UIImage systemImageNamed:@"wifi"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [[FHPingService shared] requestPcs:@[@(pc.pcId)] force:YES];
        }]];
        [actions addObject:[UIAction actionWithTitle:@"Карточка ПК"
                                               image:[UIImage systemImageNamed:@"desktopcomputer"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [weakSelf openPcDetail:pc];
        }]];
        return [UIMenu menuWithTitle:(pc.name.length ? pc.name : @"Компьютер") children:actions];
    }];
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionRefresh: [self refreshTapped]; return YES;
        case FHGamepadActionMenu: [self openLogs]; return YES;
        case FHGamepadActionBack: if (self.rootMode) return NO; [self close]; return YES;
        default: return NO;
    }
}

- (void)fh_gamepadStateDidChange {
    [self reloadTableData];
}

@end

#pragma mark - FHAboutViewController

typedef NS_ENUM(NSInteger, FHAboutSection) {
    FHAboutSectionApp = 0,
    FHAboutSectionLinks,
    FHAboutSectionAuthor,
    FHAboutSectionCount,
};

@interface FHAboutViewController () <FHGamepadNavigable>
@property (nonatomic, copy, nullable) NSString *cacheSizeText;
@property (nonatomic) BOOL clearingCache;
@end

@implementation FHAboutViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"О приложении";
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    FHConfigureBackGlyph(self);
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(updateInfoChanged:)
                                                 name:FHAppUpdateCheckerDidUpdateNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    FHConfigureBackGlyph(self);
    [self refreshCacheSize];
    [self.tableView reloadData];
}

- (void)refreshCacheSize {
    __weak FHAboutViewController *weakSelf = self;
    [[FHImageCache shared] diskCacheSizeWithCompletion:^(unsigned long long bytes) {
        FHAboutViewController *s = weakSelf;
        if (!s) return;
        s.cacheSizeText = (bytes == 0)
            ? @"Пусто"
            : [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
        [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHAboutSectionApp] withRowAnimation:UITableViewRowAnimationNone];
    }];
}

- (void)updateInfoChanged:(NSNotification *)note {
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHAboutSectionApp] withRowAnimation:UITableViewRowAnimationNone];
}

- (void)openExternalURLString:(NSString *)urlString {
    NSURL *url = [NSURL URLWithString:urlString];
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHAboutSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHAboutSectionApp: return 5;
        case FHAboutSectionLinks: return 4;
        case FHAboutSectionAuthor: return 2;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHAboutSectionApp: return @"FogHub";
        case FHAboutSectionLinks: return @"Репозитории и сайт";
        case FHAboutSectionAuthor: return @"Автор";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == FHAboutSectionApp) {
        return @"Форк Moonlight iOS под лицензией GNU GPLv3. Исходный код открыт в публичном репозитории.";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHAboutSectionApp) {
        if (ip.row == 0 || ip.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"abVal"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"abVal"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
            if (ip.row == 0) {
                cfg.text = @"Версия";
                NSString *ver = FHCurrentAppVersion();
                NSString *build = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"];
                cfg.secondaryText = (build.length > 0) ? [NSString stringWithFormat:@"%@ (%@)", ver, build] : ver;
            } else {
                cfg.text = @"Лицензия";
                cfg.secondaryText = @"GNU GPLv3";
            }
            cell.contentConfiguration = cfg;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        if (ip.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"abUpd"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"abUpd"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
            FHAppUpdateChecker *checker = [FHAppUpdateChecker shared];
            if (checker.checking) {
                cfg.text = @"Проверка обновлений…";
                cfg.secondaryText = nil;
                cfg.image = [UIImage systemImageNamed:@"arrow.clockwise"];
                cfg.textProperties.color = [UIColor secondaryLabelColor];
                cell.accessoryType = UITableViewCellAccessoryNone;
            } else if (checker.latestInfo.hasUpdate) {
                cfg.text = [NSString stringWithFormat:@"Доступно обновление %@", checker.latestInfo.latestTag];
                cfg.secondaryText = @"Открыть релиз на GitHub";
                cfg.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
                cfg.textProperties.color = self.view.tintColor;
                cfg.imageProperties.tintColor = self.view.tintColor;
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else {
                cfg.text = @"Проверить обновления";
                if (checker.lastError) cfg.secondaryText = [NSString stringWithFormat:@"Ошибка проверки: %@", checker.lastError.localizedDescription];
                else if (checker.latestInfo) cfg.secondaryText = [NSString stringWithFormat:@"Установлена последняя версия (%@)", checker.latestInfo.latestTag];
                else cfg.secondaryText = @"Сверить с релизами на GitHub";
                cfg.image = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath"];
                cfg.textProperties.color = self.view.tintColor;
                cfg.imageProperties.tintColor = self.view.tintColor;
                cell.accessoryType = UITableViewCellAccessoryNone;
            }
            cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
            cell.contentConfiguration = cfg;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (ip.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"abOnb"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"abOnb"];
            UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
            cfg.text = @"Показать знакомство";
            cfg.image = [UIImage systemImageNamed:@"questionmark.circle"];
            cfg.textProperties.color = self.view.tintColor;
            cfg.imageProperties.tintColor = self.view.tintColor;
            cell.contentConfiguration = cfg;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"abCache"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"abCache"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
        cfg.text = self.clearingCache ? @"Очистка кэша…" : @"Очистить кэш обложек";
        cfg.secondaryText = self.cacheSizeText ?: @"…";
        cfg.image = [UIImage systemImageNamed:@"trash"];
        cfg.textProperties.color = self.clearingCache ? [UIColor secondaryLabelColor] : self.view.tintColor;
        cfg.imageProperties.tintColor = self.clearingCache ? [UIColor secondaryLabelColor] : self.view.tintColor;
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = self.clearingCache ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"abLink"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"abLink"];
    if (ip.section == FHAboutSectionLinks) {
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        if (ip.row == 0) {
            cfg.text = @"Сайт FogHub";
            cfg.secondaryText = @"foghub.ru";
            cfg.image = [UIImage systemImageNamed:@"globe"];
        } else if (ip.row == 1) {
            cfg.text = @"Репозиторий FogHub для iOS";
            cfg.secondaryText = @"github.com/simulaxx/moonlight-ios-fh";
            cfg.image = [UIImage systemImageNamed:@"chevron.left.forwardslash.chevron.right"];
        } else if (ip.row == 2) {
            cfg.text = @"Установщик";
            cfg.secondaryText = @"github.com/simulaxx/moonlight-fh-install";
            cfg.image = [UIImage systemImageNamed:@"arrow.down.app"];
        } else {
            cfg.text = @"Репозиторий Moonlight (GPLv3)";
            cfg.secondaryText = @"github.com/moonlight-stream/moonlight-ios";
            cfg.image = [UIImage systemImageNamed:@"doc.text"];
        }
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    UIListContentConfiguration *cfg = [UIListContentConfiguration valueCellConfiguration];
    if (ip.row == 0) {
        cfg.text = @"GitHub";
        cfg.secondaryText = @"simulaxx";
        cfg.image = [UIImage systemImageNamed:@"person.crop.circle"];
    } else {
        cfg.text = @"Telegram";
        cfg.secondaryText = @"@simulaxx";
        cfg.image = [UIImage systemImageNamed:@"paperplane.fill"];
    }
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHAboutSectionApp) {
        if (ip.row == 2) {
            FHAppUpdateChecker *checker = [FHAppUpdateChecker shared];
            if (checker.latestInfo.hasUpdate && checker.latestInfo.releaseURL) {
                [[UIApplication sharedApplication] openURL:checker.latestInfo.releaseURL options:@{} completionHandler:nil];
            } else {
                [checker checkForUpdatesForce:YES completion:nil];
            }
        } else if (ip.row == 3) {
            FHOnboardingViewController *onb = [FHOnboardingViewController new];
            onb.modalPresentationStyle = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad)
                ? UIModalPresentationFormSheet
                : UIModalPresentationFullScreen;
            [self presentViewController:onb animated:YES completion:nil];
        } else if (ip.row == 4 && !self.clearingCache) {
            self.clearingCache = YES;
            [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHAboutSectionApp] withRowAnimation:UITableViewRowAnimationNone];
            [[FHSteamMediaResolver shared] clearMemory];
            __weak FHAboutViewController *weakSelf = self;
            [[FHImageCache shared] clearDiskAndMemoryWithCompletion:^{
                FHAboutViewController *s = weakSelf;
                if (!s) return;
                s.clearingCache = NO;
                s.cacheSizeText = @"Пусто";
                [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
                [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHAboutSectionApp] withRowAnimation:UITableViewRowAnimationNone];
            }];
        }
        return;
    }
    if (ip.section == FHAboutSectionLinks) {
        if (ip.row == 0) [self openExternalURLString:FHFogHubSiteURLString];
        else if (ip.row == 1) [self openExternalURLString:FHPublicRepoURLString];
        else if (ip.row == 2) [self openExternalURLString:FHInstallerRepoURLString];
        else [self openExternalURLString:FHUpstreamMoonlightRepoURLString];
        return;
    }
    if (ip.row == 0) [self openExternalURLString:FHAuthorGitHubURLString];
    else [self openExternalURLString:FHAuthorTelegramURLString];
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [[FHAppUpdateChecker shared] checkForUpdatesForce:YES completion:nil];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    FHConfigureBackGlyph(self);
}

@end

#pragma mark - FHSidebarViewController

typedef NS_ENUM(NSInteger, FHSidebarSection) {
    FHSidebarSectionAccount = 0,
    FHSidebarSectionFogHub,
    FHSidebarSectionApp,
    FHSidebarSectionCount,
};

@interface FHSidebarItem : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbolName;
+ (instancetype)itemWithKey:(NSString *)key title:(NSString *)title symbol:(NSString *)symbol;
@end

@implementation FHSidebarItem
+ (instancetype)itemWithKey:(NSString *)key title:(NSString *)title symbol:(NSString *)symbol {
    FHSidebarItem *item = [FHSidebarItem new];
    item.key = key;
    item.title = title;
    item.symbolName = symbol;
    return item;
}
@end

@interface FHSidebarViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onSelect)(NSString *key);
@property (nonatomic, copy) NSString *selectedKey;
@property (nonatomic) NSInteger activeSessionCount;
@property (nonatomic, strong) NSArray<FHSidebarItem *> *fogHubItems;
@property (nonatomic, strong) NSArray<FHSidebarItem *> *appItems;
- (void)reloadAccountSummary;
@end

@implementation FHSidebarViewController

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _selectedKey = @"home";
        _fogHubItems = @[
            [FHSidebarItem itemWithKey:@"home" title:@"Главная" symbol:@"house.fill"],
            [FHSidebarItem itemWithKey:@"pcs" title:@"Компьютеры" symbol:@"desktopcomputer"],
            [FHSidebarItem itemWithKey:@"games" title:@"Игры" symbol:@"gamecontroller.fill"],
            [FHSidebarItem itemWithKey:@"bookings" title:@"Мои брони" symbol:@"calendar.badge.clock"],
            [FHSidebarItem itemWithKey:@"sessions" title:@"Сессии" symbol:@"clock.arrow.circlepath"],
            [FHSidebarItem itemWithKey:@"balance" title:@"Баланс" symbol:@"rublesign.circle"],
            [FHSidebarItem itemWithKey:@"profile" title:@"Профиль" symbol:@"person.crop.circle"],
        ];
        _appItems = @[
            [FHSidebarItem itemWithKey:@"stream_settings" title:@"Настройки стрима" symbol:@"slider.horizontal.3"],
            [FHSidebarItem itemWithKey:@"about" title:@"О приложении" symbol:@"info.circle"],
            [FHSidebarItem itemWithKey:@"logs" title:@"Журнал диагностики" symbol:@"doc.text"],
        ];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"FogHub";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadAccountSummary)
                                                 name:FHAuthStateDidChangeNotification
                                               object:nil];
    [self reloadAccountSummary];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadAccountSummary];
}

- (void)reloadAccountSummary {
    [self.tableView reloadData];
    [self syncSelectionAnimated:NO];
}

- (void)syncSelectionAnimated:(BOOL)animated {
    for (NSUInteger i = 0; i < self.fogHubItems.count; i++) {
        if ([self.fogHubItems[i].key isEqualToString:self.selectedKey]) {
            NSIndexPath *ip = [NSIndexPath indexPathForRow:(NSInteger)i inSection:FHSidebarSectionFogHub];
            [self.tableView selectRowAtIndexPath:ip animated:animated scrollPosition:UITableViewScrollPositionNone];
            return;
        }
    }
    for (NSUInteger i = 0; i < self.appItems.count; i++) {
        if ([self.appItems[i].key isEqualToString:self.selectedKey]) {
            NSIndexPath *ip = [NSIndexPath indexPathForRow:(NSInteger)i inSection:FHSidebarSectionApp];
            [self.tableView selectRowAtIndexPath:ip animated:animated scrollPosition:UITableViewScrollPositionNone];
            return;
        }
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHSidebarSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHSidebarSectionAccount: return 1;
        case FHSidebarSectionFogHub: return (NSInteger)self.fogHubItems.count;
        case FHSidebarSectionApp: return (NSInteger)self.appItems.count;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHSidebarSectionFogHub: return @"FogHub";
        case FHSidebarSectionApp: return @"Приложение";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHSidebarSectionAccount) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sbAcc"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sbAcc"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
        FHClient *c = [FHClient shared];
        cfg.image = [UIImage systemImageNamed:@"person.crop.circle.fill"];
        cfg.imageProperties.tintColor = self.view.tintColor;
        if (!c.hasStoredAuth) {
            cfg.text = @"Аккаунт FogHub";
            cfg.secondaryText = @"Нажмите, чтобы войти";
        } else {
            FHUser *u = c.currentUser;
            cfg.text = u.login.length > 0 ? u.login : @"Аккаунт FogHub";
            cfg.secondaryText = c.lastBalance.length > 0
                ? [NSString stringWithFormat:@"Баланс: %@ ₽", c.lastBalance]
                : (u.regionName.length > 0 ? u.regionName : @"Профиль и баланс");
        }
        cfg.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        cell.contentConfiguration = cfg;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    FHSidebarItem *item = (ip.section == FHSidebarSectionFogHub) ? self.fogHubItems[ip.row] : self.appItems[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sbItem"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sbItem"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration sidebarCellConfiguration];
    cfg.text = item.title;
    cfg.image = [UIImage systemImageNamed:item.symbolName];
    if ([item.key isEqualToString:@"sessions"] && self.activeSessionCount > 0) {
        cfg.secondaryText = [NSString stringWithFormat:@"Активно: %ld", (long)self.activeSessionCount];
        cfg.secondaryTextProperties.color = [UIColor systemGreenColor];
    }
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHSidebarSectionAccount) {
        [tableView deselectRowAtIndexPath:ip animated:YES];
        self.selectedKey = [FHClient shared].hasStoredAuth ? @"profile" : @"home";
        [self syncSelectionAnimated:NO];
        if (self.onSelect) self.onSelect(self.selectedKey);
        return;
    }
    FHSidebarItem *item = (ip.section == FHSidebarSectionFogHub) ? self.fogHubItems[ip.row] : self.appItems[ip.row];
    if ([item.key isEqualToString:@"logs"]) {
        [tableView deselectRowAtIndexPath:ip animated:YES];
        if (self.onSelect) self.onSelect(item.key);
        [self syncSelectionAnimated:NO];
        return;
    }
    self.selectedKey = item.key;
    if (self.onSelect) self.onSelect(item.key);
}

@end

#pragma mark - FHRootContainerViewController

@interface FHRootContainerViewController () <UITabBarControllerDelegate>
@property (nonatomic, strong) UIViewController *moonlightRevealController;
@property (nonatomic, strong) UISplitViewController *splitVC;
@property (nonatomic, strong) UITabBarController *tabController;
@property (nonatomic, strong) FHSidebarViewController *sidebarVC;
@property (nonatomic, strong) UINavigationController *detailNav;
@property (nonatomic, strong) FHViewController *homeVC;
@property (nonatomic, strong) FHViewController *compactHomeVC;
@property (nonatomic) BOOL showingMoonlight;
@property (nonatomic) BOOL moonlightPreloaded;
@property (nonatomic) BOOL onboardingChecked;
@end

@implementation FHRootContainerViewController

- (instancetype)initWithMoonlightRevealController:(UIViewController *)moonlightRevealController {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _moonlightRevealController = moonlightRevealController;
    }
    return self;
}

- (UIViewController *)fh_activeChildViewController {
    return self.showingMoonlight ? self.moonlightRevealController : self.splitVC;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    [self buildSplitAndTabs];

    // Moonlight остаётся внутри иерархии для корректной работы storyboard-переходов.
    [self addChildViewController:self.moonlightRevealController];
    self.moonlightRevealController.view.frame = self.view.bounds;
    self.moonlightRevealController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.moonlightRevealController.view.hidden = YES;
    [self.view addSubview:self.moonlightRevealController.view];
    [self.moonlightRevealController didMoveToParentViewController:self];

    [self addChildViewController:self.splitVC];
    self.splitVC.view.frame = self.view.bounds;
    self.splitVC.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.splitVC.view];
    [self.splitVC didMoveToParentViewController:self];

    [self preloadMoonlightHierarchyIfNeeded];
    [[FHAppUpdateChecker shared] checkForUpdatesForce:NO completion:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleWillEnterForeground)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleWillEnterForeground {
    if (self.showingMoonlight) return;
    [self refreshActiveHomeScreensForce:NO];
}

- (void)refreshActiveHomeScreensForce:(BOOL)force {
    if (self.sidebarVC.isViewLoaded) [self.sidebarVC reloadAccountSummary];
    if (self.homeVC.isViewLoaded && self.homeVC.view.window) [self.homeVC reloadAccountForce:force];
    if (self.compactHomeVC.isViewLoaded && self.compactHomeVC.view.window) [self.compactHomeVC reloadAccountForce:force];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.onboardingChecked) {
        self.onboardingChecked = YES;
        if (!self.showingMoonlight && [FHOnboardingViewController shouldPresentOnLaunch]) {
            FHOnboardingViewController *onb = [FHOnboardingViewController new];
            onb.modalPresentationStyle = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad)
                ? UIModalPresentationFormSheet
                : UIModalPresentationFullScreen;
            __weak FHRootContainerViewController *weakSelf = self;
            onb.onFinish = ^(BOOL authenticated) {
                if (authenticated) {
                    [weakSelf refreshActiveHomeScreensForce:YES];
                }
            };
            [self presentViewController:onb animated:YES completion:nil];
        }
    }
}

- (void)buildSplitAndTabs {
    __weak FHRootContainerViewController *weakSelf = self;

    self.sidebarVC = [[FHSidebarViewController alloc] init];
    UINavigationController *sidebarNav = [[UINavigationController alloc] initWithRootViewController:self.sidebarVC];

    self.homeVC = [[FHViewController alloc] initAsRoot];
    self.homeVC.onOpenAllGames = ^{
        weakSelf.sidebarVC.selectedKey = @"games";
        [weakSelf.sidebarVC reloadAccountSummary];
        [weakSelf handleSidebarSelection:@"games"];
    };
    self.homeVC.onOpenAllPcs = ^{
        weakSelf.sidebarVC.selectedKey = @"pcs";
        [weakSelf.sidebarVC reloadAccountSummary];
        [weakSelf handleSidebarSelection:@"pcs"];
    };
    self.detailNav = [[UINavigationController alloc] initWithRootViewController:self.homeVC];

    self.sidebarVC.onSelect = ^(NSString *key) {
        [weakSelf handleSidebarSelection:key];
    };

    FHViewController *tabHome = [[FHViewController alloc] initAsRoot];
    self.compactHomeVC = tabHome;
    tabHome.onOpenAllGames = ^{
        UITabBarController *tc = weakSelf.tabController;
        if (tc.viewControllers.count > 2 && tc.selectedIndex != 2) {
            UIViewController *dest = tc.viewControllers[2];
            if ([weakSelf tabBarController:tc shouldSelectViewController:dest]) {
                tc.selectedIndex = 2;
            }
        }
    };
    tabHome.onOpenAllPcs = ^{
        UITabBarController *tc = weakSelf.tabController;
        if (tc.viewControllers.count > 1 && tc.selectedIndex != 1) {
            UIViewController *dest = tc.viewControllers[1];
            if ([weakSelf tabBarController:tc shouldSelectViewController:dest]) {
                tc.selectedIndex = 1;
            }
        }
    };
    UINavigationController *homeTabNav = [[UINavigationController alloc] initWithRootViewController:tabHome];
    homeTabNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Главная"
                                                          image:[UIImage systemImageNamed:@"house"]
                                                  selectedImage:[UIImage systemImageNamed:@"house.fill"]];

    FHPcListViewController *tabPcs = [[FHPcListViewController alloc] initWithInitialGameFilter:nil];
    tabPcs.onSessionOrBalanceChange = ^{ [tabHome reloadAccountForce:YES]; };
    UINavigationController *pcsTabNav = [[UINavigationController alloc] initWithRootViewController:tabPcs];
    pcsTabNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Компьютеры"
                                                         image:[UIImage systemImageNamed:@"desktopcomputer"]
                                                 selectedImage:[UIImage systemImageNamed:@"desktopcomputer"]];

    FHGamesViewController *tabGames = [[FHGamesViewController alloc] initForSearch];
    __weak FHGamesViewController *weakTabGames = tabGames;
    tabGames.onPick = ^(FHGame *game) {
        FHGamesViewController *gvc = weakTabGames;
        if (!gvc || !game) return;
        FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:game];
        listVC.onSessionOrBalanceChange = ^{ [tabHome reloadAccountForce:YES]; };
        [gvc.navigationController pushViewController:listVC animated:YES];
    };
    UINavigationController *gamesTabNav = [[UINavigationController alloc] initWithRootViewController:tabGames];
    gamesTabNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Игры"
                                                           image:[UIImage systemImageNamed:@"gamecontroller"]
                                                   selectedImage:[UIImage systemImageNamed:@"gamecontroller.fill"]];

    FHSessionsViewController *tabSessions = [FHSessionsViewController new];
    tabSessions.onChange = ^{ [tabHome reloadAccountForce:YES]; };
    UINavigationController *sessionsTabNav = [[UINavigationController alloc] initWithRootViewController:tabSessions];
    sessionsTabNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Сессии"
                                                              image:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
                                                      selectedImage:[UIImage systemImageNamed:@"clock.arrow.circlepath"]];

    self.tabController = [[UITabBarController alloc] init];
    self.tabController.delegate = self;
    self.tabController.viewControllers = @[homeTabNav, pcsTabNav, gamesTabNav, sessionsTabNav];

    UISplitViewController *split = [[UISplitViewController alloc] initWithStyle:UISplitViewControllerStyleDoubleColumn];
    split.preferredDisplayMode = UISplitViewControllerDisplayModeOneBesideSecondary;
    split.preferredSplitBehavior = UISplitViewControllerSplitBehaviorTile;
    split.primaryBackgroundStyle = UISplitViewControllerBackgroundStyleSidebar;
    split.minimumPrimaryColumnWidth = 260.0;
    split.maximumPrimaryColumnWidth = 320.0;
    split.preferredPrimaryColumnWidthFraction = 0.27;
    [split setViewController:sidebarNav forColumn:UISplitViewControllerColumnPrimary];
    [split setViewController:self.detailNav forColumn:UISplitViewControllerColumnSecondary];
    [split setViewController:self.tabController forColumn:UISplitViewControllerColumnCompact];
    self.splitVC = split;
}

- (BOOL)tabBarController:(UITabBarController *)tabBarController shouldSelectViewController:(UIViewController *)viewController {
    UIViewController *fromVC = tabBarController.selectedViewController;
    if (fromVC != viewController) {
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    }
    if (fromVC == viewController || UIAccessibilityIsReduceMotionEnabled()) return YES;
    UIView *fromView = fromVC.view;
    UIView *toView = viewController.view;
    if (!fromView || !toView) return YES;
    [UIView transitionFromView:fromView
                        toView:toView
                      duration:0.18
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    completion:nil];
    return YES;
}

- (void)handleSidebarSelection:(NSString *)key {
    if ([key isEqualToString:@"logs"]) {
        [FHLogViewController presentFrom:self.detailNav.topViewController ?: self];
        return;
    }

    __weak FHRootContainerViewController *weakSelf = self;
    UIViewController *root = nil;
    if ([key isEqualToString:@"home"]) {
        [self.homeVC reloadAccountForce:NO];
        root = self.homeVC;
    } else if ([key isEqualToString:@"stream_settings"]) {
        root = [FHStreamSettingsViewController new];
    } else if ([key isEqualToString:@"about"]) {
        root = [FHAboutViewController new];
    } else if ([key isEqualToString:@"pcs"]) {
        FHPcListViewController *vc = [[FHPcListViewController alloc] initWithInitialGameFilter:nil];
        vc.onSessionOrBalanceChange = ^{
            [weakSelf.homeVC reloadAccountForce:YES];
            [weakSelf.sidebarVC reloadAccountSummary];
        };
        root = vc;
    } else if ([key isEqualToString:@"games"]) {
        FHGamesViewController *g = [[FHGamesViewController alloc] initForSearch];
        __weak FHGamesViewController *weakG = g;
        g.onPick = ^(FHGame *game) {
            FHGamesViewController *gvc = weakG;
            if (!gvc || !game) return;
            FHPcListViewController *listVC = [[FHPcListViewController alloc] initWithInitialGameFilter:game];
            listVC.onSessionOrBalanceChange = ^{
                [weakSelf.homeVC reloadAccountForce:YES];
                [weakSelf.sidebarVC reloadAccountSummary];
            };
            [gvc.navigationController pushViewController:listVC animated:YES];
        };
        root = g;
    } else if ([key isEqualToString:@"bookings"]) {
        FHMyBookingsViewController *vc = [FHMyBookingsViewController new];
        vc.onChange = ^{
            [weakSelf.homeVC reloadAccountForce:YES];
            [weakSelf.sidebarVC reloadAccountSummary];
        };
        root = vc;
    } else if ([key isEqualToString:@"sessions"]) {
        FHSessionsViewController *vc = [FHSessionsViewController new];
        vc.onChange = ^{
            [weakSelf.homeVC reloadAccountForce:YES];
            [weakSelf.sidebarVC reloadAccountSummary];
        };
        root = vc;
    } else if ([key isEqualToString:@"balance"]) {
        FHBalanceViewController *vc = [FHBalanceViewController new];
        vc.onBalanceChange = ^{
            [weakSelf.homeVC reloadAccountForce:YES];
            [weakSelf.sidebarVC reloadAccountSummary];
        };
        root = vc;
    } else if ([key isEqualToString:@"profile"]) {
        if (![FHClient shared].hasStoredAuth) {
            [FHActions presentLoginFrom:self.detailNav.topViewController ?: self completion:^(BOOL ok) {
                if (ok) {
                    [weakSelf.homeVC reloadAccountForce:YES];
                    [weakSelf.sidebarVC reloadAccountSummary];
                }
            }];
            return;
        }
        FHProfileViewController *vc = [FHProfileViewController new];
        vc.onUpdate = ^{
            [weakSelf.homeVC reloadAccountForce:YES];
            [weakSelf.sidebarVC reloadAccountSummary];
        };
        root = vc;
    }

    if (root) {
        if (UIAccessibilityIsReduceMotionEnabled()) {
            [self.detailNav setViewControllers:@[root] animated:NO];
        } else {
            [UIView transitionWithView:self.detailNav.view
                              duration:0.18
                               options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                            animations:^{ [self.detailNav setViewControllers:@[root] animated:NO]; }
                            completion:nil];
        }
    }
}

- (void)preloadMoonlightHierarchyIfNeeded {
    if (self.moonlightPreloaded) return;
    self.moonlightPreloaded = YES;

    [self.moonlightRevealController loadViewIfNeeded];
    if ([self.moonlightRevealController isKindOfClass:[SWRevealViewController class]]) {
        SWRevealViewController *reveal = (SWRevealViewController *)self.moonlightRevealController;
        UIViewController *front = reveal.frontViewController;
        [front loadViewIfNeeded];
        if ([front isKindOfClass:[UINavigationController class]]) {
            [((UINavigationController *)front).topViewController loadViewIfNeeded];
        }
    }

    __weak FHRootContainerViewController *weakSelf = self;
    FHMoonlightBridge *bridge = [FHMoonlightBridge shared];
    bridge.showMoonlight = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf showMoonlightAnimated:YES]; });
    };
    bridge.returnToFogHub = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf showFogHubAnimated:YES]; });
    };
    bridge.openMoonlightSettings = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf presentStreamSettings]; });
    };
}

- (void)presentStreamSettings {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[FHStreamSettingsViewController new]];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UIViewController *presenter = self;
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
        presenter = presenter.presentedViewController;
    }
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)showMoonlightAnimated:(BOOL)animated {
    [self loadViewIfNeeded];
    [self preloadMoonlightHierarchyIfNeeded];
    if (self.showingMoonlight) return;
    self.showingMoonlight = YES;

    self.moonlightRevealController.view.hidden = NO;
    [self.view bringSubviewToFront:self.moonlightRevealController.view];
    if (animated && !UIAccessibilityIsReduceMotionEnabled()) {
        self.moonlightRevealController.view.alpha = 0.0;
        [UIView animateWithDuration:0.22 animations:^{
            self.moonlightRevealController.view.alpha = 1.0;
        } completion:^(BOOL finished) {
            if (self.showingMoonlight) self.splitVC.view.hidden = YES;
        }];
    } else {
        self.moonlightRevealController.view.alpha = 1.0;
        self.splitVC.view.hidden = YES;
    }
    [self refreshOrientationAndStatusBar];
}

- (void)showFogHubAnimated:(BOOL)animated {
    [self loadViewIfNeeded];
    if (self.sidebarVC.isViewLoaded) [self.sidebarVC reloadAccountSummary];
    if (self.homeVC.isViewLoaded) [self.homeVC reloadAccountForce:YES];
    if (self.compactHomeVC.isViewLoaded) [self.compactHomeVC reloadAccountForce:YES];
    if (!self.showingMoonlight) return;
    self.showingMoonlight = NO;

    self.splitVC.view.hidden = NO;
    [self.view bringSubviewToFront:self.splitVC.view];
    if (animated && !UIAccessibilityIsReduceMotionEnabled()) {
        self.splitVC.view.alpha = 0.0;
        [UIView animateWithDuration:0.22 animations:^{
            self.splitVC.view.alpha = 1.0;
        } completion:^(BOOL finished) {
            if (!self.showingMoonlight) self.moonlightRevealController.view.hidden = YES;
        }];
    } else {
        self.splitVC.view.alpha = 1.0;
        self.moonlightRevealController.view.hidden = YES;
    }
    [self refreshOrientationAndStatusBar];
}

- (void)refreshOrientationAndStatusBar {
    [self setNeedsStatusBarAppearanceUpdate];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
    }
}

- (void)updateActiveSessionBadgeCount:(NSInteger)count {
    NSInteger clamped = MAX(0, count);
    if (self.tabController.viewControllers.count > 3) {
        self.tabController.viewControllers[3].tabBarItem.badgeValue = clamped > 0
            ? [NSString stringWithFormat:@"%ld", (long)clamped]
            : nil;
    }
    if (self.sidebarVC.activeSessionCount != clamped) {
        self.sidebarVC.activeSessionCount = clamped;
        if (self.sidebarVC.isViewLoaded) [self.sidebarVC reloadAccountSummary];
    }
}

- (void)handleQuickActionType:(NSString *)type {
    [self showFogHubAnimated:NO];
    if ([type isEqualToString:@"foghub.pcs"]) {
        [self selectSectionIndex:1 key:@"pcs"];
    } else if ([type isEqualToString:@"foghub.games"]) {
        [self selectSectionIndex:2 key:@"games"];
    } else if ([type isEqualToString:@"foghub.bookings"]) {
        if (self.splitVC.isCollapsed) {
            self.tabController.selectedIndex = 0;
            UINavigationController *nav = (UINavigationController *)self.tabController.viewControllers.firstObject;
            if ([nav isKindOfClass:[UINavigationController class]]) {
                [nav popToRootViewControllerAnimated:NO];
                [nav pushViewController:[FHMyBookingsViewController new] animated:NO];
            }
        } else {
            self.sidebarVC.selectedKey = @"bookings";
            [self.sidebarVC reloadAccountSummary];
            [self handleSidebarSelection:@"bookings"];
        }
    } else if ([type isEqualToString:@"foghub.balance"]) {
        if (self.splitVC.isCollapsed) {
            self.tabController.selectedIndex = 0;
            UINavigationController *nav = (UINavigationController *)self.tabController.viewControllers.firstObject;
            if ([nav isKindOfClass:[UINavigationController class]]) {
                [nav popToRootViewControllerAnimated:NO];
                [nav pushViewController:[FHBalanceViewController new] animated:NO];
            }
        } else {
            self.sidebarVC.selectedKey = @"balance";
            [self.sidebarVC reloadAccountSummary];
            [self handleSidebarSelection:@"balance"];
        }
    }
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    if (self.showingMoonlight) return @[];
    UIKeyCommand *kRefresh = [UIKeyCommand commandWithTitle:@"Обновить" image:nil action:@selector(keyCmdRefresh) input:@"r" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand *kSearch = [UIKeyCommand commandWithTitle:@"Поиск" image:nil action:@selector(keyCmdSearch) input:@"f" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand *kEsc = [UIKeyCommand commandWithTitle:@"Закрыть" image:nil action:@selector(keyCmdEscape) input:UIKeyInputEscape modifierFlags:0 propertyList:nil];
    UIKeyCommand *k1 = [UIKeyCommand commandWithTitle:@"Главная" image:nil action:@selector(keyCmdTab1) input:@"1" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand *k2 = [UIKeyCommand commandWithTitle:@"Компьютеры" image:nil action:@selector(keyCmdTab2) input:@"2" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand *k3 = [UIKeyCommand commandWithTitle:@"Игры" image:nil action:@selector(keyCmdTab3) input:@"3" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand *k4 = [UIKeyCommand commandWithTitle:@"Сессии" image:nil action:@selector(keyCmdTab4) input:@"4" modifierFlags:UIKeyModifierCommand propertyList:nil];
    return @[kRefresh, kSearch, kEsc, k1, k2, k3, k4];
}

- (void)keyCmdRefresh {
    [self refreshActiveHomeScreensForce:YES];
}

- (void)keyCmdSearch {
    UIViewController *top = nil;
    if (self.splitVC.isCollapsed) {
        UIViewController *sel = self.tabController.selectedViewController;
        top = [sel isKindOfClass:[UINavigationController class]] ? ((UINavigationController *)sel).topViewController : sel;
    } else {
        top = self.detailNav.topViewController;
    }
    SEL focusSel = NSSelectorFromString(@"fh_focusSearch");
    if (top && [top respondsToSelector:focusSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [top performSelector:focusSel];
#pragma clang diagnostic pop
    }
}

- (void)keyCmdEscape {
    UIViewController *top = self;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
        top = top.presentedViewController;
    }
    if (top != self && !top.modalInPresentation) {
        [top dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)selectSectionIndex:(NSUInteger)idx key:(NSString *)key {
    if (self.splitVC.isCollapsed) {
        if (idx < self.tabController.viewControllers.count) {
            self.tabController.selectedIndex = idx;
        }
    } else {
        self.sidebarVC.selectedKey = key;
        [self.sidebarVC reloadAccountSummary];
        [self handleSidebarSelection:key];
    }
}

- (void)keyCmdTab1 { [self selectSectionIndex:0 key:@"home"]; }
- (void)keyCmdTab2 { [self selectSectionIndex:1 key:@"pcs"]; }
- (void)keyCmdTab3 { [self selectSectionIndex:2 key:@"games"]; }
- (void)keyCmdTab4 { [self selectSectionIndex:3 key:@"sessions"]; }

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    AppDelegate *ad = (AppDelegate *)[UIApplication sharedApplication].delegate;
    if (ad.lockLandscapeForStream) return UIInterfaceOrientationMaskLandscape;
    if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) return UIInterfaceOrientationMaskAll;
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

@end
