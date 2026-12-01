//
//  FHPcViewController.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//
//  Карточка ПК: данные из GET /gamer/pc/view?id=&expand=games (рейтинг, ОЗУ, разрешение,
//  виртуальный дисплей, микрофон, DLSS, бесплатная установка, мерчант, цена/цена insecure,
//  hourback, избранное с комментарием, игры с launcher_type и обложки из PcGame.url_image /
//  url_capsule_image) + страница /pc/preview (только для признака PS5 и адреса TCP-пинга),
//  живой TCP-пинг, избранное (POST /gamer/pc/favorite), бронь и автосопряжение.
//

#import "FHPcViewController.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FHActions.h"
#import "FHPing.h"
#import "FHPingService.h"
#import "FHImageCache.h"
#import "FHGamesViewController.h"
#import "FHAutoPair.h"

typedef NS_ENUM(NSInteger, FHPcSection) { FHPcSectionInfo = 0, FHPcSectionGames, FHPcSectionActions, FHPcSectionCount };
static const NSUInteger kGamesPreview = 6;
static const CGSize kLogo = {92, 35};

@interface FHPcViewController ()
@property (nonatomic, strong) FHPc *pc;
@property (nonatomic, strong, nullable) NSArray<FHGame *> *games;   // nil, пока список не загружен
@property (nonatomic) BOOL playStationKnown;
@property (nonatomic) NSInteger foghubPingMs;              // Базовый пинг до сайта; 0, если ещё не измерялся
@property (nonatomic, strong) NSDate *foghubPingAt;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *primaryInfo;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *secondaryInfo;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *info;
@property (nonatomic) BOOL detailsExpanded;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) NSArray<FHGame *> *topGames;
@property (nonatomic, strong) UIBarButtonItem *favButton;
@property (nonatomic) BOOL loadingView, loadingPreview;
@property (nonatomic) NSUInteger refreshToken;
@property (nonatomic, copy, nullable) NSString *gamesLoadError;
@end

@implementation FHPcViewController

- (instancetype)initWithPc:(FHPc *)pc {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pc = pc;
        self.games = pc.games ?: [[FHClient shared] cachedGamesForPc:pc.pcId];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.pc.name;
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refresh)];
    refresh.accessibilityLabel = @"Обновить";
    self.favButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"star"] style:UIBarButtonItemStylePlain target:self action:@selector(promptFavorite)];
    self.favButton.accessibilityLabel = @"Избранное";
    self.navigationItem.rightBarButtonItems = @[refresh, self.favButton];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pingUpdated:) name:FHPingUpdatedNotification object:nil];
    [self rebuild];
    [self refresh];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak FHPcViewController *weakSelf = self;
    [self.timer invalidate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *t) {
        FHPcViewController *s = weakSelf; if (!s) { [t invalidate]; return; }
        [[FHPingService shared] requestPcs:@[@(s.pc.pcId)] force:NO];   // Замеряет повторно не чаще раза в 30 с
        [s rebuild];                                                     // Обновляет подпись давности замера
    }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.timer invalidate];
    self.timer = nil;
}

- (void)refresh {
    __weak FHPcViewController *weakSelf = self;
    NSUInteger token = ++self.refreshToken;
    self.loadingView = YES;
    self.loadingPreview = YES;
    self.gamesLoadError = nil;
    [self rebuild];

    // 1. Официальный JSON API: GET /gamer/pc/view?id=&expand=games (игры и обложки PcGame.url_image / url_capsule_image).
    [[FHClient shared] fetchPcView:self.pc.pcId expandGames:YES completion:^(FHPc * _Nullable pc, NSError * _Nullable err) {
        FHPcViewController *s = weakSelf;
        if (!s || s.refreshToken != token) return;
        s.loadingView = NO;
        if (pc) {
            pc.playStation = s.playStationKnown;
            s.pc = pc;
            if (pc.name.length) s.title = pc.name;
            s.games = pc.games ?: @[];
            s.gamesLoadError = nil;
        } else if (!s.games) {
            s.gamesLoadError = err.localizedDescription ?: @"Не удалось загрузить игры";
        } else if (err && s.view.window) {
            [FHActions showError:err.localizedDescription ?: @"Не удалось обновить карточку ПК" from:s];
        }
        [s rebuild];
    }];

    // 2. HTML /pc/preview: остался только для адреса Sunshine/Moonlight (TCP-пинг) и признака PS5.
    [[FHClient shared] fetchPreviewExtras:self.pc.pcId completion:^(BOOL ps5, NSString * _Nullable moonlightAddr, NSError * _Nullable err) {
        FHPcViewController *s = weakSelf;
        if (!s || s.refreshToken != token) return;
        s.loadingPreview = NO;
        if (err) {
            [s rebuild];
            if ([[FHClient shared] bestMoonlightAddress:s.pc.pcId]) [s measure:YES];
            return;
        }
        s.playStationKnown = ps5;
        s.pc.playStation = ps5;
        [s rebuild];
        [s measure:YES];
    }];
}

