//
//  FHPing.m
//  Moonlight (форк FogHub)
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
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

@implementation FHPing

+ (BOOL)splitHostPort:(NSString *)hostPort host:(NSString **)host port:(uint16_t *)port defaultPort:(uint16_t)def {
    NSString *s = [hostPort stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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
        if (close.location + 2 < s.length && [s characterAtIndex:close.location + 1] == ':') {
            p = [[s substringFromIndex:close.location + 2] integerValue];
        }
    } else {
        NSArray *parts = [s componentsSeparatedByString:@":"];
        if (parts.count == 2) { h = parts[0]; p = [parts[1] integerValue]; }
    }
    if (h.length == 0 || p <= 0 || p > 65535) return NO;
    if (host) *host = h;
    if (port) *port = (uint16_t)p;
    return YES;
}

+ (NSInteger)syncPing:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout {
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
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
        double t0 = nowMs();
        int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
        if (rc == 0) {
            result = (NSInteger)(nowMs() - t0 + 0.5);
        } else if (errno == EINPROGRESS) {
            struct pollfd pfd = { .fd = fd, .events = POLLOUT };
            if (poll(&pfd, 1, (int)(timeout * 1000)) == 1) {
                int err = 0; socklen_t len = sizeof(err);
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len);
                double dt = nowMs() - t0;
                // ECONNREFUSED тоже подтверждает сетевой путь, но засчитываем только успешное подключение
                if (err == 0) result = (NSInteger)(dt + 0.5);
            }
        }
        close(fd);
    }
    freeaddrinfo(res);
    return result;
}

+ (void)tcpPingHost:(NSString *)host port:(uint16_t)port timeout:(NSTimeInterval)timeout completion:(void (^)(NSInteger))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Делаем две попытки и берём лучший результат: первый замер может включать прогрев ARP/маршрута.
        NSInteger a = [self syncPing:host port:port timeout:timeout];
        NSInteger b = [self syncPing:host port:port timeout:timeout];
        NSInteger best = (a < 0) ? b : (b < 0 ? a : MIN(a, b));
        dispatch_async(dispatch_get_main_queue(), ^{ completion(best); });
    });
}

@end
