//
//  FHStreamBalanceMonitor.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHStreamBalanceMonitor.h"
#import "FHClient.h"
#import "FHModels.h"
#import "Utils.h"
#include <math.h>

static const NSTimeInterval kInitialDelaySeconds = 1.5;
static const NSTimeInterval kStandardPollInterval = 60.0;
static const NSTimeInterval kFastPollInterval = 30.0;
static const NSTimeInterval kLocalTickInterval = 2.0;
static const NSTimeInterval kWarningCooldownSeconds = 45.0;
static const double kFastPollThresholdMinutes = 12.0;
static const double kThreshold10Minutes = 10.0;
static const double kThreshold5Minutes = 5.0;
static const double kHysteresis10Minutes = 11.5;
static const double kHysteresis5Minutes = 6.5;

static NSDate * _Nullable FHParseMoscowDate(NSString * _Nullable raw) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;
    static NSDateFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        f.timeZone = [NSTimeZone timeZoneWithName:@"Europe/Moscow"];
        f.dateFormat = @"dd.MM.yyyy HH:mm:ss";
    });
    @synchronized (f) {
        return [f dateFromString:trimmed];
    }
}

static BOOL FHSplitHostPortOptional(NSString * _Nullable raw, NSString * _Nullable * _Nullable outHost, uint16_t * _Nullable outPort) {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    NSRange scheme = [s rangeOfString:@"://"];
    if (scheme.location != NSNotFound) {
        s = [s substringFromIndex:NSMaxRange(scheme)];
    }
    NSRange slash = [s rangeOfString:@"/"];
    if (slash.location != NSNotFound) {
        s = [s substringToIndex:slash.location];
    }
    if (s.length == 0) return NO;

    NSString *host = nil;
    uint16_t port = 0;
    BOOL hasBrackets = ([s rangeOfString:@"["].location != NSNotFound || [s rangeOfString:@"]"].location != NSNotFound);
    NSArray<NSString *> *colonParts = [s componentsSeparatedByString:@":"];
    if (!hasBrackets && colonParts.count > 2) {
        // IPv6 без квадратных скобок и без порта.
        host = s;
    } else {
        NSRange addrRange = NSMakeRange(NSNotFound, 0);
        NSRange portRange = NSMakeRange(NSNotFound, 0);
        if (![Utils parseAddressPortString:s address:&addrRange port:&portRange] || addrRange.location == NSNotFound || addrRange.length == 0) {
            return NO;
        }
        host = [s substringWithRange:addrRange];
        if (portRange.location != NSNotFound && portRange.length > 0 && portRange.length <= 5) {
            NSString *portStr = [s substringWithRange:portRange];
            NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
            if ([portStr rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
                return NO;
            }
            NSInteger parsed = [portStr integerValue];
            if (parsed <= 0 || parsed > 65535) {
                return NO;
            }
            port = (uint16_t)parsed;
        }
    }

    if (host.length == 0) return NO;
    if (outHost) *outHost = host;
    if (outPort) *outPort = port;
    return YES;
}

static NSTimeInterval FHRateLimitWaitSeconds(BOOL is429) {
    FHRateLimitInfo *rl = [FHClient shared].lastRateLimit;
    if (rl != nil && (is429 || rl.remaining == 0)) {
        if (rl.updatedAt != nil) {
            BOOL freshForThisError = (fabs([[NSDate date] timeIntervalSinceDate:rl.updatedAt]) < 5.0);
            if (rl.resetSeconds > 0 && (rl.remaining == 0 || freshForThisError)) {
                NSDate *unlockDate = [rl.updatedAt dateByAddingTimeInterval:(NSTimeInterval)rl.resetSeconds + 1.0];
                NSTimeInterval wait = [unlockDate timeIntervalSinceDate:[NSDate date]];
                if (wait > 0.0) return wait;
            }
            return is429 ? kStandardPollInterval : 0.0;
        }
        if (rl.resetSeconds > 0) {
            return (NSTimeInterval)rl.resetSeconds + 1.0;
        }
        if (is429) {
            return kStandardPollInterval;
        }
    }
    return is429 ? kStandardPollInterval : 0.0;
}

@interface FHStreamBalanceMonitor ()
@property (nonatomic, copy, nullable) NSString *hostAddress;
@property (nonatomic) unsigned short httpsPort;
@property (nonatomic, copy, nullable) void (^warningHandler)(NSInteger remainingMinutes);
@property (nonatomic, readwrite, getter=isRunning) BOOL running;
@property (atomic) NSUInteger generationToken;

@property (nonatomic) BOOL initialPollStarted;
@property (nonatomic) BOOL appInactive;
@property (nonatomic) BOOL pausedAfterResign;
@property (nonatomic) BOOL pollInFlight;
@property (nonatomic) BOOL sessionResolved;

@property (nonatomic) NSInteger pcId;
@property (nonatomic) NSInteger sessionId;
@property (nonatomic, strong, nullable) FHSession *currentSession;
@property (nonatomic, strong, nullable) FHPc *fetchedPc;
@property (nonatomic) BOOL hasFetchedPcView;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *candidatePriceByPc;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *candidateInsecurePriceByPc;

@property (nonatomic) BOOL hasInitialBalance;
@property (nonatomic) int64_t maxObservedBalanceKopecks;
@property (nonatomic) BOOL balanceDroppedFromInitial;
@property (nonatomic) BOOL bonusExhaustedObserved;

@property (nonatomic, readwrite) BOOL hasKnownRemaining;
@property (nonatomic) double serverAnchorRemainingMinutes;
@property (nonatomic) NSTimeInterval serverAnchorUptime;
@property (nonatomic) double lastRemainingMinutes;
@property (nonatomic) NSTimeInterval lastPollCompletedUptime;
@property (nonatomic) NSTimeInterval scheduledPollInterval;

@property (nonatomic) BOOL warned10;
@property (nonatomic) BOOL warned5;
@property (nonatomic) BOOL hasShownAnyWarning;
@property (nonatomic) NSTimeInterval lastWarningUptime;

@property (nonatomic, strong, nullable) NSTimer *initialDelayTimer;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@property (nonatomic, strong, nullable) NSTimer *localTickTimer;
@end

@implementation FHStreamBalanceMonitor

- (instancetype)initWithHostAddress:(nullable NSString *)hostAddress
                          httpsPort:(unsigned short)httpsPort
                     warningHandler:(void (^)(NSInteger remainingMinutes))warningHandler {
    if ((self = [super init])) {
        _hostAddress = [hostAddress copy];
        _httpsPort = httpsPort;
        _warningHandler = [warningHandler copy];
        _candidatePriceByPc = [NSMutableDictionary dictionary];
        _candidateInsecurePriceByPc = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSInteger)currentRemainingMinutes {
    if (!self.hasKnownRemaining) return -1;
    return (self.lastRemainingMinutes <= 0.0) ? 0 : MAX(1, (NSInteger)ceil(self.lastRemainingMinutes));
}

- (NSInteger)resolvedPcId {
    return self.pcId;
}

- (NSInteger)resolvedSessionId {
    return self.sessionId;
}

- (void)dealloc {
    _generationToken += 1;
    _running = NO;
    _warningHandler = nil;
    if ([NSThread isMainThread]) {
        [self invalidateTimers];
    } else {
        NSTimer *t1 = _initialDelayTimer;
        NSTimer *t2 = _pollTimer;
        NSTimer *t3 = _localTickTimer;
        _initialDelayTimer = nil;
        _pollTimer = nil;
        _localTickTimer = nil;
        if (t1 || t2 || t3) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [t1 invalidate];
                [t2 invalidate];
                [t3 invalidate];
            });
        }
    }
}

