//
//  FHActions.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHActions.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FH2FAViewController.h"
#import "FHRegisterViewController.h"
#import "FHBookingConfirmViewController.h"
#import "FHSessionsViewController.h"
#import "FHAutoPair.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

@interface FHLoginSheetViewController : UITableViewController <UITextFieldDelegate, UIAdaptivePresentationControllerDelegate, FHGamepadNavigable>
@property (nonatomic, copy, nullable) void (^onComplete)(BOOL ok);
@property (nonatomic, strong) UITextField *loginField;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UIButton *eyeButton;
@property (nonatomic, copy, nullable) NSString *errorText;
@property (nonatomic) BOOL submitting;
@property (nonatomic) BOOL finished;
@end

@implementation FHLoginSheetViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Вход в FogHub";
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(cancelTapped)];
    self.navigationController.presentationController.delegate = self;

    self.loginField = [UITextField new];
    self.loginField.placeholder = @"Логин от foghub.ru";
    self.loginField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.loginField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.loginField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.loginField.textContentType = UITextContentTypeUsername;
    self.loginField.returnKeyType = UIReturnKeyNext;
    self.loginField.delegate = self;
    self.loginField.translatesAutoresizingMaskIntoConstraints = NO;

    self.passwordField = [UITextField new];
    self.passwordField.placeholder = @"Пароль";
    self.passwordField.secureTextEntry = YES;
    self.passwordField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.passwordField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.passwordField.textContentType = UITextContentTypePassword;
    self.passwordField.returnKeyType = UIReturnKeyGo;
    self.passwordField.delegate = self;
    self.passwordField.translatesAutoresizingMaskIntoConstraints = NO;

    self.eyeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.eyeButton setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
    self.eyeButton.tintColor = [UIColor secondaryLabelColor];
    self.eyeButton.accessibilityLabel = @"Показать пароль";
    self.eyeButton.frame = CGRectMake(0, 0, 36, 36);
    [self.eyeButton addTarget:self action:@selector(togglePasswordVisibility) forControlEvents:UIControlEventTouchUpInside];
    self.passwordField.rightView = self.eyeButton;
    self.passwordField.rightViewMode = UITextFieldViewModeAlways;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.loginField.text.length == 0) {
        [self.loginField becomeFirstResponder];
    }
}

- (void)togglePasswordVisibility {
    BOOL nextSecure = !self.passwordField.secureTextEntry;
    self.passwordField.secureTextEntry = nextSecure;
    [self.eyeButton setImage:[UIImage systemImageNamed:(nextSecure ? @"eye" : @"eye.slash")] forState:UIControlStateNormal];
    self.eyeButton.accessibilityLabel = nextSecure ? @"Показать пароль" : @"Скрыть пароль";
}

- (void)finishWithSuccess:(BOOL)ok {
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(BOOL) = self.onComplete;
    self.onComplete = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(ok);
    }];
}

- (void)cancelTapped {
    if (self.submitting) return;
    [self finishWithSuccess:NO];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(BOOL) = self.onComplete;
    self.onComplete = nil;
    if (cb) cb(NO);
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.loginField) {
        [self.passwordField becomeFirstResponder];
    } else {
        [self submitTapped];
    }
    return YES;
}

