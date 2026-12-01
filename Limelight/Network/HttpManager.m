//
//  HttpManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/16/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpManager.h"
#import "HttpRequest.h"
#import "CryptoManager.h"
#import "TemporaryApp.h"
#import "ServerInfoResponse.h"
#import "DiscoveryManager.h"

#import <CommonCrypto/CommonDigest.h>

#include <libxml2/libxml/xmlreader.h>
#include <string.h>

#include <Limelight.h>

#define LAN_SHORT_TIMEOUT_SEC 2
#define WAN_SHORT_TIMEOUT_SEC 5
#define NORMAL_TIMEOUT_SEC 5
#define LONG_TIMEOUT_SEC 60
#define EXTRA_LONG_TIMEOUT_SEC 180
#define MAX_CACHED_SESSIONS 16

@interface _HttpSessionPinningDelegate : NSObject <NSURLSessionDelegate>

- (instancetype) initWithServerCert:(NSData*)serverCert;

@end

@implementation _HttpSessionPinningDelegate {
    NSData* _serverCert;
}

- (instancetype) initWithServerCert:(NSData*)serverCert {
    self = [super init];
    if (self) {
        _serverCert = [serverCert copy];
    }
    return self;
}

// Returns an array containing the certificate
- (NSArray*) getCertificate:(SecIdentityRef)identity {
    SecCertificateRef certificate = nil;

    SecIdentityCopyCertificate(identity, &certificate);

    return certificate != nil ? [[NSArray alloc] initWithObjects:(__bridge_transfer id)certificate, nil] : @[];
}

// Returns the identity
- (SecIdentityRef) getClientCertificate {
    SecIdentityRef identityApp = nil;
    NSData* p12NSData = [CryptoManager readP12FromFile];
    if (p12NSData == nil) {
        Log(LOG_E, @"Error opening Certificate.");
        return nil;
    }
    CFDataRef p12Data = (__bridge CFDataRef)p12NSData;

    CFStringRef password = CFSTR("limelight");
    const void *keys[] = { kSecImportExportPassphrase };
    const void *values[] = { password };
    CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 1, NULL, NULL);
    CFArrayRef items = nil;
    OSStatus securityError = SecPKCS12Import(p12Data, options, &items);

    if (securityError == errSecSuccess && items != NULL && CFArrayGetCount(items) > 0) {
        //Log(LOG_D, @"Success opening p12 certificate. Items: %ld", CFArrayGetCount(items));
        CFDictionaryRef identityDict = CFArrayGetValueAtIndex(items, 0);
        CFTypeRef identityVal = CFDictionaryGetValue(identityDict, kSecImportItemIdentity);
        if (identityVal != NULL) {
            identityApp = (SecIdentityRef)CFRetain(identityVal);
        }
        CFRelease(items);
    } else {
        if (items != NULL) {
            CFRelease(items);
        }
        Log(LOG_E, @"Error opening Certificate.");
    }

    CFRelease(options);

    return identityApp;
}

- (void) URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(nonnull void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential * __nullable))completionHandler {
    // Allow untrusted server certificates
    if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust])
    {
        if (SecTrustGetCertificateCount(challenge.protectionSpace.serverTrust) != 1) {
            Log(LOG_E, @"Server certificate count mismatch");
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }

        SecCertificateRef actualCert = SecTrustGetCertificateAtIndex(challenge.protectionSpace.serverTrust, 0);
        if (actualCert == nil) {
            Log(LOG_E, @"Server certificate parsing error");
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }

        CFDataRef actualCertData = SecCertificateCopyData(actualCert);
        if (actualCertData == nil) {
            Log(LOG_E, @"Server certificate data parsing error");
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }

        if (_serverCert == nil || !CFEqual(actualCertData, (__bridge CFDataRef)_serverCert)) {
            Log(LOG_E, @"Server certificate mismatch");
            CFRelease(actualCertData);
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }

        CFRelease(actualCertData);

        // Allow TLS handshake to proceed
        completionHandler(NSURLSessionAuthChallengeUseCredential,
                          [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
    }
    // Respond to client certificate challenge with our certificate
    else if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodClientCertificate])
    {
        SecIdentityRef identity = [self getClientCertificate];
        if (identity == nil) {
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }
        NSArray* certArray = [self getCertificate:identity];
        NSURLCredential* newCredential = [NSURLCredential credentialWithIdentity:identity certificates:certArray persistence:NSURLCredentialPersistencePermanent];
        CFRelease(identity);
        if (newCredential == nil) {
            completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
            return;
        }
        completionHandler(NSURLSessionAuthChallengeUseCredential, newCredential);
    }
    else
    {
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, NULL);
    }
}