- (void)invalidateTimers {
    [_initialDelayTimer invalidate];
    _initialDelayTimer = nil;
    [_pollTimer invalidate];
    _pollTimer = nil;
    [_localTickTimer invalidate];
    _localTickTimer = nil;
}

- (void)start {
    if (![NSThread isMainThread]) {
        NSUInteger token = ++self.generationToken;
        __weak FHStreamBalanceMonitor *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            FHStreamBalanceMonitor *s = weakSelf;
            if (!s || s.generationToken != token) return;
            [s startOnMain];
        });
        return;
    }
    [self startOnMain];
}

- (void)startOnMain {
    [self invalidateTimers];
    NSUInteger token = ++self.generationToken;

    if (![FHClient shared].hasStoredAuth) {
        self.running = NO;
        return;
    }

    self.running = YES;
    self.initialPollStarted = NO;
    self.appInactive = NO;
    self.pausedAfterResign = NO;
    self.pollInFlight = NO;
    self.sessionResolved = NO;
    self.pcId = 0;
    self.sessionId = 0;
    self.currentSession = nil;
    self.fetchedPc = nil;
    self.hasFetchedPcView = NO;
    [self.candidatePriceByPc removeAllObjects];
    [self.candidateInsecurePriceByPc removeAllObjects];

    self.hasInitialBalance = NO;
    self.maxObservedBalanceKopecks = 0;
    self.balanceDroppedFromInitial = NO;
    self.bonusExhaustedObserved = NO;

    self.hasKnownRemaining = NO;
    self.serverAnchorRemainingMinutes = 0.0;
    self.serverAnchorUptime = 0.0;
    self.lastRemainingMinutes = 0.0;
    self.lastPollCompletedUptime = 0.0;
    self.scheduledPollInterval = 0.0;

    self.warned10 = NO;
    self.warned5 = NO;
    self.hasShownAnyWarning = NO;
    self.lastWarningUptime = 0.0;

    __weak FHStreamBalanceMonitor *weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kInitialDelaySeconds repeats:NO block:^(NSTimer *t) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        s.initialDelayTimer = nil;
        s.initialPollStarted = YES;
        [s runPollCycleForToken:token];
    }];
    self.initialDelayTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)stop {
    NSUInteger token = ++self.generationToken;
    self.running = NO;

    if ([NSThread isMainThread]) {
        [self invalidateTimers];
        self.pollInFlight = NO;
        self.warningHandler = nil;
    } else {
        __weak FHStreamBalanceMonitor *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            FHStreamBalanceMonitor *s = weakSelf;
            if (!s || s.generationToken != token) return;
            [s invalidateTimers];
            s.pollInFlight = NO;
            s.warningHandler = nil;
        });
    }
}

