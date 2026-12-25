//
//  FHProfileViewController.m
//  Moonlight (форк FogHub)
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHProfileViewController.h"
#import "FHBalanceViewController.h"
#import "FHLogViewController.h"
#import "FHClient.h"
#import "FHActions.h"
#import "FHGamepadService.h"
#import "FHGamepadGlyphView.h"

@interface FHRegionPickerViewController () <UISearchBarDelegate>
@property (nonatomic, strong, nullable) NSNumber *selectedRegionId;
@property (nonatomic, strong) NSArray<FHRegion *> *allRegions;
@property (nonatomic, strong) NSArray<FHRegion *> *filteredRegions;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic) BOOL loading;
@end

@implementation FHRegionPickerViewController

- (instancetype)initWithSelectedRegionId:(NSNumber *)regionId {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _selectedRegionId = regionId;
        _allRegions = @[];
        _filteredRegions = @[];
        self.title = @"Регион";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];
    self.searchBar.placeholder = @"Поиск региона";
    self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchBar.delegate = self;
    self.tableView.tableHeaderView = self.searchBar;

    if (self.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemCancel
                                                                                  gamepadAction:FHGamepadActionBack
                                                                                         target:self
                                                                                       selector:@selector(cancelTapped)];
    } else {
        [FHGamepadGlyphView configureBackGlyphForViewController:self];
    }

    self.allRegions = [FHClient shared].regions ?: @[];
    [self applyFilter];
    if (self.allRegions.count == 0) {
        self.loading = YES;
        __weak FHRegionPickerViewController *weakSelf = self;
        [[FHClient shared] fetchRegionsWithCompletion:^(NSArray<FHRegion *> *regions, NSError *err) {
            FHRegionPickerViewController *s = weakSelf;
            if (!s) return;
            s.loading = NO;
            s.allRegions = regions ?: @[];
            [s applyFilter];
        }];
    }
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)applyFilter {
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (q.length == 0) {
        self.filteredRegions = self.allRegions;
    } else {
        self.filteredRegions = [self.allRegions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name CONTAINS[cd] %@", q]];
    }
    [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [self applyFilter]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return self.hideManualEntry ? 1 : 2;
    return MAX((NSInteger)self.filteredRegions.count, self.loading ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"Регионы FogHub";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"opt"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"opt"];
        cell.accessoryType = UITableViewCellAccessoryNone;
        if (ip.row == 0) {
            cell.textLabel.text = self.clearOptionTitle.length ? self.clearOptionTitle : @"Не выбран (сбросить)";
            cell.textLabel.textColor = [UIColor labelColor];
            if (!self.selectedRegionId) cell.accessoryType = UITableViewCellAccessoryCheckmark;
        } else {
            cell.textLabel.text = @"Ввести ID региона вручную…";
            cell.textLabel.textColor = self.view.tintColor;
        }
        return cell;
    }
    if (self.loading && self.filteredRegions.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"load"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"load"];
        cell.textLabel.text = @"Загрузка списка регионов…";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    FHRegion *r = self.filteredRegions[ip.row];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"reg"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"reg"];
    cell.textLabel.text = r.name;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"ID %ld", (long)r.regionId];
    cell.accessoryType = (self.selectedRegionId && self.selectedRegionId.integerValue == r.regionId)
        ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)finishWithRegionId:(NSNumber *)rid name:(NSString *)name {
    void (^cb)(NSNumber *, NSString *) = self.onSelect;
    if (self.navigationController.viewControllers.firstObject == self && self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:^{ if (cb) cb(rid, name); }];
    } else {
        [self.navigationController popViewControllerAnimated:YES];
        if (cb) cb(rid, name);
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 0) {
        if (ip.row == 0) {
            [self finishWithRegionId:nil name:nil];
            return;
        }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"ID региона"
                                                                   message:@"Укажите числовой идентификатор региона."
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Например, 77";
            tf.keyboardType = UIKeyboardTypeNumberPad;
            if (self.selectedRegionId) tf.text = [self.selectedRegionId stringValue];
        }];
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        __weak FHRegionPickerViewController *weakSelf = self;
        __weak UIAlertController *wa = a;
        [a addAction:[UIAlertAction fh_actionWithTitle:@"Выбрать" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSString *raw = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSInteger val = raw.integerValue;
            if (raw.length == 0 || val <= 0) {
                [FHActions showError:@"Введите положительное число" from:weakSelf];
                return;
            }
            NSString *foundName = nil;
            for (FHRegion *r in weakSelf.allRegions) {
                if (r.regionId == val) { foundName = r.name; break; }
            }
            [weakSelf finishWithRegionId:@(val) name:foundName ?: [NSString stringWithFormat:@"ID %ld", (long)val]];
        }]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    if ((NSUInteger)ip.row >= self.filteredRegions.count) return;
    FHRegion *r = self.filteredRegions[ip.row];
    [self finishWithRegionId:@(r.regionId) name:r.name];
}

