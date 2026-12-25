//
//  FHRegisterViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHRegisterViewController.h"
#import "FHProfileViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

typedef NS_ENUM(NSInteger, FHRegSection) {
    FHRegSectionCredentials = 0,
    FHRegSectionOptions,
    FHRegSectionAgreement,
    FHRegSectionSubmit,
    FHRegSectionCount,
};

@interface FHRegisterViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *loginField;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UITextField *confirmField;
@property (nonatomic, strong) UITextField *referralField;
@property (nonatomic, strong, nullable) NSNumber *regionId;
@property (nonatomic, copy, nullable) NSString *regionName;
@property (nonatomic) BOOL alignAgreed;
@property (nonatomic) BOOL submitting;
@end

@implementation FHRegisterViewController

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _alignAgreed = NO;
    }
    return self;
}

- (UITextField *)fieldWithPlaceholder:(NSString *)ph secure:(BOOL)secure {
    UITextField *tf = [UITextField new];
    tf.placeholder = ph;
    tf.secureTextEntry = secure;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.clearButtonMode = secure ? UITextFieldViewModeNever : UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    if (secure) {
        UIButton *eye = [UIButton buttonWithType:UIButtonTypeSystem];
        [eye setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
        eye.tintColor = [UIColor secondaryLabelColor];
        eye.accessibilityLabel = @"Показать пароль";
        eye.frame = CGRectMake(0, 0, 36, 36);
        [eye addTarget:self action:@selector(toggleSecureField:) forControlEvents:UIControlEventTouchUpInside];
        tf.rightView = eye;
        tf.rightViewMode = UITextFieldViewModeAlways;
    }
    return tf;
}

- (void)toggleSecureField:(UIButton *)sender {
    UITextField *tf = (sender == self.passwordField.rightView) ? self.passwordField : self.confirmField;
    BOOL nextSecure = !tf.secureTextEntry;
    tf.secureTextEntry = nextSecure;
    [sender setImage:[UIImage systemImageNamed:(nextSecure ? @"eye" : @"eye.slash")] forState:UIControlStateNormal];
    sender.accessibilityLabel = nextSecure ? @"Показать пароль" : @"Скрыть пароль";
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Регистрация";
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(close)];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    self.loginField = [self fieldWithPlaceholder:@"Логин" secure:NO];
    self.loginField.textContentType = UITextContentTypeUsername;
    self.passwordField = [self fieldWithPlaceholder:@"Пароль (8-20 символов)" secure:YES];
    self.passwordField.textContentType = UITextContentTypeNewPassword;
    self.confirmField = [self fieldWithPlaceholder:@"Повторите пароль" secure:YES];
    self.confirmField.textContentType = UITextContentTypeNewPassword;
    self.referralField = [self fieldWithPlaceholder:@"Реферальный код (необязательно)" secure:NO];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == self.loginField) [self.passwordField becomeFirstResponder];
    else if (textField == self.passwordField) [self.confirmField becomeFirstResponder];
    else if (textField == self.confirmField) [self.referralField becomeFirstResponder];
    else {
        [textField resignFirstResponder];
        if (self.alignAgreed) [self submit];
    }
    return YES;
}