- (void)appWillResignActive {
    if (![NSThread isMainThread]) {
        __weak FHStreamBalanceMonitor *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf appWillResignActive];
        });
        return;
    }
    if (!self.running) return;
    self.appInactive = YES;
    self.pausedAfterResign = YES;
}

- (void)appDidBecomeActive {
    if (![NSThread isMainThread]) {
        __weak FHStreamBalanceMonitor *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf appDidBecomeActive];
        });
        return;
    }
    if (!self.running) return;
    self.appInactive = NO;
    if (!self.pausedAfterResign) return;
    self.pausedAfterResign = NO;

    if (!self.initialPollStarted || self.pollInFlight) return;
    NSTimeInterval rateWait = FHRateLimitWaitSeconds(NO);
    if (rateWait > 0.0) {
        [self schedulePollTimerWithDelay:rateWait];
        return;
    }
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    [self runPollCycleForToken:self.generationToken];
}

- (void)ensureLocalTickTimer {
    if (self.localTickTimer != nil || !self.running) return;
    NSUInteger token = self.generationToken;
    __weak FHStreamBalanceMonitor *weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kLocalTickInterval repeats:YES block:^(NSTimer *t) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) {
            [t invalidate];
            return;
        }
        [s handleLocalTick];
    }];
    self.localTickTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)handleLocalTick {
    if (!self.running || !self.hasKnownRemaining) return;
    NSTimeInterval nowUptime = [NSProcessInfo processInfo].systemUptime;
    double elapsedMin = MAX(0.0, (nowUptime - self.serverAnchorUptime) / 60.0);
    double currentRemaining = MAX(0.0, self.serverAnchorRemainingMinutes - elapsedMin);
    self.lastRemainingMinutes = currentRemaining;

    if (!self.appInactive) {
        [self evaluateThresholdsForRemaining:currentRemaining];
    }

    if (currentRemaining <= kFastPollThresholdMinutes && self.scheduledPollInterval > kFastPollInterval && !self.pollInFlight && self.pollTimer != nil) {
        NSTimeInterval rateWait = FHRateLimitWaitSeconds(NO);
        NSTimeInterval targetDelay = MAX(kFastPollInterval - (nowUptime - self.lastPollCompletedUptime), rateWait);
        targetDelay = MAX(targetDelay, 1.0);
        [self schedulePollTimerWithDelay:targetDelay];
    }
}

- (void)schedulePollTimerWithDelay:(NSTimeInterval)delay {
    if (!self.running) return;
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    NSTimeInterval clamped = MAX(delay, 1.0);
    self.scheduledPollInterval = clamped;
    NSUInteger token = self.generationToken;
    __weak FHStreamBalanceMonitor *weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:clamped repeats:NO block:^(NSTimer *t) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        s.pollTimer = nil;
        [s runPollCycleForToken:token];
    }];
    self.pollTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)scheduleNextPollAfterRateLimit:(BOOL)is429 {
    if (!self.running) return;
    NSTimeInterval baseInterval = (self.hasKnownRemaining && self.lastRemainingMinutes <= kFastPollThresholdMinutes)
        ? kFastPollInterval
        : kStandardPollInterval;
    NSTimeInterval rateWait = FHRateLimitWaitSeconds(is429);
    [self schedulePollTimerWithDelay:MAX(baseInterval, rateWait)];
}

- (void)runPollCycleForToken:(NSUInteger)token {
    if (!self.running || self.generationToken != token) return;
    if (![FHClient shared].hasStoredAuth) {
        [self stop];
        return;
    }
    if (self.pollInFlight) return;
    self.pollInFlight = YES;

    if (!self.sessionResolved) {
        [self resolveSessionAndRefreshForToken:token];
    } else {
        [self refreshActiveSessionAndBalanceForToken:token];
    }
}

- (BOOL)isSessionEnded:(nullable FHSession *)ses {
    if (!ses) return YES;
    if (ses.statusCode >= 0 && ses.statusCode != 1) {
        return YES;
    }
    if (ses.dateEnd.length > 0) {
        NSDate *endDate = FHParseMoscowDate(ses.dateEnd);
        if (!endDate || [endDate timeIntervalSinceDate:[NSDate date]] <= 0.0) {
            return YES;
        }
        return (ses.statusCode != 1);
    }
    return !ses.active;
}

