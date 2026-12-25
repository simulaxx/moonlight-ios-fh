//
//  FHResponseCache.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHResponseCache.h"
#import <CommonCrypto/CommonDigest.h>

static const NSUInteger kMaxMemoryEntries = 200;
static const NSUInteger kMaxDiskFiles = 200;
static const unsigned long long kMaxDiskBytes = 10ULL * 1024ULL * 1024ULL;
static const NSTimeInterval kMaxDiskAgeSeconds = 86400.0;

@interface FHResponseCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) id object;
@property (nonatomic) NSTimeInterval cachedAt;
@end

@implementation FHResponseCacheEntry
@end

static id FHDeepCopyJSONObject(id obj) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithCapacity:dict.count];
        for (id key in dict) {
            id val = dict[key];
            if (!val) continue;
            id copiedKey = [key conformsToProtocol:@protocol(NSCopying)] ? [key copy] : key;
            copy[copiedKey] = FHDeepCopyJSONObject(val);
        }
        return [copy copy];
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)obj;
        NSMutableArray *copy = [NSMutableArray arrayWithCapacity:arr.count];
        for (id item in arr) {
            id copiedItem = FHDeepCopyJSONObject(item);
            if (copiedItem) [copy addObject:copiedItem];
        }
        return [copy copy];
    }
    if ([obj isKindOfClass:[NSString class]]) {
        return [obj copy];
    }
    return obj;
}

@interface FHResponseCache ()
@property (nonatomic, strong) dispatch_queue_t memQueue;
@property (nonatomic, strong) dispatch_queue_t diskQueue;
@property (nonatomic, strong) NSCache<NSString *, FHResponseCacheEntry *> *memoryCache;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *memoryOrder;
@property (nonatomic) NSUInteger memGeneration;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *diskKeysByFile;
@property (nonatomic, strong) NSURL *diskDir;
@property (nonatomic) BOOL diskIndexLoaded;
@property (nonatomic) NSUInteger writesSinceTrim;
@end

@implementation FHResponseCache

+ (instancetype)shared {
    static FHResponseCache *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [FHResponseCache new];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _memQueue = dispatch_queue_create("ru.foghub.moonlight.responsecache.mem", DISPATCH_QUEUE_SERIAL);
        _diskQueue = dispatch_queue_create("ru.foghub.moonlight.responsecache.disk", DISPATCH_QUEUE_SERIAL);
        _memoryCache = [NSCache new];
        _memoryCache.countLimit = kMaxMemoryEntries;
        _memoryOrder = [NSMutableOrderedSet orderedSet];
        _diskKeysByFile = [NSMutableDictionary dictionary];

        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        _diskDir = [caches URLByAppendingPathComponent:@"FogHubApiCache" isDirectory:YES];
        [[NSFileManager defaultManager] createDirectoryAtURL:_diskDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return self;
}

- (NSString *)fileNameForKey:(NSString *)key {
    NSData *d = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *hex = [NSMutableString stringWithCapacity:37];
    for (int i = 0; i < 16; i++) {
        [hex appendFormat:@"%02x", h[i]];
    }
    [hex appendString:@".json"];
    return hex;
}

- (NSURL *)fileURLForKey:(NSString *)key {
    return [self.diskDir URLByAppendingPathComponent:[self fileNameForKey:key]];
}

- (void)storeMemoryEntry:(FHResponseCacheEntry *)entry {
    NSString *key = entry.key;
    [self.memoryCache setObject:entry forKey:key];
    [self.memoryOrder removeObject:key];
    [self.memoryOrder addObject:key];
    while (self.memoryOrder.count > kMaxMemoryEntries) {
        NSString *oldest = self.memoryOrder.firstObject;
        if (!oldest) break;
        [self.memoryOrder removeObjectAtIndex:0];
        [self.memoryCache removeObjectForKey:oldest];
    }
}

- (void)removeMemoryKey:(NSString *)key {
    [self.memoryCache removeObjectForKey:key];
    [self.memoryOrder removeObject:key];
}

- (void)removeDiskKey:(NSString *)key {
    NSString *fileName = [self fileNameForKey:key];
    NSURL *fileURL = [self.diskDir URLByAppendingPathComponent:fileName];
    [[NSFileManager defaultManager] removeItemAtURL:fileURL error:nil];
    [self.diskKeysByFile removeObjectForKey:fileName];
}

- (void)ensureDiskIndexLoaded {
    if (self.diskIndexLoaded) return;
    self.diskIndexLoaded = YES;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:self.diskDir
                              includingPropertiesForKeys:@[NSURLIsRegularFileKey]
                                                 options:NSDirectoryEnumerationSkipsHiddenFiles
                                                   error:nil];
    for (NSURL *u in files) {
        NSNumber *isFile = nil;
        [u getResourceValue:&isFile forKey:NSURLIsRegularFileKey error:nil];
        if (!isFile.boolValue) continue;
        NSString *fileName = u.lastPathComponent;
        if (fileName.length == 0 || self.diskKeysByFile[fileName]) continue;
        NSData *data = [NSData dataWithContentsOfURL:u];
        if (data.length == 0) {
            [fm removeItemAtURL:u error:nil];
            continue;
        }
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([obj isKindOfClass:[NSDictionary class]] && [obj[@"key"] isKindOfClass:[NSString class]]) {
            self.diskKeysByFile[fileName] = obj[@"key"];
        } else {
            [fm removeItemAtURL:u error:nil];
        }
    }
}