- (void)measure:(BOOL)force {
    [[FHPingService shared] requestPcs:@[@(self.pc.pcId)] force:force];
    __weak FHPcViewController *weakSelf = self;
    NSString *siteHost = [NSURL URLWithString:FHBaseURL].host ?: @"foghub.ru";
    [FHPing tcpPingHost:siteHost port:443 timeout:3 completion:^(NSInteger ms) {
        FHPcViewController *s = weakSelf;
        if (!s) return;
        s.foghubPingMs = ms == 0 ? 1 : ms;
        s.foghubPingAt = [NSDate date];
        [s rebuild];
    }];
    [self rebuild];
}

- (void)pingUpdated:(NSNotification *)n {
    if ([n.userInfo[@"pcId"] integerValue] == self.pc.pcId) [self rebuild];
}

- (NSString *)address { return [[FHClient shared] bestMoonlightAddress:self.pc.pcId]; }

- (void)rebuild {
    FHPc *pc = self.pc;
    self.favButton.image = [UIImage systemImageNamed:(pc.hasViewDetails && pc.isFavorite) ? @"star.fill" : @"star"];

    NSMutableArray *primary = [NSMutableArray array];
    NSMutableArray *secondary = [NSMutableArray array];
    NSString *status = pc.bookable ? @"🟢 свободен (FH)" : (pc.busy ? @"🔴 занят" : [NSString stringWithFormat:@"⚪️ %@", pc.status ?: @"?"]);
    [primary addObject:@[@"Статус", status]];
    if (pc.hasViewDetails && pc.viewLoadedWithAuth) {
        [primary addObject:@[@"Запуск сейчас", pc.canPlay ? @"доступен" : @"недоступен"]];
    }
    [primary addObject:@[@"Цена", [pc formattedPricePerHour]]];
    if (pc.gpu.length) [primary addObject:@[@"Видеокарта", pc.gpu]];
    if (pc.ramGb > 0) {
        [primary addObject:@[@"ОЗУ", pc.ramAuto ? [NSString stringWithFormat:@"%ld ГБ (авто)", (long)pc.ramGb]
                                                 : [NSString stringWithFormat:@"%ld ГБ", (long)pc.ramGb]]];
    }
    if (pc.resolutionText.length) [primary addObject:@[@"Разрешение", pc.resolutionText]];
    if (pc.ratingTotal > 0 || pc.ratingHardware > 0) {
        [primary addObject:@[@"Рейтинг", [NSString stringWithFormat:@"общий %.1f · железо %.1f", pc.ratingTotal, pc.ratingHardware]]];
    }
    FHPingService *ps = [FHPingService shared];
    FHPingResult *r = [ps resultForPc:pc.pcId];
    NSString *pingText;
    if (r) {
        pingText = r.ms >= 0 ? [NSString stringWithFormat:@"%ld мс · %@", (long)r.ms, [FHPingService ageText:r.at]]
                             : [NSString stringWithFormat:@"нет ответа · %@", [FHPingService ageText:r.at]];
        if ([ps isMeasuring:pc.pcId]) pingText = [pingText stringByAppendingString:@" ↻"];
    } else {
        pingText = [ps isMeasuring:pc.pcId] ? @"меряю…" : @"-";
    }
    [primary addObject:@[@"📶 Пинг до ПК (TCP)", pingText]];

    NSString *insecPrice = [pc formattedInsecurePricePerHour];
    if (insecPrice.length) [secondary addObject:@[@"Цена insecure", insecPrice]];
    if (pc.hasViewDetails && pc.hourback > 0) {
        [secondary addObject:@[@"Кешбэк (бонусы/час)", [NSString stringWithFormat:@"%ld%%", (long)pc.hourback]]];
    }
    if (pc.cpu.length) [secondary addObject:@[@"Процессор", pc.cpu]];
    [secondary addObject:@[@"Виртуальный дисплей", pc.virtualDisplay ? @"да" : @"нет"]];
    NSString *mic = @"нет";
    if (pc.microphone && pc.streamingMicrophone) mic = @"да (передача в стрим)";
    else if (pc.microphone) mic = @"да (без передачи в стрим)";
    else if (pc.streamingMicrophone) mic = @"передача в стрим";
    [secondary addObject:@[@"Микрофон", mic]];
    [secondary addObject:@[@"DLSS", pc.dlss5 ? @"да" : @"нет"]];
    [secondary addObject:@[@"Бесплатная установка", pc.freeInstall ? @"да" : @"нет"]];
    [secondary addObject:@[@"PS5", pc.playStation ? @"есть" : @"нет"]];
    if (pc.merchant.length) [secondary addObject:@[@"Мерчант", pc.merchant]];
    if (pc.regionName.length || pc.region) {
        [secondary addObject:@[@"Регион", pc.regionName.length ? pc.regionName : [NSString stringWithFormat:@"ID %@", pc.region]]];
    }
    if (pc.hasViewDetails && pc.viewLoadedWithAuth) {
        NSString *favText;
        if (pc.isFavorite) {
            favText = pc.favoriteComment.length ? [NSString stringWithFormat:@"да (%@)", pc.favoriteComment] : @"да";
        } else {
            favText = pc.favoriteCount > 0 ? [NSString stringWithFormat:@"нет (у игроков: %ld)", (long)pc.favoriteCount] : @"нет";
        }
        [secondary addObject:@[@"Избранное", favText]];
    } else if (pc.favoriteCount > 0) {
        [secondary addObject:@[@"В избранном у игроков", [NSString stringWithFormat:@"%ld", (long)pc.favoriteCount]]];
    }
    if (pc.dateUpdate.length) [secondary addObject:@[@"Обновлено", pc.dateUpdate]];

    NSString *addr = [self address];
    [secondary addObject:@[@"Адрес Moonlight", addr ? [FHActions plainAddress:addr] : (self.loadingPreview ? @"…" : @"-")]];
    NSString *fh = self.foghubPingMs == 0 ? @"…" : (self.foghubPingMs > 0 ? [NSString stringWithFormat:@"%ld мс", (long)self.foghubPingMs] : @"нет ответа");
    if (self.foghubPingAt) fh = [fh stringByAppendingFormat:@" · %@", [FHPingService ageText:self.foghubPingAt]];
    [secondary addObject:@[@"Пинг до сайта foghub.ru", fh]];
    self.primaryInfo = primary;
    self.secondaryInfo = secondary;
    self.info = [self visibleInfo];
    [self.tableView reloadData];
}