- (BOOL)address:(nullable NSString *)rawAddr matchesHost:(NSString *)targetHost port:(uint16_t)targetPort {
    NSString *candHost = nil;
    uint16_t candPort = 0;
    if (!FHSplitHostPortOptional(rawAddr, &candHost, &candPort)) return NO;
    if ([candHost caseInsensitiveCompare:targetHost] != NSOrderedSame) return NO;
    if (targetPort > 0) {
        return candPort == targetPort;
    }
    return YES;
}

- (void)resolveSessionAndRefreshForToken:(NSUInteger)token {
    NSString *targetHost = nil;
    uint16_t targetPort = 0;
    FHSplitHostPortOptional(self.hostAddress, &targetHost, &targetPort);
    uint16_t inferredPort = (targetPort == 0 && self.httpsPort > 0 && (NSUInteger)self.httpsPort + 5 <= 65535)
        ? (uint16_t)(self.httpsPort + 5)
        : 0;

    NSInteger knownPcId = [[FHClient shared] pcIdForMoonlightAddress:self.hostAddress];
    if (knownPcId == 0 && targetPort == 0 && inferredPort > 0 && targetHost.length > 0) {
        NSString *addrWithPort = [Utils addressAndPortToAddressPortString:targetHost port:inferredPort];
        knownPcId = [[FHClient shared] pcIdForMoonlightAddress:addrWithPort];
    }

    if (knownPcId > 0) {
        __weak FHStreamBalanceMonitor *weakSelf = self;
        [[FHClient shared] fetchPlaySuccessForPc:knownPcId withResume:NO
                                      completion:^(FHPlaySuccess *ps, NSInteger status, NSError *err) {
            FHStreamBalanceMonitor *s = weakSelf;
            if (!s || !s.running || s.generationToken != token) return;
            if (status == 401 || ![FHClient shared].hasStoredAuth) {
                [s stop];
                return;
            }
            if (status == 404) {
                [s stop];
                return;
            }
            if (status >= 200 && status < 300 && ps) {
                if (!ps.session || [s isSessionEnded:ps.session]) {
                    [s stop];
                    return;
                }
                s.pcId = ps.session.pcId > 0 ? ps.session.pcId : knownPcId;
                s.sessionId = ps.session.sessionId;
                s.currentSession = ps.session;
                if (ps.pc) s.fetchedPc = ps.pc;
                s.sessionResolved = YES;
                [s ensurePriceAndFetchBalanceForToken:token];
                return;
            }
            if (status == 429) {
                s.pollInFlight = NO;
                [s scheduleNextPollAfterRateLimit:YES];
                return;
            }
            // При 403, 5xx или сбое сети пробуем получить сессию через GET /gamer/session.
            [[FHClient shared] fetchSessionsWithStatus:@1
                                                  pcId:@(knownPcId)
                                                gameId:nil
                                             dateStart:nil
                                               dateEnd:nil
                                                  page:1
                                               perPage:20
                                          expandReview:NO
                                            completion:^(FHSessionListPage *pageResult, NSError *e2) {
                FHStreamBalanceMonitor *s2 = weakSelf;
                if (!s2 || !s2.running || s2.generationToken != token) return;
                if (e2) {
                    if (e2.code == 401 || ![FHClient shared].hasStoredAuth) {
                        [s2 stop];
                        return;
                    }
                    s2.pollInFlight = NO;
                    [s2 scheduleNextPollAfterRateLimit:(e2.code == 429)];
                    return;
                }
                FHSession *found = nil;
                for (FHSession *ses in pageResult.items) {
                    if (![s2 isSessionEnded:ses] && (ses.pcId == knownPcId || ses.pcId == 0)) {
                        found = ses;
                        break;
                    }
                }
                if (!found) {
                    [s2 stop];
                    return;
                }
                s2.pcId = found.pcId > 0 ? found.pcId : knownPcId;
                s2.sessionId = found.sessionId;
                s2.currentSession = found;
                s2.sessionResolved = YES;
                [s2 ensurePriceAndFetchBalanceForToken:token];
            }];
        }];
        return;
    }

    if (targetHost.length == 0) {
        [self stop];
        return;
    }

    __weak FHStreamBalanceMonitor *weakSelf = self;
    [[FHClient shared] fetchSessionsWithStatus:@1
                                          pcId:nil
                                        gameId:nil
                                     dateStart:nil
                                       dateEnd:nil
                                          page:1
                                       perPage:20
                                  expandReview:NO
                                    completion:^(FHSessionListPage *pageResult, NSError *err) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        if (err || !pageResult) {
            if (err.code == 401 || ![FHClient shared].hasStoredAuth) {
                [s stop];
                return;
            }
            s.pollInFlight = NO;
            [s scheduleNextPollAfterRateLimit:(err.code == 429)];
            return;
        }
        NSMutableArray<FHSession *> *active = [NSMutableArray array];
        for (FHSession *ses in pageResult.items) {
            if (ses.sessionId > 0 && ses.pcId > 0 && ![s isSessionEnded:ses]) {
                [active addObject:ses];
            }
        }
        if (active.count == 0) {
            [s stop];
            return;
        }
        [s resolveColdStartCandidates:active
                                index:0
                           targetHost:targetHost
                           targetPort:targetPort
                         inferredPort:inferredPort
                              matches:[NSMutableArray array]
                    hadTransientError:NO
                                token:token];
    }];
}

