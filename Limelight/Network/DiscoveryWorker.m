//
//  DiscoveryWorker.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/2/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "DiscoveryWorker.h"
#import "DiscoveryManager.h"
#import "Utils.h"
#import "HttpManager.h"
#import "ServerInfoResponse.h"
#import "HttpRequest.h"
#import "DataManager.h"

static void AddUniqueAddress(NSMutableArray<NSString*>* array, NSString* address) {
    if (address.length > 0 && ![array containsObject:address]) {
        [array addObject:address];
    }
}

@implementation DiscoveryWorker {
    TemporaryHost* _host;
    NSString* _uniqueId;
    dispatch_semaphore_t _sleepSem;
    HttpManager* _activeHttp;
    NSUInteger _consecutiveFailures;
}

static const NSTimeInterval LAN_POLL_RATE = 2.0;
static const NSTimeInterval WAN_POLL_RATE = 8.0;

- (id) initWithHost:(TemporaryHost*)host uniqueId:(NSString*)uniqueId {
    self = [super init];
    if (self) {
        _host = host;
        _uniqueId = uniqueId;
        _sleepSem = dispatch_semaphore_create(0);
        _consecutiveFailures = 0;
    }
    return self;
}

- (TemporaryHost*) getHost {
    return _host;
}

- (void) cancel {
    [super cancel];
    HttpManager* activeHttp = nil;
    @synchronized(self) {
        activeHttp = _activeHttp;
    }
    [activeHttp cancelRequests];
    if (_sleepSem != nil) {
        dispatch_semaphore_signal(_sleepSem);
    }
}

- (void) main {
    while (!self.cancelled) {
        @autoreleasepool {
            [self discoverHost];
        }
        if (!self.cancelled) {
            NSTimeInterval pollInterval = [self pollInterval];
            dispatch_semaphore_wait(_sleepSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(pollInterval * NSEC_PER_SEC)));
        }
    }
}

- (NSArray*) getHostAddressList {
    NSMutableArray<NSString*>* array = [[NSMutableArray alloc] initWithCapacity:5];
    AddUniqueAddress(array, _host.activeAddress);
    AddUniqueAddress(array, _host.localAddress);
    AddUniqueAddress(array, _host.address);
    AddUniqueAddress(array, _host.externalAddress);
    AddUniqueAddress(array, _host.ipv6Address);
    return array;
}

- (BOOL) isRemoteHostWithAddresses:(NSArray<NSString*>*)addresses {
    NSString* activeAddress = _host.activeAddress;
    if (activeAddress.length > 0) {
        return ![DiscoveryManager isLANAddressString:activeAddress];
    }
    if (addresses.count == 0) {
        return NO;
    }
    for (NSString* addr in addresses) {
        if ([DiscoveryManager isLANAddressString:addr]) {
            return NO;
        }
    }
    return YES;
}

- (NSTimeInterval) pollInterval {
    NSString* activeAddress = _host.activeAddress;
    if (activeAddress.length > 0) {
        return ![DiscoveryManager isLANAddressString:activeAddress] ? WAN_POLL_RATE : LAN_POLL_RATE;
    }
    return [self isRemoteHostWithAddresses:[self getHostAddressList]] ? WAN_POLL_RATE : LAN_POLL_RATE;
}

- (void) discoverHost {
    BOOL receivedResponse = NO;
    NSArray *addresses = [self getHostAddressList];
    
    Log(LOG_D, @"%@ has %lu unique addresses", _host.name, (unsigned long)[addresses count]);
    
    // Give the PC 2 tries to respond before declaring it offline if we've seen it before.
    // If this is an unknown PC, update the status after 1 attempt to get the UI refreshed quickly.
    for (int i = 0; i < (_host.state == StateUnknown ? 1 : 2); i++) {
        for (NSString *address in addresses) {
            if (self.cancelled) {
                // Get out without updating the status because
                // it might not have finished checking the various
                // addresses
                return;
            }
            
            ServerInfoResponse* serverInfoResp = [self requestInfoAtAddress:address cert:_host.serverCert];
            if (self.cancelled) {
                return;
            }
            receivedResponse = [self checkResponse:serverInfoResp];
            if (receivedResponse) {
                _host.activeAddress = address;
                [serverInfoResp populateHost:_host];
                
                // Update the database using the response
                DataManager *dataManager = [[DataManager alloc] init];
                [dataManager updateHost:_host];
                break;
            }
        }
        
        if (receivedResponse) {
            Log(LOG_D, @"Received serverinfo response on try %d", i);
            break;
        }
    }

    if (self.cancelled) {
        return;
    }

    if (receivedResponse) {
        _consecutiveFailures = 0;
        _host.state = StateOnline;
        Log(LOG_D, @"Received response from: %@\n{\n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", _host.name, _host.address, _host.localAddress, _host.externalAddress, _host.ipv6Address, _host.uuid, _host.mac, _host.pairState, _host.state, _host.activeAddress);
    } else {
        _consecutiveFailures++;
        if (_host.state == StateOnline && [self isRemoteHostWithAddresses:addresses] && _consecutiveFailures < 2) {
            Log(LOG_D, @"Remote host %@ missed poll (%lu/2), keeping online", _host.name, (unsigned long)_consecutiveFailures);
        } else {
            _host.state = StateOffline;
        }
    }
}

- (ServerInfoResponse*) requestInfoAtAddress:(NSString*)address cert:(NSData*)cert {
    HttpManager* hMan = nil;
    @synchronized(self) {
        if (self.cancelled) {
            return nil;
        }
        hMan = [[HttpManager alloc] initWithAddress:address httpsPort:_host.httpsPort serverCert:cert host:_host];
        _activeHttp = hMan;
    }

    ServerInfoResponse* response = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:response
                                                       withUrlRequest:[hMan newServerInfoRequest:true]
                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest:true]]];

    @synchronized(self) {
        if (_activeHttp == hMan) {
            _activeHttp = nil;
        }
    }
    return response;
}

- (BOOL) checkResponse:(ServerInfoResponse*)response {
    if ([response isStatusOk]) {
        // If the response is from a different host then do not update this host
        if ((_host.uuid == nil || [[response getStringTag:TAG_UNIQUE_ID] isEqualToString:_host.uuid])) {
            return YES;
        } else {
            Log(LOG_I, @"Received response from incorrect host: %@ expected: %@", [response getStringTag:TAG_UNIQUE_ID], _host.uuid);
        }
    }
    return NO;
}

@end