@end

typedef NS_ENUM(NSInteger, FHProfileSection) {
    FHProfileSectionInfo = 0,
    FHProfileSectionSecurity,
    FHProfileSectionClient,
    FHProfileSectionNotifications,
    FHProfileSectionCount,
};

typedef NS_ENUM(NSInteger, FHProfileInfoRow) {
    FHProfileInfoRowLogin = 0,
    FHProfileInfoRowUserId,
    FHProfileInfoRowBalance,
    FHProfileInfoRowPoints,
    FHProfileInfoRowRegion,
    FHProfileInfoRowReferralMy,
    FHProfileInfoRowReferral,
};

@interface FHProfileViewController () <FHGamepadNavigable>
@property (nonatomic, strong, nullable) FHUser *user;
@property (nonatomic, strong, nullable) FHNotificationsSettings *notifications;
@property (nonatomic) BOOL loadingUser, loadingNotifs, saving, regeneratingToken;
@property (nonatomic, copy, nullable) NSString *notifsError;
@end

@implementation FHProfileViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Профиль и настройки";
    self.user = [FHClient shared].currentUser;
    self.notifications = [FHClient shared].notificationsSettings;

    [FHGamepadGlyphView configureBackGlyphForViewController:self];

    UIBarButtonItem *refresh = [FHGamepadGlyphView barButtonItemWithSystemItem:UIBarButtonSystemItemRefresh
                                                                gamepadAction:FHGamepadActionRefresh
                                                                       target:self
                                                                     selector:@selector(refreshTriggered)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refresh;

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshTriggered) forControlEvents:UIControlEventValueChanged];

    [self loadAllForceRefresh:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

- (void)refreshTriggered {
    [self loadAllForceRefresh:YES];
}

- (void)loadAllForceRefresh:(BOOL)forceRefresh {
    FHClient *c = [FHClient shared];
    self.loadingUser = YES;
    self.loadingNotifs = YES;
    self.notifsError = nil;
    __weak FHProfileViewController *weakSelf = self;

    [c fetchMeWithForceRefresh:forceRefresh completion:^(FHUser *user, NSError *err) {
        FHProfileViewController *s = weakSelf;
        if (!s) return;
        s.loadingUser = NO;
        if (user) s.user = user;
        else if (err) [FHActions showError:err.localizedDescription from:s];
        if (!s.loadingNotifs) [s.refreshControl endRefreshing];
        [s.tableView reloadData];
        if (user && s.onUpdate) s.onUpdate();
    }];

    [c fetchNotificationsWithForceRefresh:forceRefresh completion:^(FHNotificationsSettings *settings, NSError *err) {
        FHProfileViewController *s = weakSelf;
        if (!s) return;
        s.loadingNotifs = NO;
        if (settings) {
            s.notifications = settings;
            s.notifsError = nil;
        } else if (err) {
            s.notifsError = err.localizedDescription;
        }
        if (!s.loadingUser) [s.refreshControl endRefreshing];
        [s.tableView reloadData];
    }];
}

- (void)patchUser:(NSDictionary *)fields revertSwitch:(nullable UISwitch *)sw oldValue:(BOOL)oldVal {
    if (sw) sw.enabled = NO;
    self.saving = YES;
    __weak FHProfileViewController *weakSelf = self;
    [[FHClient shared] updateUserFields:fields completion:^(FHUser *user, NSError *err) {
        FHProfileViewController *s = weakSelf;
        if (!s) return;
        s.saving = NO;
        if (sw) sw.enabled = YES;
        if (err || !user) {
            if (sw) [sw setOn:oldVal animated:YES];
            [FHActions showError:err.localizedDescription ?: @"Не удалось сохранить настройку" from:s];
            return;
        }
        s.user = user;
        [s.tableView reloadData];
        if (s.onUpdate) s.onUpdate();
    }];
}

- (void)patchNotificationKey:(NSString *)key value:(BOOL)val switchControl:(UISwitch *)sw {
    sw.enabled = NO;
    __weak FHProfileViewController *weakSelf = self;
    [[FHClient shared] updateNotificationsFields:@{key: val ? @YES : @NO} completion:^(FHNotificationsSettings *settings, NSError *err) {
        FHProfileViewController *s = weakSelf;
        if (!s) return;
        sw.enabled = YES;
        if (err || !settings) {
            [sw setOn:!val animated:YES];
            [FHActions showError:err.localizedDescription ?: @"Не удалось обновить уведомления" from:s];
            return;
        }
        s.notifications = settings;
        [s.tableView reloadData];
    }];
}

- (void)switchToggled:(UISwitch *)sw {
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
    NSInteger tag = sw.tag;
    BOOL on = sw.isOn;
    switch (tag) {
        case 101:
            [self patchUser:@{@"with_2fa": on ? @YES : @NO} revertSwitch:sw oldValue:!on];
            break;
        case 201:
            [self patchUser:@{@"resume": on ? @YES : @NO} revertSwitch:sw oldValue:!on];
            break;
        case 301:
            [self patchNotificationKey:@"notify_favorite_pc" value:on switchControl:sw];
            break;
        case 302:
            [self patchNotificationKey:@"notify_favorite_game" value:on switchControl:sw];
            break;
        case 303:
            [self patchNotificationKey:@"notify_save" value:on switchControl:sw];
            break;
        case 304:
            [self patchNotificationKey:@"notify_cloud_save" value:on switchControl:sw];
            break;
        case 305:
            [self patchNotificationKey:@"notify_session" value:on switchControl:sw];
            break;
        case 306:
            [self patchNotificationKey:@"notify_pc_offline" value:on switchControl:sw];
            break;
        default:
            break;
    }
}

- (NSArray<NSNumber *> *)infoRowKinds {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObjects:
        @(FHProfileInfoRowLogin),
        @(FHProfileInfoRowUserId),
        @(FHProfileInfoRowBalance),
        nil];
    if (self.user && self.user.points > 0) {
        [rows addObject:@(FHProfileInfoRowPoints)];
    }
    [rows addObjectsFromArray:@[
        @(FHProfileInfoRowRegion),
        @(FHProfileInfoRowReferralMy),
        @(FHProfileInfoRowReferral),
    ]];
    return rows;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return FHProfileSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHProfileSectionInfo: return (NSInteger)[self infoRowKinds].count;
        case FHProfileSectionSecurity: return 6;
        case FHProfileSectionClient: return 3;
        case FHProfileSectionNotifications: return self.notifications ? 6 : 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case FHProfileSectionInfo: return @"Профиль";
        case FHProfileSectionSecurity: return @"Безопасность и 2FA";
        case FHProfileSectionClient: return @"Настройки клиента";
        case FHProfileSectionNotifications: return @"Уведомления";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == FHProfileSectionSecurity && self.user && self.user.with2fa && !self.user.telegramConnected && !self.user.vkConnected) {
        return @"Настройка 2FA включена, но Telegram и VK не подключены. Для активации 2FA привяжите мессенджер на foghub.ru.";
    }
    if (section == FHProfileSectionNotifications) {
        FHRateLimitInfo *rl = [FHClient shared].lastRateLimit;
        if (rl && rl.limit > 0) {
            return [NSString stringWithFormat:@"Лимит API: осталось %ld из %ld запросов (сброс через %ld с).",
                    (long)rl.remaining, (long)rl.limit, (long)rl.resetSeconds];
        }
    }
    return nil;
}

