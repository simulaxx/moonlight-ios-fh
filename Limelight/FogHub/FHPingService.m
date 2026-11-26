//
//  FHPingService.m
//  Moonlight (форк FogHub)
//

#import "FHPingService.h"
#import "FHPing.h"
#import "FHClient.h"

NSString *const FHPingUpdatedNotification = @"FHPingUpdatedNotification";

static const NSUInteger kMaxProbes = 3;
static const NSUInteger kMaxPreviewFetches = 2;

@implementation FHPingResult
@end

@interface FHPingService ()
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, FHPingResult *> *results;
@property (nonatomic, strong) NSMutableOrderedSet<NSNumber *> *queue;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *inFlight;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSDate *> *previewFailedAt;
@property (nonatomic) NSUInteger probes, previews;
@end

@implementation FHPingService

+ (instancetype)shared {
    static FHPingService *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [FHPingService new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _results = [NSMutableDictionary dictionary];
        _queue = [NSMutableOrderedSet orderedSet];
        _inFlight = [NSMutableSet set];
        _previewFailedAt = [NSMutableDictionary dictionary];
        _minInterval = 30;
    }
    return self;
}

- (FHPingResult *)resultForPc:(NSInteger)pcId { return self.results[@(pcId)]; }
- (BOOL)isMeasuring:(NSInteger)pcId { return [self.inFlight containsObject:@(pcId)] || [self.queue containsObject:@(pcId)]; }

- (void)requestPcs:(NSArray<NSNumber *> *)pcIds force:(BOOL)force {
    NSDate *now = [NSDate date];
    for (NSNumber *n in pcIds) {
        if ([self.inFlight containsObject:n] || [self.queue containsObject:n]) continue;
        FHPingResult *r = self.results[n];
        if (!force && r && [now timeIntervalSinceDate:r.at] < self.minInterval) continue;
        [self.queue addObject:n];
    }
    [self pump];
}

- (void)cancelPending { [self.queue removeAllObjects]; }

- (void)pump {
    while (self.queue.count > 0 && self.probes + self.previews < kMaxProbes) {
        NSNumber *n = self.queue.firstObject;
        NSString *addr = [[FHClient shared] bestMoonlightAddress:n.integerValue];
        if (!addr && self.previews >= kMaxPreviewFetches) break;
        [self.queue removeObjectAtIndex:0];
        [self.inFlight addObject:n];
        if (addr) [self probe:n address:addr];
        else [self resolveThenProbe:n];
    }
}

- (void)resolveThenProbe:(NSNumber *)n {
    NSDate *failed = self.previewFailedAt[n];
    if (failed && [[NSDate date] timeIntervalSinceDate:failed] < 300) {   // Не долбим повторно страницы без скрипта с адресом
        [self finish:n ms:-1 target:@"адрес неизвестен"];
        return;
    }
    self.previews += 1;
    __weak FHPingService *weakSelf = self;
    [[FHClient shared] fetchPreview:n.integerValue completion:^(FHPc *pc, NSArray *games, NSError *error) {
        FHPingService *s = weakSelf; if (!s) return;
        s.previews -= 1;
        NSString *addr = [[FHClient shared] bestMoonlightAddress:n.integerValue];
        if (!addr) {
            s.previewFailedAt[n] = [NSDate date];
            [s finish:n ms:-1 target:@"адрес неизвестен"];
        } else {
            [s probe:n address:addr];
        }
        [s pump];
    }];
}

- (void)probe:(NSNumber *)n address:(NSString *)addr {
    NSString *host = nil; uint16_t port = 0;
    if (![FHPing splitHostPort:addr host:&host port:&port defaultPort:47989]) {
        [self finish:n ms:-1 target:addr];
        return;
    }
    self.probes += 1;
    __weak FHPingService *weakSelf = self;
    [FHPing tcpPingHost:host port:port timeout:2 completion:^(NSInteger ms) {
        FHPingService *s = weakSelf; if (!s) return;
        s.probes -= 1;
        [s finish:n ms:(ms == 0 ? 1 : ms) target:addr];
        [s pump];
    }];
}

- (void)finish:(NSNumber *)n ms:(NSInteger)ms target:(NSString *)target {
    FHPingResult *r = [FHPingResult new];
    r.ms = ms; r.at = [NSDate date]; r.target = target;
    self.results[n] = r;
    [self.inFlight removeObject:n];
    [[NSNotificationCenter defaultCenter] postNotificationName:FHPingUpdatedNotification object:self userInfo:@{@"pcId": n}];
}

+ (NSString *)ageText:(NSDate *)date {
    NSTimeInterval s = -[date timeIntervalSinceNow];
    if (s < 5) return @"только что";
    if (s < 60) return [NSString stringWithFormat:@"%.0f с назад", s];
    if (s < 3600) return [NSString stringWithFormat:@"%.0f мин назад", floor(s / 60)];
    return [NSString stringWithFormat:@"%.0f ч назад", floor(s / 3600)];
}

+ (NSString *)shortText:(FHPingResult *)r measuring:(BOOL)measuring {
    if (!r) return measuring ? @"📶 меряю…" : @"📶 -";
    NSString *v = r.ms >= 0 ? [NSString stringWithFormat:@"%ld мс", (long)r.ms] : @"нет ответа";
    return [NSString stringWithFormat:@"📶 %@ · %@%@", v, [self ageText:r.at], measuring ? @" ↻" : @""];
}

@end
