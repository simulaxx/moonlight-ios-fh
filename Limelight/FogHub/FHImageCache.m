// FHImageCache.m — GPLv3

#import "FHImageCache.h"
#import "FHModels.h"
#import "FHPcSorter.h"
#import "FHResponseCache.h"
#import <CommonCrypto/CommonDigest.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>

static const NSUInteger kMaxDiskFiles = 500;
static const unsigned long long kMaxDiskBytes = 50ULL * 1024ULL * 1024ULL;
static const NSTimeInterval kMaxDiskAgeSeconds = 7.0 * 24.0 * 60.0 * 60.0;
static const NSUInteger kMaxMemoryBytes = 50 * 1024 * 1024;
static const NSTimeInterval kSteamMetaCacheTTL = 86400.0;
static const NSTimeInterval kSteamReqCacheTTL = 7.0 * 24.0 * 60.0 * 60.0;

static NSString *const kSteamStoreBase = @"https://shared.akamai.steamstatic.com/store_item_assets/";
static NSString *const kSteamGetItemsEndpoint = @"https://api.steampowered.com/IStoreBrowseService/GetItems/v1/";
static NSString *const kSteamSearchEndpoint = @"https://store.steampowered.com/api/storesearch/";
static NSString *const kSteamAppDetailsEndpoint = @"https://store.steampowered.com/api/appdetails";
static NSString *const kSteamItemCachePrefix = @"steam:item2:";
static NSString *const kSteamSearchCachePrefix = @"steam:search2:";
static NSString *const kSteamReqCachePrefix = @"steam:req2:";

static NSUInteger FHImageMemoryCost(UIImage *image) {
    if (!image) return 0;
    CGImageRef cg = image.CGImage;
    if (cg) {
        size_t cost = CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg);
        if (cost > 0) return (NSUInteger)cost;
    }
    NSUInteger est = (NSUInteger)(image.size.width * image.scale * image.size.height * image.scale * 4.0);
    return est > 0 ? est : 1;
}

static void FHDeliverOnMain(void (^ _Nullable completion)(UIImage * _Nullable), UIImage * _Nullable image) {
    if (!completion) return;
    if ([NSThread isMainThread]) completion(image);
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(image); });
}

static NSString * _Nullable FHExtractSteamAppId(NSString * _Nullable url) {
    if (url.length == 0) return nil;
    static NSRegularExpression *rx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rx = [NSRegularExpression regularExpressionWithPattern:@"/apps/(\\d+)/" options:0 error:nil];
    });
    NSTextCheckingResult *m = [rx firstMatchInString:url options:0 range:NSMakeRange(0, url.length)];
    if (m && m.numberOfRanges > 1) {
        NSString *digits = [url substringWithRange:[m rangeAtIndex:1]];
        return digits.length > 0 ? digits : nil;
    }
    return nil;
}

static NSString *FHNormalizeGameTitle(NSString * _Nullable title) {
    if (title.length == 0) return @"";
    NSString *folded = [title stringByFoldingWithOptions:(NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch) locale:nil];
    NSCharacterSet *nonAlnum = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    NSArray<NSString *> *parts = [folded componentsSeparatedByCharactersInSet:nonAlnum];
    return [parts componentsJoinedByString:@""] ?: @"";
}

@interface FHImageCache ()
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *memory;
@property (nonatomic, strong) NSURL *dir;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *waiters;
@property (nonatomic, strong) dispatch_queue_t stateQueue;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
@property (nonatomic) NSUInteger writesSinceTrim;
@end

@implementation FHImageCache

+ (instancetype)shared {
    static FHImageCache *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [FHImageCache new]; });
    return c;
}

- (instancetype)init {
    if ((self = [super init])) {
        _memory = [NSCache new];
        _memory.countLimit = 360;
        _memory.totalCostLimit = kMaxMemoryBytes;
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        _dir = [caches URLByAppendingPathComponent:@"FogHubLogos" isDirectory:YES];
        [[NSFileManager defaultManager] createDirectoryAtURL:_dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.HTTPMaximumConnectionsPerHost = 6;
        cfg.timeoutIntervalForRequest = 15;
        cfg.timeoutIntervalForResource = 30;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _waiters = [NSMutableDictionary dictionary];
        _stateQueue = dispatch_queue_create("ru.foghub.moonlight.imagecache.state", DISPATCH_QUEUE_SERIAL);
        _ioQueue = dispatch_queue_create("ru.foghub.moonlight.imagecache.io", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (NSURL *)fileFor:(NSString *)url {
    NSData *d = [url dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < 16; i++) [hex appendFormat:@"%02x", h[i]];
    return [self.dir URLByAppendingPathComponent:hex];
}

+ (nullable NSURL *)httpsURLFromString:(NSString *)url {
    NSURLComponents *c = [NSURLComponents componentsWithString:url];
    if (!c || c.host.length == 0) return nil;
    NSString *scheme = c.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"]) c.scheme = @"https";
    else if (![scheme isEqualToString:@"https"]) return nil;
    return c.URL;
}

- (void)trimDiskCacheIfNeeded {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURLResourceKey> *keys = @[NSURLContentAccessDateKey, NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLIsRegularFileKey];
    NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:self.dir includingPropertiesForKeys:keys options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    if (files.count == 0) return;

    NSDate *now = [NSDate date];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray arrayWithCapacity:files.count];
    unsigned long long totalBytes = 0;
    for (NSURL *u in files) {
        NSDictionary *vals = [u resourceValuesForKeys:keys error:nil];
        if (![vals[NSURLIsRegularFileKey] boolValue]) continue;
        NSDate *modDate = vals[NSURLContentModificationDateKey];
        if (modDate) {
            NSTimeInterval age = [now timeIntervalSinceDate:modDate];
            if (age > kMaxDiskAgeSeconds || age < -60.0) {
                [fm removeItemAtURL:u error:nil];
                continue;
            }
        }
        unsigned long long sz = [vals[NSURLFileSizeKey] unsignedLongLongValue];
        NSDate *dt = vals[NSURLContentAccessDateKey] ?: modDate ?: [NSDate distantPast];
        totalBytes += sz;
        [entries addObject:@{@"url": u, @"size": @(sz), @"date": dt}];
    }
    if (entries.count <= kMaxDiskFiles && totalBytes <= kMaxDiskBytes) return;

    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"date"] compare:b[@"date"]];
    }];
    NSUInteger remaining = entries.count;
    for (NSDictionary *e in entries) {
        if (remaining <= kMaxDiskFiles && totalBytes <= kMaxDiskBytes) break;
        [fm removeItemAtURL:e[@"url"] error:nil];
        totalBytes -= [e[@"size"] unsignedLongLongValue];
        remaining--;
    }
}

- (UIImage *)cachedImageForURL:(NSString *)url {
    return url.length ? [self.memory objectForKey:url] : nil;
}

- (void)clearMemory {
    [self.memory removeAllObjects];
}

- (void)diskCacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion {
    if (!completion) return;
    __weak FHImageCache *weakSelf = self;
    dispatch_async(self.ioQueue, ^{
        FHImageCache *s = weakSelf;
        unsigned long long total = 0;
        if (s) {
            NSArray<NSURL *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:s.dir
                                                                    includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey]
                                                                                       options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                                         error:nil];
            for (NSURL *u in files) {
                NSDictionary *vals = [u resourceValuesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey] error:nil];
                if ([vals[NSURLIsRegularFileKey] boolValue]) {
                    total += [vals[NSURLFileSizeKey] unsignedLongLongValue];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(total); });
    });
}