@end

static NSMutableDictionary<NSString*, NSURLSession*>* sSessionPool = nil;
static NSMutableArray<NSString*>* sSessionLRU = nil;
static NSObject* sSessionPoolLock = nil;

@implementation HttpManager {
    NSString* _urlSafeHostName;
    NSString* _baseHTTPURL;
    NSString* _uniqueId;
    NSString* _deviceName;
    NSData* _serverCert;
    BOOL _isLAN;

    TemporaryHost *_host; // May be nil
    NSString* _baseHTTPSURL;
    NSURLSession* _urlSession;
    NSURLSessionDataTask* _activeTask;
    BOOL _cancelled;
}

+ (void) initialize {
    if (self == [HttpManager class]) {
        sSessionPool = [[NSMutableDictionary alloc] init];
        sSessionLRU = [[NSMutableArray alloc] init];
        sSessionPoolLock = [[NSObject alloc] init];
    }
}

+ (NSString*) certFingerprint:(NSData*)serverCert {
    if (serverCert.length == 0) {
        return @"none";
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(serverCert.bytes, (CC_LONG)serverCert.length, digest);
    NSMutableString* hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

+ (NSURLSession*) sessionForBaseHTTPURL:(NSString*)baseHTTPURL
                             serverCert:(NSData*)serverCert
                                request:(NSURLRequest*)request
                      completionHandler:(void (^)(NSData* __nullable, NSURLResponse* __nullable, NSError* __nullable))completionHandler
                                outTask:(NSURLSessionDataTask* __strong *)outTask {
    NSString* key = [NSString stringWithFormat:@"%@|%@", baseHTTPURL ?: @"", [self certFingerprint:serverCert]];
    NSURLSession* session = nil;
    NSURLSession* evictedSession = nil;

    @synchronized(sSessionPoolLock) {
        session = sSessionPool[key];
        if (session != nil) {
            [sSessionLRU removeObject:key];
            [sSessionLRU addObject:key];
        } else {
            NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            config.URLCache = nil;
            config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
            _HttpSessionPinningDelegate* delegate = [[_HttpSessionPinningDelegate alloc] initWithServerCert:serverCert];
            session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];

            sSessionPool[key] = session;
            [sSessionLRU addObject:key];

            if (sSessionLRU.count > MAX_CACHED_SESSIONS) {
                NSString* oldestKey = sSessionLRU.firstObject;
                if (oldestKey != nil) {
                    evictedSession = sSessionPool[oldestKey];
                    [sSessionPool removeObjectForKey:oldestKey];
                    [sSessionLRU removeObjectAtIndex:0];
                }
            }
        }

        if (request != nil && outTask != NULL) {
            *outTask = [session dataTaskWithRequest:request completionHandler:completionHandler];
        }
    }

    if (evictedSession != nil) {
        [evictedSession finishTasksAndInvalidate];
    }

    return session;
}

+ (NSString*) redactSensitiveParamsInString:(NSString*)text {
    if (text.length == 0) {
        return @"";
    }
    static NSRegularExpression* rx = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rx = [NSRegularExpression regularExpressionWithPattern:@"([?&](?:rikey|salt|clientchallenge|serverchallengeresp|clientpairingsecret|pin|token|secret|password)=)[^&\\s\"'\\}\\),;>]*"
                                                       options:NSRegularExpressionCaseInsensitive
                                                         error:nil];
    });
    if (rx == nil) {
        return text;
    }
    return [rx stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1***"];
}

