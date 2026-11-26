//
//  FHImageCache.m
//  Moonlight (форк FogHub)
//

#import "FHImageCache.h"
#import <CommonCrypto/CommonDigest.h>

@interface FHImageCache ()
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *memory;
@property (nonatomic, strong) NSURL *dir;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *waiters;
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
        cfg.HTTPMaximumConnectionsPerHost = 4;
        cfg.timeoutIntervalForRequest = 15;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _waiters = [NSMutableDictionary dictionary];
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

- (UIImage *)cachedImageForURL:(NSString *)url {
    return url ? [self.memory objectForKey:url] : nil;
}

- (void)imageForURL:(NSString *)url completion:(void (^)(UIImage *))completion {
    if (url.length == 0) { completion(nil); return; }
    UIImage *m = [self.memory objectForKey:url];
    if (m) { completion(m); return; }
    NSMutableArray *w = self.waiters[url];
    if (w) { [w addObject:[completion copy]]; return; }
    self.waiters[url] = [NSMutableArray arrayWithObject:[completion copy]];
    NSURL *file = [self fileFor:url];
    __weak FHImageCache *weakSelf = self;
    void (^finish)(UIImage *) = ^(UIImage *img) {
        dispatch_async(dispatch_get_main_queue(), ^{
            FHImageCache *s = weakSelf; if (!s) return;
            if (img) [s.memory setObject:img forKey:url];
            NSArray *cbs = s.waiters[url] ?: @[];
            [s.waiters removeObjectForKey:url];
            for (void (^cb)(UIImage *) in cbs) cb(img);
        });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *disk = [NSData dataWithContentsOfURL:file];
        UIImage *img = disk ? [UIImage imageWithData:disk] : nil;
        if (img) { finish(img); return; }
        NSURL *u = [NSURL URLWithString:url];
        if (!u || ![u.scheme hasPrefix:@"http"]) { finish(nil); return; }
        [[weakSelf.session dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            UIImage *net = data.length ? [UIImage imageWithData:data] : nil;
            if (net) [data writeToURL:file atomically:YES];
            finish(net);
        }] resume];
    });
}

+ (UIImage *)thumbnail:(UIImage *)image size:(CGSize)size {
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height) cornerRadius:4];
        [clip addClip];
        [[UIColor tertiarySystemFillColor] setFill];
        UIRectFill(CGRectMake(0, 0, size.width, size.height));
        if (image) {
            CGFloat scale = MAX(size.width / image.size.width, size.height / image.size.height);
            CGSize s = CGSizeMake(image.size.width * scale, image.size.height * scale);
            [image drawInRect:CGRectMake((size.width - s.width) / 2, (size.height - s.height) / 2, s.width, s.height)];
        }
    }];
}

@end
