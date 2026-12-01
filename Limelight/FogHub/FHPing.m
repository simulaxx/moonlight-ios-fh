//
//  FHPing.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHPing.h"
#include <sys/socket.h>
#include <netdb.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <errno.h>
#include <mach/mach_time.h>

static double nowMs(void) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&tb);
    });
    if (tb.denom == 0) return 0;
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

static BOOL FHParseStrictPort(NSString *s, NSInteger *outPort) {
    if (s.length == 0 || s.length > 5) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    if ([s rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return NO;
    NSInteger v = [s integerValue];
    if (v <= 0 || v > 65535) return NO;
    if (outPort) *outPort = v;
    return YES;
}

@implementation FHPing

+ (BOOL)splitHostPort:(NSString *)hostPort host:(NSString **)host port:(uint16_t *)port defaultPort:(uint16_t)def {
    NSString *s = [hostPort stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    NSRange scheme = [s rangeOfString:@"://"];
    if (scheme.location != NSNotFound) s = [s substringFromIndex:NSMaxRange(scheme)];
    NSRange slash = [s rangeOfString:@"/"];
    if (slash.location != NSNotFound) s = [s substringToIndex:slash.location];
    if (s.length == 0) return NO;
    NSString *h = s; NSInteger p = def;
    if ([s hasPrefix:@"["]) {
        NSRange close = [s rangeOfString:@"]"];
        if (close.location == NSNotFound) return NO;
        h = [s substringWithRange:NSMakeRange(1, close.location - 1)];
        NSUInteger after = NSMaxRange(close);
        if (after < s.length) {
            if ([s characterAtIndex:after] != ':') return NO;
            if (!FHParseStrictPort([s substringFromIndex:after + 1], &p)) return NO;
        }
    } else {
        NSArray *parts = [s componentsSeparatedByString:@":"];
        if (parts.count == 2) {
            h = parts[0];
            if (!FHParseStrictPort(parts[1], &p)) return NO;
        } else if (parts.count > 2) {
            return NO;
        }
    }
    if (h.length == 0 || p <= 0 || p > 65535) return NO;
    if (host) *host = h;
    if (port) *port = (uint16_t)p;
    return YES;
}

+ (NSInteger)syncPing:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout {
    if (host.length == 0 || port == 0 || timeout <= 0) return -1;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_family = AF_UNSPEC;
    char portStr[8]; snprintf(portStr, sizeof(portStr), "%u", port);
    if (getaddrinfo(host.UTF8String, portStr, &hints, &res) != 0 || !res) return -1;
    NSInteger result = -1;
    for (struct addrinfo *ai = res; ai && result < 0; ai = ai->ai_next) {
        int fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) continue;
        int on = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) {
            close(fd);
            continue;
        }
        double t0 = nowMs();
        int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
        if (rc == 0) {
            result = (NSInteger)(nowMs() - t0 + 0.5);
        } else if (errno == EINPROGRESS) {
            double deadlineMs = t0 + timeout * 1000.0;
            int prc = 0;
            do {
                double remMs = deadlineMs - nowMs();
                if (remMs <= 0) { prc = 0; break; }
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                prc = poll(&pfd, 1, (int)remMs);
            } while (prc < 0 && errno == EINTR);
            if (prc == 1) {
                int err = 0; socklen_t len = sizeof(err);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0) {
                    double dt = nowMs() - t0;
                    // ECONNREFUSED тоже подтверждает сетевой путь, но засчитываем только успешное подключение
                    result = (NSInteger)(dt + 0.5);
                }
            }
        }
        close(fd);
    }
    freeaddrinfo(res);
    return result;
}

+ (void)tcpPingHost:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout completion:(void (^)(NSInteger))completion {
    if (host.length == 0 || port == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(-1); });
        }
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger a = [self syncPing:host port:port timeout:timeout];
        NSInteger best = a;
        if (a >= 0) {
            // Делаем вторую попытку для более точного RTT только после успешного отклика.
            NSInteger b = [self syncPing:host port:port timeout:timeout];
            if (b >= 0) best = MIN(a, b);
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(best); });
        }
    });
}

@end