- (UITableViewCell *)infoCellTitle:(NSString *)title detail:(NSString *)detail selectable:(BOOL)selectable disclosure:(BOOL)disclosure {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"info"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
    cell.textLabel.text = title;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.numberOfLines = 2;
    cell.accessoryView = nil;
    cell.accessoryType = disclosure ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.selectionStyle = selectable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)switchCellTitle:(NSString *)title on:(BOOL)on tag:(NSInteger)tag enabled:(BOOL)enabled {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"sw"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"sw"];
    cell.textLabel.text = title;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.numberOfLines = 2;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    UISwitch *sw = [cell.accessoryView isKindOfClass:[UISwitch class]] ? (UISwitch *)cell.accessoryView : [UISwitch new];
    [sw removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
    sw.tag = tag;
    sw.on = on;
    sw.enabled = enabled;
    [sw addTarget:self action:@selector(switchToggled:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    FHUser *u = self.user;
    if (ip.section == FHProfileSectionInfo) {
        NSArray<NSNumber *> *rows = [self infoRowKinds];
        FHProfileInfoRow kind = (FHProfileInfoRow)rows[(NSUInteger)ip.row].integerValue;
        switch (kind) {
            case FHProfileInfoRowLogin: return [self infoCellTitle:@"Логин" detail:(u.login.length ? u.login : @"-") selectable:NO disclosure:NO];
            case FHProfileInfoRowUserId: return [self infoCellTitle:@"ID пользователя" detail:(u.userId > 0 ? [NSString stringWithFormat:@"%ld", (long)u.userId] : @"-") selectable:NO disclosure:NO];
            case FHProfileInfoRowBalance: return [self infoCellTitle:@"Баланс" detail:(u ? [NSString stringWithFormat:@"%@ ₽", [u formattedBalanceRub]] : @"-") selectable:YES disclosure:YES];
            case FHProfileInfoRowPoints: return [self infoCellTitle:@"Бонусные очки" detail:[NSString stringWithFormat:@"%ld", (long)u.points] selectable:NO disclosure:NO];
            case FHProfileInfoRowRegion: {
                NSString *reg = u.regionName.length ? u.regionName : (u.region ? [NSString stringWithFormat:@"ID %@", u.region] : @"-");
                return [self infoCellTitle:@"Регион" detail:reg selectable:YES disclosure:YES];
            }
            case FHProfileInfoRowReferralMy: return [self infoCellTitle:@"Мой реферальный код" detail:(u.referralMy.length ? u.referralMy : @"-") selectable:(u.referralMy.length > 0) disclosure:NO];
            case FHProfileInfoRowReferral:
            default:
                return [self infoCellTitle:@"Пригласил" detail:(u.referral.length ? u.referral : @"-") selectable:NO disclosure:NO];
        }
    }
    if (ip.section == FHProfileSectionSecurity) {
        switch (ip.row) {
            case 0: return [self infoCellTitle:@"Telegram" detail:(u ? (u.telegramConnected ? @"подключён" : @"не подключён") : @"-") selectable:NO disclosure:NO];
            case 1: return [self infoCellTitle:@"VK" detail:(u ? (u.vkConnected ? @"подключён" : @"не подключён") : @"-") selectable:NO disclosure:NO];
            case 2: {
                NSString *st = @"-";
                if (u) st = u.is2faEnabled ? @"активна" : (u.with2fa ? @"включена (нужен TG/VK)" : @"выключена");
                return [self infoCellTitle:@"Статус 2FA" detail:st selectable:NO disclosure:NO];
            }
            case 3: return [self switchCellTitle:@"Вход с 2FA" on:u.with2fa tag:101 enabled:(u != nil)];
            case 4: {
                UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"btn"]
                    ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"btn"];
                cell.textLabel.text = @"Сменить пароль…";
                cell.textLabel.textColor = self.view.tintColor;
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryNone;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                return cell;
            }
            default: {
                UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"btn"]
                    ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"btn"];
                cell.textLabel.text = self.regeneratingToken ? @"Перевыпуск API-токена…" : @"Перевыпустить API-токен…";
                cell.textLabel.textColor = self.regeneratingToken ? [UIColor secondaryLabelColor] : [UIColor systemOrangeColor];
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryNone;
                cell.selectionStyle = self.regeneratingToken ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
                return cell;
            }
        }
    }
    if (ip.section == FHProfileSectionClient) {
        switch (ip.row) {
            case 0: return [self switchCellTitle:@"Быстрое продолжение" on:u.resume tag:201 enabled:(u != nil)];
            case 1: {
                NSString *iv = (u && u.interval > 0) ? [NSString stringWithFormat:@"%ld мин", (long)u.interval] : @"-";
                return [self infoCellTitle:@"Интервал обновления плагина" detail:iv selectable:(u != nil) disclosure:YES];
            }
            default: {
                UITableViewCell *cell = [self infoCellTitle:@"Журнал диагностики" detail:@"" selectable:YES disclosure:YES];
                return cell;
            }
        }
    }
    FHNotificationsSettings *n = self.notifications;
    if (!n) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"nmsg"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"nmsg"];
        cell.textLabel.text = self.loadingNotifs ? @"Загрузка уведомлений…" : (self.notifsError ?: @"Не удалось загрузить уведомления");
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.numberOfLines = 0;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = self.loadingNotifs ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        return cell;
    }
    switch (ip.row) {
        case 0: return [self switchCellTitle:@"Избранные ПК" on:n.notifyFavoritePc tag:301 enabled:YES];
        case 1: return [self switchCellTitle:@"Избранные игры" on:n.notifyFavoriteGame tag:302 enabled:YES];
        case 2: return [self switchCellTitle:@"Проверка сохранений" on:n.notifySave tag:303 enabled:YES];
        case 3: return [self switchCellTitle:@"Облачные сохранения" on:n.notifyCloudSave tag:304 enabled:YES];
        case 4: return [self switchCellTitle:@"Старт и конец сессий" on:n.notifySession tag:305 enabled:YES];
        default: return [self switchCellTitle:@"Проверка статуса ПК на сайте" on:n.notifyPcOffline tag:306 enabled:YES];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHProfileViewController *weakSelf = self;

    if (ip.section == FHProfileSectionInfo) {
        NSArray<NSNumber *> *rows = [self infoRowKinds];
        if ((NSUInteger)ip.row >= rows.count) return;
        FHProfileInfoRow kind = (FHProfileInfoRow)rows[(NSUInteger)ip.row].integerValue;
        if (kind == FHProfileInfoRowBalance) {
            FHBalanceViewController *bal = [FHBalanceViewController new];
            bal.onBalanceChange = ^{ [weakSelf loadAllForceRefresh:YES]; };
            [self.navigationController pushViewController:bal animated:YES];
        } else if (kind == FHProfileInfoRowRegion && self.user) {
            FHRegionPickerViewController *picker = [[FHRegionPickerViewController alloc] initWithSelectedRegionId:self.user.region];
            picker.onSelect = ^(NSNumber *regionId, NSString *regionName) {
                [weakSelf patchUser:@{@"region": regionId ?: [NSNull null]} revertSwitch:nil oldValue:NO];
            };
            [self.navigationController pushViewController:picker animated:YES];
        } else if (kind == FHProfileInfoRowReferralMy && self.user.referralMy.length) {
            NSString *code = [self.user.referralMy copy];
            UITableViewCell *cell = [tableView cellForRowAtIndexPath:ip];
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Реферальный код"
                                                                           message:code
                                                                    preferredStyle:UIAlertControllerStyleActionSheet];
            [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Скопировать код" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [UIPasteboard generalPasteboard].string = code;
                [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
            }]];
            [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Поделиться…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                FHProfileViewController *s = weakSelf;
                if (!s) return;
                NSString *shareText = [NSString stringWithFormat:@"Мой реферальный код в FogHub: %@ (https://foghub.ru)", code];
                UIActivityViewController *act = [[UIActivityViewController alloc] initWithActivityItems:@[shareText] applicationActivities:nil];
                act.popoverPresentationController.sourceView = cell ?: s.view;
                act.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(s.view.bounds), CGRectGetMidY(s.view.bounds), 1, 1);
                [s presentViewController:act animated:YES completion:nil];
            }]];
            [sheet addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
            sheet.popoverPresentationController.sourceView = cell ?: self.view;
            sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
            [self presentViewController:sheet animated:YES completion:nil];
        }
        return;
    }

    if (ip.section == FHProfileSectionSecurity) {
        if (ip.row == 4) {
            [self promptChangePassword];
        } else if (ip.row == 5) {
            [self promptRegenerateToken];
        }
        return;
    }

    if (ip.section == FHProfileSectionClient) {
        if (ip.row == 1 && self.user) {
            [self promptIntervalFromCell:[tableView cellForRowAtIndexPath:ip]];
        } else if (ip.row == 2) {
            [FHLogViewController presentFrom:self];
        }
        return;
    }

    if (ip.section == FHProfileSectionNotifications && !self.notifications && !self.loadingNotifs) {
        [self loadAllForceRefresh:YES];
    }
}

