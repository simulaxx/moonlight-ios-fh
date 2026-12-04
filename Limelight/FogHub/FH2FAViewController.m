//
//  FH2FAViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FH2FAViewController.h"
#import "FHClient.h"

static const NSInteger kMaxAttempts = 5;

@interface FH2FAViewController () <UITextFieldDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, copy) NSString *twoFactorToken;
@property (nonatomic) NSInteger expiresIn;
@property (nonatomic, copy) NSString *infoMessage;
@property (nonatomic, strong) NSDate *deadline;
@property (nonatomic) NSInteger remainingAttempts;
@property (nonatomic) BOOL lockedOut;
@property (nonatomic) BOOL submitting;
@property (nonatomic) BOOL finished;

@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UITextField *codeField;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UIButton *submitButton;
@property (nonatomic, strong) UIButton *restartButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) NSTimer *countdownTimer;
@end

@implementation FH2FAViewController

- (instancetype)initWithTwoFactorToken:(NSString *)twoFactorToken
                             expiresIn:(NSInteger)expiresIn
                               message:(NSString *)message {
    if ((self = [super init])) {
        _twoFactorToken = [twoFactorToken copy];
        _expiresIn = expiresIn > 0 ? expiresIn : 300;
        _infoMessage = message.length ? [message copy] : @"Код подтверждения отправлен в Telegram или VK.";
        _remainingAttempts = kMaxAttempts;
    }
    return self;
}

- (void)dealloc {
    [_countdownTimer invalidate];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Подтверждение 2FA";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                         target:self action:@selector(cancelTapped)];

    self.deadline = [NSDate dateWithTimeIntervalSinceNow:(NSTimeInterval)self.expiresIn];

    self.titleLabel = [UILabel new];
    self.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 0;
    self.titleLabel.text = @"Введите код из Telegram или VK";

    self.messageLabel = [UILabel new];
    self.messageLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    self.messageLabel.textColor = [UIColor secondaryLabelColor];
    self.messageLabel.textAlignment = NSTextAlignmentCenter;
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.text = self.infoMessage;

    self.metaLabel = [UILabel new];
    self.metaLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    self.metaLabel.textColor = [UIColor secondaryLabelColor];
    self.metaLabel.textAlignment = NSTextAlignmentCenter;
    self.metaLabel.numberOfLines = 0;

    self.codeField = [UITextField new];
    self.codeField.borderStyle = UITextBorderStyleRoundedRect;
    self.codeField.font = [UIFont monospacedSystemFontOfSize:24 weight:UIFontWeightSemibold];
    self.codeField.textAlignment = NSTextAlignmentCenter;
    self.codeField.placeholder = @"Код 2FA";
    self.codeField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.codeField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.codeField.textContentType = UITextContentTypeOneTimeCode;
    self.codeField.returnKeyType = UIReturnKeyDone;
    self.codeField.delegate = self;
    [self.codeField addTarget:self action:@selector(codeChanged) forControlEvents:UIControlEventEditingChanged];

    self.errorLabel = [UILabel new];
    self.errorLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.errorLabel.textColor = [UIColor systemRedColor];
    self.errorLabel.textAlignment = NSTextAlignmentCenter;
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.hidesWhenStopped = YES;

    UIButtonConfiguration *submitCfg = [UIButtonConfiguration filledButtonConfiguration];
    submitCfg.title = @"Подтвердить";
    submitCfg.buttonSize = UIButtonConfigurationSizeLarge;
    self.submitButton = [UIButton buttonWithConfiguration:submitCfg primaryAction:nil];
    [self.submitButton addTarget:self action:@selector(submitTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButtonConfiguration *restartCfg = [UIButtonConfiguration grayButtonConfiguration];
    restartCfg.title = @"Войти заново";
    restartCfg.buttonSize = UIButtonConfigurationSizeLarge;
    self.restartButton = [UIButton buttonWithConfiguration:restartCfg primaryAction:nil];
    [self.restartButton addTarget:self action:@selector(restartTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.titleLabel,
        self.messageLabel,
        self.metaLabel,
        self.codeField,
        self.errorLabel,
        self.spinner,
        self.submitButton,
        self.restartButton,
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];

    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    NSLayoutYAxisAnchor *bottomAnchor = g.bottomAnchor;
    if (@available(iOS 15.0, *)) {
        bottomAnchor = self.view.keyboardLayoutGuide.topAnchor;
    }
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:g.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-24],
        [self.codeField.heightAnchor constraintEqualToConstant:48],
    ]];

    [self updateStateUI];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationController.presentationController.delegate = self;
    [self updateStateUI];
    if (!self.countdownTimer && !self.finished && !self.lockedOut) {
        __weak FH2FAViewController *weakSelf = self;
        self.countdownTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            FH2FAViewController *s = weakSelf;
            if (!s) { [t invalidate]; return; }
            [s updateStateUI];
        }];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.codeField becomeFirstResponder];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(void) = self.onCancel;
    self.onCancel = nil;
    self.onRestartLogin = nil;
    self.onSuccess = nil;
    if (cb) cb();
}