- (void)trimDiskCacheIfNeeded {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURLResourceKey> *keys = @[
        NSURLContentAccessDateKey,
        NSURLContentModificationDateKey,
        NSURLFileSizeKey,
        NSURLIsRegularFileKey,
    ];
    NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:self.diskDir
                              includingPropertiesForKeys:keys
                                                 options:NSDirectoryEnumerationSkipsHiddenFiles
                                                   error:nil];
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
                if (u.lastPathComponent.length) [self.diskKeysByFile removeObjectForKey:u.lastPathComponent];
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
        NSURL *u = e[@"url"];
        [fm removeItemAtURL:u error:nil];
        if (u.lastPathComponent.length) [self.diskKeysByFile removeObjectForKey:u.lastPathComponent];
        totalBytes -= [e[@"size"] unsignedLongLongValue];
        remaining--;
    }
}

- (nullable id)objectForKey:(NSString *)key
                         ttl:(NSTimeInterval)ttl
               persistToDisk:(BOOL)persistToDisk {
    if (key.length == 0 || ttl <= 0) return nil;
    NSString *keyCopy = [key copy];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    __block id result = nil;
    __block BOOL expiredInMemory = NO;
    __block NSUInteger genBeforeDisk = 0;
    dispatch_sync(self.memQueue, ^{
        FHResponseCacheEntry *entry = [self.memoryCache objectForKey:keyCopy];
        if (entry) {
            NSTimeInterval age = now - entry.cachedAt;
            if (age <= ttl && age >= -60.0) {
                [self storeMemoryEntry:entry];
                result = entry.object;
            } else {
                [self removeMemoryKey:keyCopy];
                self.memGeneration += 1;
                expiredInMemory = YES;
            }
            return;
        }
        [self removeMemoryKey:keyCopy];
        genBeforeDisk = self.memGeneration;
    });
    if (result) return result;
    if (expiredInMemory) {
        if (persistToDisk) {
            dispatch_async(self.diskQueue, ^{
                [self removeDiskKey:keyCopy];
            });
        }
        return nil;
    }
    if (!persistToDisk) return nil;

    __block FHResponseCacheEntry *promoted = nil;
    dispatch_sync(self.diskQueue, ^{
        NSString *fileName = [self fileNameForKey:keyCopy];
        NSURL *fileURL = [self.diskDir URLByAppendingPathComponent:fileName];
        NSData *data = [NSData dataWithContentsOfURL:fileURL];
        if (data.length == 0) return;

        id raw = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![raw isKindOfClass:[NSDictionary class]]) {
            [self removeDiskKey:keyCopy];
            return;
        }
        NSDictionary *wrapper = (NSDictionary *)raw;
        NSString *storedKey = [wrapper[@"key"] isKindOfClass:[NSString class]] ? wrapper[@"key"] : nil;
        if (storedKey && ![storedKey isEqualToString:keyCopy]) {
            return;
        }
        NSNumber *cachedAtNum = [wrapper[@"cachedAt"] isKindOfClass:[NSNumber class]] ? wrapper[@"cachedAt"] : nil;
        id payload = wrapper[@"payload"];
        if (!cachedAtNum || !payload || payload == [NSNull null]) {
            [self removeDiskKey:keyCopy];
            return;
        }
        NSTimeInterval cachedAt = cachedAtNum.doubleValue;
        NSTimeInterval age = now - cachedAt;
        if (age > ttl || age < -60.0) {
            [self removeDiskKey:keyCopy];
            return;
        }

        self.diskKeysByFile[fileName] = keyCopy;
        [fileURL setResourceValue:[NSDate date] forKey:NSURLContentAccessDateKey error:nil];

        // Восстанавливаем запись в памяти с исходным cachedAt, чтобы не продлить TTL.
        FHResponseCacheEntry *entry = [FHResponseCacheEntry new];
        entry.key = keyCopy;
        entry.object = payload;
        entry.cachedAt = cachedAt;
        promoted = entry;
    });

    if (!promoted) return nil;

    dispatch_sync(self.memQueue, ^{
        FHResponseCacheEntry *current = [self.memoryCache objectForKey:keyCopy];
        if (current) {
            NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - current.cachedAt;
            if (age <= ttl && age >= -60.0) {
                [self storeMemoryEntry:current];
                result = current.object;
            }
            return;
        }
        // Не возвращаем запись с диска в память, если за время чтения кеш изменили.
        if (self.memGeneration == genBeforeDisk) {
            [self storeMemoryEntry:promoted];
            result = promoted.object;
        }
    });
    return result;
}