// Маскирует значения секретных XML-тегов GameStream-ответов (сопряжение и т.п.),
// чтобы сырые тела ответов не попадали в системный журнал.
+ (NSString*) redactSensitiveXmlTagsInString:(NSString*)text {
    if (text.length == 0) {
        return @"";
    }
    static NSRegularExpression* rx = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rx = [NSRegularExpression regularExpressionWithPattern:@"(<\\s*(?:salt|challengeresponse|plainchallengeresp|challengeresp|pairingsecret|clientpairingsecret|pin|token|accesstoken|secret|password)\\s*>)[^<]*(<\\s*/)"
                                                       options:NSRegularExpressionCaseInsensitive
                                                         error:nil];
    });
    if (rx == nil) {
        return text;
    }
    return [rx stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1***$2"];
}

+ (NSData*) fixXmlVersion:(NSData*) xmlData {
    NSString* dataString = [[NSString alloc] initWithData:xmlData encoding:NSUTF8StringEncoding];
    NSString* xmlString = [dataString stringByReplacingOccurrencesOfString:@"UTF-16" withString:@"UTF-8" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [dataString length])];
    
    return [xmlString dataUsingEncoding:NSUTF8StringEncoding];
}

- (void) setServerCert:(NSData*) serverCert {
    @synchronized(self) {
        _serverCert = [serverCert copy];
        _urlSession = [HttpManager sessionForBaseHTTPURL:_baseHTTPURL serverCert:_serverCert request:nil completionHandler:nil outTask:NULL];
    }
}

- (id) initWithHost:(TemporaryHost*) host {
    return [self initWithAddress:host.activeAddress httpsPort:host.httpsPort serverCert:host.serverCert host:host];
}

- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short)httpsPort serverCert:(NSData*) serverCert {
    return [self initWithAddress:hostAddressPortString httpsPort:httpsPort serverCert:serverCert host:nil];
}

- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short)httpsPort serverCert:(NSData*) serverCert host:(TemporaryHost*) host {
    self = [super init];
    if (self == nil) {
        return nil;
    }
    // Use the same UID for all Moonlight clients to allow them
    // quit games started on another Moonlight client.
    _uniqueId = @"0123456789ABCDEF";
    _deviceName = deviceName;
    _serverCert = [serverCert copy];
    _host = host;
    _isLAN = [DiscoveryManager isLANAddressString:hostAddressPortString];
    
    NSString* address = [Utils addressPortStringToAddress:hostAddressPortString];
    unsigned short port = [Utils addressPortStringToPort:hostAddressPortString];
    
    // If this is an IPv6 literal, we must properly enclose it in brackets
    if ([address containsString:@":"]) {
        _urlSafeHostName = [NSString stringWithFormat:@"[%@]", address];
    } else {
        _urlSafeHostName = address;
    }
    
    _baseHTTPURL = [NSString stringWithFormat:@"http://%@:%u", _urlSafeHostName, port];
    
    if (httpsPort) {
        _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, httpsPort];
    }

    _urlSession = [HttpManager sessionForBaseHTTPURL:_baseHTTPURL serverCert:_serverCert request:nil completionHandler:nil outTask:NULL];
    
    return self;
}

- (int) fastFailTimeout {
    return _isLAN ? LAN_SHORT_TIMEOUT_SEC : WAN_SHORT_TIMEOUT_SEC;
}