- (void)cachePriceFromPlayInfo:(nullable FHPlayInfo *)info forPcId:(NSInteger)pcId {
    if (!info || pcId <= 0) return;
    int64_t reg = info.priceKopecks > 0 ? info.priceKopecks : info.pc.priceKopecks;
    if (reg > 0) {
        self.candidatePriceByPc[@(pcId)] = @(reg);
    }
    if (info.pc.priceInsecureKopecks != nil) {
        self.candidateInsecurePriceByPc[@(pcId)] = info.pc.priceInsecureKopecks;
    }
}

- (void)resolveColdStartCandidates:(NSArray<FHSession *> *)activeSessions
                             index:(NSUInteger)index
                        targetHost:(NSString *)targetHost
                        targetPort:(uint16_t)targetPort
                      inferredPort:(uint16_t)inferredPort
                           matches:(NSMutableArray<NSDictionary *> *)matches
                 hadTransientError:(BOOL)hadTransientError
                             token:(NSUInteger)token {
    if (!self.running || self.generationToken != token) return;

    if (index >= activeSessions.count) {
        FHSession *matched = nil;
        if (targetPort == 0) {
            NSMutableArray<NSDictionary *> *sameIp = [NSMutableArray array];
            NSMutableArray<NSDictionary *> *portMatched = [NSMutableArray array];
            for (NSDictionary *entry in matches) {
                NSString *candAddr = entry[@"address"];
                NSString *candHost = nil;
                uint16_t candPort = 0;
                if (!FHSplitHostPortOptional(candAddr, &candHost, &candPort)) continue;
                if ([candHost caseInsensitiveCompare:targetHost] != NSOrderedSame) continue;
                [sameIp addObject:entry];
                if (inferredPort > 0 && candPort == inferredPort) {
                    [portMatched addObject:entry];
                }
            }
            if (inferredPort > 0) {
                if (portMatched.count == 1) {
                    matched = portMatched.firstObject[@"session"];
                } else if (portMatched.count == 0 && sameIp.count == 1 && inferredPort == 47989) {
                    matched = sameIp.firstObject[@"session"];
                }
            } else if (sameIp.count == 1) {
                matched = sameIp.firstObject[@"session"];
            }
        }
        if (matched) {
            self.pcId = matched.pcId;
            self.sessionId = matched.sessionId;
            self.currentSession = matched;
            self.sessionResolved = YES;
            [self ensurePriceAndFetchBalanceForToken:token];
        } else if (hadTransientError) {
            self.pollInFlight = NO;
            [self scheduleNextPollAfterRateLimit:NO];
        } else {
            [self stop];
        }
        return;
    }

    FHSession *ses = activeSessions[index];
    FHPlayInfo *cachedInfo = [[FHClient shared] cachedPlayInfoForPc:ses.pcId];
    [self cachePriceFromPlayInfo:cachedInfo forPcId:ses.pcId];
    NSString *cachedAddr = [[FHClient shared] bestMoonlightAddress:ses.pcId];
    if (cachedAddr.length == 0 && cachedInfo.urlMoonlight.length > 0) {
        cachedAddr = cachedInfo.urlMoonlight;
    }

    if (cachedAddr.length > 0) {
        if (targetPort > 0 && [self address:cachedAddr matchesHost:targetHost port:targetPort]) {
            self.pcId = ses.pcId;
            self.sessionId = ses.sessionId;
            self.currentSession = ses;
            self.sessionResolved = YES;
            [self ensurePriceAndFetchBalanceForToken:token];
            return;
        }
        [matches addObject:@{@"session": ses, @"address": cachedAddr}];
        [self resolveColdStartCandidates:activeSessions
                                   index:index + 1
                              targetHost:targetHost
                              targetPort:targetPort
                            inferredPort:inferredPort
                                 matches:matches
                       hadTransientError:hadTransientError
                                   token:token];
        return;
    }

    __weak FHStreamBalanceMonitor *weakSelf = self;
    [[FHClient shared] fetchPlayInfoForPc:ses.pcId gameId:nil resume:NO completion:^(FHPlayInfo *info, NSError *err) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        if (err.code == 401 || ![FHClient shared].hasStoredAuth) {
            [s stop];
            return;
        }
        if (err.code == 429) {
            s.pollInFlight = NO;
            [s scheduleNextPollAfterRateLimit:YES];
            return;
        }
        [s cachePriceFromPlayInfo:info forPcId:ses.pcId];
        if (info.urlMoonlight.length > 0) {
            if (targetPort > 0 && [s address:info.urlMoonlight matchesHost:targetHost port:targetPort]) {
                s.pcId = ses.pcId;
                s.sessionId = ses.sessionId;
                s.currentSession = ses;
                s.sessionResolved = YES;
                [s ensurePriceAndFetchBalanceForToken:token];
                return;
            }
            [matches addObject:@{@"session": ses, @"address": info.urlMoonlight}];
            [s resolveColdStartCandidates:activeSessions
                                    index:index + 1
                               targetHost:targetHost
                               targetPort:targetPort
                             inferredPort:inferredPort
                                  matches:matches
                        hadTransientError:hadTransientError
                                    token:token];
            return;
        }

        // При 403 на /gamer/pc/play (сессия уже идёт) или пустом url_moonlight берём адрес с публичного /pc/preview.
        [[FHClient shared] fetchPreviewExtras:ses.pcId completion:^(BOOL playStation, NSString *moonlightAddress, NSError *previewErr) {
            FHStreamBalanceMonitor *s2 = weakSelf;
            if (!s2 || !s2.running || s2.generationToken != token) return;
            BOOL nextTransient = hadTransientError || (previewErr != nil && previewErr.code != 403 && previewErr.code != 404);
            if (moonlightAddress.length > 0) {
                if (targetPort > 0 && [s2 address:moonlightAddress matchesHost:targetHost port:targetPort]) {
                    s2.pcId = ses.pcId;
                    s2.sessionId = ses.sessionId;
                    s2.currentSession = ses;
                    s2.sessionResolved = YES;
                    [s2 ensurePriceAndFetchBalanceForToken:token];
                    return;
                }
                [matches addObject:@{@"session": ses, @"address": moonlightAddress}];
            }
            [s2 resolveColdStartCandidates:activeSessions
                                     index:index + 1
                                targetHost:targetHost
                                targetPort:targetPort
                              inferredPort:inferredPort
                                   matches:matches
                         hadTransientError:nextTransient
                                     token:token];
        }];
    }];
}

