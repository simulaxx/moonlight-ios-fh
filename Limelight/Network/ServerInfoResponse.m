//
//  ServerInfoResponse.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/1/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "ServerInfoResponse.h"
#include <Limelight.h>
#include <stdlib.h>
#import <libxml2/libxml/xmlreader.h>
#if !TARGET_OS_TV
#import "FHDiagLog.h"
#endif

static BOOL IsFourPartNumericVersion(NSString *s) {
    if (s.length == 0) {
        return NO;
    }
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@"."];
    if (parts.count != 4) {
        return NO;
    }
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    for (NSString *part in parts) {
        if (part.length == 0 || part.length > 3 || [part rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
            return NO;
        }
    }
    return YES;
}

static NSString *FormatVersionForSummary(NSString *raw) {
    NSString *trimmed = [raw trim];
    if (trimmed.length == 0) {
        return @"?";
    }
    // Префикс 'v' защищает 4-октетные версии (напр. GfeVersion 3.23.0.74) от IP-маски в FHDiagLog.
    if (IsFourPartNumericVersion(trimmed)) {
        return [@"v" stringByAppendingString:trimmed];
    }
    return trimmed;
}

static NSString *DescribeCodecModeSupport(NSString *raw) {
    NSString *trimmed = [raw trim];
    if (trimmed.length == 0) {
        return @"?";
    }
    uint32_t scm = (uint32_t)strtoul(trimmed.UTF8String, NULL, 0);
    NSMutableArray<NSString *> *codecs = [NSMutableArray array];
    if (scm & SCM_H264) [codecs addObject:@"H264"];
    if (scm & SCM_H264_HIGH8_444) [codecs addObject:@"H264_444"];
    if (scm & SCM_HEVC) [codecs addObject:@"HEVC"];
    if (scm & SCM_HEVC_MAIN10) [codecs addObject:@"HEVC10"];
    if (scm & SCM_HEVC_REXT8_444) [codecs addObject:@"HEVC_444"];
    if (scm & SCM_HEVC_REXT10_444) [codecs addObject:@"HEVC10_444"];
    if (scm & SCM_AV1_MAIN8) [codecs addObject:@"AV1"];
    if (scm & SCM_AV1_MAIN10) [codecs addObject:@"AV1_10"];
    if (scm & SCM_AV1_HIGH8_444) [codecs addObject:@"AV1_444"];
    if (scm & SCM_AV1_HIGH10_444) [codecs addObject:@"AV1_10_444"];
    NSString *codecList = codecs.count > 0 ? [codecs componentsJoinedByString:@","] : @"none";
    return [NSString stringWithFormat:@"0x%x(%u)[%@]", scm, scm, codecList];
}

@implementation ServerInfoResponse
@synthesize data, statusCode, statusMessage;

- (void) populateWithData:(NSData *)xml {
    self.data = xml;
    [super parseData];
}

- (void) populateHost:(TemporaryHost*)host {
    host.name = [[self getStringTag:TAG_HOSTNAME] trim];
    host.uuid = [[self getStringTag:TAG_UNIQUE_ID] trim];
    host.mac = [[self getStringTag:TAG_MAC_ADDRESS] trim];
    host.currentGame = [[self getStringTag:TAG_CURRENT_GAME] trim];
    
    NSInteger httpsPort;
    if ([self getIntTag:TAG_HTTPS_PORT value:&httpsPort]) {
        host.httpsPort = (unsigned short)httpsPort;
    }
    else {
        // Use the default if it's not specified
        host.httpsPort = 47984;
    }
    
    // We might get an IPv4 loopback address if we're using GS IPv6 Forwarder
    NSString *lanAddr = [[self getStringTag:TAG_LOCAL_IP] trim];
    if (![lanAddr hasPrefix:@"127."]) {
        unsigned short localPort;
        
        // If we reached this host through this port, store our port there
        if (host.activeAddress && [lanAddr isEqualToString:[Utils addressPortStringToAddress:host.activeAddress]]) {
            localPort = [Utils addressPortStringToPort:host.activeAddress];
        }
        else if (host.localAddress) {
            // If there's an existing local address, use the port from that
            localPort = [Utils addressPortStringToPort:host.localAddress];
        }
        else {
            // If all else fails, use 47989
            localPort = 47989;
        }
        
        host.localAddress = [Utils addressAndPortToAddressPortString:lanAddr port:localPort];
    }
    
    // This is a Sunshine extension for WAN port remapping
    NSInteger externalHttpPort;
    if (![self getIntTag:TAG_EXTERNAL_PORT value:&externalHttpPort]) {
        // Use our active port if it's not specified
        if (host.activeAddress) {
            externalHttpPort = [Utils addressPortStringToPort:host.activeAddress];
        }
        else {
            // Otherwise use the default
            externalHttpPort = 47989;
        }
    }
    
    // Modern GFE versions don't actually give us a WAN address anymore
    // so we leave the one that we populated from mDNS discovery via STUN.
    NSString *wanAddr = [[self getStringTag:TAG_EXTERNAL_IP] trim];
    if (wanAddr) {
        host.externalAddress = [Utils addressAndPortToAddressPortString:wanAddr port:externalHttpPort];
    }
    else if (host.externalAddress) {
        // If we have an external address (via STUN) already, we still need to populate the port
        host.externalAddress = [Utils addressAndPortToAddressPortString:[Utils addressPortStringToAddress:host.externalAddress] port:externalHttpPort];
    }
    
    NSString *state = [[self getStringTag:TAG_STATE] trim];
    if (![state hasSuffix:@"_SERVER_BUSY"]) {
        // GFE 2.8 started keeping currentgame set to the last game played. As a result, it no longer
        // has the semantics that its name would indicate. To contain the effects of this change as much
        // as possible, we'll force the current game to zero if the server isn't in a streaming session.
        host.currentGame = @"0";
    }
    
    // GFE uses the Mjolnir codename in their state enum values
    host.isNvidiaServerSoftware = [state containsString:@"MJOLNIR"];
    
    NSInteger pairStatus;
    if ([self getIntTag:TAG_PAIR_STATUS value:&pairStatus]) {
        host.pairState = pairStatus ? PairStatePaired : PairStateUnpaired;
    } else {
        host.pairState = PairStateUnknown;
    }
    
    NSString *serverCodecModeString = [self getStringTag:TAG_SERVER_CODEC_MODE_SUPPORT];
    if (serverCodecModeString != nil) {
        host.serverCodecModeSupport = [[serverCodecModeString trim] intValue];
    }
    
    [self logHostSoftwareIfChanged];
}