- (BOOL) ensureHttpsUrlPopulated:(bool)fastFail {
    @synchronized(self) {
        if (_cancelled) {
            return NO;
        }
    }
    if (!_baseHTTPSURL) {
        // Use the caller's provided port if one was specified
        if (_host && _host.httpsPort != 0) {
            _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, _host.httpsPort];
        }
        else {
            // Query the host to retrieve the HTTPS port
            ServerInfoResponse* serverInfoResponse = [[ServerInfoResponse alloc] init];
            [self executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResponse withUrlRequest:[self newHttpServerInfoRequest:fastFail]]];
            @synchronized(self) {
                if (_cancelled) {
                    return NO;
                }
            }
            TemporaryHost* dummyHost = [[TemporaryHost alloc] init];
            if (![serverInfoResponse isStatusOk]) {
                return NO;
            }
            [serverInfoResponse populateHost:dummyHost];
            
            // Pass the port back if the caller provided storage for it
            if (_host && dummyHost.httpsPort != 0 &&
                (_host.uuid == nil || [dummyHost.uuid isEqualToString:_host.uuid])) {
                _host.httpsPort = dummyHost.httpsPort;
            }
            
            _baseHTTPSURL = [NSString stringWithFormat:@"https://%@:%u", _urlSafeHostName, dummyHost.httpsPort];
        }
    }
    
    return YES;
}

- (void) executeRequestSynchronously:(HttpRequest*)request {
    // This is a special case to handle failure of HTTPS port fetching
    if (!request.request) {
        if (request.response) {
            BOOL isCancelled = NO;
            @synchronized(self) {
                isCancelled = _cancelled;
            }
            if (isCancelled) {
                request.response.statusCode = NSURLErrorCancelled;
                request.response.statusMessage = @"Cancelled";
            } else {
                request.response.statusCode = EHOSTDOWN;
                request.response.statusMessage = @"Host is unreachable";
            }
        }
        
        return;
    }

    __block NSData* requestResp = nil;
    __block NSError* respError = nil;
    __block dispatch_semaphore_t requestLock = dispatch_semaphore_create(0);
    
    Log(LOG_D, @"Making Request: %@", [HttpManager redactSensitiveParamsInString:[request.request description]]);
    NSURLSessionDataTask* task = nil;
    NSData* cert = nil;
    @synchronized(self) {
        if (_cancelled) {
            if (request.response) {
                request.response.statusCode = NSURLErrorCancelled;
                request.response.statusMessage = @"Cancelled";
            }
            return;
        }
        cert = _serverCert;
        _urlSession = [HttpManager sessionForBaseHTTPURL:_baseHTTPURL
                                              serverCert:cert
                                                 request:request.request
                                       completionHandler:^(NSData * __nullable data, NSURLResponse * __nullable response, NSError * __nullable error) {
            
            if (error != NULL) {
                Log(LOG_D, @"Connection error: %@", [HttpManager redactSensitiveParamsInString:[error description]]);
                respError = error;
            }
            else {
                Log(LOG_D, @"Received response: %@", [HttpManager redactSensitiveParamsInString:[response description]]);

                if (data != NULL) {
                    Log(LOG_D, @"\n\nReceived data: %@\n\n",
                        [HttpManager redactSensitiveXmlTagsInString:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]]);
                    if ([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] != nil) {
                        requestResp = [HttpManager fixXmlVersion:data];
                    } else {
                        requestResp = data;
                    }
                }
            }
            
            dispatch_semaphore_signal(requestLock);
        }
                                                 outTask:&task];
        if (task == nil) {
            if (request.response) {
                request.response.statusCode = EHOSTDOWN;
                request.response.statusMessage = @"Host is unreachable";
            }
            return;
        }
        _activeTask = task;
        [task resume];
    }
    
    dispatch_semaphore_wait(requestLock, DISPATCH_TIME_FOREVER);
    @synchronized(self) {
        if (_activeTask == task) {
            _activeTask = nil;
        }
    }
    
    if (!respError && request.response) {
        [request.response populateWithData:requestResp];
        
        // If the fallback error code was detected, issue the fallback request
        if (request.response.statusCode == request.fallbackError && request.fallbackRequest != NULL) {
            Log(LOG_D, @"Request failed with fallback error code: %d", request.fallbackError);
            request.request = request.fallbackRequest;
            request.fallbackError = 0;
            request.fallbackRequest = NULL;
            [self executeRequestSynchronously:request];
        }
    }
    else if (respError && [respError code] == NSURLErrorServerCertificateUntrusted) {
        // We must have a pinned cert for HTTPS. If we fail, it must be due to
        // a non-matching cert, not because we had no cert at all.
        assert(cert != nil);
        
        if (request.fallbackRequest) {
            // This will fall back to HTTP on serverinfo queries to allow us to pair again
            // and get the server cert updated.
            Log(LOG_D, @"Attempting fallback request after certificate trust failure");
            request.request = request.fallbackRequest;
            request.fallbackError = 0;
            request.fallbackRequest = NULL;
            [self executeRequestSynchronously:request];
        }
    }
    else if (respError && request.response) {
        request.response.statusCode = [respError code];
        request.response.statusMessage = [respError localizedDescription];
    }
}

