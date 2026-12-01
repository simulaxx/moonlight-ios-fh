//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"

#include <Limelight.h>
#include <string.h>

#if !TARGET_OS_TV
#import "FHDiagLog.h"
#endif

static inline uint32_t RtpStatDelta(uint32_t now, uint32_t prev, BOOL reset) {
    if (reset || now < prev) {
        return now;
    }
    return now - prev;
}

@implementation StreamManager {
    StreamConfiguration* _config;

    UIView* _renderView;
    // Слабая ссылка: разрывает цикл удержания StreamFrameViewController <-> StreamManager.
    __weak id<ConnectionCallbacks> _callbacks;
    Connection* _connection;
    // Выставляется в stopStream; main/main-queue блок проверяют его, чтобы не
    // стартовать Connection после выхода пользователя со стрима.
    BOOL _stopRequested;
    BOOL _hasLastRtpStats;
    RTP_VIDEO_STATS _lastVideoRtpStats;
    RTP_AUDIO_STATS _lastAudioRtpStats;
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
    _hasLastRtpStats = NO;
    memset(&_lastVideoRtpStats, 0, sizeof(_lastVideoRtpStats));
    memset(&_lastAudioRtpStats, 0, sizeof(_lastAudioRtpStats));
    return self;
}

- (BOOL) stopRequested
{
    @synchronized (self) {
        return _stopRequested;
    }
}

- (void)main {
    if ([self stopRequested]) {
        return;
    }
    [CryptoManager generateKeyPairUsingSSL];
    
    HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort
                                                     serverCert:_config.serverCert];
    
    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    // После HTTP-шага: если пользователь уже вышел, выходим без вызова колбэков.
    if ([self stopRequested]) {
        return;
    }
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (![serverInfoResp isStatusOk]) {
        [_callbacks launchFailed:serverInfoResp.statusMessage];
        return;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [_callbacks launchFailed:@"Failed to connect to PC"];
        return;
    }
    
    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [_callbacks launchFailed:@"Device not paired to PC"];
        return;
    }
    
#if !TARGET_OS_TV
    [[FHDiagLog shared] add:@"stream" text:[serverInfoResp hostSoftwareSummary]];
#endif
    
    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [_callbacks launchFailed:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
            return;
        }
    }
    
    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    _config.gfeVersion = gfeVersion;
    
    // resumeApp and launchApp handle calling launchFailed
    NSString* sessionUrl;
    if ([serverState hasSuffix:@"_SERVER_BUSY"]) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    }
    
    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;
    
    if ([self stopRequested]) {
        return;
    }
    
    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        id<ConnectionCallbacks> callbacks = self->_callbacks;
        if (callbacks == nil) {
            return;
        }
        Connection* conn = nil;
        @synchronized (self) {
            // Повторная проверка: stopStream мог прийти после HTTP-шагов.
            if (self->_stopRequested) {
                return;
            }
            VideoDecoderRenderer* renderer = [[VideoDecoderRenderer alloc] initWithView:self->_renderView callbacks:callbacks streamAspectRatio:(float)self->_config.width / (float)self->_config.height useFramePacing:self->_config.useFramePacing frameBufferDepth:self->_config.frameBufferDepth];
            conn = [[Connection alloc] initWithConfig:self->_config renderer:renderer connectionCallbacks:callbacks];
            self->_connection = conn;
        }
        NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
        [opQueue addOperation:conn];
    });
}

- (void) stopStream
{
    Connection* conn;
    @synchronized (self) {
        _stopRequested = YES;
        conn = _connection;
        // Разрываем цикл StreamManager -> Connection -> callbacks -> StreamFrameViewController.
        _connection = nil;
    }
    [conn terminate];
}

- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:launchResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"launch" config:_config]]];
    if ([self stopRequested]) {
        return FALSE;
    }
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [_callbacks launchFailed:launchResp.statusMessage];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Failed to launch app"];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }
    
    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]];
    if ([self stopRequested]) {
        return FALSE;
    }
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [_callbacks launchFailed:resumeResp.statusMessage];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Failed to resume app"];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }
    
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (NSString*) getStatsOverlayText {
    video_stats_t stats;
    
    // Сильная локальная копия: stopStream с другого потока может обнулить _connection.
    Connection* conn;
    @synchronized (self) {
        conn = _connection;
    }
    if (!conn) {
        return nil;
    }
    
    if (![conn getVideoStats:&stats]) {
        return nil;
    }
    
    RTP_VIDEO_STATS videoRtpStats;
    memset(&videoRtpStats, 0, sizeof(videoRtpStats));
    LiGetRTPVideoStats(&videoRtpStats);
    
    RTP_AUDIO_STATS audioRtpStats;
    memset(&audioRtpStats, 0, sizeof(audioRtpStats));
    LiGetRTPAudioStats(&audioRtpStats);
    
    uint32_t dVidPkt, dVidFec, dVidRec, dVidFail;
    uint32_t dAudPkt, dAudRec, dAudFail, dAudOOS, dAudInv;
    @synchronized (self) {
        BOOL videoReset = !_hasLastRtpStats || videoRtpStats.packetCountVideo < _lastVideoRtpStats.packetCountVideo;
        dVidPkt = RtpStatDelta(videoRtpStats.packetCountVideo, _lastVideoRtpStats.packetCountVideo, videoReset);
        dVidFec = RtpStatDelta(videoRtpStats.packetCountFec, _lastVideoRtpStats.packetCountFec, videoReset);
        dVidRec = RtpStatDelta(videoRtpStats.packetCountFecRecovered, _lastVideoRtpStats.packetCountFecRecovered, videoReset);
        dVidFail = RtpStatDelta(videoRtpStats.packetCountFecFailed, _lastVideoRtpStats.packetCountFecFailed, videoReset);
        
        BOOL audioReset = !_hasLastRtpStats || audioRtpStats.packetCountAudio < _lastAudioRtpStats.packetCountAudio;
        dAudPkt = RtpStatDelta(audioRtpStats.packetCountAudio, _lastAudioRtpStats.packetCountAudio, audioReset);
        dAudRec = RtpStatDelta(audioRtpStats.packetCountFecRecovered, _lastAudioRtpStats.packetCountFecRecovered, audioReset);
        dAudFail = RtpStatDelta(audioRtpStats.packetCountFecFailed, _lastAudioRtpStats.packetCountFecFailed, audioReset);
        dAudOOS = RtpStatDelta(audioRtpStats.packetCountOOS, _lastAudioRtpStats.packetCountOOS, audioReset);
        dAudInv = RtpStatDelta(audioRtpStats.packetCountInvalid, _lastAudioRtpStats.packetCountInvalid, audioReset);
        
        _lastVideoRtpStats = videoRtpStats;
        _lastAudioRtpStats = audioRtpStats;
        _hasLastRtpStats = YES;
    }
    
    float interval = stats.endTime - stats.startTime;
    float fps = interval > 0.0f ? (stats.totalFrames / interval) : 0.0f;
    float frameDropPct = stats.totalFrames > 0 ? ((float)stats.networkDroppedFrames * 100.0f / (float)stats.totalFrames) : 0.0f;
    
    float videoFecPct = dVidPkt > 0 ? ((float)dVidFec * 100.0f / (float)dVidPkt)
                                    : (videoRtpStats.packetCountVideo > 0 ? ((float)videoRtpStats.packetCountFec * 100.0f / (float)videoRtpStats.packetCountVideo) : 0.0f);
    NSString* videoRecoveryString = @"";
    if (dVidRec > 0 || dVidFail > 0 || videoRtpStats.packetCountFecRecovered > 0 || videoRtpStats.packetCountFecFailed > 0) {
        videoRecoveryString = [NSString stringWithFormat:@", rec %u/%u, fail %u/%u",
                               dVidRec, videoRtpStats.packetCountFecRecovered,
                               dVidFail, videoRtpStats.packetCountFecFailed];
    }
    
    uint32_t dAudLost = dAudFail + dAudInv;
    uint32_t audDenom = dAudPkt + dAudLost;
    float audioLossPct = audDenom > 0 ? ((float)dAudLost * 100.0f / (float)audDenom) : 0.0f;
    NSString* audioExtraString = audioRtpStats.packetCountFecInvalid > 0
        ? [NSString stringWithFormat:@" (fecInv %u)", audioRtpStats.packetCountFecInvalid]
        : @"";
    
    uint32_t rtt = 0, variance = 0;
    NSString* latencyString;
    if (LiGetEstimatedRttInfo(&rtt, &variance)) {
        latencyString = [NSString stringWithFormat:@"%u ms (var %u ms)", rtt, variance];
    }
    else {
        latencyString = @"N/A";
    }
    
    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [NSString stringWithFormat:@" | Host: %.1f/%.1f/%.1f ms",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        hostProcessingString = @"";
    }
    
    return [NSString stringWithFormat:
            @"Video: %dx%d %.2f FPS (%@) | Drop: %.2f%% (%d/%d)\n"
            @"Video RTP: %u pkt + %u FEC (%.0f%%) [tot %u/%u]%@\n"
            @"Audio RTP: %u/%u | Loss: %.2f%% (fail %u/%u, inv %u/%u, OOS %u/%u) | rec %u/%u%@\n"
            @"RTT: %@%@",
            _config.width,
            _config.height,
            fps,
            [conn getActiveCodecName],
            frameDropPct,
            stats.networkDroppedFrames,
            stats.totalFrames,
            dVidPkt,
            dVidFec,
            videoFecPct,
            videoRtpStats.packetCountVideo,
            videoRtpStats.packetCountFec,
            videoRecoveryString,
            dAudPkt,
            audioRtpStats.packetCountAudio,
            audioLossPct,
            dAudFail,
            audioRtpStats.packetCountFecFailed,
            dAudInv,
            audioRtpStats.packetCountInvalid,
            dAudOOS,
            audioRtpStats.packetCountOOS,
            dAudRec,
            audioRtpStats.packetCountFecRecovered,
            audioExtraString,
            latencyString,
            hostProcessingString];
}

- (NSString*) getPoorConnectionOverlayTextWithBitrate:(int)bitRate {
    uint32_t rtt = 0;
    uint32_t variance = 0;
    BOOL hasRtt = LiGetEstimatedRttInfo(&rtt, &variance);
    
    if (bitRate > 5000) {
        if (hasRtt) {
            return [NSString stringWithFormat:@"Slow connection to PC (RTT: %u ms, var: %u ms)\nReduce your bitrate (current: %.1f Mbps)",
                    rtt, variance, bitRate / 1000.0f];
        }
        return [NSString stringWithFormat:@"Slow connection to PC\nReduce your bitrate (current: %.1f Mbps)",
                bitRate / 1000.0f];
    }
    
    if (hasRtt) {
        return [NSString stringWithFormat:@"Poor connection to PC (RTT: %u ms, var: %u ms)",
                rtt, variance];
    }
    return @"Poor connection to PC";
}

@end