- (void)clearDiskAndMemoryWithCompletion:(nullable void (^)(void))completion {
    [self.memory removeAllObjects];
    __weak FHImageCache *weakSelf = self;
    dispatch_async(self.ioQueue, ^{
        FHImageCache *s = weakSelf;
        if (s) {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:s.dir includingPropertiesForKeys:nil options:0 error:nil];
            for (NSURL *u in files) [fm removeItemAtURL:u error:nil];
            s.writesSinceTrim = 0;
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    });
}

- (void)imageForURL:(NSString *)url completion:(void (^)(UIImage * _Nullable))completion {
    if (url.length == 0) {
        FHDeliverOnMain(completion, nil);
        return;
    }
    NSString *key = [url copy];
    UIImage *m = [self.memory objectForKey:key];
    if (m) {
        FHDeliverOnMain(completion, m);
        return;
    }

    __block BOOL shouldStart = NO;
    dispatch_sync(self.stateQueue, ^{
        NSMutableArray *w = self.waiters[key];
        if (w) {
            if (completion) [w addObject:[completion copy]];
        } else {
            NSMutableArray *list = [NSMutableArray array];
            if (completion) [list addObject:[completion copy]];
            self.waiters[key] = list;
            shouldStart = YES;
        }
    });
    if (!shouldStart) return;

    NSURL *file = [self fileFor:key];
    __weak FHImageCache *weakSelf = self;
    void (^finish)(UIImage * _Nullable) = ^(UIImage * _Nullable img) {
        FHImageCache *s0 = weakSelf;
        if (!s0) return;
        if (img) [s0.memory setObject:img forKey:key cost:FHImageMemoryCost(img)];
        __block NSArray *cbs = nil;
        dispatch_sync(s0.stateQueue, ^{
            cbs = [s0.waiters[key] copy] ?: @[];
            [s0.waiters removeObjectForKey:key];
        });
        if (cbs.count == 0) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            for (void (^cb)(UIImage * _Nullable) in cbs) cb(img);
        });
    };

    dispatch_async(self.ioQueue, ^{
        FHImageCache *s = weakSelf;
        if (!s) return;
        BOOL expired = NO;
        NSDate *modDate = nil;
        if ([file getResourceValue:&modDate forKey:NSURLContentModificationDateKey error:nil] && modDate) {
            NSTimeInterval age = [[NSDate date] timeIntervalSinceDate:modDate];
            if (age > kMaxDiskAgeSeconds || age < -60.0) {
                expired = YES;
                [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
            }
        }
        NSData *disk = expired ? nil : [NSData dataWithContentsOfURL:file];
        UIImage *img = disk.length ? [UIImage imageWithData:disk] : nil;
        if (img) {
            finish(img);
            return;
        }
        NSURL *u = [FHImageCache httpsURLFromString:key];
        if (!u) {
            finish(nil);
            return;
        }
        [[s.session dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            FHImageCache *s2 = weakSelf;
            if (!s2) return;
            NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
            BOOL okStatus = !err && http && http.statusCode >= 200 && http.statusCode < 300;
            UIImage *net = (okStatus && data.length > 0) ? [UIImage imageWithData:data] : nil;
            if (net) {
                dispatch_async(s2.ioQueue, ^{
                    [data writeToURL:file atomically:YES];
                    s2.writesSinceTrim += 1;
                    if (s2.writesSinceTrim >= 25) {
                        s2.writesSinceTrim = 0;
                        [s2 trimDiskCacheIfNeeded];
                    }
                });
            }
            finish(net);
        }] resume];
    });
}

+ (UIImage *)thumbnail:(UIImage *)image size:(CGSize)size {
    if (size.width <= 0 || size.height <= 0) return image ?: [UIImage new];
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height) cornerRadius:6];
        [clip addClip];
        [[UIColor tertiarySystemFillColor] setFill];
        UIRectFill(CGRectMake(0, 0, size.width, size.height));
        if (image && image.size.width > 0 && image.size.height > 0) {
            CGFloat scale = MAX(size.width / image.size.width, size.height / image.size.height);
            CGSize s = CGSizeMake(image.size.width * scale, image.size.height * scale);
            [image drawInRect:CGRectMake((size.width - s.width) / 2, (size.height - s.height) / 2, s.width, s.height)];
        }
    }];
}

@end

@implementation FHSteamGameMedia
@end

static NSArray<NSString *> *FHStripHtmlToLines(NSString * _Nullable html) {
    if (html.length == 0) return @[];
    static NSRegularExpression *brRx;
    static NSRegularExpression *tagRx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        brRx = [NSRegularExpression regularExpressionWithPattern:@"(?:<br\\s*/?>|</li>|</p>|</div>)"
                                                         options:NSRegularExpressionCaseInsensitive
                                                           error:nil];
        tagRx = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    });
    NSString *s = [brRx stringByReplacingMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@"\n"];
    s = [tagRx stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
    s = [s stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    s = [s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    s = [s stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    s = [s stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    s = [s stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&reg;" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"&trade;" withString:@""];

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSString *raw in [s componentsSeparatedByString:@"\n"]) {
        NSString *t = [raw stringByTrimmingCharactersInSet:ws];
        if (t.length > 0) [lines addObject:t];
    }
    return lines;
}

static NSInteger FHParseRamGbFromLine(NSString *line) {
    static NSRegularExpression *rx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rx = [NSRegularExpression regularExpressionWithPattern:@"(\\d+(?:[.,]\\d+)?)\\s*(gb|mb)"
                                                       options:NSRegularExpressionCaseInsensitive
                                                         error:nil];
    });
    NSTextCheckingResult *m = [rx firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
    if (!m || m.numberOfRanges < 3) return 0;
    NSString *numStr = [[line substringWithRange:[m rangeAtIndex:1]] stringByReplacingOccurrencesOfString:@"," withString:@"."];
    NSString *unit = [[line substringWithRange:[m rangeAtIndex:2]] lowercaseString];
    double val = [numStr doubleValue];
    if (val <= 0.0) return 0;
    NSInteger gb = [unit isEqualToString:@"mb"] ? MAX(1, (NSInteger)llround(val / 1024.0)) : (NSInteger)llround(val);
    return (gb >= 1 && gb <= 256) ? gb : 0;
}

static void FHParseSteamRequirementBlock(NSString * _Nullable html,
                                         NSInteger *outRamGb,
                                         NSInteger *outGpuScore,
                                         NSInteger *outVramGb,
                                         NSString * _Nullable *outGpuLabel) {
    if (outRamGb) *outRamGb = 0;
    if (outGpuScore) *outGpuScore = 0;
    if (outVramGb) *outVramGb = 0;
    if (outGpuLabel) *outGpuLabel = nil;
    if (html.length == 0) return;

    static NSRegularExpression *splitRx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        splitRx = [NSRegularExpression regularExpressionWithPattern:@"(?:\\s+or\\s+|[/,;|])"
                                                            options:NSRegularExpressionCaseInsensitive
                                                              error:nil];
    });

    NSArray<NSString *> *lines = FHStripHtmlToLines(html);
    for (NSString *line in lines) {
        NSString *low = [line lowercaseString];
        if ([low hasPrefix:@"memory:"] || [low hasPrefix:@"ram:"]) {
            NSInteger gb = FHParseRamGbFromLine(line);
            if (gb > 0 && outRamGb && *outRamGb == 0) *outRamGb = gb;
            continue;
        }
        if ([low hasPrefix:@"graphics:"] || [low hasPrefix:@"video card:"] || [low hasPrefix:@"video:"] || [low hasPrefix:@"gpu:"]) {
            NSRange colon = [line rangeOfString:@":"];
            NSString *val = (colon.location != NSNotFound) ? [line substringFromIndex:NSMaxRange(colon)] : line;
            NSString *marked = [splitRx stringByReplacingMatchesInString:val options:0 range:NSMakeRange(0, val.length) withTemplate:@"\n"];
            NSArray<NSString *> *segs = [marked componentsSeparatedByString:@"\n"];

            NSInteger bestScore = 0;
            NSString *firstLabel = nil;
            NSString *nvidiaLabel = nil;
            NSInteger bestVram = 0;
            for (NSString *seg in segs) {
                NSInteger sc = [FHPcSorter gpuPerformanceScoreForName:seg];
                if (sc > 0) {
                    if (bestScore == 0 || sc < bestScore) bestScore = sc;
                    NSString *lbl = [FHPcSorter shortGpuLabelFromString:seg];
                    if (lbl.length > 0) {
                        if (!firstLabel) firstLabel = lbl;
                        if (!nvidiaLabel && ([lbl hasPrefix:@"RTX"] || [lbl hasPrefix:@"GTX"])) nvidiaLabel = lbl;
                    }
                }
                NSInteger vr = [FHPcSorter vramGbFromGpuString:seg];
                if (vr > 0 && (bestVram == 0 || vr < bestVram)) {
                    bestVram = vr;
                }
            }
            NSString *bestLabel = nvidiaLabel ?: firstLabel;
            if (bestScore == 0) {
                bestScore = [FHPcSorter gpuPerformanceScoreForName:val];
                bestLabel = [FHPcSorter shortGpuLabelFromString:val];
            }
            if (bestVram == 0) {
                bestVram = [FHPcSorter vramGbFromGpuString:val];
            }
            if (bestScore > 0 && outGpuScore && *outGpuScore == 0) {
                *outGpuScore = bestScore;
                if (outGpuLabel) *outGpuLabel = bestLabel;
            }
            if (bestVram > 0 && outVramGb && *outVramGb == 0) {
                *outVramGb = bestVram;
            }
        }
    }
}

@implementation FHSteamGameRequirements

- (BOOL)hasUsableMinimum {
    return (self.minRamGb > 0 || self.minGpuScore > 0 || self.minVramGb > 0);
}

- (BOOL)hasUsableRecommended {
    return (self.recRamGb > 0 || self.recGpuScore > 0 || self.recVramGb > 0);
}

+ (nullable NSString *)formatSummaryWithGpuLabel:(nullable NSString *)gpuLabel vramGb:(NSInteger)vramGb ramGb:(NSInteger)ramGb {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (gpuLabel.length > 0) [parts addObject:gpuLabel];
    else if (vramGb > 0) [parts addObject:[NSString stringWithFormat:@"VRAM %ld ГБ", (long)vramGb]];
    if (ramGb > 0) [parts addObject:[NSString stringWithFormat:@"%ld ГБ ОЗУ", (long)ramGb]];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : nil;
}

- (nullable NSString *)recommendedSummary {
    return [FHSteamGameRequirements formatSummaryWithGpuLabel:self.recGpuLabel vramGb:self.recVramGb ramGb:self.recRamGb];
}

- (nullable NSString *)minimumSummary {
    return [FHSteamGameRequirements formatSummaryWithGpuLabel:self.minGpuLabel vramGb:self.minVramGb ramGb:self.minRamGb];
}

- (NSDictionary *)toCacheDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (self.steamAppId.length) d[@"appId"] = self.steamAppId;
    d[@"minRam"] = @(self.minRamGb);
    d[@"recRam"] = @(self.recRamGb);
    d[@"minGpu"] = @(self.minGpuScore);
    d[@"recGpu"] = @(self.recGpuScore);
    d[@"minVram"] = @(self.minVramGb);
    d[@"recVram"] = @(self.recVramGb);
    if (self.minGpuLabel.length) d[@"minLbl"] = self.minGpuLabel;
    if (self.recGpuLabel.length) d[@"recLbl"] = self.recGpuLabel;
    return d;
}