- (NSArray<NSArray<NSString *> *> *)visibleInfo {
    NSMutableArray *rows = [NSMutableArray arrayWithArray:self.primaryInfo ?: @[]];
    if (self.secondaryInfo.count) {
        if (self.detailsExpanded) [rows addObjectsFromArray:self.secondaryInfo];
        [rows addObject:@[self.detailsExpanded ? @"Свернуть" : @"Подробнее", @""]];
    }
    return rows;
}

- (BOOL)isDetailsToggleRow:(NSInteger)row {
    if (self.secondaryInfo.count == 0) return NO;
    return row == (NSInteger)self.primaryInfo.count + (self.detailsExpanded ? (NSInteger)self.secondaryInfo.count : 0);
}

- (void)toggleDetails {
    NSUInteger primaryCount = self.primaryInfo.count;
    NSUInteger secondaryCount = self.secondaryInfo.count;
    if (secondaryCount == 0) return;
    BOOL expanding = !self.detailsExpanded;
    self.detailsExpanded = expanding;
    self.info = [self visibleInfo];

    NSMutableArray<NSIndexPath *> *changed = [NSMutableArray array];
    for (NSUInteger i = 0; i < secondaryCount; i++) {
        [changed addObject:[NSIndexPath indexPathForRow:(NSInteger)(primaryCount + i) inSection:FHPcSectionInfo]];
    }
    NSIndexPath *toggle = [NSIndexPath indexPathForRow:(NSInteger)primaryCount + (expanding ? (NSInteger)secondaryCount : 0) inSection:FHPcSectionInfo];
    [self.tableView performBatchUpdates:^{
        if (expanding) [self.tableView insertRowsAtIndexPaths:changed withRowAnimation:UITableViewRowAnimationFade];
        else [self.tableView deleteRowsAtIndexPaths:changed withRowAnimation:UITableViewRowAnimationFade];
    } completion:nil];
    // Индекс строки-переключателя уже в новой раскладке: обновляем её после вставки/удаления,
    // а не внутри batch (там reload использует старые индексы).
    [self.tableView reloadRowsAtIndexPaths:@[toggle] withRowAnimation:UITableViewRowAnimationNone];
}