- (void)refreshActiveSessionAndBalanceForToken:(NSUInteger)token {
    if (self.sessionId <= 0) {
        self.sessionResolved = NO;
        [self resolveSessionAndRefreshForToken:token];
        return;
    }
    __weak FHStreamBalanceMonitor *weakSelf = self;
    [[FHClient shared] fetchSessionView:self.sessionId expandReview:NO completion:^(FHSession *ses, NSError *err) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        if (err) {
            if (err.code == 401 || ![FHClient shared].hasStoredAuth) {
                [s stop];
                return;
            }
            if (err.code == 404) {
                [s stop];
                return;
            }
            if (err.code == 429) {
                s.pollInFlight = NO;
                [s scheduleNextPollAfterRateLimit:YES];
                return;
            }
            [[FHClient shared] fetchSessionsWithStatus:@1
                                                  pcId:(s.pcId > 0 ? @(s.pcId) : nil)
                                                gameId:nil
                                             dateStart:nil
                                               dateEnd:nil
                                                  page:1
                                               perPage:20
                                          expandReview:NO
                                            completion:^(FHSessionListPage *pageResult, NSError *e2) {
                FHStreamBalanceMonitor *s2 = weakSelf;
                if (!s2 || !s2.running || s2.generationToken != token) return;
                if (e2) {
                    if (e2.code == 401 || ![FHClient shared].hasStoredAuth) {
                        [s2 stop];
                        return;
                    }
                    s2.pollInFlight = NO;
                    [s2 scheduleNextPollAfterRateLimit:(e2.code == 429)];
                    return;
                }
                FHSession *found = nil;
                for (FHSession *item in pageResult.items) {
                    if (item.sessionId == s2.sessionId) {
                        found = item;
                        break;
                    }
                }
                if (!found || [s2 isSessionEnded:found]) {
                    [s2 stop];
                    return;
                }
                s2.currentSession = found;
                [s2 ensurePriceAndFetchBalanceForToken:token];
            }];
            return;
        }
        if ([s isSessionEnded:ses]) {
            [s stop];
            return;
        }
        s.currentSession = ses;
        [s ensurePriceAndFetchBalanceForToken:token];
    }];
}