+ (nullable instancetype)fromCacheDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:[NSDictionary class]] || [d[@"empty"] boolValue]) return nil;
    FHSteamGameRequirements *r = [FHSteamGameRequirements new];
    r.steamAppId = [d[@"appId"] isKindOfClass:[NSString class]] ? d[@"appId"] : nil;
    r.minRamGb = [d[@"minRam"] integerValue];
    r.recRamGb = [d[@"recRam"] integerValue];
    r.minGpuScore = [d[@"minGpu"] integerValue];
    r.recGpuScore = [d[@"recGpu"] integerValue];
    r.minVramGb = [d[@"minVram"] integerValue];
    r.recVramGb = [d[@"recVram"] integerValue];
    r.minGpuLabel = [d[@"minLbl"] isKindOfClass:[NSString class]] ? d[@"minLbl"] : nil;
    r.recGpuLabel = [d[@"recLbl"] isKindOfClass:[NSString class]] ? d[@"recLbl"] : nil;
    return (r.hasUsableRecommended || r.hasUsableMinimum) ? r : nil;
}

@end

@implementation FHSteamMediaResolver {
    NSURLSession *_session;
    NSMutableDictionary<NSString *, FHSteamGameMedia *> *_mediaByAppId;
    NSMutableDictionary<NSString *, NSString *> *_appIdByNormalizedName;
    NSMutableDictionary<NSString *, id> *_reqByAppId;
    NSMutableSet<NSString *> *_missingLogoAppIds;
    NSMutableSet<NSString *> *_inFlightBatchKeys;
    NSMutableDictionary<NSString *, NSMutableArray<void (^)(void)> *> *_batchWaiters;
    NSMutableDictionary<NSString *, NSMutableArray<void (^)(NSString * _Nullable)> *> *_searchWaiters;
    NSMutableDictionary<NSString *, NSMutableArray<void (^)(FHSteamGameRequirements * _Nullable)> *> *_reqWaiters;
    dispatch_queue_t _stateQueue;
}

