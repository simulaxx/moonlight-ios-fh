//
//  FHImageCache.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHImageCache.h"
#import <CommonCrypto/CommonDigest.h>

static const NSUInteger kMaxDiskFiles = 400;
static const unsigned long long kMaxDiskBytes = 40ULL * 1024ULL * 1024ULL;

static void FHDeliverOnMain(void (^ _Nullable completion)(UIImage * _Nullable), UIImage * _Nullable image) {
    if (!completion) return;
    if ([NSThread isMainThread]) {
        completion(image);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(image);
        });
    }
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
    static FHImageCache *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [FHImageCache new]; });
    return c;
}

- (instancetype)init {
    if ((self = [super init])) {
        _memory = [NSCache new];
        _memory.countLimit = 300;
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        _dir = [caches URLByAppendingPathComponent:@"FogHubLogos" isDirectory:YES];
        [[NSFileManager defaultManager] createDirectoryAtURL:_dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.HTTPMaximumConnectionsPerHost = 4;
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
    if ([scheme isEqualToString:@"http"]) {
        c.scheme = @"https";
    } else if (![scheme isEqualToString:@"https"]) {
        return nil;
    }
    return c.URL;
}

- (void)trimDiskCacheIfNeeded {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURLResourceKey> *keys = @[NSURLContentAccessDateKey, NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLIsRegularFileKey];
    NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:self.dir includingPropertiesForKeys:keys options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    if (files.count == 0) return;

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray arrayWithCapacity:files.count];
    unsigned long long totalBytes = 0;
    for (NSURL *u in files) {
        NSDictionary *vals = [u resourceValuesForKeys:keys error:nil];
        if (![vals[NSURLIsRegularFileKey] boolValue]) continue;
        unsigned long long sz = [vals[NSURLFileSizeKey] unsignedLongLongValue];
        NSDate *dt = vals[NSURLContentAccessDateKey] ?: vals[NSURLContentModificationDateKey] ?: [NSDate distantPast];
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
        if (img) [s0.memory setObject:img forKey:key];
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
        NSData *disk = [NSData dataWithContentsOfURL:file];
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
        UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height) cornerRadius:4];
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
