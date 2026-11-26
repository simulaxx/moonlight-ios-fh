//
//  FHPcViewController.m
//  Moonlight (форк FogHub)
//
//  Карточка ПК: статус, цена, наличие PS5, характеристики, адрес Moonlight, живой пинг и игры на ПК.
//  Действия: бронь и автосопряжение (с подтверждением), добавление в Moonlight, открытие страницы на foghub.ru.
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
@property (nonatomic, strong) NSArray<FHGame *> *games;   // nil, пока список не загружен
@property (nonatomic) NSInteger foghubPingMs;              // Базовый пинг до сайта; 0, если ещё не измерялся
@property (nonatomic, strong) NSDate *foghubPingAt;
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *info;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) NSArray<FHGame *> *topGames;
@end

@implementation FHPcViewController

- (instancetype)initWithPc:(FHPc *)pc {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _pc = pc;
        self.games = [[FHClient shared] cachedGamesForPc:pc.pcId];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.pc.name;
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refresh)];
    refresh.accessibilityLabel = @"Обновить";
    self.navigationItem.rightBarButtonItem = refresh;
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
    // Публичная страница без входа: статус, PS5, игры и адрес для замера пинга.
    [[FHClient shared] fetchPreview:self.pc.pcId completion:^(FHPc *pc, NSArray<FHGame *> *games, NSError *err) {
        FHPcViewController *s = weakSelf; if (!s) return;
        if (pc) {
            if (!pc.specs) pc.specs = s.pc.specs;
            if (!pc.city) pc.city = s.pc.city;
            if (pc.priceRubPerHour == 0) pc.priceRubPerHour = s.pc.priceRubPerHour;
            if (!pc.name.length) pc.name = s.pc.name;
            s.pc = pc;
        }
        if (games) s.games = games;
        else if (!s.games) s.games = @[];
        [s rebuild];
        [s measure:YES];
    }];
}

- (void)measure:(BOOL)force {
    [[FHPingService shared] requestPcs:@[@(self.pc.pcId)] force:force];
    __weak FHPcViewController *weakSelf = self;
    [FHPing tcpPingHost:@"foghub.ru" port:443 timeout:3 completion:^(NSInteger ms) {
        weakSelf.foghubPingMs = ms == 0 ? 1 : ms;
        weakSelf.foghubPingAt = [NSDate date];
        [weakSelf rebuild];
    }];
    [self rebuild];
}

- (void)pingUpdated:(NSNotification *)n {
    if ([n.userInfo[@"pcId"] integerValue] == self.pc.pcId) [self rebuild];
}

- (NSString *)address { return [[FHClient shared] bestMoonlightAddress:self.pc.pcId]; }