+ (instancetype)shared {
    static FHSteamMediaResolver *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [FHSteamMediaResolver new];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 10.0;
        cfg.timeoutIntervalForResource = 20.0;
        cfg.HTTPMaximumConnectionsPerHost = 4;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _mediaByAppId = [NSMutableDictionary dictionary];
        _appIdByNormalizedName = [NSMutableDictionary dictionary];
        _reqByAppId = [NSMutableDictionary dictionary];
        _missingLogoAppIds = [NSMutableSet set];
        _inFlightBatchKeys = [NSMutableSet set];
        _batchWaiters = [NSMutableDictionary dictionary];
        _searchWaiters = [NSMutableDictionary dictionary];
        _reqWaiters = [NSMutableDictionary dictionary];
        _stateQueue = dispatch_queue_create("ru.foghub.moonlight.steammedia", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)clearMemory {
    dispatch_async(_stateQueue, ^{
        [self->_mediaByAppId removeAllObjects];
        [self->_appIdByNormalizedName removeAllObjects];
        [self->_reqByAppId removeAllObjects];
        [self->_missingLogoAppIds removeAllObjects];
    });
}

- (nullable NSString *)steamAppIdForGame:(FHGame *)game {
    if (!game) return nil;
    NSString *aid = FHExtractSteamAppId(game.urlImage)
        ?: FHExtractSteamAppId(game.urlCapsuleImage)
        ?: FHExtractSteamAppId(game.logoURL);
    if (aid.length > 0) return aid;

    NSMutableArray<NSString *> *norms = [NSMutableArray array];
    NSString *nOrig = FHNormalizeGameTitle(game.nameOriginal);
    NSString *nName = FHNormalizeGameTitle(game.name);
    if (nOrig.length >= 2) [norms addObject:nOrig];
    if (nName.length >= 2 && ![norms containsObject:nName]) [norms addObject:nName];
    if (norms.count == 0) return nil;

    __block NSString *found = nil;
    dispatch_sync(_stateQueue, ^{
        for (NSString *norm in norms) {
            NSString *mem = self->_appIdByNormalizedName[norm];
            if (mem) {
                if (![mem isEqualToString:@"none"]) { found = mem; return; }
                continue;
            }
            id cached = [[FHResponseCache shared] objectForKey:[kSteamSearchCachePrefix stringByAppendingString:norm]
                                                           ttl:kSteamMetaCacheTTL
                                                 persistToDisk:YES];
            if ([cached isKindOfClass:[NSString class]]) {
                self->_appIdByNormalizedName[norm] = cached;
                if (![cached isEqualToString:@"none"]) { found = cached; return; }
            }
        }
    });
    return found;
}

- (FHSteamGameMedia *)fallbackMediaForGame:(FHGame *)game appId:(nullable NSString *)appId {
    FHSteamGameMedia *m = [FHSteamGameMedia new];
    m.steamAppId = appId;
    if (appId.length > 0) {
        m.heroURL = [NSString stringWithFormat:@"%@steam/apps/%@/library_hero.jpg", kSteamStoreBase, appId];
        m.coverURL = [game preferredHeaderURL]
            ?: [NSString stringWithFormat:@"https://cdn.akamai.steamstatic.com/steam/apps/%@/header.jpg", appId];
        m.logoURL = [NSString stringWithFormat:@"%@steam/apps/%@/logo.png", kSteamStoreBase, appId];
    } else {
        m.heroURL = nil;
        m.coverURL = [game preferredHeaderURL] ?: [game preferredThumbnailURL];
        m.logoURL = nil;
        m.logoUnavailable = YES;
    }
    return m;
}

- (nullable FHSteamGameMedia *)parseAssets:(NSDictionary *)assets appId:(NSString *)appId game:(nullable FHGame *)game {
    if (![assets isKindOfClass:[NSDictionary class]]) return nil;
    NSString *fmt = [assets[@"asset_url_format"] isKindOfClass:[NSString class]] ? assets[@"asset_url_format"] : nil;
    NSString *(^buildURL)(NSString *) = ^NSString *(NSString *key) {
        NSString *file = [assets[key] isKindOfClass:[NSString class]] ? assets[key] : nil;
        if (file.length == 0 || fmt.length == 0) return nil;
        return [kSteamStoreBase stringByAppendingString:[fmt stringByReplacingOccurrencesOfString:@"${FILENAME}" withString:file]];
    };
    FHSteamGameMedia *m = [FHSteamGameMedia new];
    m.steamAppId = appId;
    m.heroURL = buildURL(@"library_hero") ?: buildURL(@"library_hero_2x")
        ?: [NSString stringWithFormat:@"%@steam/apps/%@/library_hero.jpg", kSteamStoreBase, appId];
    m.coverURL = buildURL(@"header") ?: buildURL(@"header_2x")
        ?: (game ? ([game preferredHeaderURL] ?: [game preferredThumbnailURL]) : nil)
        ?: [NSString stringWithFormat:@"https://cdn.akamai.steamstatic.com/steam/apps/%@/header.jpg", appId];
    m.logoURL = [NSString stringWithFormat:@"%@steam/apps/%@/logo.png", kSteamStoreBase, appId];
    return m;
}

- (FHSteamGameMedia *)cachedMediaForGame:(FHGame *)game {
    if (!game) return [FHSteamGameMedia new];
    NSString *aid = [self steamAppIdForGame:game];
    if (aid.length == 0) return [self fallbackMediaForGame:game appId:nil];

    __block FHSteamGameMedia *media = nil;
    dispatch_sync(_stateQueue, ^{
        media = self->_mediaByAppId[aid];
        if (!media) {
            NSDictionary *cached = [[FHResponseCache shared] objectForKey:[kSteamItemCachePrefix stringByAppendingString:aid]
                                                                      ttl:kSteamMetaCacheTTL
                                                            persistToDisk:YES];
            if ([cached isKindOfClass:[NSDictionary class]]) {
                media = [self parseAssets:cached appId:aid game:game];
                if (media) self->_mediaByAppId[aid] = media;
            }
        }
        if (media && [self->_missingLogoAppIds containsObject:aid]) {
            media.logoUnavailable = YES;
        }
    });
    if (!media) {
        media = [self fallbackMediaForGame:game appId:aid];
        dispatch_sync(_stateQueue, ^{
            if ([self->_missingLogoAppIds containsObject:aid]) media.logoUnavailable = YES;
        });
    }
    return media;
}

- (void)searchSteamAppIdForGame:(FHGame *)game completion:(void (^)(NSString * _Nullable appId))completion {
    NSString *rawName = game.nameOriginal.length ? game.nameOriginal : game.name;
    NSString *norm = FHNormalizeGameTitle(rawName);
    if (norm.length < 2) {
        if (completion) completion(nil);
        return;
    }

    NSMutableSet<NSString *> *acceptedNorms = [NSMutableSet setWithObject:norm];
    NSString *altNorm = FHNormalizeGameTitle(game.name);
    if (altNorm.length >= 2) [acceptedNorms addObject:altNorm];

    __block BOOL cachedDone = NO;
    __block NSString *cachedAid = nil;
    __block BOOL shouldStart = NO;
    dispatch_sync(_stateQueue, ^{
        NSString *mem = self->_appIdByNormalizedName[norm];
        if (mem) {
            cachedDone = YES;
            cachedAid = [mem isEqualToString:@"none"] ? nil : mem;
            return;
        }
        id disk = [[FHResponseCache shared] objectForKey:[kSteamSearchCachePrefix stringByAppendingString:norm]
                                                     ttl:kSteamMetaCacheTTL
                                           persistToDisk:YES];
        if ([disk isKindOfClass:[NSString class]]) {
            self->_appIdByNormalizedName[norm] = disk;
            cachedDone = YES;
            cachedAid = [disk isEqualToString:@"none"] ? nil : disk;
            return;
        }
        NSMutableArray *list = self->_searchWaiters[norm];
        if (list) {
            if (completion) [list addObject:[completion copy]];
        } else {
            list = [NSMutableArray array];
            if (completion) [list addObject:[completion copy]];
            self->_searchWaiters[norm] = list;
            shouldStart = YES;
        }
    });
    if (cachedDone) {
        if (completion) completion(cachedAid);
        return;
    }
    if (!shouldStart) return;

    NSURLComponents *comps = [NSURLComponents componentsWithString:kSteamSearchEndpoint];
    comps.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"term" value:rawName],
        [NSURLQueryItem queryItemWithName:@"l" value:@"english"],
        [NSURLQueryItem queryItemWithName:@"cc" value:@"US"],
    ];
    NSURL *url = comps.URL;
    if (!url) {
        dispatch_sync(_stateQueue, ^{
            NSArray *cbs = [self->_searchWaiters[norm] copy];
            [self->_searchWaiters removeObjectForKey:norm];
            for (void (^cb)(NSString * _Nullable) in cbs) cb(nil);
        });
        return;
    }

    [[_session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *bestId = nil;
        if (!err && data.length > 0) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *items = [obj isKindOfClass:[NSDictionary class]] ? obj[@"items"] : nil;
            if ([items isKindOfClass:[NSArray class]]) {
                for (id raw in items) {
                    if (![raw isKindOfClass:[NSDictionary class]]) continue;
                    NSNumber *idNum = [raw[@"id"] isKindOfClass:[NSNumber class]] ? raw[@"id"] : nil;
                    NSString *name = [raw[@"name"] isKindOfClass:[NSString class]] ? raw[@"name"] : nil;
                    if (!idNum || idNum.integerValue <= 0 || name.length == 0) continue;
                    if ([acceptedNorms containsObject:FHNormalizeGameTitle(name)]) {
                        bestId = [idNum stringValue];
                        break;
                    }
                }
            }
        }
        NSString *storeVal = bestId.length > 0 ? bestId : @"none";
        __block NSArray *cbs = nil;
        dispatch_sync(self->_stateQueue, ^{
            self->_appIdByNormalizedName[norm] = storeVal;
            [[FHResponseCache shared] setObject:storeVal forKey:[kSteamSearchCachePrefix stringByAppendingString:norm] persistToDisk:YES];
            cbs = [self->_searchWaiters[norm] copy];
            [self->_searchWaiters removeObjectForKey:norm];
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            for (void (^cb)(NSString * _Nullable) in cbs) cb(bestId);
        });
    }] resume];
}