#pragma mark - Избранное (POST /gamer/pc/favorite)

- (void)promptFavorite {
    if (![FHClient shared].hasStoredAuth) {
        __weak FHPcViewController *weakSelf = self;
        [FHActions presentLoginFrom:self completion:^(BOOL ok) {
            FHPcViewController *s = weakSelf;
            if (ok && s) [s refresh];
        }];
        return;
    }
    BOOL currentlyFav = self.pc.hasViewDetails && self.pc.isFavorite;
    NSString *currentComment = self.pc.favoriteComment ?: @"";
    UIAlertController *a = [UIAlertController alertControllerWithTitle:(currentlyFav ? @"Избранное" : @"Добавить в избранное")
                                                               message:@"Необязательный комментарий (до 200 символов)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Например, любимый сервер";
        tf.text = currentComment;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak FHPcViewController *weakSelf = self;
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:(currentlyFav ? @"Сохранить" : @"Добавить") style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        FHPcViewController *s0 = weakSelf;
        if (!s0) return;
        NSString *comment = wa.textFields.firstObject.text ?: @"";
        [[FHClient shared] setFavoritePc:s0.pc.pcId remove:NO comment:comment completion:^(FHFavoriteResult * _Nullable res, NSError * _Nullable err) {
            FHPcViewController *s = weakSelf; if (!s) return;
            if (err || !res) { [FHActions showError:err.localizedDescription ?: @"Не удалось обновить избранное" from:s]; return; }
            if (!s.pc.isFavorite && res.isFavorite) s.pc.favoriteCount += 1;
            s.pc.hasViewDetails = YES;
            s.pc.viewLoadedWithAuth = YES;
            s.pc.isFavorite = res.isFavorite;
            s.pc.favoriteComment = res.comment;
            [s rebuild];
            if (s.onChange) s.onChange();
        }];
    }]];
    if (currentlyFav) {
        [a addAction:[UIAlertAction actionWithTitle:@"Удалить из избранного" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            FHPcViewController *s0 = weakSelf;
            if (!s0) return;
            [[FHClient shared] setFavoritePc:s0.pc.pcId remove:YES comment:nil completion:^(FHFavoriteResult * _Nullable res, NSError * _Nullable err) {
                FHPcViewController *s = weakSelf; if (!s) return;
                if (err || !res) { [FHActions showError:err.localizedDescription ?: @"Не удалось удалить из избранного" from:s]; return; }
                if (s.pc.isFavorite && !res.isFavorite && s.pc.favoriteCount > 0) s.pc.favoriteCount -= 1;
                s.pc.hasViewDetails = YES;
                s.pc.viewLoadedWithAuth = YES;
                s.pc.isFavorite = res.isFavorite;
                s.pc.favoriteComment = res.comment;
                [s rebuild];
                if (s.onChange) s.onChange();
            }];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - Таблица

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return FHPcSectionCount; }

- (NSInteger)gameRows {
    if (!self.games) return 1;
    if (self.games.count == 0) return 1;
    return (NSInteger)MIN(self.games.count, kGamesPreview) + (self.games.count > kGamesPreview ? 1 : 0);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case FHPcSectionInfo: return (NSInteger)self.info.count;
        case FHPcSectionGames: return [self gameRows];
        default: return 5;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == FHPcSectionGames) {
        NSUInteger count = self.games ? self.games.count : (self.pc.gameCount > 0 ? (NSUInteger)self.pc.gameCount : 0);
        return count > 0 ? [NSString stringWithFormat:@"Игры на ПК (%lu)", (unsigned long)count] : @"Игры на ПК";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHPcSectionInfo) {
        if ([self isDetailsToggleRow:ip.row]) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"infoToggle"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"infoToggle"];
            cell.textLabel.text = self.detailsExpanded ? @"Свернуть" : @"Подробнее";
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
        cell.textLabel.text = self.info[ip.row][0];
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = self.info[ip.row][1];
        cell.detailTextLabel.numberOfLines = 2;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (ip.section == FHPcSectionGames) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"game"];
        cell.imageView.image = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = [UIColor labelColor];
        cell.textLabel.numberOfLines = 1;
        cell.detailTextLabel.text = nil;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (!self.games) {
            if (self.gamesLoadError.length) {
                cell.textLabel.text = [NSString stringWithFormat:@"Ошибка загрузки игр: %@ (нажмите, чтобы повторить)", self.gamesLoadError];
                cell.textLabel.textColor = [UIColor systemRedColor];
                cell.textLabel.numberOfLines = 0;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = @"Загрузка…";
            }
            return cell;
        }
        if (self.games.count == 0) {
            cell.textLabel.text = @"Список игр пуст";
            cell.textLabel.textColor = [UIColor secondaryLabelColor];
            return cell;
        }
        if ((NSUInteger)ip.row >= kGamesPreview) {
            cell.textLabel.text = [NSString stringWithFormat:@"Все игры (%lu)…", (unsigned long)self.games.count];
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        FHGame *g = [self previewGames][ip.row];
        cell.textLabel.text = g.name.length ? g.name : [NSString stringWithFormat:@"Игра #%ld", (long)g.gameId];
        cell.detailTextLabel.text = g.launcherType;
        cell.accessoryType = UITableViewCellAccessoryDetailDisclosureButton;
        cell.selectionStyle = self.pc.bookable ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;

        NSString *thumb = [g preferredThumbnailURL];
        NSString *logoURL = g.urlCapsuleImage.length ? g.urlCapsuleImage
            : (g.urlImage.length ? g.urlImage
               : (thumb.length ? thumb : [[FHClient shared] cachedLogoForGameId:g.gameId]));
        UIImage *cached = logoURL.length ? [[FHImageCache shared] cachedImageForURL:logoURL] : nil;
        cell.imageView.image = [FHImageCache thumbnail:cached size:kLogo];
        if (!cached && logoURL.length) {
            NSInteger gid = g.gameId;
            __weak FHPcViewController *weakSelf = self;
            [[FHImageCache shared] imageForURL:logoURL completion:^(UIImage * _Nullable img) {
                FHPcViewController *s = weakSelf;
                if (!s || !img) return;
                UITableViewCell *c = [s.tableView cellForRowAtIndexPath:ip];
                NSArray<FHGame *> *cur = [s previewGames];
                if (c && (NSUInteger)ip.row < cur.count && cur[ip.row].gameId == gid) {
                    c.imageView.image = [FHImageCache thumbnail:img size:kLogo];
                }
            }];
        }
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"act"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"act"];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.imageView.image = nil;
    cell.textLabel.textColor = self.view.tintColor;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    switch (ip.row) {
        case 0:
            cell.textLabel.text = @"Забронировать и подключить…";
            cell.textLabel.textColor = self.pc.bookable ? [UIColor systemRedColor] : [UIColor tertiaryLabelColor];
            break;
        case 1:
            cell.textLabel.text = (self.pc.hasViewDetails && self.pc.isFavorite)
                ? @"Избранное: изменить или удалить…"
                : @"Добавить в избранное…";
            break;
        case 2:
            cell.textLabel.text = @"Только добавить в Moonlight";
            if (![self address]) cell.textLabel.textColor = [UIColor tertiaryLabelColor];
            break;
        case 3: cell.textLabel.text = @"Измерить пинг сейчас"; break;
        default: cell.textLabel.text = @"Открыть на foghub.ru"; break;
    }
    return cell;
}

