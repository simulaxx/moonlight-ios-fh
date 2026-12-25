// FHImageCache.h — GPLv3

#import <UIKit/UIKit.h>

@class FHGame;

NS_ASSUME_NONNULL_BEGIN

@interface FHImageCache : NSObject
+ (instancetype)shared;
- (void)imageForURL:(NSString *)url completion:(nullable void (^)(UIImage * _Nullable image))completion;
- (nullable UIImage *)cachedImageForURL:(NSString *)url;
- (void)clearMemory;
- (void)diskCacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion;
- (void)clearDiskAndMemoryWithCompletion:(nullable void (^)(void))completion;
+ (UIImage *)thumbnail:(nullable UIImage *)image size:(CGSize)size;
@end

@interface FHSteamGameMedia : NSObject
@property (nonatomic, copy, nullable) NSString *steamAppId;
@property (nonatomic, copy, nullable) NSString *coverURL;
@property (nonatomic, copy, nullable) NSString *heroURL;
@property (nonatomic, copy, nullable) NSString *logoURL;
@property (nonatomic) BOOL logoUnavailable;
@end

@interface FHSteamGameRequirements : NSObject
@property (nonatomic, copy, nullable) NSString *steamAppId;
@property (nonatomic) NSInteger minRamGb;
@property (nonatomic) NSInteger recRamGb;
@property (nonatomic) NSInteger minGpuScore;
@property (nonatomic) NSInteger recGpuScore;
@property (nonatomic) NSInteger minVramGb;
@property (nonatomic) NSInteger recVramGb;
@property (nonatomic, copy, nullable) NSString *minGpuLabel;
@property (nonatomic, copy, nullable) NSString *recGpuLabel;
@property (nonatomic, readonly) BOOL hasUsableMinimum;
@property (nonatomic, readonly) BOOL hasUsableRecommended;
- (nullable NSString *)recommendedSummary;
- (nullable NSString *)minimumSummary;
@end

@interface FHSteamMediaResolver : NSObject
+ (instancetype)shared;
- (void)clearMemory;
- (nullable NSString *)steamAppIdForGame:(FHGame *)game;
- (FHSteamGameMedia *)cachedMediaForGame:(FHGame *)game;
- (void)resolveMediaForGames:(NSArray<FHGame *> *)games completion:(nullable void (^)(void))completion;
- (void)cachedCardArtworkForGame:(FHGame *)game
                      background:(UIImage * _Nullable * _Nullable)outBackground
                            logo:(UIImage * _Nullable * _Nullable)outLogo;
- (void)loadCardArtworkForGame:(FHGame *)game
                    completion:(void (^)(UIImage * _Nullable background, UIImage * _Nullable logo))completion;
- (void)loadCoverForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable image, NSString * _Nullable usedURL))completion;
- (void)loadHeroForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable image, NSString * _Nullable usedURL))completion;
- (void)loadLogoForGame:(FHGame *)game completion:(void (^)(UIImage * _Nullable logo))completion;
- (nullable FHSteamGameRequirements *)cachedRequirementsForGame:(FHGame *)game;
- (void)loadRequirementsForGame:(FHGame *)game
                     completion:(nullable void (^)(FHSteamGameRequirements * _Nullable requirements))completion;
@end

typedef NS_ENUM(NSInteger, FHSkeletonStyle) {
    FHSkeletonStylePcRow = 0,
    FHSkeletonStylePcGrid,
    FHSkeletonStyleGameRow,
    FHSkeletonStyleGameGrid,
    FHSkeletonStyleSessionRow,
    FHSkeletonStyleDetailRow,
};

@interface FHSkeletonBlockView : UIView
- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius;
- (void)startShimmerIfNeeded;
@end

@interface FHSkeletonTableCell : UITableViewCell
+ (instancetype)dequeueInTableView:(UITableView *)tableView style:(FHSkeletonStyle)style;
- (void)restartShimmer;
@end

@interface UIView (FHMotion)
- (void)fh_animateSpringPress:(BOOL)pressed;
@end

@interface UIImageView (FHMotion)
- (void)fh_setImage:(nullable UIImage *)image animated:(BOOL)animated;
@end

@interface UITableView (FHMotion)
- (void)fh_animateStaggeredReveal;
@end

NS_ASSUME_NONNULL_END
