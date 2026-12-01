//
//  FHImageCache.h
//  Moonlight (форк FogHub)
//
//  Кэш обложек игр (картинки из API FogHub): в памяти и на диске в Library/Caches/FogHubLogos.
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHImageCache : NSObject
+ (instancetype)shared;
/// Вызывает completion на главной очереди (если уже на главной очереди и картинка в памяти, сразу); при ошибке передаёт nil.
- (void)imageForURL:(NSString *)url completion:(nullable void (^)(UIImage * _Nullable image))completion;
- (nullable UIImage *)cachedImageForURL:(NSString *)url;
/// Миниатюра фиксированного размера для ячеек таблицы, чтобы строки не скакали при загрузке.
+ (UIImage *)thumbnail:(nullable UIImage *)image size:(CGSize)size;
@end

NS_ASSUME_NONNULL_END