- (void)resolveMediaForGames:(NSArray<FHGame *> *)games completion:(nullable void (^)(void))completion {
    NSMutableArray<NSString *> *missingIds = [NSMutableArray array];
    NSMutableArray<FHGame *> *gamesWithoutId = [NSMutableArray array];
    NSMutableDictionary<NSString *, FHGame *> *gamesByAppId = [NSMutableDictionary dictionary];

    for (FHGame *g in games) {
        NSString *aid = [self steamAppIdForGame:g];
        if (aid.length > 0) {
            gamesByAppId[aid] = g;
            __block BOOL hasCached = NO;
            dispatch_sync(self->_stateQueue, ^{
                if (self->_mediaByAppId[aid]) {
                    hasCached = YES;
                    return;
                }
                NSDictionary *cached = [[FHResponseCache shared] objectForKey:[kSteamItemCachePrefix stringByAppendingString:aid]
                                                                          ttl:kSteamMetaCacheTTL
                                                                persistToDisk:YES];
                if ([cached isKindOfClass:[NSDictionary class]]) {
                    FHSteamGameMedia *m = [self parseAssets:cached appId:aid game:g];
                    if (m) {
                        self->_mediaByAppId[aid] = m;
                        hasCached = YES;
                    }
                }
            });
            if (!hasCached && ![missingIds containsObject:aid]) {
                [missingIds addObject:aid];
            }
        } else if (gamesWithoutId.count < 8) {
            NSString *norm = FHNormalizeGameTitle(g.nameOriginal.length ? g.nameOriginal : g.name);
            __block BOOL knownMiss = NO;
            if (norm.length > 0) {
                dispatch_sync(self->_stateQueue, ^{
                    NSString *mem = self->_appIdByNormalizedName[norm];
                    if ([mem isEqualToString:@"none"]) knownMiss = YES;
                });
            }
            if (!knownMiss) [gamesWithoutId addObject:g];
        }
    }

    if (missingIds.count == 0 && gamesWithoutId.count == 0) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }

    dispatch_group_t group = dispatch_group_create();
    const NSUInteger batchSize = 40;
    for (NSUInteger offset = 0; offset < missingIds.count; offset += batchSize) {
        NSRange r = NSMakeRange(offset, MIN(batchSize, missingIds.count - offset));
        NSArray<NSString *> *chunk = [missingIds subarrayWithRange:r];
        dispatch_group_enter(group);
        [self fetchSteamItemsBatch:chunk gamesByAppId:gamesByAppId completion:^{
            dispatch_group_leave(group);
        }];
    }
    for (FHGame *g in gamesWithoutId) {
        dispatch_group_enter(group);
        [self searchSteamAppIdForGame:g completion:^(NSString * _Nullable appId) {
            if (appId.length > 0) {
                [self fetchSteamItemsBatch:@[appId] gamesByAppId:@{appId: g} completion:^{
                    dispatch_group_leave(group);
                }];
            } else {
                dispatch_group_leave(group);
            }
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (completion) completion();
    });
}

- (void)fetchSteamItemsBatch:(NSArray<NSString *> *)appIds
                gamesByAppId:(NSDictionary<NSString *, FHGame *> *)gamesByAppId
                  completion:(void (^)(void))completion {
    NSArray<NSString *> *sortedIds = [appIds sortedArrayUsingSelector:@selector(compare:)];
    NSString *batchKey = [sortedIds componentsJoinedByString:@","];

    __block BOOL alreadyRunning = NO;
    dispatch_sync(_stateQueue, ^{
        NSMutableArray *list = self->_batchWaiters[batchKey] ?: [NSMutableArray array];
        if (completion) [list addObject:[completion copy]];
        self->_batchWaiters[batchKey] = list;
        if ([self->_inFlightBatchKeys containsObject:batchKey]) {
            alreadyRunning = YES;
        } else {
            [self->_inFlightBatchKeys addObject:batchKey];
        }
    });
    if (alreadyRunning) return;

    NSMutableArray *idsPayload = [NSMutableArray arrayWithCapacity:sortedIds.count];
    for (NSString *aid in sortedIds) {
        if (aid.integerValue > 0) [idsPayload addObject:@{@"appid": @(aid.integerValue)}];
    }
    NSDictionary *inputObj = @{
        @"ids": idsPayload,
        @"context": @{@"language": @"english", @"country_code": @"US", @"steam_realm": @1},
        @"data_request": @{@"include_assets": @YES, @"include_assets_without_overrides": @YES}
    };
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:inputObj options:0 error:nil];
    NSString *jsonStr = jsonData ? [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] : @"{}";
    NSURLComponents *comps = [NSURLComponents componentsWithString:kSteamGetItemsEndpoint];
    comps.queryItems = @[[NSURLQueryItem queryItemWithName:@"input_json" value:jsonStr]];

    void (^finishBatch)(void) = ^{
        __block NSArray<void (^)(void)> *waiters = nil;
        dispatch_sync(self->_stateQueue, ^{
            waiters = [self->_batchWaiters[batchKey] copy];
            [self->_batchWaiters removeObjectForKey:batchKey];
            [self->_inFlightBatchKeys removeObject:batchKey];
        });
        for (void (^cb)(void) in waiters) cb();
    };

    if (!comps.URL) {
        finishBatch();
        return;
    }

    [[_session dataTaskWithURL:comps.URL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!err && data.length > 0) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSDictionary *respDict = [obj isKindOfClass:[NSDictionary class]] ? obj[@"response"] : nil;
            NSArray *items = [respDict isKindOfClass:[NSDictionary class]] ? respDict[@"store_items"] : nil;
            if ([items isKindOfClass:[NSArray class]]) {
                dispatch_sync(self->_stateQueue, ^{
                    for (id raw in items) {
                        if (![raw isKindOfClass:[NSDictionary class]]) continue;
                        NSNumber *aidNum = raw[@"appid"] ?: raw[@"id"];
                        if (![aidNum isKindOfClass:[NSNumber class]]) continue;
                        NSString *aid = [aidNum stringValue];
                        NSDictionary *assets = [raw[@"assets"] isKindOfClass:[NSDictionary class]] ? raw[@"assets"] : nil;
                        if (!assets) continue;
                        [[FHResponseCache shared] setObject:assets forKey:[kSteamItemCachePrefix stringByAppendingString:aid] persistToDisk:YES];
                        FHSteamGameMedia *m = [self parseAssets:assets appId:aid game:gamesByAppId[aid]];
                        if (m) self->_mediaByAppId[aid] = m;
                    }
                });
            }
        }
        finishBatch();
    }] resume];
}

- (NSArray<NSString *> *)coverCandidatesForGame:(FHGame *)game media:(FHSteamGameMedia *)media {
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    void (^addURL)(NSString * _Nullable) = ^(NSString * _Nullable u) {
        if (u.length > 0 && ![urls containsObject:u]) [urls addObject:u];
    };
    addURL(media.coverURL);
    addURL([game preferredHeaderURL]);
    addURL([game preferredThumbnailURL]);
    return urls;
}