- (void) cancelRequests {
    NSURLSessionDataTask* taskToCancel = nil;
    @synchronized(self) {
        _cancelled = YES;
        taskToCancel = _activeTask;
    }
    [taskToCancel cancel];
}

- (void) executeUnpairSynchronously {
    NSURLRequest* unpairReq = [self newUnpairRequest];
    if (!unpairReq) {
        return;
    }
    NSData* cert = nil;
    @synchronized(self) {
        cert = _serverCert;
    }
    dispatch_semaphore_t lock = dispatch_semaphore_create(0);
    NSURLSessionDataTask* task = nil;
    [HttpManager sessionForBaseHTTPURL:_baseHTTPURL
                            serverCert:cert
                               request:unpairReq
                     completionHandler:^(NSData * __nullable data, NSURLResponse * __nullable response, NSError * __nullable error) {
        dispatch_semaphore_signal(lock);
    }
                               outTask:&task];
    if (task == nil) {
        return;
    }
    [task resume];
    if (dispatch_semaphore_wait(lock, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NORMAL_TIMEOUT_SEC * NSEC_PER_SEC))) != 0) {
        [task cancel];
    }
}

- (NSURLRequest*) createRequestFromString:(NSString*) urlString timeout:(int)timeout {
    NSURL* url = [[NSURL alloc] initWithString:urlString];
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
    [request setTimeoutInterval:timeout];
    return request;
}

