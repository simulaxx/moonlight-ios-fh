//
//  FHLogViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHLogViewController.h"
#import "FHDiagLog.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"
#import <sys/utsname.h>

@interface FHLogViewController () <FHGamepadNavigable>
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UIBarButtonItem *shareBarItem;
@end

@implementation FHLogViewController

+ (NSString *)appVersionLine {
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    struct utsname u; uname(&u);
    return [NSString stringWithFormat:@"%@ %@ (build %@), commit %@, iOS %@, %s",
            info[@"CFBundleDisplayName"] ?: @"FogHub", info[@"CFBundleShortVersionString"] ?: @"?",
            info[@"CFBundleVersion"] ?: @"?", info[@"FHGitCommit"] ?: @"неизвестен",
            [UIDevice currentDevice].systemVersion, u.machine];
}

+ (void)presentFrom:(UIViewController *)presenter {
    FHLogViewController *vc = [FHLogViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Журнал";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.textView = [UITextView new];
    self.textView.editable = NO;
    self.textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.alwaysBounceVertical = YES;
    [self.view addSubview:self.textView];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.textView.topAnchor constraintEqualToAnchor:g.topAnchor],
        [self.textView.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [self.textView.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:8],
        [self.textView.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],
    ]];
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemDone
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(close)];
    UIBarButtonItem *share = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemAction
                                                               gamepadAction:FHGamepadActionMenu
                                                                      target:self
                                                                    selector:@selector(share:)];
    share.accessibilityLabel = @"Поделиться";
    self.shareBarItem = share;
    UIBarButtonItem *copy = [FHGamepadGlyphView barButtonItemWithTitle:@"Скопировать"
                                                           systemImage:nil
                                                         gamepadAction:FHGamepadActionSecondary
                                                                target:self
                                                              selector:@selector(copyAll)];
    self.navigationItem.rightBarButtonItems = @[share, copy];
    self.toolbarItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"Очистить" style:UIBarButtonItemStylePlain target:self action:@selector(clearLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
        [FHGamepadGlyphView barButtonItemWithTitle:@"Обновить"
                                       systemImage:nil
                                     gamepadAction:FHGamepadActionRefresh
                                            target:self
                                          selector:@selector(reload)],
    ];
    self.navigationController.toolbarHidden = NO;
    [self reload];
}

- (NSString *)fullText {
    FHDiagLog *log = [FHDiagLog shared];
    log.header = [NSString stringWithFormat:@"Журнал FogHub · %@\nПароли, логин, API-токен, two_factor_token, cookie, _csrf, _identity и PIN замаскированы.", [FHLogViewController appVersionLine]];
    return [log exportText];
}

- (void)reload {
    NSString *t = [self fullText];
    self.textView.text = [FHDiagLog shared].entries.count ? t : [t stringByAppendingString:@"(пусто)"];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUInteger len = self.textView.text.length;
        if (len) [self.textView scrollRangeToVisible:NSMakeRange(len - 1, 1)];
    });
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)copyAll {
    [UIPasteboard generalPasteboard].string = [self fullText];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:@"Журнал скопирован" preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:a animated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [a dismissViewControllerAnimated:YES completion:nil];
        });
    }];
}

- (void)share:(UIBarButtonItem *)sender {
    NSString *name = [NSString stringWithFormat:@"foghub-journal-%ld.txt", (long)[[NSDate date] timeIntervalSince1970]];
    NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:name];
    NSArray *items = [[self fullText] writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil] ? @[file] : @[[self fullText]];
    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)clearLog {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Очистить журнал?" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    __weak FHLogViewController *weakSelf = self;
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Очистить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [[FHDiagLog shared] clear];
        [weakSelf reload];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    if (direction != FHGamepadDirectionUp && direction != FHGamepadDirectionDown) {
        return NO;
    }
    CGFloat step = MAX(100.0, self.textView.bounds.size.height * 0.45);
    UIEdgeInsets insets = self.textView.adjustedContentInset;
    CGFloat minY = -insets.top;
    CGFloat maxY = MAX(minY, self.textView.contentSize.height + insets.bottom - self.textView.bounds.size.height);
    CGFloat nextY = self.textView.contentOffset.y + (direction == FHGamepadDirectionDown ? step : -step);
    nextY = MAX(minY, MIN(maxY, nextY));
    [self.textView setContentOffset:CGPointMake(self.textView.contentOffset.x, nextY) animated:YES];
    return YES;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    switch (action) {
        case FHGamepadActionBack:
            [self close];
            return YES;
        case FHGamepadActionRefresh:
            [self reload];
            return YES;
        case FHGamepadActionSecondary:
            [self copyAll];
            return YES;
        case FHGamepadActionMenu:
            [self share:self.shareBarItem];
            return YES;
        default:
            return NO;
    }
}

@end