- (void)loadFirstAvailableImageFromURLs:(NSArray<NSString *> *)urls
                                  index:(NSUInteger)idx
                             completion:(void (^)(UIImage * _Nullable, NSString * _Nullable))completion {
    if (idx >= urls.count) {
        if (completion) {
            if ([NSThread isMainThread]) completion(nil, nil);
            else dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil); });
        }
        return;
    }
    NSString *u = urls[idx];
    __weak FHSteamMediaResolver *weakSelf = self;
    [[FHImageCache shared] imageForURL:u completion:^(UIImage * _Nullable img) {
        if (img) {
            if (completion) completion(img, u);
            return;
        }
        FHSteamMediaResolver *s = weakSelf;
        if (!s) {
            if (completion) completion(nil, nil);
            return;
        }
        [s loadFirstAvailableImageFromURLs:urls index:(idx + 1) completion:completion];
    }];
}

- (void)cachedCardArtworkForGame:(FHGame *)game
                      background:(UIImage * _Nullable * _Nullable)outBackground
                            logo:(UIImage * _Nullable * _Nullable)outLogo {
    if (outBackground) *outBackground = nil;
    if (outLogo) *outLogo = nil;
    if (!game) return;

    FHSteamGameMedia *media = [self cachedMediaForGame:game];
    FHImageCache *cache = [FHImageCache shared];
    if (media.steamAppId.length > 0 && !media.logoUnavailable && media.heroURL.length > 0 && media.logoURL.length > 0) {
        UIImage *hero = [cache cachedImageForURL:media.heroURL];
        UIImage *logo = [cache cachedImageForURL:media.logoURL];
        if (hero && logo) {
            if (outBackground) *outBackground = hero;
            if (outLogo) *outLogo = logo;
            return;
        }
        return;
    }

    for (NSString *u in [self coverCandidatesForGame:game media:media]) {
        UIImage *img = [cache cachedImageForURL:u];
        if (img) {
            if (outBackground) *outBackground = img;
            return;
        }
    }
}

- (void)loadCardArtworkForGame:(FHGame *)game
                    completion:(void (^)(UIImage * _Nullable background, UIImage * _Nullable logo))completion {
    if (!game) {
        if (completion) {
            if ([NSThread isMainThread]) completion(nil, nil);
            else dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil); });
        }
        return;
    }
    FHSteamGameMedia *media = [self cachedMediaForGame:game];
    NSString *aid = media.steamAppId;

    void (^loadFallback)(void) = ^{
        [self loadCoverForGame:game completion:^(UIImage * _Nullable cover, NSString * _Nullable usedURL) {
            if (completion) completion(cover, nil);
        }];
    };

    if (aid.length == 0 || media.logoUnavailable || media.heroURL.length == 0 || media.logoURL.length == 0) {
        loadFallback();
        return;
    }

    __block BOOL knownMissing = NO;
    dispatch_sync(_stateQueue, ^{
        knownMissing = [self->_missingLogoAppIds containsObject:aid];
    });
    if (knownMissing) {
        loadFallback();
        return;
    }

    dispatch_group_t group = dispatch_group_create();
    __block UIImage *heroImg = nil;
    __block UIImage *logoImg = nil;

    dispatch_group_enter(group);
    [[FHImageCache shared] imageForURL:media.heroURL completion:^(UIImage * _Nullable img) {
        heroImg = img;
        dispatch_group_leave(group);
    }];

    dispatch_group_enter(group);
    [[FHImageCache shared] imageForURL:media.logoURL completion:^(UIImage * _Nullable img) {
        logoImg = img;
        dispatch_group_leave(group);
    }];

    __weak FHSteamMediaResolver *weakSelf = self;
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        FHSteamMediaResolver *s = weakSelf;
        if (!logoImg && s) {
            dispatch_sync(s->_stateQueue, ^{
                [s->_missingLogoAppIds addObject:aid];
                if (s->_mediaByAppId[aid]) s->_mediaByAppId[aid].logoUnavailable = YES;
            });
        }
        if (heroImg && logoImg) {
            if (completion) completion(heroImg, logoImg);
        } else {
            loadFallback();
        }
    });
}

- (void)loadCoverForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable, NSString * _Nullable))completion {
    FHSteamGameMedia *media = [self cachedMediaForGame:game];
    NSArray<NSString *> *urls = [self coverCandidatesForGame:game media:media];
    [self loadFirstAvailableImageFromURLs:urls index:0 completion:completion];
}

- (void)loadHeroForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable, NSString * _Nullable))completion {
    FHSteamGameMedia *media = [self cachedMediaForGame:game];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    if (media.heroURL.length > 0) [urls addObject:media.heroURL];
    for (NSString *u in [self coverCandidatesForGame:game media:media]) {
        if (![urls containsObject:u]) [urls addObject:u];
    }
    [self loadFirstAvailableImageFromURLs:urls index:0 completion:completion];
}

- (void)loadLogoForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable))completion {
    FHSteamGameMedia *media = [self cachedMediaForGame:game];
    NSString *aid = media.steamAppId;
    if (aid.length == 0 || media.logoUnavailable || media.logoURL.length == 0) {
        if (completion) completion(nil);
        return;
    }
    __block BOOL knownMissing = NO;
    dispatch_sync(_stateQueue, ^{
        knownMissing = [self->_missingLogoAppIds containsObject:aid];
    });
    if (knownMissing) {
        if (completion) completion(nil);
        return;
    }
    NSString *logoURL = media.logoURL;
    [[FHImageCache shared] imageForURL:logoURL completion:^(UIImage * _Nullable img) {
        if (!img) {
            dispatch_sync(self->_stateQueue, ^{
                [self->_missingLogoAppIds addObject:aid];
                if (self->_mediaByAppId[aid]) self->_mediaByAppId[aid].logoUnavailable = YES;
            });
        }
        if (completion) completion(img);
    }];
}

- (nullable FHSteamGameRequirements *)cachedRequirementsForGame:(FHGame *)game {
    if (!game) return nil;
    NSString *aid = [self steamAppIdForGame:game];
    if (aid.length == 0) return nil;

    __block FHSteamGameRequirements *result = nil;
    dispatch_sync(_stateQueue, ^{
        id mem = self->_reqByAppId[aid];
        if (mem) {
            if ([mem isKindOfClass:[FHSteamGameRequirements class]]) result = mem;
            return;
        }
        NSDictionary *cached = [[FHResponseCache shared] objectForKey:[kSteamReqCachePrefix stringByAppendingString:aid]
                                                                  ttl:kSteamReqCacheTTL
                                                        persistToDisk:YES];
        if ([cached isKindOfClass:[NSDictionary class]]) {
            FHSteamGameRequirements *parsed = [FHSteamGameRequirements fromCacheDictionary:cached];
            self->_reqByAppId[aid] = parsed ?: [NSNull null];
            result = parsed;
        }
    });
    return result;
}

- (void)loadRequirementsForGame:(FHGame *)game
                     completion:(nullable void (^)(FHSteamGameRequirements * _Nullable requirements))completion {
    if (!game) {
        if (completion) {
            if ([NSThread isMainThread]) completion(nil);
            else dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        }
        return;
    }

    NSString *aid = [self steamAppIdForGame:game];
    if (aid.length > 0) {
        [self fetchRequirementsForAppId:aid completion:completion];
        return;
    }

    __weak FHSteamMediaResolver *weakSelf = self;
    [self searchSteamAppIdForGame:game completion:^(NSString * _Nullable foundAppId) {
        FHSteamMediaResolver *s = weakSelf;
        if (!s || foundAppId.length == 0) {
            if (completion) completion(nil);
            return;
        }
        [s fetchRequirementsForAppId:foundAppId completion:completion];
    }];
}