- (void)promptRegenerateToken {
    if (self.regeneratingToken) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Перевыпустить API-токен?"
                                                               message:@"Старый токен сразу перестанет работать. Новый токен сохранится в Keychain этого устройства (доступно только игрокам)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    __weak FHProfileViewController *weakSelf = self;
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Перевыпустить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        FHProfileViewController *s0 = weakSelf;
        if (!s0 || s0.regeneratingToken) return;
        s0.regeneratingToken = YES;
        [s0.tableView reloadData];
        [[FHClient shared] regenerateApiTokenWithCompletion:^(FHLoginResult *res) {
            FHProfileViewController *s = weakSelf;
            if (!s) return;
            s.regeneratingToken = NO;
            if (res.outcome != FHLoginOutcomeSuccess) {
                [s.tableView reloadData];
                [FHActions showError:res.error.localizedDescription ?: @"Не удалось перевыпустить токен" from:s];
                return;
            }
            if (res.user) s.user = res.user;
            [s.tableView reloadData];
            if (s.onUpdate) s.onUpdate();
            [FHActions showError:@"Новый API-токен выпущен и сохранён в Keychain." from:s];
        }];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)promptIntervalFromCell:(UITableViewCell *)cell {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Интервал обновления плагина"
                                                               message:@"Значение в минутах"
                                                        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak FHProfileViewController *weakSelf = self;
    for (NSNumber *mins in @[@1, @2, @3, @5, @10, @15, @30]) {
        [a addAction:[UIAlertAction fh_actionWithTitle:[NSString stringWithFormat:@"%ld мин", (long)mins.integerValue]
                                                 style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [weakSelf patchUser:@{@"interval": mins} revertSwitch:nil oldValue:NO];
        }]];
    }
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Другое значение…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIAlertController *inp = [UIAlertController alertControllerWithTitle:@"Интервал обновления"
                                                                     message:@"Введите число минут"
                                                              preferredStyle:UIAlertControllerStyleAlert];
        [inp addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Минуты";
            tf.keyboardType = UIKeyboardTypeNumberPad;
            if (weakSelf.user.interval > 0) tf.text = [@(weakSelf.user.interval) stringValue];
        }];
        [inp addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *wi = inp;
        [inp addAction:[UIAlertAction fh_actionWithTitle:@"Сохранить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
            NSInteger v = [wi.textFields.firstObject.text integerValue];
            if (v <= 0) { [FHActions showError:@"Укажите положительное число минут" from:weakSelf]; return; }
            [weakSelf patchUser:@{@"interval": @(v)} revertSwitch:nil oldValue:NO];
        }]];
        [weakSelf presentViewController:inp animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView = cell ?: self.view;
    a.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
    [self presentViewController:a animated:YES completion:nil];
}

