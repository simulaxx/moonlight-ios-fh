//
//  FHResponseCache.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHResponseCache : NSObject

+ (instancetype)shared;

- (nullable id)objectForKey:(NSString *)key
                         ttl:(NSTimeInterval)ttl
               persistToDisk:(BOOL)persistToDisk;
- (void)setObject:(nullable id)object
           forKey:(NSString *)key
    persistToDisk:(BOOL)persistToDisk;
- (void)removeObjectForKey:(NSString *)key;
- (void)removeObjectsWithPrefix:(NSString *)prefix;
- (void)clearMemoryOnly;
- (void)clearAll;

@end

NS_ASSUME_NONNULL_END