- (void)fetchRequirementsForAppId:(NSString *)appId
                       completion:(nullable void (^)(FHSteamGameRequirements * _Nullable requirements))completion {
    __block BOOL cachedDone = NO;
    __block FHSteamGameRequirements *cachedReq = nil;
    __block BOOL shouldStart = NO;

    dispatch_sync(_stateQueue, ^{
        id mem = self->_reqByAppId[appId];
        if (mem) {
            cachedDone = YES;
            cachedReq = [mem isKindOfClass:[FHSteamGameRequirements class]] ? mem : nil;
            return;
        }
        NSDictionary *disk = [[FHResponseCache shared] objectForKey:[kSteamReqCachePrefix stringByAppendingString:appId]
                                                                ttl:kSteamReqCacheTTL
                                                      persistToDisk:YES];
        if ([disk isKindOfClass:[NSDictionary class]]) {
            FHSteamGameRequirements *parsed = [FHSteamGameRequirements fromCacheDictionary:disk];
            self->_reqByAppId[appId] = parsed ?: [NSNull null];
            cachedDone = YES;
            cachedReq = parsed;
            return;
        }
        NSMutableArray *list = self->_reqWaiters[appId];
        if (list) {
            if (completion) [list addObject:[completion copy]];
        } else {
            list = [NSMutableArray array];
            if (completion) [list addObject:[completion copy]];
            self->_reqWaiters[appId] = list;
            shouldStart = YES;
        }
    });

    if (cachedDone) {
        if (completion) {
            if ([NSThread isMainThread]) completion(cachedReq);
            else dispatch_async(dispatch_get_main_queue(), ^{ completion(cachedReq); });
        }
        return;
    }
    if (!shouldStart) return;

    NSURLComponents *comps = [NSURLComponents componentsWithString:kSteamAppDetailsEndpoint];
    comps.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"appids" value:appId],
        [NSURLQueryItem queryItemWithName:@"cc" value:@"us"],
        [NSURLQueryItem queryItemWithName:@"l" value:@"english"],
    ];

    void (^finish)(FHSteamGameRequirements * _Nullable, BOOL) = ^(FHSteamGameRequirements * _Nullable reqs, BOOL shouldCache) {
        __block NSArray *cbs = nil;
        dispatch_sync(self->_stateQueue, ^{
            if (shouldCache) {
                self->_reqByAppId[appId] = reqs ?: [NSNull null];
                NSDictionary *payload = reqs ? [reqs toCacheDictionary] : @{@"empty": @YES};
                [[FHResponseCache shared] setObject:payload
                                             forKey:[kSteamReqCachePrefix stringByAppendingString:appId]
                                      persistToDisk:YES];
            }
            cbs = [self->_reqWaiters[appId] copy] ?: @[];
            [self->_reqWaiters removeObjectForKey:appId];
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            for (void (^cb)(FHSteamGameRequirements * _Nullable) in cbs) cb(reqs);
        });
    };

    if (!comps.URL) {
        finish(nil, NO);
        return;
    }

    [[_session dataTaskWithURL:comps.URL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (err || !http || http.statusCode != 200 || data.length == 0) {
            finish(nil, NO);
            return;
        }
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *entry = [root isKindOfClass:[NSDictionary class]] ? root[appId] : nil;
        if (![entry isKindOfClass:[NSDictionary class]]) {
            finish(nil, NO);
            return;
        }
        if (![entry[@"success"] boolValue]) {
            finish(nil, YES);
            return;
        }
        NSDictionary *dataDict = [entry[@"data"] isKindOfClass:[NSDictionary class]] ? entry[@"data"] : nil;
        if (!dataDict) {
            finish(nil, NO);
            return;
        }
        NSDictionary *pcReqs = [dataDict[@"pc_requirements"] isKindOfClass:[NSDictionary class]] ? dataDict[@"pc_requirements"] : nil;
        if (!pcReqs) {
            finish(nil, YES);
            return;
        }
        NSString *minHtml = [pcReqs[@"minimum"] isKindOfClass:[NSString class]] ? pcReqs[@"minimum"] : nil;
        NSString *recHtml = [pcReqs[@"recommended"] isKindOfClass:[NSString class]] ? pcReqs[@"recommended"] : nil;

        FHSteamGameRequirements *parsed = [FHSteamGameRequirements new];
        parsed.steamAppId = appId;
        NSInteger minRam = 0, minGpu = 0, minVram = 0;
        NSString *minLbl = nil;
        FHParseSteamRequirementBlock(minHtml, &minRam, &minGpu, &minVram, &minLbl);
        parsed.minRamGb = minRam;
        parsed.minGpuScore = minGpu;
        parsed.minVramGb = minVram;
        parsed.minGpuLabel = minLbl;

        NSInteger recRam = 0, recGpu = 0, recVram = 0;
        NSString *recLbl = nil;
        FHParseSteamRequirementBlock(recHtml, &recRam, &recGpu, &recVram, &recLbl);
        parsed.recRamGb = recRam;
        parsed.recGpuScore = recGpu;
        parsed.recVramGb = recVram;
        parsed.recGpuLabel = recLbl;

        finish((parsed.hasUsableRecommended || parsed.hasUsableMinimum) ? parsed : nil, YES);
    }] resume];
}

@end

@interface FHSkeletonBlockView ()
@property (nonatomic, strong) CAGradientLayer *shimmerLayer;
@end

@implementation FHSkeletonBlockView

- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius {
    if ((self = [super initWithFrame:CGRectZero])) {
        self.clipsToBounds = YES;
        self.layer.cornerRadius = cornerRadius;
        self.backgroundColor = [UIColor tertiarySystemFillColor];
        self.userInteractionEnabled = NO;

        _shimmerLayer = [CAGradientLayer layer];
        _shimmerLayer.startPoint = CGPointMake(0.0, 0.5);
        _shimmerLayer.endPoint = CGPointMake(1.0, 0.5);
        _shimmerLayer.locations = @[@0.0, @0.5, @1.0];
        [self updateGradientColors];
        [self.layer addSublayer:_shimmerLayer];
    }
    return self;
}

- (void)updateGradientColors {
    UIColor *base = [UIColor tertiarySystemFillColor];
    UIColor *highlight = [UIColor secondarySystemFillColor];
    _shimmerLayer.colors = @[
        (id)[base resolvedColorWithTraitCollection:self.traitCollection].CGColor,
        (id)[highlight resolvedColorWithTraitCollection:self.traitCollection].CGColor,
        (id)[base resolvedColorWithTraitCollection:self.traitCollection].CGColor,
    ];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self updateGradientColors];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shimmerLayer.frame = CGRectInset(self.bounds, -self.bounds.size.width * 0.5, 0);
    [CATransaction commit];
    [self startShimmerIfNeeded];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self startShimmerIfNeeded];
    else [_shimmerLayer removeAnimationForKey:@"fh.shimmer"];
}

- (void)startShimmerIfNeeded {
    if (UIAccessibilityIsReduceMotionEnabled() || !self.window || self.bounds.size.width <= 0) {
        [_shimmerLayer removeAnimationForKey:@"fh.shimmer"];
        return;
    }
    if ([_shimmerLayer animationForKey:@"fh.shimmer"]) return;
    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"locations"];
    anim.fromValue = @[@(-0.8), @(-0.4), @(0.0)];
    anim.toValue = @[@(1.0), @(1.4), @(1.8)];
    anim.duration = 1.25;
    anim.repeatCount = HUGE_VALF;
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_shimmerLayer addAnimation:anim forKey:@"fh.shimmer"];
}

@end

@interface FHSkeletonTableCell ()
@property (nonatomic) FHSkeletonStyle skeletonStyle;
@property (nonatomic, strong) NSMutableArray<FHSkeletonBlockView *> *blocks;
@end

@implementation FHSkeletonTableCell

+ (instancetype)dequeueInTableView:(UITableView *)tableView style:(FHSkeletonStyle)style {
    NSString *reuseId = [NSString stringWithFormat:@"fh.skel.%ld", (long)style];
    FHSkeletonTableCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseId];
    if (!cell) {
        cell = [[FHSkeletonTableCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseId skeletonStyle:style];
    }
    [cell restartShimmer];
    return cell;
}

