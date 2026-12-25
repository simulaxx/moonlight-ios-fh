//
//  FHBookingConfirmViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHBookingConfirmViewController.h"
#import "FHActions.h"
#import "FHBalanceViewController.h"
#import "FHClient.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

typedef NS_ENUM(NSInteger, FHBookSection) {
    FHBookSectionParams = 0,
    FHBookSectionOptions,
    FHBookSectionConfirm,
    FHBookSectionCount,
};

@interface FHBookingConfirmViewController () <UIAdaptivePresentationControllerDelegate, UITextFieldDelegate, FHGamepadNavigable>
@property (nonatomic, strong) FHPlayInfo *playInfo;
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *pcName;
@property (nonatomic) BOOL manualPinMode;
@property (nonatomic, strong) UITextField *pinField;
@property (nonatomic) BOOL useBonus;
@property (nonatomic) BOOL insecure;
@property (nonatomic) BOOL confirmed;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *paramRows;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *optionKinds;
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
            _pinField.placeholder = @"PIN-код (4 цифры)";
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
    self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                              gamepadAction:FHGamepadActionBack
                                                                                     target:self
                                                                                   selector:@selector(cancelTapped)];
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

- (BOOL)canSpendBonusMinutes {
    FHPlayInfo *info = self.playInfo;
    if (!info || info.bonusMinutes <= 0) return NO;
    return !info.hasCanUseBonus || info.canUseBonus;
}

- (nullable NSNumber *)activeInsecurePriceKopecks {
    FHPlayInfo *info = self.playInfo;
    if (!info) return nil;
    if (info.priceInsecureKopecks != nil && info.priceInsecureKopecks.longLongValue > 0) {
        return info.priceInsecureKopecks;
    }
    if (info.pc.priceInsecureKopecks != nil && info.pc.priceInsecureKopecks.longLongValue > 0) {
        return info.pc.priceInsecureKopecks;
    }
    return nil;
}

- (NSInteger)estimatedPlayableMinutes {
    FHPlayInfo *info = self.playInfo;
    if (!info) return -1;
    NSNumber *insecPrice = [self activeInsecurePriceKopecks];
    int64_t activePrice = (self.insecure && insecPrice != nil) ? insecPrice.longLongValue : info.priceKopecks;
    if (activePrice <= 0) return -1;
    NSInteger paidMins = info.balanceKopecks > 0 ? (NSInteger)((info.balanceKopecks * 60LL) / activePrice) : 0;
    NSInteger bonusMins = (self.useBonus && [self canSpendBonusMinutes]) ? info.bonusMinutes : 0;
    return paidMins + bonusMins;
}

- (BOOL)isBalanceLow {
    NSInteger mins = [self estimatedPlayableMinutes];
    return (mins >= 0 && mins < 10);
}

- (void)openTopUpTapped {
    FHBalanceViewController *bal = [FHBalanceViewController new];
    __weak FHBookingConfirmViewController *weakSelf = self;
    bal.onBalanceChange = ^{
        FHBookingConfirmViewController *s = weakSelf;
        if (!s) return;
        NSNumber *gid = s.playInfo.gameId > 0 ? @(s.playInfo.gameId) : nil;
        [[FHClient shared] fetchPlayInfoForPc:s.pcId gameId:gid resume:!s.manualPinMode completion:^(FHPlayInfo *updated, NSError *err) {
            FHBookingConfirmViewController *s2 = weakSelf;
            if (!s2 || !updated) return;
            s2.playInfo = updated;
            [s2 rebuildRows];
            [s2.tableView reloadData];
        }];
    };
    [self.navigationController pushViewController:bal animated:YES];
}

- (void)rebuildRows {
    FHPlayInfo *info = self.playInfo;
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:@[@"Компьютер", self.pcName]];

    NSString *gameTitle = @"По умолчанию";
    if (info.game.name.length) {
        NSString *meta = [info.game pcGameMetadataSummary];
        gameTitle = meta.length
            ? [NSString stringWithFormat:@"%@ (%@)", info.game.name, meta]
            : info.game.name;
    } else if (info.gameId > 0) {
        gameTitle = [NSString stringWithFormat:@"Игра #%ld", (long)info.gameId];
    }
    [rows addObject:@[@"Игра", gameTitle]];

    NSString *modeText;
    if (self.manualPinMode) {
        modeText = @"С вашим PIN-кодом";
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
            [rows addObject:@[@"Адрес сервера", addr]];
        }
    }

    NSNumber *insecPrice = [self activeInsecurePriceKopecks];
    int64_t activePrice = (self.insecure && insecPrice != nil)
        ? insecPrice.longLongValue
        : info.priceKopecks;
    NSString *priceText = activePrice > 0
        ? [NSString stringWithFormat:@"%@ ₽/час%@", [FHPc formatKopecks:activePrice], (self.insecure ? @" (insecure)" : @"")]
        : @"по тарифу ПК";
    [rows addObject:@[@"Тариф", priceText]];

    if (info.allowInsecure && insecPrice != nil) {
        [rows addObject:@[@"Цена insecure", [NSString stringWithFormat:@"%@ ₽/час", [FHPc formatKopecks:insecPrice.longLongValue]]]];
    }

    [rows addObject:@[@"Баланс", [NSString stringWithFormat:@"%@ ₽", [FHUser formatBalanceKopecks:info.balanceKopecks]]]];
    NSInteger estMins = [self estimatedPlayableMinutes];
    if (estMins >= 0) {
        NSString *estText;
        if (estMins < 1) {
            estText = @"недостаточно средств";
        } else if (estMins >= 60) {
            NSInteger h = estMins / 60;
            NSInteger m = estMins % 60;
            estText = m > 0 ? [NSString stringWithFormat:@"~%ld ч %ld мин", (long)h, (long)m]
                            : [NSString stringWithFormat:@"~%ld ч", (long)h];
        } else {
            estText = [NSString stringWithFormat:@"~%ld мин", (long)estMins];
        }
        [rows addObject:@[@"Хватит примерно на", estText]];
    }
    BOOL canSpendBonus = [self canSpendBonusMinutes];
    if (info.bonusMinutes > 0 && !canSpendBonus) {
        [rows addObject:@[@"Бонусные минуты", [NSString stringWithFormat:@"%ld мин (нельзя списать на этом ПК)", (long)info.bonusMinutes]]];
    } else {
        [rows addObject:@[@"Бонусные минуты", [NSString stringWithFormat:@"%ld мин", (long)info.bonusMinutes]]];
    }
    self.paramRows = rows;

    NSMutableArray *opts = [NSMutableArray array];
    if (self.manualPinMode) [opts addObject:@1];
    if (canSpendBonus) [opts addObject:@2];
    if (info.allowInsecure) [opts addObject:@3];
    self.optionKinds = opts;
}

