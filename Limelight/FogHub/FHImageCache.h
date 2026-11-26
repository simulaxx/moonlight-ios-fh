//
//  FHImageCache.h
//  Moonlight (форк FogHub)
//
//  Кэш обложек игр (картинки Steam со страниц foghub.ru): в памяти и на диске в Library/Caches/FogHubLogos.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHImageCache : NSObject
+ (instancetype)shared;
/// Вызывает completion на главной очереди (сразу, если картинка уже в памяти); при ошибке передаёт nil.
- (void)imageForURL:(NSString *)url completion:(void (^)(UIImage * _Nullable image))completion;
- (nullable UIImage *)cachedImageForURL:(NSString *)url;
/// Миниатюра фиксированного размера для ячеек таблицы, чтобы строки не скакали при загрузке.
+ (UIImage *)thumbnail:(nullable UIImage *)image size:(CGSize)size;
@end

NS_ASSUME_NONNULL_END