- (FHSkeletonBlockView *)makeBlockWithHeight:(CGFloat)h width:(CGFloat)w radius:(CGFloat)r {
    FHSkeletonBlockView *b = [[FHSkeletonBlockView alloc] initWithCornerRadius:r];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.heightAnchor constraintEqualToConstant:h].active = YES;
    if (w > 0) [b.widthAnchor constraintEqualToConstant:w].active = YES;
    [self.blocks addObject:b];
    return b;
}

- (UIView *)buildPcCardSkeleton {
    UIView *card = [UIView new];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12.0;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = [UIColor separatorColor].CGColor;
    card.clipsToBounds = YES;

    FHSkeletonBlockView *title = [self makeBlockWithHeight:16 width:0 radius:5];
    FHSkeletonBlockView *sub1 = [self makeBlockWithHeight:12 width:0 radius:4];
    FHSkeletonBlockView *sub2 = [self makeBlockWithHeight:12 width:120 radius:4];
    FHSkeletonBlockView *price = [self makeBlockWithHeight:20 width:78 radius:10];
    FHSkeletonBlockView *meta = [self makeBlockWithHeight:14 width:96 radius:7];

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[title, price]];
    top.spacing = 10;
    top.alignment = UIStackViewAlignmentCenter;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[top, sub1, sub2, meta]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
    ]];
    return card;
}

- (UIView *)buildGameCardSkeleton {
    UIView *card = [UIView new];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12.0;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = [UIColor separatorColor].CGColor;
    card.clipsToBounds = YES;

    FHSkeletonBlockView *cover = [self makeBlockWithHeight:56 width:112 radius:8];
    FHSkeletonBlockView *title = [self makeBlockWithHeight:15 width:0 radius:5];
    FHSkeletonBlockView *sub = [self makeBlockWithHeight:12 width:110 radius:4];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 8;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[cover, text]];
    row.spacing = 12;
    row.alignment = UIStackViewAlignmentCenter;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
        [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:10],
        [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-10],
    ]];
    return card;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)cellStyle reuseIdentifier:(NSString *)reuseIdentifier skeletonStyle:(FHSkeletonStyle)style {
    if ((self = [super initWithStyle:cellStyle reuseIdentifier:reuseIdentifier])) {
        _skeletonStyle = style;
        _blocks = [NSMutableArray array];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.userInteractionEnabled = NO;

        UIView *root = nil;
        UIEdgeInsets pad = UIEdgeInsetsMake(10, 16, 10, 16);

        if (style == FHSkeletonStylePcGrid || style == FHSkeletonStyleGameGrid) {
            self.backgroundColor = [UIColor clearColor];
            self.contentView.backgroundColor = [UIColor clearColor];
            UIView *left = (style == FHSkeletonStylePcGrid) ? [self buildPcCardSkeleton] : [self buildGameCardSkeleton];
            UIView *right = (style == FHSkeletonStylePcGrid) ? [self buildPcCardSkeleton] : [self buildGameCardSkeleton];
            UIStackView *grid = [[UIStackView alloc] initWithArrangedSubviews:@[left, right]];
            grid.spacing = 12;
            grid.distribution = UIStackViewDistributionFillEqually;
            root = grid;
            pad = UIEdgeInsetsMake(6, 16, 6, 16);
        } else if (style == FHSkeletonStyleGameRow) {
            FHSkeletonBlockView *cover = [self makeBlockWithHeight:44 width:92 radius:7];
            FHSkeletonBlockView *title = [self makeBlockWithHeight:15 width:0 radius:5];
            FHSkeletonBlockView *sub = [self makeBlockWithHeight:12 width:150 radius:4];
            UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
            text.axis = UILayoutConstraintAxisVertical;
            text.spacing = 7;
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[cover, text]];
            row.spacing = 12;
            row.alignment = UIStackViewAlignmentCenter;
            root = row;
        } else if (style == FHSkeletonStylePcRow) {
            FHSkeletonBlockView *title = [self makeBlockWithHeight:16 width:0 radius:5];
            FHSkeletonBlockView *price = [self makeBlockWithHeight:20 width:74 radius:10];
            UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[title, price]];
            top.spacing = 12;
            top.alignment = UIStackViewAlignmentCenter;
            FHSkeletonBlockView *sub1 = [self makeBlockWithHeight:12 width:0 radius:4];
            FHSkeletonBlockView *sub2 = [self makeBlockWithHeight:12 width:140 radius:4];
            UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[top, sub1, sub2]];
            col.axis = UILayoutConstraintAxisVertical;
            col.spacing = 8;
            root = col;
            pad = UIEdgeInsetsMake(12, 16, 12, 16);
        } else if (style == FHSkeletonStyleSessionRow) {
            FHSkeletonBlockView *dot = [self makeBlockWithHeight:24 width:24 radius:12];
            FHSkeletonBlockView *title = [self makeBlockWithHeight:15 width:0 radius:5];
            FHSkeletonBlockView *sub = [self makeBlockWithHeight:12 width:165 radius:4];
            UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
            text.axis = UILayoutConstraintAxisVertical;
            text.spacing = 7;
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[dot, text]];
            row.spacing = 12;
            row.alignment = UIStackViewAlignmentCenter;
            root = row;
        } else {
            FHSkeletonBlockView *line1 = [self makeBlockWithHeight:15 width:0 radius:5];
            FHSkeletonBlockView *line2 = [self makeBlockWithHeight:12 width:180 radius:4];
            UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[line1, line2]];
            col.axis = UILayoutConstraintAxisVertical;
            col.spacing = 8;
            root = col;
        }

        root.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:root];
        [NSLayoutConstraint activateConstraints:@[
            [root.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:pad.top],
            [root.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-pad.bottom],
            [root.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:pad.left],
            [root.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-pad.right],
        ]];
    }
    return self;
}

- (void)restartShimmer {
    for (FHSkeletonBlockView *b in self.blocks) [b startShimmerIfNeeded];
}

@end

@implementation UIView (FHMotion)

- (void)fh_animateSpringPress:(BOOL)pressed {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        self.alpha = pressed ? 0.72 : 1.0;
        return;
    }
    CGAffineTransform target = pressed ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity;
    [UIView animateWithDuration:pressed ? 0.16 : 0.34
                          delay:0
         usingSpringWithDamping:0.68
          initialSpringVelocity:0.35
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.transform = target;
        self.alpha = pressed ? 0.88 : 1.0;
    } completion:nil];
}

@end

@implementation UIImageView (FHMotion)

- (void)fh_setImage:(nullable UIImage *)image animated:(BOOL)animated {
    if (!animated || UIAccessibilityIsReduceMotionEnabled() || self.image == image) {
        self.image = image;
        return;
    }
    [UIView transitionWithView:self
                      duration:0.22
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{ self.image = image; }
                    completion:nil];
}

@end

@implementation UITableView (FHMotion)

- (void)fh_animateStaggeredReveal {
    if (UIAccessibilityIsReduceMotionEnabled()) return;
    NSArray<UITableViewCell *> *cells = self.visibleCells;
    NSUInteger maxCount = MIN(cells.count, (NSUInteger)8);
    for (NSUInteger i = 0; i < maxCount; i++) {
        UITableViewCell *cell = cells[i];
        cell.alpha = 0.0;
        cell.transform = CGAffineTransformMakeTranslation(0, 10);
        [UIView animateWithDuration:0.32
                              delay:0.025 * (NSTimeInterval)i
             usingSpringWithDamping:0.86
              initialSpringVelocity:0.2
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            cell.alpha = 1.0;
            cell.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

@end
