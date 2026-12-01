//
//  FHBookingConfirmViewController.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHBookingConfirmViewController.h"
#import "FHActions.h"

typedef NS_ENUM(NSInteger, FHBookSection) {
    FHBookSectionParams = 0,
    FHBookSectionOptions,
    FHBookSectionConfirm,
    FHBookSectionCount,
};

@interface FHBookingConfirmViewController () <UIAdaptivePresentationControllerDelegate, UITextFieldDelegate>
@property (nonatomic, strong) FHPlayInfo *playInfo;
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *pcName;
@property (nonatomic) BOOL manualPinMode;
@property (nonatomic, strong) UITextField *pinField;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL insecure;
@property (nonatomic) BOOL confirmed;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *paramRows;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *optionKinds;   // 1 = PIN, 2 = use_bonus, 3 = insecure
@end

@implementation FHBookingConfirmViewController

- (instancetype)initWithPlayInfo:(FHPlayInfo *)playInfo
                            pcId:(NSInteger)pcId
                          pcName:(NSString *)pcName
                   manualPinMode:(BOOL)manualPinMode
                      initialPin:(NSString *)initialPin {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _playInfo = playInfo;
        _pcId = pcId;
        NSString *resolvedName = playInfo.pc.name.length ? playInfo.pc.name : (pcName.length ? pcName : [NSString stringWithFormat:@"ПК #%ld", (long)pcId]);
        _pcName = resolvedName;
        _manualPinMode = manualPinMode;
        // По умолчанию бонусные минуты накапливаются (use_bonus = false), если пользователь не выбрал списание.
        _useBonus = NO;
        _insecure = playInfo.allowInsecure ? playInfo.insecure : NO;

        if (manualPinMode) {
            _pinField = [UITextField new];
            _pinField.placeholder = @"PIN из Moonlight (4 цифры)";
            _pinField.keyboardType = UIKeyboardTypeNumberPad;
            _pinField.clearButtonMode = UITextFieldViewModeWhileEditing;
            _pinField.text = initialPin ?: @"";
            _pinField.delegate = self;
            _pinField.translatesAutoresizingMaskIntoConstraints = NO;
        }
        self.title = [NSString stringWithFormat:@"Бронь · %@", resolvedName];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                         target:self action:@selector(cancelTapped)];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationController.presentationController.delegate = self;
    [self rebuildRows];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (!self.confirmed && self.onCancel) self.onCancel();
}

- (void)cancelTapped {
    if (self.confirmed) return;
    void (^cb)(void) = self.onCancel;
    self.onCancel = nil;
    self.onConfirm = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

#pragma mark - UITextFieldDelegate

- (BOOL)textField:(UITextField *)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString *)string {
    if (textField != self.pinField) return YES;
    if (string.length > 0) {
        NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
        if ([string rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
            return NO;
        }
    }
    NSString *cur = textField.text ?: @"";
    if (range.location + range.length > cur.length) return NO;
    NSString *next = [cur stringByReplacingCharactersInRange:range withString:string];
    return next.length <= 4;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)rebuildRows {
    FHPlayInfo *info = self.playInfo;
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:@[@"Компьютер", self.pcName]];

    NSString *gameTitle = @"По умолчанию";
    if (info.game.name.length) {
        gameTitle = info.game.launcherType.length
            ? [NSString stringWithFormat:@"%@ (%@)", info.game.name, info.game.launcherType]
            : info.game.name;
    } else if (info.gameId > 0) {
        gameTitle = [NSString stringWithFormat:@"Игра #%ld", (long)info.gameId];
    }
    [rows addObject:@[@"Игра", gameTitle]];

    NSString *modeText;
    if (self.manualPinMode) {
        modeText = @"С вашим PIN из Moonlight";
    } else if (info.resume && !info.requiresPin) {
        modeText = @"Продолжить (без PIN, если ПК сопряжён)";
    } else {
        modeText = @"Новое сопряжение (PIN передастся сам)";
    }
    [rows addObject:@[@"Подключение", modeText]];

    if (info.urlMoonlight.length > 0) {
        NSString *trimmedUrl = [info.urlMoonlight stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *addr = [FHActions plainAddress:trimmedUrl];
        if (addr.length > 0) {
            [rows addObject:@[@"Адрес Moonlight", addr]];
        }
    }

    int64_t activePrice = (self.insecure && info.pc.priceInsecureKopecks != nil && info.pc.priceInsecureKopecks.longLongValue > 0)
        ? info.pc.priceInsecureKopecks.longLongValue
        : info.priceKopecks;
    NSString *priceText = activePrice > 0
        ? [NSString stringWithFormat:@"%@ ₽/час%@", [FHPc formatKopecks:activePrice], (self.insecure ? @" (insecure)" : @"")]
        : @"по тарифу ПК";
    [rows addObject:@[@"Тариф", priceText]];

    if (info.allowInsecure && info.pc.priceInsecureKopecks != nil && info.pc.priceInsecureKopecks.longLongValue > 0) {
        [rows addObject:@[@"Цена insecure", [NSString stringWithFormat:@"%@ ₽/час", [FHPc formatKopecks:info.pc.priceInsecureKopecks.longLongValue]]]];
    }

    [rows addObject:@[@"Баланс", [NSString stringWithFormat:@"%@ ₽", [FHUser formatBalanceKopecks:info.balanceKopecks]]]];
    [rows addObject:@[@"Бонусные минуты", [NSString stringWithFormat:@"%ld мин", (long)info.bonusMinutes]]];
    self.paramRows = rows;

    NSMutableArray *opts = [NSMutableArray array];
    if (self.manualPinMode) [opts addObject:@1];
    if (info.bonusMinutes > 0) [opts addObject:@2];
    if (info.allowInsecure) [opts addObject:@3];
    self.optionKinds = opts;
}

- (void)switchChanged:(UISwitch *)sw {
    if (sw.tag == 2) {
        self.useBonus = sw.isOn;
    } else if (sw.tag == 3) {
        self.insecure = sw.isOn;
        [self rebuildRows];
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:FHBookSectionParams] withRowAnimation:UITableViewRowAnimationNone];
    }
}

