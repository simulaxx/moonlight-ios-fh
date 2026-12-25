//
//  FHSchema.m
//  Moonlight (форк FogHub)
//
//  Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHSchema.h"
#include <limits.h>

static BOOL FHIsDictionary(id _Nullable value) {
    return [value isKindOfClass:[NSDictionary class]];
}

static BOOL FHIsBoolean(id _Nullable value) {
    return [value isKindOfClass:[NSNumber class]]
        && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL FHIsTrueBoolean(id _Nullable value) {
    return FHIsBoolean(value) && [(NSNumber *)value boolValue];
}

static BOOL FHIsIntegerNumber(id _Nullable value) {
    if (![value isKindOfClass:[NSNumber class]]) return NO;
    CFTypeID type = CFGetTypeID((__bridge CFTypeRef)value);
    if (type == CFBooleanGetTypeID()) return NO;
    return !CFNumberIsFloatType((__bridge CFNumberRef)value);
}

static BOOL FHHasInteger(NSDictionary * _Nullable object, NSString *key, long long minValue, long long maxValue) {
    if (!FHIsDictionary(object)) return NO;
    id value = object[key];
    if (!FHIsIntegerNumber(value)) return NO;
    long long number = [value longLongValue];
    return number >= minValue && number <= maxValue;
}

static BOOL FHHasId(NSDictionary * _Nullable object, NSString *key) {
    return FHHasInteger(object, key, 1, INT_MAX);
}

static BOOL FHIsNullish(id _Nullable value) {
    return value == nil || value == [NSNull null];
}

static BOOL FHValidToken(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return NO;
    NSString *token = (NSString *)value;
    if (token.length == 0) return NO;
    for (NSUInteger i = 0; i < token.length; i++) {
        unichar c = [token characterAtIndex:i];
        if (c < '!' || c > '~') return NO;
    }
    return YES;
}

static BOOL FHOptionalBoolean(NSDictionary *object, NSString *key) {
    if (!FHIsDictionary(object)) return NO;
    id value = object[key];
    if (value == nil) return YES;
    return FHIsBoolean(value);
}

static BOOL FHNullableString(NSDictionary *object, NSString *key) {
    if (!FHIsDictionary(object)) return NO;
    id value = object[key];
    return FHIsNullish(value) || [value isKindOfClass:[NSString class]];
}

static BOOL FHValidTokenType(NSDictionary *json) {
    id value = json[@"token_type"];
    NSString *type = nil;
    if (FHIsNullish(value)) {
        type = @"Bearer";
    } else if ([value isKindOfClass:[NSString class]]) {
        type = (NSString *)value;
    } else if ([value isKindOfClass:[NSNumber class]]) {
        type = [(NSNumber *)value stringValue];
    } else {
        return NO;
    }
    return [type caseInsensitiveCompare:@"Bearer"] == NSOrderedSame;
}

static BOOL FHValidSession(id _Nullable value) {
    if (!FHIsDictionary(value)) return NO;
    NSDictionary *session = (NSDictionary *)value;
    return FHHasInteger(session, @"id", 1, LLONG_MAX)
        && FHHasId(session, @"pc_id")
        && FHHasInteger(session, @"status", 0, INT_MAX)
        && (FHIsNullish(session[@"game_id"]) || FHHasId(session, @"game_id"));
}

static BOOL FHValidBooking(id _Nullable value) {
    if (!FHIsDictionary(value)) return NO;
    NSDictionary *booking = (NSDictionary *)value;
    return FHHasInteger(booking, @"id", 1, LLONG_MAX)
        && FHHasId(booking, @"pc_id");
}

static BOOL FHValidPay(NSDictionary *json) {
    if (!FHNullableString(json, @"payment_url") || !FHNullableString(json, @"confirmation_url")) return NO;
    NSString *payURL = [json[@"payment_url"] isKindOfClass:[NSString class]] ? json[@"payment_url"] : nil;
    NSString *confURL = [json[@"confirmation_url"] isKindOfClass:[NSString class]] ? json[@"confirmation_url"] : nil;
    return payURL.length > 0 || confURL.length > 0;
}

static BOOL FHValidItems(FHEndpoint endpoint, id _Nullable value) {
    if (![value isKindOfClass:[NSArray class]]) return NO;
    for (id item in (NSArray *)value) {
        if (!FHIsDictionary(item)) return NO;
        if (endpoint == FHEndpointSessions) {
            if (!FHValidSession(item)) return NO;
        } else if (endpoint == FHEndpointPcBookings) {
            if (!FHValidBooking(item)) return NO;
        } else if (endpoint == FHEndpointOperations) {
            if (!FHHasInteger(item, @"id", 1, LLONG_MAX)) return NO;
        } else if (!FHHasId(item, @"id")) {
            return NO;
        }
    }
    return YES;
}

static BOOL FHValidNotificationFlags(id _Nullable value) {
    if (!FHIsDictionary(value)) return NO;
    NSDictionary *flags = (NSDictionary *)value;
    NSArray<NSString *> *keys = @[
        @"notify_favorite_pc",
        @"notify_favorite_game",
        @"notify_save",
        @"notify_cloud_save",
        @"notify_session",
        @"notify_pc_offline",
    ];
    for (NSString *key in keys) {
        if (!FHIsBoolean(flags[key])) return NO;
    }
    return YES;
}

static BOOL FHValidReview(id _Nullable value, BOOL isGet) {
    if (!FHIsDictionary(value)) return NO;
    NSDictionary *review = (NSDictionary *)value;
    if (!FHIsNullish(review[@"session_id"]) && !FHHasInteger(review, @"session_id", 1, LLONG_MAX)) return NO;
    if (!FHIsNullish(review[@"pc_id"]) && !FHHasId(review, @"pc_id")) return NO;
    id rating = review[@"rating"];
    if (FHIsNullish(rating)) return isGet;
    return FHHasInteger(review, @"rating", isGet ? 0 : 1, 5);
}

static BOOL FHValidUserMessages(id _Nullable value) {
    if (![value isKindOfClass:[NSArray class]]) return NO;
    for (id item in (NSArray *)value) {
        if (!FHIsDictionary(item)) return NO;
        NSDictionary *msg = (NSDictionary *)item;
        if (![msg[@"type"] isKindOfClass:[NSString class]]) return NO;
        if (![msg[@"message"] isKindOfClass:[NSString class]]) return NO;
    }
    return YES;
}

static BOOL FHValidPlayInfo(NSDictionary *json) {
    if (!FHHasId(json[@"pc"], @"id")) return NO;
    if (!FHIsNullish(json[@"game_id"]) && !FHHasInteger(json, @"game_id", 0, INT_MAX)) return NO;
    if (!FHIsBoolean(json[@"resume"])) return NO;
    if (!FHIsBoolean(json[@"requires_pin"])) return NO;
    if (![(NSNumber *)json[@"resume"] boolValue] && ![(NSNumber *)json[@"requires_pin"] boolValue]) return NO;
    if (!FHHasInteger(json, @"price", 0, LLONG_MAX)) return NO;
    // Клиент допускает отсутствие balance, поэтому поле необязательно.
    if (!FHIsNullish(json[@"balance"]) && !FHHasInteger(json, @"balance", LLONG_MIN, LLONG_MAX)) return NO;
    if (!FHHasInteger(json, @"bonus_minutes", 0, INT_MAX)) return NO;
    if (!FHOptionalBoolean(json, @"use_bonus")) return NO;
    if (!FHOptionalBoolean(json, @"allow_insecure")) return NO;
    if (!FHOptionalBoolean(json, @"insecure")) return NO;
    id url = json[@"url_moonlight"];
    return FHIsNullish(url) || [url isKindOfClass:[NSString class]];
}

static BOOL FHValidPlay(NSDictionary *json, BOOL isSuccessEndpoint) {
    NSDictionary *session = json[@"session"];
    NSDictionary *pc = json[@"pc"];
    if (!FHHasId(pc, @"id")) return NO;
    if (!FHHasInteger(session, @"id", 1, LLONG_MAX)) return NO;
    if (!FHHasId(session, @"pc_id")) return NO;
    if ([session[@"pc_id"] integerValue] != [pc[@"id"] integerValue]) return NO;
    if (isSuccessEndpoint && session[@"status"] != nil && !FHHasInteger(session, @"status", 1, 1)) return NO;
    if (!FHIsNullish(session[@"game_id"]) && !FHHasId(session, @"game_id")) return NO;
    if (!FHNullableString(json, @"url_microphone")) return NO;
    return FHOptionalBoolean(json, @"with_resume");
}

static NSString *FHEndpointName(FHEndpoint endpoint) {
    switch (endpoint) {
        case FHEndpointNone: return @"none";
        case FHEndpointLogin: return @"user/login";
        case FHEndpointLogin2FA: return @"user/login-2fa";
        case FHEndpointRegister: return @"user/register";
        case FHEndpointRestore: return @"user/restore";
        case FHEndpointChangePassword: return @"user/change-password";
        case FHEndpointMe: return @"user/me";
        case FHEndpointUpdate: return @"user/update";
        case FHEndpointNotifications: return @"user/notifications";
        case FHEndpointUpdateNotifications: return @"user/notifications";
        case FHEndpointRegenerateApiToken: return @"user/regenerate-api-token";
        case FHEndpointUserMessages: return @"user/messages";
        case FHEndpointGames: return @"game";
        case FHEndpointGameSearch: return @"game/search";
        case FHEndpointGame: return @"game/view";
        case FHEndpointSetGameFavorite: return @"game/favorite";
        case FHEndpointPcs: return @"pc";
        case FHEndpointPc: return @"pc/view";
        case FHEndpointFavoritePcs: return @"pc?mode=4";
        case FHEndpointSetPcFavorite: return @"pc/favorite";
        case FHEndpointPlayInfo: return @"pc/play";
        case FHEndpointPlay: return @"pc/play";
        case FHEndpointPlaySuccess: return @"pc/play-success";
        case FHEndpointSessions: return @"session";
        case FHEndpointSession: return @"session/view";
        case FHEndpointCloseSession: return @"session/close";
        case FHEndpointSessionReview: return @"session/review";
        case FHEndpointSaveSessionReview: return @"session/review";
        case FHEndpointPcBookings: return @"pc/bookings";
        case FHEndpointPcBook: return @"pc/book";
        case FHEndpointPcBookDelete: return @"pc/book";
        case FHEndpointPlans: return @"user/plans";
        case FHEndpointOperations: return @"user/operations";
        case FHEndpointPay: return @"user/pay";
    }
    return @"unknown";
}

@implementation FHSchema

+ (NSString *)nameForEndpoint:(FHEndpoint)endpoint {
    return FHEndpointName(endpoint);
}

+ (BOOL)endpoint:(FHEndpoint)endpoint acceptsJSON:(NSDictionary *)json {
    if (!FHIsDictionary(json)) return NO;

    id result = json[@"result"];

    if (endpoint == FHEndpointGames || endpoint == FHEndpointPcs || endpoint == FHEndpointFavoritePcs
        || endpoint == FHEndpointGameSearch || endpoint == FHEndpointSessions
        || endpoint == FHEndpointPcBookings || endpoint == FHEndpointPlans || endpoint == FHEndpointOperations) {
        if (result != nil && !([result isKindOfClass:[NSString class]] && [(NSString *)result isEqualToString:@"success"])) {
            return NO;
        }
        if (!FHValidItems(endpoint, json[@"items"])) return NO;
        if (endpoint == FHEndpointGameSearch) {
            id pagination = json[@"pagination"];
            return FHIsDictionary(pagination) && FHIsBoolean(((NSDictionary *)pagination)[@"more"]);
        }
        // Пагинацию можно брать из заголовков X-Pagination-*, поэтому _meta необязателен, но при наличии проверяется.
        id meta = json[@"_meta"];
        if (FHIsNullish(meta)) return YES;
        return FHHasInteger(meta, @"currentPage", 1, INT_MAX)
            && FHHasInteger(meta, @"pageCount", 0, INT_MAX);
    }

    if ([result isKindOfClass:[NSString class]] && [(NSString *)result isEqualToString:@"2fa_required"]) {
        return endpoint == FHEndpointLogin
            && FHIsTrueBoolean(json[@"requires_2fa"])
            && FHValidToken(json[@"two_factor_token"]);
    }

    if (!([result isKindOfClass:[NSString class]] && [(NSString *)result isEqualToString:@"success"])) {
        return NO;
    }

    switch (endpoint) {
        case FHEndpointLogin:
        case FHEndpointLogin2FA:
        case FHEndpointRegister:
            return FHValidToken(json[@"token"])
                && FHIsDictionary(json[@"user"])
                && FHValidTokenType(json);
        case FHEndpointRegenerateApiToken: {
            if (!FHValidToken(json[@"token"])) return NO;
            if (!FHIsNullish(json[@"user"]) && !FHIsDictionary(json[@"user"])) return NO;
            return FHIsNullish(json[@"token_type"]) || FHValidTokenType(json);
        }
        case FHEndpointMe:
        case FHEndpointUpdate:
            return FHIsDictionary(json[@"user"]);
        case FHEndpointNotifications:
        case FHEndpointUpdateNotifications:
            return FHValidNotificationFlags(json[@"notifications"]);
        case FHEndpointRestore:
        case FHEndpointChangePassword:
            return YES;
        case FHEndpointUserMessages:
            return FHValidUserMessages(json[@"messages"]);
        case FHEndpointGame:
            return FHHasId(json[@"game"], @"id");
        case FHEndpointSetGameFavorite:
            return FHIsBoolean(json[@"is_favorite"])
                && FHOptionalBoolean(json, @"is_want")
                && FHNullableString(json, @"comment");
        case FHEndpointPc:
            return FHHasId(json[@"pc"], @"id");
        case FHEndpointSetPcFavorite:
            return FHIsBoolean(json[@"is_favorite"])
                && FHNullableString(json, @"comment");
        case FHEndpointSession:
        case FHEndpointCloseSession:
            return FHValidSession(json[@"session"]);
        case FHEndpointSessionReview:
            return FHValidReview(json[@"review"], YES);
        case FHEndpointSaveSessionReview:
            return FHValidReview(json[@"review"], NO);
        case FHEndpointPlayInfo:
            return FHValidPlayInfo(json);
        case FHEndpointPlay:
            return FHValidPlay(json, NO);
        case FHEndpointPlaySuccess:
            return FHValidPlay(json, YES);
        case FHEndpointPcBook:
            return FHValidBooking(json[@"booking"]);
        case FHEndpointPcBookDelete:
            return FHNullableString(json, @"message");
        case FHEndpointPay:
            return FHValidPay(json);
        case FHEndpointNone:
        case FHEndpointGames:
        case FHEndpointGameSearch:
        case FHEndpointPcs:
        case FHEndpointFavoritePcs:
        case FHEndpointSessions:
        case FHEndpointPcBookings:
        case FHEndpointPlans:
        case FHEndpointOperations:
            return NO;
    }
    return NO;
}

@end