- (void)submitTapped {
    if (self.submitting) return;
    NSString *u = [self.loginField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *p = self.passwordField.text ?: @"";
    if (u.length == 0 || p.length == 0) {
        self.errorText = @"Введите логин и пароль";
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [self.tableView reloadData];
        return;
    }
    [self.view endEditing:YES];
    self.errorText = nil;
    self.submitting = YES;
    self.modalInPresentation = YES;
    self.navigationController.modalInPresentation = YES;
    [self.tableView reloadData];

    __weak FHLoginSheetViewController *weakSelf = self;
    [[FHClient shared] apiLoginWithUsername:u password:p completion:^(FHLoginResult *res) {
        FHLoginSheetViewController *s = weakSelf;
        if (!s) return;
        s.submitting = NO;
        s.modalInPresentation = NO;
        s.navigationController.modalInPresentation = NO;
        if (res.outcome == FHLoginOutcomeSuccess) {
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            [s finishWithSuccess:YES];
            return;
        }
        if (res.outcome == FHLoginOutcomeRequires2FA) {
            void (^cb)(BOOL) = s.onComplete;
            s.onComplete = nil;
            s.finished = YES;
            UIViewController *presenter = s.presentingViewController;
            [s dismissViewControllerAnimated:YES completion:^{
                if (presenter) {
                    [FHActions present2FAFrom:presenter token:(res.twoFactorToken ?: @"") expiresIn:res.expiresIn message:res.message completion:cb];
                } else if (cb) {
                    cb(NO);
                }
            }];
            return;
        }
        s.errorText = res.error.localizedDescription.length ? res.error.localizedDescription : @"Неверный логин или пароль";
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [s.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    if (section == 1) return 1;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return self.errorText.length ? self.errorText : @"Используйте логин и пароль от аккаунта foghub.ru.";
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (section == 0 && [view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        UITableViewHeaderFooterView *hf = (UITableViewHeaderFooterView *)view;
        hf.textLabel.textColor = self.errorText.length ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
    }
}

- (UITableViewCell *)fieldCell:(UITextField *)tf identifier:(NSString *)rid {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:rid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        [cell.contentView addSubview:tf];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [tf.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:11.0],
            [tf.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-11.0],
            [tf.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [tf.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        ]];
    }
    tf.enabled = !self.submitting;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        return (ip.row == 0) ? [self fieldCell:self.loginField identifier:@"l0"] : [self fieldCell:self.passwordField identifier:@"l1"];
    }
    if (ip.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lSubmit"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"lSubmit"];
            cell.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.tag = 901;
            btn.translatesAutoresizingMaskIntoConstraints = NO;
            [btn addTarget:self action:@selector(submitTapped) forControlEvents:UIControlEventTouchUpInside];
            [cell.contentView addSubview:btn];
            [NSLayoutConstraint activateConstraints:@[
                [btn.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
                [btn.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
                [btn.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
                [btn.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
                [btn.heightAnchor constraintGreaterThanOrEqualToConstant:50.0],
            ]];
        }
        UIButton *btn = (UIButton *)[cell.contentView viewWithTag:901];
        UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
        cfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
        cfg.buttonSize = UIButtonConfigurationSizeLarge;
        cfg.title = self.submitting ? @"Вход…" : @"Войти";
        cfg.showsActivityIndicator = self.submitting;
        btn.configuration = cfg;
        btn.enabled = !self.submitting;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lLink"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"lLink"];
    UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
    cfg.text = (ip.row == 0) ? @"Забыли пароль?" : @"Создать аккаунт";
    cfg.textProperties.color = self.view.tintColor;
    cell.contentConfiguration = cfg;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = self.submitting ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (self.submitting || ip.section != 2) return;
    NSString *currentLogin = [self.loginField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    void (^cb)(BOOL) = self.onComplete;
    self.onComplete = nil;
    self.finished = YES;
    UIViewController *presenter = self.presentingViewController;
    [self dismissViewControllerAnimated:YES completion:^{
        if (!presenter) {
            if (cb) cb(NO);
            return;
        }
        if (ip.row == 0) {
            [FHActions presentPasswordRestoreFrom:presenter initialLogin:currentLogin completion:^(BOOL changed) {
                if (cb) cb([FHClient shared].hasStoredAuth);
            }];
        } else {
            [FHActions presentRegistrationFrom:presenter completion:cb];
        }
    }];
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionBack) {
        [self cancelTapped];
        return YES;
    }
    return NO;
}

@end

@interface FHActions (FHRestoreInternal)
+ (NSString *)extractRestoreToken:(nullable NSString *)raw;
@end

@interface FHPasswordRestoreSheetViewController : UITableViewController <UITextFieldDelegate, UIAdaptivePresentationControllerDelegate, FHGamepadNavigable>
@property (nonatomic, copy, nullable) void (^onComplete)(BOOL changed);
@property (nonatomic, strong) UITextField *tokenField;
@property (nonatomic, strong) UITextField *pass1Field;
@property (nonatomic, strong) UITextField *pass2Field;
@property (nonatomic, strong) UIButton *eyeButton;
@property (nonatomic, copy, nullable) NSString *errorText;
@property (nonatomic) BOOL submitting;
@property (nonatomic) BOOL finished;
@end

@implementation FHPasswordRestoreSheetViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Новый пароль";
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(cancelTapped)];
    self.navigationController.presentationController.delegate = self;

    self.tokenField = [UITextField new];
    self.tokenField.placeholder = @"Токен или ссылка из Telegram/VK";
    self.tokenField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.tokenField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.tokenField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.tokenField.returnKeyType = UIReturnKeyNext;
    self.tokenField.delegate = self;
    self.tokenField.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *pasteBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [pasteBtn setTitle:@"Вставить" forState:UIControlStateNormal];
    pasteBtn.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [pasteBtn sizeToFit];
    [pasteBtn addTarget:self action:@selector(pasteTokenTapped) forControlEvents:UIControlEventTouchUpInside];
    self.tokenField.rightView = pasteBtn;
    self.tokenField.rightViewMode = UITextFieldViewModeUnlessEditing;

    self.pass1Field = [UITextField new];
    self.pass1Field.placeholder = @"Новый пароль (8–20 символов)";
    self.pass1Field.secureTextEntry = YES;
    self.pass1Field.textContentType = UITextContentTypeNewPassword;
    self.pass1Field.returnKeyType = UIReturnKeyNext;
    self.pass1Field.delegate = self;
    self.pass1Field.translatesAutoresizingMaskIntoConstraints = NO;

    self.eyeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.eyeButton setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
    self.eyeButton.tintColor = [UIColor secondaryLabelColor];
    self.eyeButton.frame = CGRectMake(0, 0, 36, 36);
    [self.eyeButton addTarget:self action:@selector(togglePasswordVisibility) forControlEvents:UIControlEventTouchUpInside];
    self.pass1Field.rightView = self.eyeButton;
    self.pass1Field.rightViewMode = UITextFieldViewModeAlways;

    self.pass2Field = [UITextField new];
    self.pass2Field.placeholder = @"Повторите пароль";
    self.pass2Field.secureTextEntry = YES;
    self.pass2Field.textContentType = UITextContentTypeNewPassword;
    self.pass2Field.returnKeyType = UIReturnKeyDone;
    self.pass2Field.delegate = self;
    self.pass2Field.translatesAutoresizingMaskIntoConstraints = NO;
}

- (void)pasteTokenTapped {
    NSString *clip = [UIPasteboard generalPasteboard].string;
    if (clip.length > 0) {
        self.tokenField.text = [FHActions extractRestoreToken:clip];
        [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    }
}

- (void)togglePasswordVisibility {
    BOOL nextSecure = !self.pass1Field.secureTextEntry;
    self.pass1Field.secureTextEntry = nextSecure;
    self.pass2Field.secureTextEntry = nextSecure;
    [self.eyeButton setImage:[UIImage systemImageNamed:(nextSecure ? @"eye" : @"eye.slash")] forState:UIControlStateNormal];
}

- (void)finishChanged:(BOOL)ok openLogin:(BOOL)openLogin {
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(BOOL) = self.onComplete;
    self.onComplete = nil;
    UIViewController *presenter = self.presentingViewController;
    [self dismissViewControllerAnimated:YES completion:^{
        if (openLogin && presenter) {
            [FHActions presentLoginFrom:presenter completion:cb];
        } else if (cb) {
            cb(ok);
        }
    }];
}

- (void)cancelTapped {
    if (self.submitting) return;
    [self finishChanged:NO openLogin:NO];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (self.finished) return;
    self.finished = YES;
    void (^cb)(BOOL) = self.onComplete;
    self.onComplete = nil;
    if (cb) cb(NO);
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.tokenField) [self.pass1Field becomeFirstResponder];
    else if (textField == self.pass1Field) [self.pass2Field becomeFirstResponder];
    else [self submitTapped];
    return YES;
}

- (void)submitTapped {
    if (self.submitting) return;
    NSString *tok = [FHActions extractRestoreToken:self.tokenField.text];
    NSString *p1 = self.pass1Field.text ?: @"";
    NSString *p2 = self.pass2Field.text ?: @"";
    if (tok.length == 0) {
        self.errorText = @"Укажите токен или ссылку из сообщения";
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [self.tableView reloadData];
        return;
    }
    if (p1.length < 8 || p1.length > 20) {
        self.errorText = @"Пароль должен быть от 8 до 20 символов";
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [self.tableView reloadData];
        return;
    }
    if (![p1 isEqualToString:p2]) {
        self.errorText = @"Пароли не совпадают";
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [self.tableView reloadData];
        return;
    }
    [self.view endEditing:YES];
    self.errorText = nil;
    self.submitting = YES;
    self.modalInPresentation = YES;
    self.navigationController.modalInPresentation = YES;
    [self.tableView reloadData];

    __weak FHPasswordRestoreSheetViewController *weakSelf = self;
    [[FHClient shared] changePasswordWithToken:tok newPassword:p1 completion:^(BOOL ok, NSString *msg) {
        FHPasswordRestoreSheetViewController *s = weakSelf;
        if (!s) return;
        s.submitting = NO;
        s.modalInPresentation = NO;
        s.navigationController.modalInPresentation = NO;
        if (!ok) {
            s.errorText = msg.length ? msg : @"Не удалось сменить пароль";
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
            [s.tableView reloadData];
            return;
        }
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        [s finishChanged:YES openLogin:YES];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return section == 0 ? 3 : 1; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return self.errorText.length ? self.errorText : @"Вставьте токен или полную ссылку из Telegram/VK и задайте новый пароль.";
    return nil;
}
- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (section == 0 && [view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.errorText.length ? [UIColor systemRedColor] : [UIColor secondaryLabelColor];
    }
}
- (UITableViewCell *)fieldCell:(UITextField *)tf rid:(NSString *)rid {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:rid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        [cell.contentView addSubview:tf];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [tf.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:11.0],
            [tf.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-11.0],
            [tf.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [tf.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        ]];
    }
    tf.enabled = !self.submitting;
    return cell;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        if (ip.row == 0) return [self fieldCell:self.tokenField rid:@"r0"];
        if (ip.row == 1) return [self fieldCell:self.pass1Field rid:@"r1"];
        return [self fieldCell:self.pass2Field rid:@"r2"];
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"rSub"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"rSub"];
        cell.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = 911;
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        [btn addTarget:self action:@selector(submitTapped) forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:btn];
        [NSLayoutConstraint activateConstraints:@[
            [btn.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
            [btn.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [btn.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
            [btn.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
            [btn.heightAnchor constraintGreaterThanOrEqualToConstant:50.0],
        ]];
    }
    UIButton *btn = (UIButton *)[cell.contentView viewWithTag:911];
    UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
    cfg.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    cfg.buttonSize = UIButtonConfigurationSizeLarge;
    cfg.title = self.submitting ? @"Сохранение…" : @"Сменить пароль";
    cfg.showsActivityIndicator = self.submitting;
    btn.configuration = cfg;
    btn.enabled = !self.submitting;
    return cell;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionBack) { [self cancelTapped]; return YES; }
    return NO;
}

@end

static UIViewController * _Nullable FHUsablePresenter(UIViewController * _Nullable vc) {
    if (!vc) return nil;
    UIViewController *top = vc;
    while (top.presentedViewController &&
           !top.presentedViewController.isBeingDismissed &&
           ![top.presentedViewController isKindOfClass:[UIAlertController class]]) {
        top = top.presentedViewController;
    }
    if (top.view.window || top.navigationController.view.window) return top;
    if (vc.view.window || vc.navigationController.view.window) return vc;
    return nil;
}

static void FHPresentSafely(UIViewController * _Nullable vc,
                            UIViewController *modal,
                            NSInteger retries,
                            void (^ _Nullable onPresented)(void),
                            void (^ _Nullable onFailed)(void)) {
    UIViewController *target = FHUsablePresenter(vc);
    if (!target) {
        if (onFailed) onFailed();
        return;
    }
    BOOL busy = target.isBeingDismissed || target.isBeingPresented ||
        (target.presentedViewController != nil &&
         (target.presentedViewController.isBeingDismissed ||
          [target.presentedViewController isKindOfClass:[UIAlertController class]]));
    if (busy) {
        if (retries > 0) {
            __weak UIViewController *weakVc = vc;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FHPresentSafely(weakVc, modal, retries - 1, onPresented, onFailed);
            });
            return;
        }
        if (target.presentedViewController != nil) {
            if (onFailed) onFailed();
            return;
        }
    }
    [target presentViewController:modal animated:YES completion:onPresented];
}

static NSMutableSet<NSNumber *> *FHClosingSessionIds(void) {
    static NSMutableSet<NSNumber *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

static NSMutableSet<NSNumber *> *FHResolvingPcIds(void) {
    static NSMutableSet<NSNumber *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

@implementation FHActions

+ (void)showError:(NSString *)message from:(UIViewController *)vc {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"FogHub" message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    FHPresentSafely(vc, a, 6, nil, nil);
}

+ (NSString *)extractRestoreToken:(nullable NSString *)raw {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([s containsString:@"://"] || [s containsString:@"token="]) {
        NSURLComponents *c = [NSURLComponents componentsWithString:s];
        for (NSURLQueryItem *it in c.queryItems) {
            if ([it.name isEqualToString:@"token"] && it.value.length > 0) return it.value;
        }
    }
    return s;
}

+ (void)presentLoginFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    FHLoginSheetViewController *login = [FHLoginSheetViewController new];
    login.onComplete = completion;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:login];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)present2FAFrom:(UIViewController *)vc
                 token:(NSString *)twoFactorToken
             expiresIn:(NSInteger)expiresIn
               message:(NSString *)message
            completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    FH2FAViewController *twoFA = [[FH2FAViewController alloc] initWithTwoFactorToken:twoFactorToken expiresIn:expiresIn message:message];
    twoFA.onSuccess = ^(FHUser *user) {
        if (completion) completion(YES);
    };
    twoFA.onRestartLogin = ^{
        UIViewController *s = FHUsablePresenter(weakVc);
        if (s) [self presentLoginFrom:s completion:completion];
        else if (completion) completion(NO);
    };
    twoFA.onCancel = ^{
        if (completion) completion(NO);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:twoFA];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentPasswordRestoreFrom:(UIViewController *)vc initialLogin:(NSString *)login completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Восстановление пароля"
                                                               message:@"Ссылка с токеном сброса придёт в подключённый Telegram или VK."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Логин";
        tf.text = login;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.textContentType = UITextContentTypeUsername;
    }];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отправить ссылку" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *u = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (u.length == 0) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (s) [self showError:@"Укажите логин" from:s];
            if (completion) completion(NO);
            return;
        }
        [[FHClient shared] restorePasswordForLogin:u completion:^(BOOL ok, NSString *msg) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (!ok) {
                if (s) [self showError:msg ?: @"Не удалось отправить ссылку" from:s];
                if (completion) completion(NO);
                return;
            }
            if (!s) {
                if (completion) completion(NO);
                return;
            }
            UIAlertController *next = [UIAlertController alertControllerWithTitle:@"Восстановление пароля"
                                                                          message:msg
                                                                   preferredStyle:UIAlertControllerStyleAlert];
            [next addAction:[UIAlertAction fh_actionWithTitle:@"Ввести токен и новый пароль" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                UIViewController *s2 = FHUsablePresenter(weakVc);
                if (s2) [self presentChangePasswordWithTokenFrom:s2 completion:completion];
                else if (completion) completion(NO);
            }]];
            [next addAction:[UIAlertAction fh_actionWithTitle:@"Закрыть" style:UIAlertActionStyleCancel handler:^(UIAlertAction *y) {
                if (completion) completion(NO);
            }]];
            FHPresentSafely(weakVc, next, 6, nil, ^{ if (completion) completion(NO); });
        }];
    }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Уже есть токен" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIViewController *s = FHUsablePresenter(weakVc);
        if (s) [self presentChangePasswordWithTokenFrom:s completion:completion];
        else if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentChangePasswordWithTokenFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    FHPasswordRestoreSheetViewController *sheet = [FHPasswordRestoreSheetViewController new];
    sheet.onComplete = completion;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentRegistrationFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    FHRegisterViewController *reg = [FHRegisterViewController new];
    reg.onRegistered = ^(FHUser *user) {
        if (completion) completion(YES);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:reg];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (NSString *)plainAddress:(nullable NSString *)address {
    NSString *a = [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSRange r = [a rangeOfString:@"://"];
    return r.location == NSNotFound ? a : [a substringFromIndex:NSMaxRange(r)];
}

+ (void)confirmBookPcId:(NSInteger)pcId name:(NSString *)name priceKopecks:(int64_t)priceKopecks pin:(NSString *)pin
                   from:(UIViewController *)vc completion:(void (^)(BOOL, NSString *))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO, nil);
        return;
    }
    __weak UIViewController *weakVc = vc;
    if (![FHClient shared].hasStoredAuth) {
        [self presentLoginFrom:presenter completion:^(BOOL ok) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (ok && s) [self confirmBookPcId:pcId name:name priceKopecks:priceKopecks pin:pin from:s completion:completion];
            else if (completion) completion(NO, nil);
        }];
        return;
    }

    NSString *title = name.length ? name : [NSString stringWithFormat:@"ПК #%ld", (long)pcId];
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:title
                                                                     message:@"Читаю параметры запуска…"
                                                              preferredStyle:UIAlertControllerStyleAlert];
    FHPresentSafely(vc, loading, 6, ^{
        [[FHClient shared] fetchPlayInfoForPc:pcId gameId:nil resume:NO completion:^(FHPlayInfo *info, NSError *err) {
            [loading dismissViewControllerAnimated:YES completion:^{
                UIViewController *s = FHUsablePresenter(weakVc);
                if (err || !info) {
                    if (s) [FHActions showError:err.localizedDescription ?: @"Не удалось получить параметры запуска" from:s];
                    if (completion) completion(NO, nil);
                    return;
                }
                if (!s) {
                    if (completion) completion(NO, nil);
                    return;
                }
                NSString *playInfoAddr = [FHActions plainAddress:info.urlMoonlight];
                if (playInfoAddr.length > 0) {
                    [[FHClient shared] rememberMoonlightAddress:playInfoAddr forPc:pcId];
                }
                FHBookingConfirmViewController *confirmVC = [[FHBookingConfirmViewController alloc] initWithPlayInfo:info
                                                                                                                pcId:pcId
                                                                                                              pcName:title
                                                                                                       manualPinMode:YES
                                                                                                          initialPin:pin];
                confirmVC.onCancel = ^{
                    if (completion) completion(NO, nil);
                };
                confirmVC.onConfirm = ^(BOOL useBonus, BOOL insecure, NSString *enteredPin, UINavigationController *nav) {
                    [nav dismissViewControllerAnimated:YES completion:^{
                        UIAlertController *booking = [UIAlertController alertControllerWithTitle:title
                                                                                         message:@"Запускаю сессию…"
                                                                                  preferredStyle:UIAlertControllerStyleAlert];
                        void (^startPlay)(void) = ^{
                            NSNumber *gid = info.gameId > 0 ? @(info.gameId) : nil;
                            [[FHClient shared] playPc:pcId gameId:gid resume:NO pin:enteredPin useBonus:useBonus insecure:insecure
                                           completion:^(FHPlaySuccess *ps, NSInteger httpStatus, NSError *playErr) {
                                void (^presentBookedAlert)(FHPlaySuccess *) = ^(FHPlaySuccess *finalPs) {
                                    void (^presentWithRawAddress)(NSString *) = ^(NSString *rawAddr) {
                                        void (^showBooked)(void) = ^{
                                            NSString *addr = [FHActions plainAddress:rawAddr];
                                            NSMutableArray *lines = [NSMutableArray array];
                                            if (finalPs.session.sessionId > 0) {
                                                [lines addObject:[NSString stringWithFormat:@"Сессия #%ld", (long)finalPs.session.sessionId]];
                                            }
                                            if (finalPs.session.dateStart.length) {
                                                [lines addObject:[NSString stringWithFormat:@"Начало: %@", finalPs.session.dateStart]];
                                            }
                                            if (addr.length) {
                                                [lines addObject:[NSString stringWithFormat:@"Адрес сервера: %@", addr]];
                                            }
                                            if (finalPs.message.length) {
                                                [lines addObject:finalPs.message];
                                            }
                                            [lines addObject:@"Если не подключитесь, завершите сессию в FogHub, чтобы не тратить баланс."];
                                            UIAlertController *done = [UIAlertController alertControllerWithTitle:@"Сессия началась"
                                                                                                          message:[lines componentsJoinedByString:@"\n"]
                                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                                            if (addr.length) {
                                                [done addAction:[UIAlertAction fh_actionWithTitle:@"Подключиться к ПК" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                                                    [FHActions addToMoonlight:addr pcId:pcId];
                                                }]];
                                            }
                                            NSString *micURL = finalPs.urlMicrophone.length > 0 ? finalPs.urlMicrophone : ps.urlMicrophone;
                                            if ([FHActions isValidMicrophoneURLString:micURL]) {
                                                [done addAction:[UIAlertAction fh_actionWithTitle:@"Подключить микрофон" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                                                    UIViewController *p = FHUsablePresenter(weakVc);
                                                    if (p) [FHActions openMicrophoneURLString:micURL from:p];
                                                }]];
                                            }
                                            [done addAction:[UIAlertAction fh_actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                                            FHPresentSafely(weakVc, done, 6, nil, nil);
                                            if (completion) completion(YES, addr.length ? addr : nil);
                                        };
                                        if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showBooked];
                                        else showBooked();
                                    };

                                    if (playInfoAddr.length > 0) {
                                        presentWithRawAddress(playInfoAddr);
                                    } else {
                                        [[FHClient shared] resolveMoonlightAddressForPc:pcId completion:^(NSString *rawAddr, NSError *addrErr) {
                                            presentWithRawAddress(rawAddr);
                                        }];
                                    }
                                };

                                if (ps) {
                                    [[FHClient shared] fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                                        presentBookedAlert(confirmed ?: ps);
                                    }];
                                    return;
                                }

                                if (httpStatus == 0 || httpStatus >= 500) {
                                    booking.message = @"Ответ сервера неясен. Проверяю статус сессии…";
                                    [[FHClient shared] checkSessionForPc:pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
                                        if (check == FHSessionCheckActive) {
                                            [[FHClient shared] fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                                                FHPlaySuccess *fallback = [FHPlaySuccess new];
                                                fallback.session = session;
                                                presentBookedAlert(confirmed ?: fallback);
                                            }];
                                            return;
                                        }
                                        void (^showOutcome)(void) = ^{
                                            UIViewController *p = FHUsablePresenter(weakVc);
                                            if (check == FHSessionCheckNone) {
                                                NSString *errText = playErr.localizedDescription ?: @"Бронь не прошла";
                                                NSString *msg = note.length ? [NSString stringWithFormat:@"%@\n%@", errText, note] : errText;
                                                if (p) [FHActions showError:msg from:p];
                                            } else {
                                                NSString *errText = playErr.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus];
                                                NSString *msg = [NSString stringWithFormat:@"Не удалось подтвердить, началась ли сессия (%@).\n%@\nПроверьте раздел «Сессии» на экране FogHub и завершите её, если она идёт.",
                                                                 errText, note ?: @""];
                                                UIAlertController *warn = [UIAlertController alertControllerWithTitle:@"Результат брони неизвестен"
                                                                                                              message:msg
                                                                                                       preferredStyle:UIAlertControllerStyleAlert];
                                                [warn addAction:[UIAlertAction fh_actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                                                FHPresentSafely(weakVc, warn, 6, nil, nil);
                                            }
                                            if (completion) completion(NO, nil);
                                        };
                                        if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showOutcome];
                                        else showOutcome();
                                    }];
                                    return;
                                }

                                void (^showFail)(void) = ^{
                                    UIViewController *p = FHUsablePresenter(weakVc);
                                    if (p) {
                                        [FHActions showError:playErr.localizedDescription ?: @"Бронь не прошла" from:p];
                                    }
                                    if (completion) completion(NO, nil);
                                };
                                if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showFail];
                                else showFail();
                            }];
                        };
                        FHPresentSafely(weakVc, booking, 6, startPlay, startPlay);
                    }];
                };
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:confirmVC];
                nav.modalPresentationStyle = UIModalPresentationFormSheet;
                FHPresentSafely(weakVc, nav, 6, nil, ^{ if (completion) completion(NO, nil); });
            }];
        }];
    }, ^{
        if (completion) completion(NO, nil);
    });
}