- (void)setGames:(NSArray<FHGame *> *)games {
    _games = games;
    // Сначала игры с обложками, остальные по алфавиту.
    NSArray *sorted = [games sortedArrayUsingComparator:^NSComparisonResult(FHGame *a, FHGame *b) {
        BOOL aHas = (a.urlCapsuleImage.length > 0 || a.urlImage.length > 0 || [a preferredThumbnailURL].length > 0);
        BOOL bHas = (b.urlCapsuleImage.length > 0 || b.urlImage.length > 0 || [b preferredThumbnailURL].length > 0);
        if (aHas != bHas) return aHas ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    _topGames = [sorted subarrayWithRange:NSMakeRange(0, MIN(sorted.count, kGamesPreview))];
}

- (NSArray<FHGame *> *)previewGames { return self.topGames ?: @[]; }

- (void)startBookingWithGameId:(nullable NSNumber *)gameId {
    if (!self.pc.bookable) {
        [FHActions showError:@"ПК сейчас занят или недоступен через FH" from:self];
        return;
    }
    __weak FHPcViewController *weakSelf = self;
    UIViewController *presenter = self.navigationController ?: self;
    [FHAutoPair confirmAndRunForPcId:self.pc.pcId name:self.pc.name gameId:gameId priceKopecks:self.pc.priceKopecks
                                from:presenter completion:^(BOOL booked) {
        FHPcViewController *s = weakSelf;
        if (!s) return;
        if (booked && s.onChange) s.onChange();
        [s refresh];
    }];
}

- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)ip {
    if (ip.section != FHPcSectionGames) return;
    NSArray<FHGame *> *cur = [self previewGames];
    if (!self.games || (NSUInteger)ip.row >= kGamesPreview || (NSUInteger)ip.row >= cur.count) return;
    FHGame *g = cur[ip.row];
    FHGameDetailViewController *detail = [[FHGameDetailViewController alloc] initWithGame:g];
    if (self.pc.bookable) {
        detail.pickButtonTitle = @"Забронировать ПК с этой игрой…";
        __weak FHPcViewController *weakSelf = self;
        detail.onPick = ^(FHGame *picked) {
            FHPcViewController *s = weakSelf;
            if (!s) return;
            [s.navigationController popToViewController:s animated:YES];
            id<UIViewControllerTransitionCoordinator> tc = s.navigationController.transitionCoordinator;
            if (tc) {
                [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                    if (!ctx.isCancelled) [s startBookingWithGameId:@(picked.gameId)];
                }];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{ [s startBookingWithGameId:@(picked.gameId)]; });
            }
        };
    }
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    __weak FHPcViewController *weakSelf = self;
    if (ip.section == FHPcSectionInfo) {
        if ([self isDetailsToggleRow:ip.row]) [self toggleDetails];
        return;
    }
    if (ip.section == FHPcSectionGames) {
        if (!self.games && self.gamesLoadError.length && !self.loadingView) {
            [self refresh];
            return;
        }
        if (self.games.count > kGamesPreview && (NSUInteger)ip.row >= kGamesPreview) {
            FHGamesViewController *g = [[FHGamesViewController alloc] initWithGames:self.games title:[NSString stringWithFormat:@"Игры · %@", self.pc.name]];
            if (self.pc.bookable) {
                g.onPick = ^(FHGame *picked) {
                    FHPcViewController *s = weakSelf;
                    if (!s) return;
                    [s startBookingWithGameId:@(picked.gameId)];
                };
            }
            [self.navigationController pushViewController:g animated:YES];
            return;
        }
        if ((NSUInteger)ip.row < [self previewGames].count && self.pc.bookable) {
            FHGame *picked = [self previewGames][ip.row];
            [self startBookingWithGameId:@(picked.gameId)];
        }
        return;
    }
    if (ip.section != FHPcSectionActions) return;
    if (ip.row == 0) {
        [self startBookingWithGameId:nil];
    } else if (ip.row == 1) {
        [self promptFavorite];
    } else if (ip.row == 2) {
        NSString *addr = [self address];
        if (!addr) { [FHActions showError:@"Адрес Moonlight пока неизвестен (страница ПК не загрузилась)" from:self]; return; }
        [FHActions addToMoonlight:addr pcId:self.pc.pcId];
    } else if (ip.row == 3) {
        [self measure:YES];
    } else {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/pc/preview?id=%ld", FHBaseURL, (long)self.pc.pcId]];
        if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
}

@end