- (void)currentRegularPriceKopecks:(int64_t *)outRegular insecurePrice:(NSNumber * _Nullable * _Nullable)outInsecure {
    int64_t reg = 0;
    NSNumber *insec = nil;

    if (self.fetchedPc) {
        if (self.fetchedPc.priceKopecks > 0) reg = self.fetchedPc.priceKopecks;
        if (self.fetchedPc.priceInsecureKopecks != nil) insec = self.fetchedPc.priceInsecureKopecks;
    }
    if (self.currentSession) {
        if (reg <= 0 && self.currentSession.priceKopecks > 0) reg = self.currentSession.priceKopecks;
        if (insec == nil && self.currentSession.priceInsecureKopecks != nil) insec = self.currentSession.priceInsecureKopecks;
    }
    if (self.sessionId > 0) {
        int64_t ctxPrice = 0;
        NSNumber *ctxInsec = nil;
        if ([[FHClient shared] cachedStartContextForSessionId:self.sessionId
                                                 bonusMinutes:NULL
                                                    startDate:NULL
                                                 priceKopecks:&ctxPrice
                                         priceInsecureKopecks:&ctxInsec]) {
            if (reg <= 0 && ctxPrice > 0) reg = ctxPrice;
            if (insec == nil && ctxInsec != nil) insec = ctxInsec;
        }
    }
    if (self.pcId > 0) {
        FHPlayInfo *cachedInfo = [[FHClient shared] cachedPlayInfoForPc:self.pcId];
        if (cachedInfo) {
            int64_t infoPrice = cachedInfo.priceKopecks > 0 ? cachedInfo.priceKopecks : cachedInfo.pc.priceKopecks;
            if (reg <= 0 && infoPrice > 0) reg = infoPrice;
            if (insec == nil && cachedInfo.pc.priceInsecureKopecks != nil) insec = cachedInfo.pc.priceInsecureKopecks;
        }
        if (reg <= 0) reg = self.candidatePriceByPc[@(self.pcId)].longLongValue;
        if (insec == nil) insec = self.candidateInsecurePriceByPc[@(self.pcId)];
    }

    if (outRegular) *outRegular = reg;
    if (outInsecure) *outInsecure = insec;
}

- (void)ensurePriceAndFetchBalanceForToken:(NSUInteger)token {
    if (!self.running || self.generationToken != token) return;

    int64_t regPrice = 0;
    NSNumber *insecPrice = nil;
    [self currentRegularPriceKopecks:&regPrice insecurePrice:&insecPrice];

    BOOL needsPcView = !self.hasFetchedPcView && self.pcId > 0
        && (regPrice <= 0 || (self.currentSession.insecure && insecPrice == nil));

    if (needsPcView) {
        __weak FHStreamBalanceMonitor *weakSelf = self;
        [[FHClient shared] fetchPcView:self.pcId expandGames:NO completion:^(FHPc *pc, NSError *err) {
            FHStreamBalanceMonitor *s = weakSelf;
            if (!s || !s.running || s.generationToken != token) return;
            if (err) {
                if (err.code == 401 || ![FHClient shared].hasStoredAuth) {
                    [s stop];
                    return;
                }
                if (err.code == 429) {
                    s.pollInFlight = NO;
                    [s scheduleNextPollAfterRateLimit:YES];
                    return;
                }
            }
            if (pc != nil || (err != nil && (err.code == 403 || err.code == 404))) {
                s.hasFetchedPcView = YES;
            }
            if (pc) s.fetchedPc = pc;
            [s fetchBalanceAndRecomputeForToken:token];
        }];
        return;
    }

    [self fetchBalanceAndRecomputeForToken:token];
}