- (void)updateStateUI {
    NSTimeInterval left = [self.deadline timeIntervalSinceNow];
    NSInteger sec = (NSInteger)MAX(0, ceil(left));
    BOOL expired = sec <= 0;
    if (expired && !self.lockedOut) {
        self.lockedOut = YES;
        self.errorLabel.text = @"Срок действия кода истёк (5 минут). Запросите вход заново.";
        self.errorLabel.hidden = NO;
    }
    NSInteger mm = sec / 60;
    NSInteger ss = sec % 60;
    self.metaLabel.text = [NSString stringWithFormat:@"Срок кода: %02ld:%02ld · Попыток осталось: %ld из %ld",
                           (long)mm, (long)ss, (long)self.remainingAttempts, (long)kMaxAttempts];
    self.metaLabel.textColor = (sec <= 30 || self.lockedOut) ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];

    NSString *trimmed = [self trimmedCode];
    self.codeField.enabled = !self.submitting && !self.lockedOut;
    self.submitButton.enabled = !self.submitting && !self.lockedOut && trimmed.length > 0;
    self.restartButton.enabled = !self.submitting;
    self.modalInPresentation = self.submitting;
    self.navigationController.modalInPresentation = self.submitting;
    if (self.submitting) [self.spinner startAnimating];
    else [self.spinner stopAnimating];
}

- (NSString *)trimmedCode {
    return [self.codeField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

- (void)codeChanged {
    [self updateStateUI];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (self.submitButton.enabled) [self submitTapped];
    return YES;
}

- (void)cancelTapped {
    if (self.submitting || self.finished) return;
    self.finished = YES;
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    void (^cb)(void) = self.onCancel;
    self.onCancel = nil;
    self.onRestartLogin = nil;
    self.onSuccess = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)restartTapped {
    if (self.submitting || self.finished) return;
    self.finished = YES;
    [self.countdownTimer invalidate];
    self.countdownTimer = nil;
    void (^cb)(void) = self.onRestartLogin;
    self.onCancel = nil;
    self.onRestartLogin = nil;
    self.onSuccess = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)submitTapped {
    NSString *code = [self trimmedCode];
    if (code.length == 0 || self.submitting || self.lockedOut) return;
    [self.codeField resignFirstResponder];
    self.submitting = YES;
    self.errorLabel.hidden = YES;
    [self updateStateUI];

    __weak FH2FAViewController *weakSelf = self;
    [[FHClient shared] complete2FALoginWithToken:self.twoFactorToken code:code completion:^(FHLoginResult *res) {
        FH2FAViewController *s = weakSelf;
        if (!s) return;
        s.submitting = NO;
        if (res.outcome == FHLoginOutcomeSuccess) {
            s.finished = YES;
            [s.countdownTimer invalidate];
            s.countdownTimer = nil;
            void (^cb)(FHUser *) = s.onSuccess;
            s.onCancel = nil;
            s.onRestartLogin = nil;
            s.onSuccess = nil;
            [s dismissViewControllerAnimated:YES completion:^{
                if (cb) cb(res.user);
            }];
            return;
        }
        NSInteger status = res.error.code;
        if (status == 429) {
            s.remainingAttempts = 0;
            s.lockedOut = YES;
            s.errorLabel.text = res.error.localizedDescription.length
                ? res.error.localizedDescription
                : @"Превышено количество попыток ввода кода (HTTP 429). Войдите заново.";
        } else {
            if (status == 401) {
                s.remainingAttempts = MAX(0, s.remainingAttempts - 1);
                if (s.remainingAttempts == 0) s.lockedOut = YES;
            }
            NSString *msg = res.error.localizedDescription ?: @"Неверный или истёкший код";
            if (s.lockedOut) {
                msg = [NSString stringWithFormat:@"%@\nПопытки исчерпаны. Войдите заново.", msg];
            }
            s.errorLabel.text = msg;
        }
        s.errorLabel.hidden = NO;
        s.codeField.text = @"";
        [s updateStateUI];
        if (!s.lockedOut) [s.codeField becomeFirstResponder];
    }];
}

@end