+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    NSInteger sessionId = session.sessionId;
    NSMutableSet<NSNumber *> *closingIds = FHClosingSessionIds();
    if (sessionId <= 0 || [closingIds containsObject:@(sessionId)]) {
        if (completion) completion(NO);
        return;
    }
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *pcTitle = session.pcName.length ? session.pcName : (session.pcId > 0 ? [NSString stringWithFormat:@"ПК #%ld", (long)session.pcId] : nil);
    if (pcTitle.length) [parts addObject:pcTitle];
    if (session.gameName.length) [parts addObject:session.gameName];
    [parts addObject:[NSString stringWithFormat:@"сессия #%ld", (long)sessionId]];

    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Завершить сессию?"
                                                               message:[parts componentsJoinedByString:@" · "]
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Завершить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        if ([closingIds containsObject:@(sessionId)]) {
            if (completion) completion(NO);
            return;
        }
        [closingIds addObject:@(sessionId)];

        UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"Завершение сессии"
                                                                          message:@"Закрываю сессию…"
                                                                   preferredStyle:UIAlertControllerStyleAlert];
        void (^runClose)(void) = ^{
            [[FHClient shared] closeSessionWithResult:sessionId completion:^(FHSession *closedSession, BOOL ok, NSString *message) {
                void (^finish)(void) = ^{
                    [closingIds removeObject:@(sessionId)];
                    void (^afterDismiss)(void) = ^{
                        UIViewController *target = FHUsablePresenter(weakVc);
                        if (!ok) {
                            if (target) [FHActions showError:message ?: @"Не удалось завершить сессию" from:target];
                            if (completion) completion(NO);
                            return;
                        }
                        BOOL alreadyReviewed = session.hasReview || closedSession.hasReview || (session.review != nil) || (closedSession.review != nil);
                        if (!alreadyReviewed && target) {
                            NSString *rateTitle = closedSession.pcName.length ? closedSession.pcName : pcTitle;
                            [FHActions askRateSession:sessionId title:rateTitle from:target completion:^(BOOL rated) {
                                if (completion) completion(YES);
                            }];
                        } else {
                            if (completion) completion(YES);
                        }
                    };
                    if (progress.presentingViewController) {
                        [progress dismissViewControllerAnimated:YES completion:afterDismiss];
                    } else {
                        afterDismiss();
                    }
                };
                if ([NSThread isMainThread]) finish();
                else dispatch_async(dispatch_get_main_queue(), finish);
            }];
        };

        FHPresentSafely(weakVc, progress, 6, runClose, runClose);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)askRateSession:(NSInteger)sessionId title:(NSString *)title from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *target = FHUsablePresenter(vc);
    if (!target) {
        if (completion) completion(NO);
        return;
    }
    FHReviewViewController *rev = [[FHReviewViewController alloc] initWithSessionId:sessionId title:title];
    rev.onSaved = ^(FHReview *saved) {
        if (completion) completion(YES);
    };
    rev.onCancel = ^{
        if (completion) completion(NO);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:rev];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)openPcInMoonlight:(NSInteger)pcId from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    NSMutableSet<NSNumber *> *resolving = FHResolvingPcIds();
    if (pcId <= 0 || [resolving containsObject:@(pcId)]) {
        if (completion) completion(NO);
        return;
    }
    [resolving addObject:@(pcId)];
    __weak UIViewController *weakVc = vc;
    [[FHClient shared] resolveMoonlightAddressForPc:pcId completion:^(NSString *addr, NSError *err) {
        void (^finish)(void) = ^{
            [resolving removeObject:@(pcId)];
            NSString *plain = [FHActions plainAddress:addr];
            if (plain.length > 0) {
                FHMoonlightBridge *b = [FHMoonlightBridge shared];
                TemporaryHost *h = b.hostForAddress ? b.hostForAddress(plain) : nil;
                if (h && b.openHost) b.openHost(h);
                else [FHActions addToMoonlight:plain pcId:pcId];
                if (completion) completion(YES);
            } else {
                UIViewController *s = FHUsablePresenter(weakVc);
                if (s) [FHActions showError:err.localizedDescription ?: @"Адрес игрового ПК не найден" from:s];
                if (completion) completion(NO);
            }
        };
        if ([NSThread isMainThread]) finish();
        else dispatch_async(dispatch_get_main_queue(), finish);
    }];
}