- (void)rebuild {
    FHPc *pc = self.pc;
    NSMutableArray *rows = [NSMutableArray array];
    NSString *status = pc.bookable ? @"🟢 свободен (FH)" : (pc.busy ? @"🔴 занят" : [NSString stringWithFormat:@"⚪️ %@", pc.status ?: @"?"]);
    [rows addObject:@[@"Статус", status]];
    if (pc.fhLabel.length) [rows addObject:@[@"FH", pc.fhLabel]];
    [rows addObject:@[@"Цена", pc.priceRubPerHour > 0 ? [NSString stringWithFormat:@"%ld ₽/час", (long)pc.priceRubPerHour] : @"-"]];
    [rows addObject:@[@"PS5", pc.playStation ? @"есть" : @"нет"]];
    if (pc.specs.length) [rows addObject:@[@"Железо", pc.specs]];
    if (pc.city.length) [rows addObject:@[@"Город", pc.city]];
    NSString *addr = [self address];
    [rows addObject:@[@"Адрес Moonlight", addr ? [FHActions plainAddress:addr] : @"…"]];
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
    [rows addObject:@[@"📶 Пинг до ПК (TCP)", pingText]];
    NSString *fh = self.foghubPingMs == 0 ? @"…" : (self.foghubPingMs > 0 ? [NSString stringWithFormat:@"%ld мс", (long)self.foghubPingMs] : @"нет ответа");
    if (self.foghubPingAt) fh = [fh stringByAppendingFormat:@" · %@", [FHPingService ageText:self.foghubPingAt]];
    [rows addObject:@[@"Пинг до сайта foghub.ru", fh]];
    self.info = rows;
    [self.tableView reloadData];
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
        default: return 4;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == FHPcSectionGames) return self.games.count ? [NSString stringWithFormat:@"Игры на ПК (%lu)", (unsigned long)self.games.count] : @"Игры на ПК";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == FHPcSectionInfo) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
        cell.textLabel.text = self.info[ip.row][0];
        cell.detailTextLabel.text = self.info[ip.row][1];
        cell.detailTextLabel.numberOfLines = 2;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (ip.section == FHPcSectionGames) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"game"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"game"];
        cell.imageView.image = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = [UIColor labelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (!self.games) { cell.textLabel.text = @"Загрузка…"; return cell; }
        if (self.games.count == 0) { cell.textLabel.text = @"Список игр не найден на странице ПК"; cell.textLabel.textColor = [UIColor secondaryLabelColor]; return cell; }
        if ((NSUInteger)ip.row >= kGamesPreview) {
            cell.textLabel.text = [NSString stringWithFormat:@"Все игры (%lu)…", (unsigned long)self.games.count];
            cell.textLabel.textColor = self.view.tintColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        FHGame *g = [self previewGames][ip.row];
        cell.textLabel.text = g.name;
        UIImage *cached = [[FHImageCache shared] cachedImageForURL:g.logoURL ?: @""];
        cell.imageView.image = [FHImageCache thumbnail:cached size:kLogo];
        if (!cached && g.logoURL) {
            [[FHImageCache shared] imageForURL:g.logoURL completion:^(UIImage *img) {
                UITableViewCell *c = [tableView cellForRowAtIndexPath:ip];
                if (img && c && [c.textLabel.text isEqualToString:g.name]) c.imageView.image = [FHImageCache thumbnail:img size:kLogo];
            }];
        }
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"act"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"act"];
    cell.textLabel.textColor = self.view.tintColor;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    switch (ip.row) {
        case 0:
            cell.textLabel.text = @"Забронировать и подключить…";
            cell.textLabel.textColor = self.pc.bookable ? [UIColor systemRedColor] : [UIColor tertiaryLabelColor];
            break;
        case 1:
            cell.textLabel.text = @"Только добавить в Moonlight";
            if (![self address]) cell.textLabel.textColor = [UIColor tertiaryLabelColor];
            break;
        case 2: cell.textLabel.text = @"Измерить пинг сейчас"; break;
        default: cell.textLabel.text = @"Открыть на foghub.ru"; break;
    }
    return cell;
}

- (void)setGames:(NSArray<FHGame *> *)games {
    _games = games;
    // Сначала игры с логотипами (помеченные на сайте), остальные по алфавиту.
    NSArray *sorted = [games sortedArrayUsingComparator:^NSComparisonResult(FHGame *a, FHGame *b) {
        if ((a.logoURL != nil) != (b.logoURL != nil)) return a.logoURL ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    _topGames = [sorted subarrayWithRange:NSMakeRange(0, MIN(sorted.count, kGamesPreview))];
}

- (NSArray<FHGame *> *)previewGames { return self.topGames ?: @[]; }

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == FHPcSectionGames) {
        if (self.games.count > kGamesPreview && (NSUInteger)ip.row >= kGamesPreview) {
            FHGamesViewController *g = [[FHGamesViewController alloc] initWithGames:self.games title:[NSString stringWithFormat:@"Игры · %@", self.pc.name]];
            [self.navigationController pushViewController:g animated:YES];
        }
        return;
    }
    if (ip.section != FHPcSectionActions) return;
    __weak FHPcViewController *weakSelf = self;
    if (ip.row == 0) {
        if (!self.pc.bookable) { [FHActions showError:@"ПК сейчас нельзя забронировать через FH" from:self]; return; }
        [FHAutoPair confirmAndRunForPcId:self.pc.pcId name:self.pc.name price:self.pc.priceRubPerHour from:self completion:^(BOOL booked) {
            if (booked && weakSelf.onChange) weakSelf.onChange();
            [weakSelf refresh];
        }];
    } else if (ip.row == 1) {
        NSString *addr = [self address];
        if (!addr) { [FHActions showError:@"Адрес Moonlight пока неизвестен (страница ПК не загрузилась)" from:self]; return; }
        [FHActions addToMoonlight:addr pcId:self.pc.pcId];
    } else if (ip.row == 2) {
        [self measure:YES];
    } else {
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"%@/pc/preview?id=%ld", FHBaseURL, (long)self.pc.pcId]];
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
}

@end
