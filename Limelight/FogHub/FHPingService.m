//
//  FHPingService.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHPingService.h"
#import "FHPing.h"
#import "FHClient.h"

NSString *const FHPingUpdatedNotification = @"FHPingUpdatedNotification";

static const NSUInteger kMaxProbes = 8;
static const NSUInteger kMaxPreviewFetches = 4;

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
        _minInterval = 120;
    }
    return self;
}

- (FHPingResult *)resultForPc:(NSInteger)pcId {
    @synchronized (self) { return self.results[@(pcId)]; }
}

- (BOOL)isMeasuring:(NSInteger)pcId {
    @synchronized (self) {
        return [self.inFlight containsObject:@(pcId)] || [self.queue containsObject:@(pcId)];
    }
}

- (NSInteger)measuredCountForPcIds:(NSArray<NSNumber *> *)pcIds {
    NSInteger count = 0;
    @synchronized (self) {
        for (NSNumber *n in pcIds) {
            if (self.results[n] != nil) count++;
        }
    }
    return count;
}

- (BOOL)hasPendingForPcIds:(NSArray<NSNumber *> *)pcIds {
    @synchronized (self) {
        for (NSNumber *n in pcIds) {
            if ([self.inFlight containsObject:n] || [self.queue containsObject:n]) return YES;
        }
    }
    return NO;
}

- (void)requestPcs:(NSArray<NSNumber *> *)pcIds force:(BOOL)force {
    NSArray<NSNumber *> *ids = [pcIds copy] ?: @[];
    void (^work)(void) = ^{
        NSDate *now = [NSDate date];
        @synchronized (self) {
            for (NSNumber *n in ids) {
                if (force) [self.previewFailedAt removeObjectForKey:n];
                if ([self.inFlight containsObject:n] || [self.queue containsObject:n]) continue;
                FHPingResult *r = self.results[n];
                if (!force && r && [now timeIntervalSinceDate:r.at] < self.minInterval) continue;
                [self.queue addObject:n];
            }
        }
        [self pump];
    };
    if ([NSThread isMainThread]) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

- (void)cancelPending {
    void (^work)(void) = ^{
        @synchronized (self) { [self.queue removeAllObjects]; }
    };
    if ([NSThread isMainThread]) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

- (void)pump {
    while (self.probes + self.previews < kMaxProbes) {
        NSArray<NSNumber *> *snapshot = nil;
        @synchronized (self) { snapshot = [self.queue array]; }
        if (snapshot.count == 0) break;

        NSNumber *picked = nil;
        NSString *pickedAddr = nil;
        for (NSNumber *cand in snapshot) {
            NSString *addr = [[FHClient shared] bestMoonlightAddress:cand.integerValue];
            if (addr.length > 0 || self.previews < kMaxPreviewFetches) {
                picked = cand;
                pickedAddr = addr.length > 0 ? addr : nil;
                break;
            }
        }
        if (!picked) break;

        BOOL dequeued = NO;
        @synchronized (self) {
            if ([self.queue containsObject:picked]) {
                [self.queue removeObject:picked];
                [self.inFlight addObject:picked];
                dequeued = YES;
            }
        }
        if (!dequeued) continue;
        if (pickedAddr) [self probe:picked address:pickedAddr];
        else [self resolveThenProbe:picked];
    }
}

- (void)resolveThenProbe:(NSNumber *)n {
    NSDate *failed = nil;
    @synchronized (self) { failed = self.previewFailedAt[n]; }
    if (failed && [[NSDate date] timeIntervalSinceDate:failed] < 300) {   // Не запрашиваем повторно в течение 5 мин страницы, где адрес не найден.
        [self finish:n ms:-1 target:@"адрес неизвестен"];
        return;
    }
    self.previews += 1;
    __weak FHPingService *weakSelf = self;
    [[FHClient shared] fetchPreviewExtras:n.integerValue completion:^(BOOL ps5, NSString *moonlightAddr, NSError *error) {
        FHPingService *s = weakSelf; if (!s) return;
        s.previews -= 1;
        NSString *best = [[FHClient shared] bestMoonlightAddress:n.integerValue];
        NSString *addr = best.length > 0 ? best : (moonlightAddr.length > 0 ? moonlightAddr : nil);
        if (!addr.length) {
            if (!error) {
                @synchronized (s) { s.previewFailedAt[n] = [NSDate date]; }
            }
            [s finish:n ms:-1 target:@"адрес неизвестен"];
        } else {
            @synchronized (s) { [s.previewFailedAt removeObjectForKey:n]; }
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
    [FHPing tcpPingHost:host port:port timeout:1.5 completion:^(NSInteger ms) {
        FHPingService *s = weakSelf; if (!s) return;
        s.probes -= 1;
        [s finish:n ms:(ms == 0 ? 1 : ms) target:addr];
        [s pump];
    }];
}

- (void)finish:(NSNumber *)n ms:(NSInteger)ms target:(NSString *)target {
    FHPingResult *r = [FHPingResult new];
    r.ms = ms; r.at = [NSDate date]; r.target = target;
    @synchronized (self) {
        self.results[n] = r;
        [self.inFlight removeObject:n];
    }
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