+ (BOOL)isValidMicrophoneURLString:(nullable NSString *)rawURL {
    if (![rawURL isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = [rawURL stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url) return NO;
    NSString *scheme = [url.scheme lowercaseString];
    if (![scheme isEqualToString:@"fogmic"]) return NO;
    return url.host.length > 0;
}

+ (void)openMicrophoneURLString:(nullable NSString *)rawURL from:(UIViewController *)vc {
    NSString *trimmed = [rawURL stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (![self isValidMicrophoneURLString:trimmed]) {
        [self showError:@"Некорректная ссылка микрофона." from:vc];
        return;
    }
    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url) {
        [self showError:@"Некорректная ссылка микрофона." from:vc];
        return;
    }
    __weak UIViewController *weakVc = vc;
    dispatch_block_t openBlock = ^{
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL success) {
            if (success) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                UIViewController *target = FHUsablePresenter(weakVc);
                if (target) {
                    [FHActions showError:@"Не удалось открыть микрофон. Установите приложение FogHub Micro для ссылок fogmic://." from:target];
                }
            });
        }];
    };
    if ([NSThread isMainThread]) openBlock();
    else dispatch_async(dispatch_get_main_queue(), openBlock);
}

static void (^sAddHostHandler)(NSString *);

+ (void)setAddHostHandler:(void (^)(NSString *))handler {
    sAddHostHandler = [handler copy];
}

+ (void)addToMoonlight:(NSString *)address pcId:(NSInteger)pcId {
    if (sAddHostHandler) {
        sAddHostHandler([self plainAddress:address]);
        return;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:FHAddMoonlightHostNotification object:nil
                                                      userInfo:@{@"address": [self plainAddress:address], @"pcId": @(pcId)}];
}

@end