- (void)setObject:(nullable id)object
           forKey:(NSString *)key
    persistToDisk:(BOOL)persistToDisk {
    if (key.length == 0) return;
    if (!object) {
        [self removeObjectForKey:key];
        return;
    }
    NSString *keyCopy = [key copy];
    id payloadSnapshot = FHDeepCopyJSONObject(object);
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    FHResponseCacheEntry *entry = [FHResponseCacheEntry new];
    entry.key = keyCopy;
    entry.object = payloadSnapshot;
    entry.cachedAt = now;
    dispatch_sync(self.memQueue, ^{
        [self storeMemoryEntry:entry];
        self.memGeneration += 1;
    });

    dispatch_async(self.diskQueue, ^{
        if (!persistToDisk) {
            [self removeDiskKey:keyCopy];
            return;
        }
        if (![payloadSnapshot isKindOfClass:[NSDictionary class]] && ![payloadSnapshot isKindOfClass:[NSArray class]]) {
            return;
        }
        NSDictionary *wrapper = @{
            @"key": keyCopy,
            @"cachedAt": @(now),
            @"payload": payloadSnapshot,
        };
        if (![NSJSONSerialization isValidJSONObject:wrapper]) return;
        NSData *data = [NSJSONSerialization dataWithJSONObject:wrapper options:0 error:nil];
        if (data.length == 0) return;

        NSString *fileName = [self fileNameForKey:keyCopy];
        NSURL *fileURL = [self.diskDir URLByAppendingPathComponent:fileName];
        if ([data writeToURL:fileURL atomically:YES]) {
            self.diskKeysByFile[fileName] = keyCopy;
            self.writesSinceTrim += 1;
            if (self.writesSinceTrim >= 20) {
                self.writesSinceTrim = 0;
                [self trimDiskCacheIfNeeded];
            }
        }
    });
}

- (void)removeObjectForKey:(NSString *)key {
    if (key.length == 0) return;
    NSString *keyCopy = [key copy];
    dispatch_sync(self.memQueue, ^{
        [self removeMemoryKey:keyCopy];
        self.memGeneration += 1;
    });
    dispatch_async(self.diskQueue, ^{
        [self removeDiskKey:keyCopy];
    });
}

- (void)removeObjectsWithPrefix:(NSString *)prefix {
    if (prefix.length == 0) return;
    NSString *prefixCopy = [prefix copy];
    dispatch_sync(self.memQueue, ^{
        NSArray<NSString *> *memKeys = [self.memoryOrder.array copy];
        for (NSString *k in memKeys) {
            if ([k hasPrefix:prefixCopy]) {
                [self removeMemoryKey:k];
            }
        }
        self.memGeneration += 1;
    });
    dispatch_async(self.diskQueue, ^{
        [self ensureDiskIndexLoaded];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *fileNames = [self.diskKeysByFile.allKeys copy];
        for (NSString *fileName in fileNames) {
            NSString *k = self.diskKeysByFile[fileName];
            if ([k hasPrefix:prefixCopy]) {
                NSURL *u = [self.diskDir URLByAppendingPathComponent:fileName];
                [fm removeItemAtURL:u error:nil];
                [self.diskKeysByFile removeObjectForKey:fileName];
            }
        }
    });
}

- (void)clearMemoryOnly {
    dispatch_sync(self.memQueue, ^{
        [self.memoryCache removeAllObjects];
        [self.memoryOrder removeAllObjects];
        self.memGeneration += 1;
    });
}

- (void)clearAll {
    dispatch_sync(self.memQueue, ^{
        [self.memoryCache removeAllObjects];
        [self.memoryOrder removeAllObjects];
        self.memGeneration += 1;
    });
    dispatch_async(self.diskQueue, ^{
        [self.diskKeysByFile removeAllObjects];
        self.writesSinceTrim = 0;
        self.diskIndexLoaded = YES;

        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:self.diskDir
                                  includingPropertiesForKeys:nil
                                                     options:NSDirectoryEnumerationSkipsHiddenFiles
                                                       error:nil];
        for (NSURL *u in files) {
            [fm removeItemAtURL:u error:nil];
        }
    });
}

@end