- (void)switchChanged:(UISwitch *)sw {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    if (sw.tag == 2) {
        self.useBonus = sw.isOn;
        [self rebuildRows];
        [self.tableView reloadData];
    } else if (sw.tag == 3) {
        self.insecure = sw.isOn;
        [self rebuildRows];
        [self.tableView reloadData];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHBookSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHBookSectionParams: return (NSInteger)self.paramRows.count;
        case FHBookSectionOptions: return (NSInteger)self.optionKinds.count;
        case FHBookSectionConfirm: return [self isBalanceLow] ? 2 : 1;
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
        BOOL canSpendBonus = [self canSpendBonusMinutes];
        if (canSpendBonus && self.playInfo.allowInsecure) {
            return @"Бонусы по умолчанию накапливаются (переключатель выключен). Режим insecure передаёт видеопоток без шифрования и иногда стоит дешевле.";
        }
        if (canSpendBonus) {
            return @"По умолчанию бонусные минуты накапливаются (переключатель выключен).";
        }
        if (self.playInfo.allowInsecure) {
            return @"Режим insecure передаёт видеопоток без шифрования и иногда стоит дешевле.";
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
            cell.textLabel.text = self.playInfo.bonusUseLabel.length > 0
                ? self.playInfo.bonusUseLabel
                : [NSString stringWithFormat:@"Списать бонусные минуты (%ld мин)", (long)self.playInfo.bonusMinutes];
            cell.detailTextLabel.text = self.playInfo.bonusKeepLabel.length > 0
                ? [NSString stringWithFormat:@"Выкл: %@", self.playInfo.bonusKeepLabel]
                : @"Выкл: накапливать";
            sw.on = self.useBonus;
        } else {
            cell.textLabel.text = @"Режим insecure";
            NSNumber *insecPrice = [self activeInsecurePriceKopecks];
            cell.detailTextLabel.text = insecPrice
                ? [NSString stringWithFormat:@"Без шифрования потока · %@ ₽/ч", [FHPc formatKopecks:insecPrice.longLongValue]]
                : @"Без шифрования видеопотока";
            sw.on = self.insecure;
        }
        cell.textLabel.numberOfLines = 2;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    if ([self isBalanceLow] && ip.row == 0) {
        UITableViewCell *topup = [tableView dequeueReusableCellWithIdentifier:@"topup"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"topup"];
        UIListContentConfiguration *cfg = [UIListContentConfiguration cellConfiguration];
        cfg.text = @"Пополнить баланс";
        cfg.image = [UIImage systemImageNamed:@"rublesign.circle.fill"];
        cfg.textProperties.color = self.view.tintColor;
        cfg.imageProperties.tintColor = self.view.tintColor;
        topup.contentConfiguration = cfg;
        topup.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return topup;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"go"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"go"];
    cell.textLabel.text = self.manualPinMode ? @"Забронировать" : @"Забронировать и подключить";
    cell.textLabel.textColor = [UIColor systemGreenColor];
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section != FHBookSectionConfirm) return;
    if ([self isBalanceLow] && ip.row == 0) {
        [self openTopUpTapped];
        return;
    }
    if (self.confirmed) return;
    NSString *pin = nil;
    if (self.manualPinMode) {
        NSString *trimmed = [self.pinField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
        if (trimmed.length != 4 || [trimmed rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Неверный PIN"
                                                                       message:@"Введите ровно 4 цифры PIN из диалога сопряжения Moonlight."
                                                                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction fh_actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
            return;
        }
        pin = trimmed;
    }
    [self.view endEditing:YES];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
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

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionBack) {
        if (self.pinField.isFirstResponder) {
            return NO;
        }
        [self cancelTapped];
        return YES;
    }
    return NO;
}

@end
