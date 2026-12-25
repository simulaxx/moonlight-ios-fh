//
//  FHSentryManager.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHSentryManager.h"
#include <stdatomic.h>

@import Sentry;

static NSString *const kFHSentryInfoEnabledKey = @"FHSentryEnabled";
static NSString *const kFHSentryInfoDSNKey = @"FHSentryDSN";
static NSString *const kFHErrorDomainName = @"ru.foghub.moonlight";
static NSString *const kFHFilteredPlaceholder = @"[Filtered]";

static atomic_bool sSentryStarted = false;

static BOOL FHIsValidSentryDSN(NSString * _Nullable rawDSN) {
    if (![rawDSN isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = [rawDSN stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    if (![trimmed hasPrefix:@"https://"]) return NO;

    NSString *upper = [trimmed uppercaseString];
    NSArray<NSString *> *placeholders = @[
        @"<", @">", @"$", @"{", @"}", @"YOUR_", @"PLACEHOLDER", @"EXAMPLE", @"CHANGE_ME", @"TEST_DSN"
    ];
    for (NSString *marker in placeholders) {
        if ([upper rangeOfString:marker].location != NSNotFound) {
            return NO;
        }
    }

    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url || ![[url.scheme lowercaseString] isEqualToString:@"https"]) return NO;
    if (url.host.length == 0 || url.user.length == 0 || url.path.length <= 1) return NO;
    return YES;
}

static NSString *FHSentryReleaseName(NSDictionary *info) {
    NSString *shortVer = [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]]
        ? [info[@"CFBundleShortVersionString"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    NSString *buildVer = [info[@"CFBundleVersion"] isKindOfClass:[NSString class]]
        ? [info[@"CFBundleVersion"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    NSString *commit = [info[@"FHGitCommit"] isKindOfClass:[NSString class]]
        ? [info[@"FHGitCommit"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";

    if (shortVer.length == 0) shortVer = @"0.0";
    if (buildVer.length == 0) buildVer = @"0";
    if (commit.length > 0) {
        return [NSString stringWithFormat:@"%@ (%@+%@)", shortVer, buildVer, commit];
    }
    return [NSString stringWithFormat:@"%@ (%@)", shortVer, buildVer];
}

static BOOL FHIsSensitiveKey(NSString * _Nullable key) {
    if (![key isKindOfClass:[NSString class]] || key.length == 0) return NO;
    NSString *lower = [[key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];

    static NSSet<NSString *> *exactKeys = nil;
    static NSArray<NSString *> *substrings = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        exactKeys = [NSSet setWithArray:@[
            @"authorization",
            @"proxy-authorization",
            @"cookie",
            @"cookies",
            @"set-cookie",
            @"password",
            @"passwd",
            @"pwd",
            @"token",
            @"access_token",
            @"refresh_token",
            @"two_factor_token",
            @"api_token",
            @"code",
            @"secret",
            @"pin",
            @"csrf",
            @"_csrf",
            @"x-csrf-token",
            @"url_microphone"
        ]];
        substrings = @[
            @"authorization",
            @"cookie",
            @"password",
            @"passwd",
            @"token",
            @"secret",
            @"csrf",
            @"fogmic",
            @"microphone"
        ];
    });

    if ([exactKeys containsObject:lower]) return YES;
    for (NSString *needle in substrings) {
        if ([lower rangeOfString:needle].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static NSString *FHSanitizeString(NSString *input) {
    if (![input isKindOfClass:[NSString class]] || input.length == 0) return input;

    static NSRegularExpression *bearerRegex = nil;
    static NSRegularExpression *urlUserInfoRegex = nil;
    static NSRegularExpression *querySecretRegex = nil;
    static NSRegularExpression *jsonSecretRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        bearerRegex = [NSRegularExpression regularExpressionWithPattern:@"(?i)\\bBearer\\s+[A-Za-z0-9._~+/=-]+"
                                                                options:0
                                                                  error:nil];
        urlUserInfoRegex = [NSRegularExpression regularExpressionWithPattern:@"([A-Za-z][A-Za-z0-9+.-]*://)([^/\\s@]+)@"
                                                                     options:0
                                                                       error:nil];
        querySecretRegex = [NSRegularExpression regularExpressionWithPattern:@"(?i)([?&;,\\s]|^)(password|passwd|token|access_token|refresh_token|two_factor_token|api_token|code|secret|pin|csrf|_csrf)=([^&\\s;,#]+)"
                                                                     options:0
                                                                       error:nil];
        jsonSecretRegex = [NSRegularExpression regularExpressionWithPattern:@"(?i)(\"(?:authorization|cookie|set-cookie|password|passwd|token|access_token|refresh_token|two_factor_token|api_token|code|secret|pin|csrf|_csrf|url_microphone)\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\""
                                                                    options:0
                                                                      error:nil];
    });

    NSString *result = input;
    if (bearerRegex) {
        result = [bearerRegex stringByReplacingMatchesInString:result
                                                       options:0
                                                         range:NSMakeRange(0, result.length)
                                                  withTemplate:@"Bearer [Filtered]"];
    }
    if (urlUserInfoRegex) {
        result = [urlUserInfoRegex stringByReplacingMatchesInString:result
                                                            options:0
                                                              range:NSMakeRange(0, result.length)
                                                       withTemplate:@"$1[Filtered]@"];
    }
    if (querySecretRegex) {
        result = [querySecretRegex stringByReplacingMatchesInString:result
                                                            options:0
                                                              range:NSMakeRange(0, result.length)
                                                       withTemplate:@"$1$2=[Filtered]"];
    }
    if (jsonSecretRegex) {
        result = [jsonSecretRegex stringByReplacingMatchesInString:result
                                                           options:0
                                                             range:NSMakeRange(0, result.length)
                                                      withTemplate:@"$1\"[Filtered]\""];
    }
    return result;
}

static id FHSanitizeValue(id value, NSUInteger depth) {
    if (value == nil || value == [NSNull null] || depth > 8) return value;

    if ([value isKindOfClass:[NSString class]]) {
        return FHSanitizeString((NSString *)value);
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)value;
        NSMutableDictionary *clean = [NSMutableDictionary dictionaryWithCapacity:dict.count];
        for (id key in dict) {
            NSString *keyStr = [key isKindOfClass:[NSString class]] ? (NSString *)key : [key description];
            if (FHIsSensitiveKey(keyStr)) {
                clean[keyStr] = kFHFilteredPlaceholder;
            } else {
                id sanitized = FHSanitizeValue(dict[key], depth + 1);
                if (sanitized != nil) {
                    clean[keyStr] = sanitized;
                }
            }
        }
        return clean;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)value;
        NSMutableArray *clean = [NSMutableArray arrayWithCapacity:arr.count];
        for (id item in arr) {
            id sanitized = FHSanitizeValue(item, depth + 1);
            if (sanitized != nil) {
                [clean addObject:sanitized];
            }
        }
        return clean;
    }
    return value;
}

static NSDictionary<NSString *, NSString *> * _Nullable FHSanitizeStringMap(NSDictionary<NSString *, NSString *> * _Nullable map) {
    if (![map isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary<NSString *, NSString *> *clean = [NSMutableDictionary dictionaryWithCapacity:map.count];
    for (id key in map) {
        NSString *keyStr = [key isKindOfClass:[NSString class]] ? (NSString *)key : [key description];
        if (FHIsSensitiveKey(keyStr)) {
            clean[keyStr] = kFHFilteredPlaceholder;
        } else {
            id rawVal = map[key];
            NSString *valStr = [rawVal isKindOfClass:[NSString class]] ? (NSString *)rawVal : [rawVal description];
            clean[keyStr] = FHSanitizeString(valStr ?: @"");
        }
    }
    return clean;
}

static SentryBreadcrumb *FHSanitizeBreadcrumb(SentryBreadcrumb *crumb) {
    if (!crumb) return crumb;
    if (crumb.message.length > 0) {
        crumb.message = FHSanitizeString(crumb.message);
    }
    if ([crumb.data isKindOfClass:[NSDictionary class]]) {
        id cleanData = FHSanitizeValue(crumb.data, 0);
        if ([cleanData isKindOfClass:[NSDictionary class]]) {
            crumb.data = (NSDictionary<NSString *, id> *)cleanData;
        }
    }
    return crumb;
}

static SentryEvent * _Nullable FHSanitizeEvent(SentryEvent * _Nullable event) {
    if (!event) return nil;

    event.user = nil;

    if (event.request) {
        event.request.cookies = nil;
        if (event.request.headers) {
            event.request.headers = FHSanitizeStringMap(event.request.headers);
        }
        if (event.request.queryString.length > 0) {
            event.request.queryString = FHSanitizeString(event.request.queryString);
        }
        if (event.request.url.length > 0) {
            event.request.url = FHSanitizeString(event.request.url);
        }
    }

    if ([event.extra isKindOfClass:[NSDictionary class]]) {
        id cleanExtra = FHSanitizeValue(event.extra, 0);
        if ([cleanExtra isKindOfClass:[NSDictionary class]]) {
            event.extra = (NSDictionary<NSString *, id> *)cleanExtra;
        }
    }

    if ([event.context isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *cleanCtx =
            [NSMutableDictionary dictionaryWithCapacity:event.context.count];
        for (NSString *ctxKey in event.context) {
            if (FHIsSensitiveKey(ctxKey)) continue;
            id rawSection = event.context[ctxKey];
            id cleanSection = FHSanitizeValue(rawSection, 0);
            if ([cleanSection isKindOfClass:[NSDictionary class]]) {
                cleanCtx[ctxKey] = (NSDictionary<NSString *, id> *)cleanSection;
            }
        }
        event.context = cleanCtx;
    }

    if ([event.tags isKindOfClass:[NSDictionary class]]) {
        event.tags = FHSanitizeStringMap(event.tags);
    }

    if (event.breadcrumbs.count > 0) {
        for (SentryBreadcrumb *crumb in event.breadcrumbs) {
            FHSanitizeBreadcrumb(crumb);
        }
    }

    return event;
}

static BOOL FHShouldIgnoreNonFatalError(NSError *error) {
    if (!error) return YES;

    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorCancelled:
            case NSURLErrorTimedOut:
            case NSURLErrorCannotFindHost:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorNetworkConnectionLost:
            case NSURLErrorDNSLookupFailed:
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorInternationalRoamingOff:
            case NSURLErrorCallIsActive:
            case NSURLErrorDataNotAllowed:
            case NSURLErrorCannotLoadFromNetwork:
            case NSURLErrorSecureConnectionFailed:
                return YES;
            default:
                break;
        }
    }

    if ([error.domain isEqualToString:kFHErrorDomainName]) {
        if ([error.userInfo[@"FHRequires2FA"] boolValue] || [error.userInfo[@"FHSessionRefreshed"] boolValue]) {
            return YES;
        }
        switch (error.code) {
            case NSURLErrorCancelled:
            case 400:
            case 401:
            case 403:
            case 404:
            case 422:
            case 429:
                return YES;
            default:
                break;
        }
    }

    return NO;
}

@implementation FHSentryManager

+ (void)startIfEnabled {
    BOOL isDebugBuild = NO;
#ifdef DEBUG
    isDebugBuild = YES;
#endif
    if (isDebugBuild) return;

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *info = [NSBundle mainBundle].infoDictionary;
        if (![info isKindOfClass:[NSDictionary class]]) return;

        id enabledObj = info[kFHSentryInfoEnabledKey];
        if (![enabledObj isKindOfClass:[NSNumber class]] || ![(NSNumber *)enabledObj boolValue]) {
            return;
        }

        id rawDSN = info[kFHSentryInfoDSNKey];
        if (![rawDSN isKindOfClass:[NSString class]]) return;
        NSString *dsn = [(NSString *)rawDSN stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!FHIsValidSentryDSN(dsn)) {
            return;
        }

        NSString *releaseName = FHSentryReleaseName(info);
        [SentrySDK startWithConfigureOptions:^(SentryOptions *options) {
            options.dsn = dsn;
            options.environment = @"production";
            options.releaseName = releaseName;
            options.enableAutoSessionTracking = YES;
            options.enableCrashHandler = YES;
            options.sendDefaultPii = NO;
            options.beforeBreadcrumb = ^SentryBreadcrumb * _Nullable(SentryBreadcrumb * _Nonnull breadcrumb) {
                return FHSanitizeBreadcrumb(breadcrumb);
            };
            options.beforeSend = ^SentryEvent * _Nullable(SentryEvent * _Nonnull event) {
                return FHSanitizeEvent(event);
            };
        }];
        atomic_store(&sSentryStarted, true);
    });
}

+ (BOOL)isEnabled {
    return atomic_load(&sSentryStarted) ? YES : NO;
}

+ (void)captureNonFatalError:(nullable NSError *)error
                     context:(nullable NSDictionary<NSString *, id> *)context {
    if (!atomic_load(&sSentryStarted) || !error) return;
    if (FHShouldIgnoreNonFatalError(error)) return;

    NSDictionary<NSString *, id> *cleanContext = nil;
    if ([context isKindOfClass:[NSDictionary class]] && context.count > 0) {
        id sanitized = FHSanitizeValue(context, 0);
        if ([sanitized isKindOfClass:[NSDictionary class]]) {
            cleanContext = (NSDictionary<NSString *, id> *)sanitized;
        }
    }

    [SentrySDK captureError:error withScopeBlock:^(SentryScope *scope) {
        if (cleanContext.count > 0) {
            [scope setContextValue:cleanContext forKey:@"foghub"];
        }
    }];
}

@end