- (NSURLRequest*) newPairRequest:(NSData*)salt clientCert:(NSData*)clientCert {
    NSString* urlString = [NSString stringWithFormat:@"%@/pair?uniqueid=%@&devicename=%@&updateState=1&phrase=getservercert&salt=%@&clientcert=%@",
                           _baseHTTPURL, _uniqueId, _deviceName, [self bytesToHex:salt], [self bytesToHex:clientCert]];
    // This call blocks while waiting for the user to input the PIN on the PC
    return [self createRequestFromString:urlString timeout:EXTRA_LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newUnpairRequest {
    NSString* urlString = [NSString stringWithFormat:@"%@/unpair?uniqueid=%@", _baseHTTPURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest*) newChallengeRequest:(NSData*)challenge {
    NSString* urlString = [NSString stringWithFormat:@"%@/pair?uniqueid=%@&devicename=%@&updateState=1&clientchallenge=%@",
                           _baseHTTPURL, _uniqueId, _deviceName, [self bytesToHex:challenge]];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest*) newChallengeRespRequest:(NSData*)challengeResp {
    NSString* urlString = [NSString stringWithFormat:@"%@/pair?uniqueid=%@&devicename=%@&updateState=1&serverchallengeresp=%@",
                           _baseHTTPURL, _uniqueId, _deviceName, [self bytesToHex:challengeResp]];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest*) newClientSecretRespRequest:(NSString*)clientPairSecret {
    NSString* urlString = [NSString stringWithFormat:@"%@/pair?uniqueid=%@&devicename=%@&updateState=1&clientpairingsecret=%@", _baseHTTPURL, _uniqueId, _deviceName, clientPairSecret];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest*) newPairChallenge {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/pair?uniqueid=%@&devicename=%@&updateState=1&phrase=pairchallenge", _baseHTTPSURL, _uniqueId, _deviceName];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest *)newAppListRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/applist?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSURLRequest *)newServerInfoRequest:(bool)fastFail {
    NSData* cert = nil;
    @synchronized(self) {
        cert = _serverCert;
    }
    if (cert == nil) {
        // Use HTTP if the cert is not pinned yet
        return [self newHttpServerInfoRequest:fastFail];
    }
    
    if (![self ensureHttpsUrlPopulated:fastFail]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/serverinfo?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:(fastFail ? [self fastFailTimeout] : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest:(bool)fastFail {
    NSString* urlString = [NSString stringWithFormat:@"%@/serverinfo", _baseHTTPURL];
    return [self createRequestFromString:urlString timeout:(fastFail ? [self fastFailTimeout] : NORMAL_TIMEOUT_SEC)];
}

- (NSURLRequest *)newHttpServerInfoRequest {
    return [self newHttpServerInfoRequest:false];
}

- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    // Using an FPS value over 60 causes SOPS to default to 720p60,
    // so force it to 0 to ensure the correct resolution is set. We
    // used to use 60 here but that locked the frame rate to 60 FPS
    // on GFE 3.20.3. We do not do this hack for Sunshine (which is
    // indicated by a negative version in the last field.
    int fps = (config.frameRate > 60 && ![config.appVersion containsString:@".-"]) ? 0 : config.frameRate;
    
    NSString* urlString = [NSString stringWithFormat:@"%@/%@?uniqueid=%@&appid=%@&mode=%dx%dx%d&additionalStates=1&sops=%d&rikey=%@&rikeyid=%d%@&localAudioPlayMode=%d&surroundAudioInfo=%d&remoteControllersBitmap=%d&gcmap=%d&gcpersist=%d%s",
                           _baseHTTPSURL, verb, _uniqueId,
                           config.appID,
                           config.width, config.height, fps,
                           config.optimizeGameSettings ? 1 : 0,
                           [Utils bytesToHex:config.riKey], config.riKeyId,
                           (config.supportedVideoFormats & VIDEO_FORMAT_MASK_10BIT) ? @"&hdrMode=1&clientHdrCapVersion=0&clientHdrCapSupportedFlagsInUint32=0&clientHdrCapMetaDataId=NV_STATIC_METADATA_TYPE_1&clientHdrCapDisplayData=0x0x0x0x0x0x0x0x0x0x0": @"",
                           config.playAudioOnPC ? 1 : 0,
                           SURROUNDAUDIOINFO_FROM_AUDIO_CONFIGURATION(config.audioConfiguration),
                           config.gamepadMask, config.gamepadMask,
                           !config.multiController ? 1 : 0,
                           LiGetLaunchUrlQueryParameters()];
    Log(LOG_I, @"Requesting: %@", [HttpManager redactSensitiveParamsInString:urlString]);
    // This blocks while the app is launching
    return [self createRequestFromString:urlString timeout:LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newQuitAppRequest {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/cancel?uniqueid=%@", _baseHTTPSURL, _uniqueId];
    return [self createRequestFromString:urlString timeout:LONG_TIMEOUT_SEC];
}

- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString *)appId {
    if (![self ensureHttpsUrlPopulated:NO]) {
        return nil;
    }
    
    NSString* urlString = [NSString stringWithFormat:@"%@/appasset?uniqueid=%@&appid=%@&AssetType=2&AssetIdx=0", _baseHTTPSURL, _uniqueId, appId];
    return [self createRequestFromString:urlString timeout:NORMAL_TIMEOUT_SEC];
}

- (NSString*) bytesToHex:(NSData*)data {
    const unsigned char* bytes = [data bytes];
    NSMutableString *hex = [[NSMutableString alloc] init];
    for (int i = 0; i < [data length]; i++) {
        [hex appendFormat:@"%02X" , bytes[i]];
    }
    return hex;
}

@end
