//
//  FHDiagLog.h
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHDiagLog : NSObject
+ (instancetype)shared;
- (instancetype)initWithPath:(NSString *)path capacity:(NSUInteger)capacity;
@property (nonatomic, readonly) NSArray<NSDictionary<NSString *, NSString *> *> *entries;
- (void)add:(NSString *)category text:(NSString *)text;   // Потокобезопасно, текст маскируется до сохранения.
- (void)clear;
- (void)flush;                                             // Сбрасывает на диск сразу, минуя задержку записи.
- (NSString *)exportText;
@property (nonatomic, copy) NSString *header;

+ (NSString *)mask:(NSString *)text;
+ (NSString *)maskFormBody:(NSString *)body;
+ (NSString *)maskJSONBody:(NSString *)body;
+ (NSString *)maskCookieHeader:(NSString *)setCookie;
+ (NSString *)htmlExtract:(NSString *)html;
+ (NSString *)bodyExcerpt:(NSString *)body limit:(NSUInteger)limit;
/// Заменяет зарегистрированную строку в журнале на "<N симв.>".
+ (void)addSecret:(NSString *)secret;
@end

NS_ASSUME_NONNULL_END