- (void)fetchBalanceAndRecomputeForToken:(NSUInteger)token {
    if (!self.running || self.generationToken != token) return;

    __weak FHStreamBalanceMonitor *weakSelf = self;
    [[FHClient shared] fetchMe:^(FHUser *user, NSError *err) {
        FHStreamBalanceMonitor *s = weakSelf;
        if (!s || !s.running || s.generationToken != token) return;
        if (err || !user) {
            if (err.code == 401 || ![FHClient shared].hasStoredAuth) {
                [s stop];
                return;
            }
            s.pollInFlight = NO;
            [s scheduleNextPollAfterRateLimit:(err.code == 429)];
            return;
        }

        s.pollInFlight = NO;
        s.lastPollCompletedUptime = [NSProcessInfo processInfo].systemUptime;

        if (!s.hasInitialBalance) {
            s.hasInitialBalance = YES;
            s.maxObservedBalanceKopecks = user.balanceKopecks;
        } else if (user.balanceKopecks > s.maxObservedBalanceKopecks) {
            s.maxObservedBalanceKopecks = user.balanceKopecks;
        } else if (user.balanceKopecks < s.maxObservedBalanceKopecks) {
            s.balanceDroppedFromInitial = YES;
        }

        int64_t regPrice = 0;
        NSNumber *insecPrice = nil;
        [s currentRegularPriceKopecks:&regPrice insecurePrice:&insecPrice];
        int64_t activePriceKopecks = (s.currentSession.insecure && insecPrice != nil && insecPrice.longLongValue > 0)
            ? insecPrice.longLongValue
            : regPrice;

        BOOL known = NO;
        double remainingMin = 0.0;
        if (activePriceKopecks > 0) {
            double ratePerMin = (double)activePriceKopecks / 60.0;
            double paidMinutes = MAX(0.0, (double)user.balanceKopecks / ratePerMin);
            NSDate *now = [NSDate date];

            if (!s.currentSession.useBonus) {
                remainingMin = paidMinutes;
                known = YES;
            } else {
                BOOL incomeCharged = (s.currentSession.incomeGamerKopecks != nil && s.currentSession.incomeGamerKopecks.longLongValue > 0);
                if (incomeCharged || s.balanceDroppedFromInitial) {
                    s.bonusExhaustedObserved = YES;
                }
                if (s.bonusExhaustedObserved) {
                    remainingMin = paidMinutes;
                    known = YES;
                } else {
                    NSInteger bonusMinutesAtStart = s.currentSession.bonusMinutesAtStart;
                    NSDate *localStartDate = nil;
                    NSInteger ctxBonus = 0;
                    if ([[FHClient shared] cachedStartContextForSessionId:s.sessionId
                                                             bonusMinutes:&ctxBonus
                                                                startDate:&localStartDate
                                                             priceKopecks:NULL
                                                     priceInsecureKopecks:NULL]) {
                        if (bonusMinutesAtStart <= 0 && ctxBonus > 0) {
                            bonusMinutesAtStart = ctxBonus;
                        }
                    }
                    if (bonusMinutesAtStart > 0) {
                        NSDate *parsedStart = FHParseMoscowDate(s.currentSession.dateStart);
                        NSDate *startDate = parsedStart;
                        if (!startDate ||
                            [now timeIntervalSinceDate:startDate] < -300.0 ||
                            (localStartDate != nil && [localStartDate timeIntervalSinceDate:startDate] < -300.0)) {
                            startDate = localStartDate;
                        }
                        if (startDate != nil) {
                            double elapsedMin = MAX(0.0, [now timeIntervalSinceDate:startDate] / 60.0);
                            remainingMin = MAX(0.0, (double)bonusMinutesAtStart - elapsedMin) + paidMinutes;
                            known = YES;
                        }
                    }
                }
            }

            if (known && s.currentSession.dateEnd.length > 0) {
                NSDate *endDate = FHParseMoscowDate(s.currentSession.dateEnd);
                if (endDate != nil) {
                    double endRemMin = MAX(0.0, [endDate timeIntervalSinceDate:now] / 60.0);
                    remainingMin = MIN(remainingMin, endRemMin);
                }
            }
        }

        if (known) {
            s.hasKnownRemaining = YES;
            s.serverAnchorRemainingMinutes = remainingMin;
            s.serverAnchorUptime = [NSProcessInfo processInfo].systemUptime;
            s.lastRemainingMinutes = remainingMin;
            [s ensureLocalTickTimer];
            if (!s.appInactive) {
                [s evaluateThresholdsForRemaining:remainingMin];
            }
        } else {
            s.hasKnownRemaining = NO;
        }

        [s scheduleNextPollAfterRateLimit:NO];
    }];
}

- (void)evaluateThresholdsForRemaining:(double)remainingMin {
    if (!self.running || !self.hasKnownRemaining || self.appInactive) return;

    if (remainingMin > kHysteresis10Minutes) {
        self.warned10 = NO;
    }
    if (remainingMin > kHysteresis5Minutes) {
        self.warned5 = NO;
    }

    NSTimeInterval nowUptime = [NSProcessInfo processInfo].systemUptime;
    if (self.hasShownAnyWarning && (nowUptime - self.lastWarningUptime) < kWarningCooldownSeconds) {
        return;
    }

    if (remainingMin <= kThreshold5Minutes && !self.warned5) {
        self.warned10 = YES;
        self.warned5 = YES;
        self.hasShownAnyWarning = YES;
        self.lastWarningUptime = nowUptime;
        NSInteger displayMin = (remainingMin <= 0.0) ? 0 : MAX(1, (NSInteger)ceil(remainingMin));
        [self deliverWarningForMinutes:displayMin];
    } else if (remainingMin <= kThreshold10Minutes && !self.warned10) {
        self.warned10 = YES;
        self.hasShownAnyWarning = YES;
        self.lastWarningUptime = nowUptime;
        NSInteger displayMin = MAX(1, (NSInteger)ceil(remainingMin));
        [self deliverWarningForMinutes:displayMin];
    }
}

- (void)deliverWarningForMinutes:(NSInteger)minutes {
    void (^handler)(NSInteger) = self.warningHandler;
    if (!handler || !self.running) return;
    if ([NSThread isMainThread]) {
        handler(minutes);
    } else {
        NSUInteger token = self.generationToken;
        __weak FHStreamBalanceMonitor *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            FHStreamBalanceMonitor *s = weakSelf;
            if (!s || !s.running || s.generationToken != token) return;
            void (^h)(NSInteger) = s.warningHandler;
            if (h) h(minutes);
        });
    }
}

@end