- (void)switchChanged:(UISwitch *)sw {
    if (sw.tag == 2) self.alignAgreed = sw.isOn;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHRegSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHRegSectionCredentials: return 4;
        case FHRegSectionOptions: return 1;
        case FHRegSectionAgreement: return 2;
        default: return 1;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHRegSectionCredentials: return @"Данные аккаунта";
        case FHRegSectionOptions: return @"Настройки";
        case FHRegSectionAgreement: return @"Согласие";
        default: return nil;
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
            [tf.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
            [tf.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
            [tf.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [tf.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
        ]];
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHRegSectionCredentials) {
        switch (ip.row) {
            case 0: return [self fieldCell:self.loginField identifier:@"f0"];
            case 1: return [self fieldCell:self.passwordField identifier:@"f1"];
            case 2: return [self fieldCell:self.confirmField identifier:@"f2"];
            default: return [self fieldCell:self.referralField identifier:@"f3"];
        }
    }
    if (ip.section == FHRegSectionOptions) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"reg"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"reg"];
        cell.textLabel.text = @"Регион";
        cell.detailTextLabel.text = self.regionName.length ? self.regionName : @"-";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (ip.section == FHRegSectionAgreement) {
        if (ip.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sw2"]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sw2"];
            cell.textLabel.text = @"Согласен с правилами, офертой и политикой ПДн";
            cell.textLabel.numberOfLines = 2;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *sw = [cell.accessoryView isKindOfClass:[UISwitch class]] ? (UISwitch *)cell.accessoryView : [UISwitch new];
            [sw removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
            sw.tag = 2;
            sw.on = self.alignAgreed;
            [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"docs"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"docs"];
        cell.textLabel.text = @"Открыть документы сайта…";
        cell.textLabel.textColor = self.view.tintColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sub"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sub"];
    cell.textLabel.text = self.submitting ? @"Регистрация…" : @"Зарегистрироваться";
    cell.textLabel.textColor = self.submitting ? [UIColor secondaryLabelColor] : self.view.tintColor;
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHRegisterViewController *weakSelf = self;
    if (ip.section == FHRegSectionOptions && ip.row == 0) {
        FHRegionPickerViewController *picker = [[FHRegionPickerViewController alloc] initWithSelectedRegionId:self.regionId];
        picker.onSelect = ^(NSNumber *regionId, NSString *regionName) {
            weakSelf.regionId = regionId;
            weakSelf.regionName = regionName;
            [weakSelf.tableView reloadData];
        };
        [self.navigationController pushViewController:picker animated:YES];
        return;
    }
    if (ip.section == FHRegSectionAgreement && ip.row == 1) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Документы foghub.ru" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        void (^openPath)(NSString *) = ^(NSString *path) {
            NSURL *u = [NSURL URLWithString:[FHBaseURL stringByAppendingString:path]];
            if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
        };
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Пользовательское соглашение" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { openPath(@"/docs/doc1.docx"); }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Оферта" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { openPath(@"/docs/oferta.docx"); }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Политика обработки ПДн" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { openPath(@"/docs/pdn.docx"); }]];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
        a.popoverPresentationController.sourceView = cell ?: self.view;
        a.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    if (ip.section == FHRegSectionSubmit) {
        [self submit];
    }
}

- (void)submit {
    if (self.submitting) return;
    [self.view endEditing:YES];
    NSString *login = [self.loginField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *pass = self.passwordField.text ?: @"";
    NSString *confirm = self.confirmField.text ?: @"";
    NSString *ref = [self.referralField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (login.length == 0) { [FHActions showError:@"Укажите логин" from:self]; return; }
    if (pass.length < 8 || pass.length > 20) { [FHActions showError:@"Пароль должен быть от 8 до 20 символов" from:self]; return; }
    if (![pass isEqualToString:confirm]) { [FHActions showError:@"Пароли не совпадают" from:self]; return; }
    if (!self.alignAgreed) { [FHActions showError:@"Подтвердите согласие с правилами, офертой и политикой ПДн" from:self]; return; }

    self.submitting = YES;
    [self.tableView reloadData];
    __weak FHRegisterViewController *weakSelf = self;
    [[FHClient shared] registerWithLogin:login password:pass align:YES referral:(ref.length ? ref : nil)
                                  region:self.regionId completion:^(FHLoginResult *res) {
        FHRegisterViewController *s = weakSelf;
        if (!s) return;
        s.submitting = NO;
        [s.tableView reloadData];
        if (res.outcome == FHLoginOutcomeSuccess) {
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            void (^cb)(FHUser *) = s.onRegistered;
            [s dismissViewControllerAnimated:YES completion:^{
                if (cb) cb(res.user);
            }];
            return;
        }
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        [FHActions showError:res.error.localizedDescription ?: @"Регистрация не удалась" from:s];
    }];
}

@end
