//
//  FHImageCache.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHImageCache : NSObject
+ (instancetype)shared;
/// Вызывает completion на главной очереди (синхронно, если уже на ней и картинка в памяти).
- (void)imageForURL:(NSString *)url completion:(nullable void (^)(UIImage * _Nullable image))completion;
- (nullable UIImage *)cachedImageForURL:(NSString *)url;
/// Миниатюра фиксированного размера, чтобы ячейки не скакали при загрузке.
+ (UIImage *)thumbnail:(nullable UIImage *)image size:(CGSize)size;
@end

NS_ASSUME_NONNULL_END
