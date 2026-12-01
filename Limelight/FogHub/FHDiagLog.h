//
//  FHDiagLog.h
//  Moonlight (форк FogHub)
//
//  Журнал диагностики: кольцевой буфер с HTTP-запросами, шагами брони и сопряжения.
//  Перед записью скрываются пароли, логин, API-токен (Authorization, token, two_factor_token, code),
//  значения cookie, _csrf / csrf-token / X-CSRF-Token, _identity, почта, имя в шапке сайта
//  и зарегистрированные секреты (от PIN остаётся только длина).
//  Зависит только от Foundation.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FHDiagLog : NSObject
/// Общий журнал приложения в Library/Application Support/FogHubDiag.json (до 600 записей).
+ (instancetype)shared;
- (instancetype)initWithPath:(NSString *)path capacity:(NSUInteger)capacity;
/// Запись вида @{@"t": время ISO, @"cat": категория, @"text": маскированный текст}. От старых к новым.
@property (nonatomic, readonly) NSArray<NSDictionary<NSString *, NSString *> *> *entries;
- (void)add:(NSString *)category text:(NSString *)text;   // Потокобезопасно; сразу маскирует текст
- (void)clear;
- (void)flush;                                             // Сразу сбрасывает на диск (обычно запись откладывается на 0,5 с)
/// Выгружает шапку (версия приложения, коммит, iOS) и все записи одним текстом.
- (NSString *)exportText;
/// Необязательная шапка с версией сборки и моделью устройства.
@property (nonatomic, copy) NSString *header;

+ (NSString *)mask:(NSString *)text;
/// Переводит тело application/x-www-form-urlencoded в "k=v&k=v", скрывая секреты (PIN -> "<4 симв.>").
+ (NSString *)maskFormBody:(NSString *)body;
/// Маскирует поля JSON-запроса/ответа (token, two_factor_token, password, code, pin, login, username, email, Authorization).
+ (NSString *)maskJSONBody:(NSString *)body;
/// Из заголовка Set-Cookie оставляет только имена cookie, например "PHPSESSID, _csrf".
+ (NSString *)maskCookieHeader:(NSString *)setCookie;
/// Краткая выжимка HTML: title, h1, сообщения сайта и action форм.
+ (NSString *)htmlExtract:(NSString *)html;
/// Маскированный фрагмент тела ответа (из <main>, если есть) без тегов, не длиннее limit символов.
+ (NSString *)bodyExcerpt:(NSString *)body limit:(NSUInteger)limit;
/// Добавляет строку в список секретов (например, PIN или токен); в журнале она заменяется на "<N симв.>".
+ (void)addSecret:(NSString *)secret;
@end

NS_ASSUME_NONNULL_END