#pragma mark - UITableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHBookSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHBookSectionParams: return (NSInteger)self.paramRows.count;
        case FHBookSectionOptions: return (NSInteger)self.optionKinds.count;
        case FHBookSectionConfirm: return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == FHBookSectionParams) return @"Параметры запуска";
    if (section == FHBookSectionOptions && self.optionKinds.count > 0) return @"Настройки сессии";
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == FHBookSectionOptions && self.optionKinds.count > 0) {
        if (self.playInfo.bonusMinutes > 0 && self.playInfo.allowInsecure) {
            return @"Бонусы по умолчанию накапливаются (переключатель выключен). Режим insecure доступен для этого ПК.";
        }
        if (self.playInfo.bonusMinutes > 0) {
            return @"По умолчанию бонусные минуты накапливаются (переключатель выключен).";
        }
        if (self.playInfo.allowInsecure) {
            return @"Для этого ПК разрешён режим insecure.";
        }
    }
    if (section == FHBookSectionConfirm) {
        return @"С момента нажатия начнётся платная сессия FogHub, списания идут с баланса аккаунта.";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHBookSectionParams) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"param"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"param"];
        cell.textLabel.text = self.paramRows[ip.row][0];
        cell.detailTextLabel.text = self.paramRows[ip.row][1];
        cell.detailTextLabel.numberOfLines = 2;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (ip.section == FHBookSectionOptions) {
        NSInteger kind = self.optionKinds[ip.row].integerValue;
        if (kind == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"pin"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"pin"];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                [cell.contentView addSubview:self.pinField];
                UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
                [NSLayoutConstraint activateConstraints:@[
                    [self.pinField.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
                    [self.pinField.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
                    [self.pinField.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
                    [self.pinField.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
                ]];
            }
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sw"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sw"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *sw = [cell.accessoryView isKindOfClass:[UISwitch class]] ? (UISwitch *)cell.accessoryView : [UISwitch new];
        [sw removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
        sw.tag = kind;
        if (kind == 2) {
            cell.textLabel.text = [NSString stringWithFormat:@"Списать бонусные минуты (%ld мин)", (long)self.playInfo.bonusMinutes];
            cell.detailTextLabel.text = @"Выкл - накапливать";
            sw.on = self.useBonus;
        } else {
            cell.textLabel.text = @"Режим insecure";
            NSString *pInsec = [self.playInfo.pc formattedInsecurePricePerHour];
            cell.detailTextLabel.text = pInsec ? [NSString stringWithFormat:@"Тариф insecure: %@", pInsec] : nil;
            sw.on = self.insecure;
        }
        cell.textLabel.numberOfLines = 2;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"go"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"go"];
    cell.textLabel.text = self.manualPinMode ? @"Забронировать" : @"Забронировать и подключить";
    cell.textLabel.textColor = [UIColor systemRedColor];
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section != FHBookSectionConfirm) return;
    if (self.confirmed) return;
    NSString *pin = nil;
    if (self.manualPinMode) {
        NSString *trimmed = [self.pinField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
        if (trimmed.length != 4 || [trimmed rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Неверный PIN"
                                                                       message:@"Введите ровно 4 цифры PIN из диалога сопряжения Moonlight."
                                                                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
            return;
        }
        pin = trimmed;
    }
    [self.view endEditing:YES];
    self.confirmed = YES;
    tableView.allowsSelection = NO;
    self.view.userInteractionEnabled = NO;
    void (^cb)(BOOL, BOOL, NSString *, UINavigationController *) = self.onConfirm;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (cb) {
        cb(self.useBonus, self.insecure, pin, self.navigationController);
    }
}

@end