- (BOOL) isApolloHost {
    return [self getStringTag:TAG_VIRTUAL_DISPLAY_CAPABLE] != nil ||
           [self getStringTag:TAG_VIRTUAL_DISPLAY_DRIVER_READY] != nil ||
           [self getStringTag:TAG_PERMISSION] != nil;
}

- (NSString *) hostSoftwareSummary {
    NSString *appVersion = FormatVersionForSummary([self getStringTag:TAG_APP_VERSION]);
    NSString *gfeVersion = FormatVersionForSummary([self getStringTag:TAG_GFE_VERSION]);
    NSString *scm = DescribeCodecModeSupport([self getStringTag:TAG_SERVER_CODEC_MODE_SUPPORT]);
    NSString *state = [[self getStringTag:TAG_STATE] trim];
    if (state.length == 0) {
        state = @"?";
    }
    BOOL apollo = [self isApolloHost];
    NSMutableString *summary = [NSMutableString stringWithFormat:
                                @"appversion=%@, GfeVersion=%@, ServerCodecModeSupport=%@, state=%@, Apollo=%@",
                                appVersion, gfeVersion, scm, state, apollo ? @"yes" : @"no"];
    
    NSString *vdc = [self getStringTag:TAG_VIRTUAL_DISPLAY_CAPABLE];
    if (vdc != nil) {
        NSString *trimmed = [vdc trim];
        [summary appendFormat:@", VirtualDisplayCapable=%@", trimmed.length > 0 ? trimmed : @"?"];
    }
    NSString *vddr = [self getStringTag:TAG_VIRTUAL_DISPLAY_DRIVER_READY];
    if (vddr != nil) {
        NSString *trimmed = [vddr trim];
        [summary appendFormat:@", VirtualDisplayDriverReady=%@", trimmed.length > 0 ? trimmed : @"?"];
    }
    NSString *perm = [self getStringTag:TAG_PERMISSION];
    if (perm != nil) {
        NSString *trimmed = [perm trim];
        [summary appendFormat:@", Permission=%@", trimmed.length > 0 ? trimmed : @"?"];
    }
    return summary;
}

- (void) logHostSoftwareIfChanged {
#if !TARGET_OS_TV
    if (![self isStatusOk]) {
        return;
    }
    NSString *summary = [self hostSoftwareSummary];
    if (summary.length == 0) {
        return;
    }
    NSString *hostKey = [[self getStringTag:TAG_UNIQUE_ID] trim];
    if (hostKey.length == 0) {
        hostKey = @"_unknown";
    }
    static NSMutableDictionary<NSString *, NSString *> *lastSummaries;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lastSummaries = [[NSMutableDictionary alloc] init];
    });
    BOOL shouldLog = NO;
    @synchronized (lastSummaries) {
        NSString *prev = lastSummaries[hostKey];
        if (![prev isEqualToString:summary]) {
            lastSummaries[hostKey] = summary;
            shouldLog = YES;
        }
    }
    if (shouldLog) {
        [[FHDiagLog shared] add:@"host" text:summary];
    }
#endif
}

@end