- (void)promptChangePassword {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Смена пароля"
                                                               message:@"Новый пароль от 8 до 20 символов."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Новый пароль (8-20 символов)";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypeNewPassword;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Повторите пароль";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypeNewPassword;
    }];
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    __weak FHProfileViewController *weakSelf = self;
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction fh_actionWithTitle:@"Сохранить" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *p1 = wa.textFields[0].text ?: @"";
        NSString *p2 = wa.textFields[1].text ?: @"";
        if (p1.length < 8 || p1.length > 20) {
            [FHActions showError:@"Пароль должен быть от 8 до 20 символов" from:weakSelf];
            return;
        }
        if (![p1 isEqualToString:p2]) {
            [FHActions showError:@"Пароли не совпадают" from:weakSelf];
            return;
        }
        [[FHClient shared] updateUserFields:@{@"password": p1} completion:^(FHUser *user, NSError *err) {
            FHProfileViewController *s = weakSelf;
            if (!s) return;
            if (err) {
                [FHActions showError:err.localizedDescription ?: @"Не удалось изменить пароль" from:s];
                return;
            }
            if (user) s.user = user;
            [FHActions showError:@"Пароль изменён" from:s];
        }];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - FHGamepadNavigable

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if (action == FHGamepadActionRefresh) {
        [self refreshTriggered];
        return YES;
    }
    return NO;
}

- (void)fh_gamepadStateDidChange {
    [FHGamepadGlyphView configureBackGlyphForViewController:self];
}

@end
