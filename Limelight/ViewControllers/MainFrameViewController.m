//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#import "AppDelegate.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"
#if !TARGET_OS_TV
#import "FHViewController.h"
#import "FHActions.h"
#import "FHClient.h"
#import "FHAutoPair.h"
#import "FHDiagLog.h"
#endif

#if !TARGET_OS_TV
#import "SettingsViewController.h"
#else
#import <sys/utsname.h>
#endif

#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>

#if !TARGET_OS_TV
static const NSInteger kFHEndSessionCardTag = 9001;
#endif

static inline UIAlertAction* FHMakeAlertAction(NSString* title, UIAlertActionStyle style, void (^handler)(UIAlertAction*)) {
#if !TARGET_OS_TV
    return [UIAlertAction fh_actionWithTitle:title style:style handler:handler];
#else
    return [UIAlertAction actionWithTitle:title style:style handler:handler];
#endif
}

@implementation MainFrameViewController {
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    UIScrollView* hostScrollView;
    FrontViewPosition currentPosition;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
    PairManager* _activePairManager;
    BOOL _pairCancelledByUser;
    BOOL _pairDeferredToFogHub;
    BOOL _fogHubDiscoveryPaused;
    BOOL _openingHostFromFogHub;
#if TARGET_OS_TV
    UITapGestureRecognizer* _menuRecognizer;
#else
    UIBarButtonItem* _fogHubButton;
    UIBarButtonItem* _settingsButtonStrong;
    UIBarButtonItem* _upButtonStrong;   // Аутлет _upButton слабый; держим сильную ссылку, пока кнопка убрана с панели
    FHSession* _activeFogHubSession;
    NSUInteger _fogHubSessionToken;
    BOOL _isFogHubHostSession;
    NSInteger _gamepadHostIndex;
    NSInteger _gamepadAppIndex;
    NSMapTable<UIComputerView*, TemporaryHost*>* _hostViewMap;
#endif
}
static NSMutableSet* hostList;

- (void)cancelActivePairing {
    PairManager* pm = nil;
    @synchronized(self) {
        pm = _activePairManager;
        _activePairManager = nil;
    }
    [pm cancel];
}

- (void)presentAlertSafely:(UIAlertController*)alert retries:(NSInteger)retries {
    UIViewController* top = [self activeViewController];
    if (top != nil && ![top isKindOfClass:[UIAlertController class]] && !top.isBeingDismissed && !top.isBeingPresented) {
        [top presentViewController:alert animated:YES completion:nil];
        return;
    }
    if (retries <= 0) {
        return;
    }
    __weak MainFrameViewController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf presentAlertSafely:alert retries:(retries - 1)];
    });
}

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        self->_pairCancelledByUser = NO;
        self->_pairDeferredToFogHub = NO;
        self->_pairAlert = [UIAlertController alertControllerWithTitle:@"Сопряжение с ПК"
                                                               message:[NSString stringWithFormat:@"Введите PIN-код %@ на удалённом ПК или подтвердите бронь в FogHub.", PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:FHMakeAlertAction(@"Отмена", UIAlertActionStyleDestructive, ^(UIAlertAction* action) {
            self->_pairAlert = nil;
            self->_pairCancelledByUser = YES;
            self->_pairDeferredToFogHub = NO;
            [self cancelActivePairing];
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
#if !TARGET_OS_TV
                if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
#endif
            }];
        })];
#if !TARGET_OS_TV
        // Предлагаем бронь по текущему PIN сопряжения; запрос уйдёт только после подтверждения.
        NSInteger fhPcId = [[FHClient shared] pcIdForMoonlightAddress:self->_selectedHost.activeAddress];
        if (fhPcId == 0) fhPcId = [[FHClient shared] pcIdForMoonlightAddress:self->_selectedHost.address];
        if (fhPcId > 0) {
            [self->_pairAlert addAction:[UIAlertAction fh_actionWithTitle:@"FogHub: забронировать с этим PIN…" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                // Сопряжение ждёт в фоне, пока FogHub передаст PIN на ПК. Закрываем диалог, убираем спиннер и открываем FogHub.
                self->_pairAlert = nil;
                self->_pairDeferredToFogHub = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (self->_pairCancelledByUser || !self->_pairDeferredToFogHub) return;
                    [self hideLoadingFrame:^{
                        if (self->_pairCancelledByUser || !self->_pairDeferredToFogHub) return;
                        [FHViewController presentFrom:self bookPcId:fhPcId pin:PIN];
                    }];
                });
            }]];
        }
#endif
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Ошибка сопряжения"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:failedDialog];
    [failedDialog addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, ^(UIAlertAction* action) {
#if !TARGET_OS_TV
        if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
#endif
    })];
    
    [_discMan startDiscovery];
    
    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        [self presentAlertSafely:failedDialog retries:6];
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized(self) {
            self->_activePairManager = nil;
        }
        if (self->_pairCancelledByUser) {
            self->_pairAlert = nil;
            self->_pairDeferredToFogHub = NO;
            return;
        }
        self->_pairDeferredToFogHub = NO;
        if (self->_pairAlert != nil) {
            UIAlertController* alert = self->_pairAlert;
            self->_pairAlert = nil;
            [alert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
        } else {
            [self displayPairingFailureDialog:message];
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized(self) {
            self->_activePairManager = nil;
        }
        if (self->_pairCancelledByUser) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
            self->_pairAlert = nil;
            return;
        }
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;
        self->_selectedHost.pairState = PairStatePaired;
        
        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;
        
        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

// На iOS 26 пустая кнопка остаётся видимой подложкой, поэтому убираем «Select New Host» с панели.
- (void)rebuildRightBarItems:(BOOL)showUpButton {
#if !TARGET_OS_TV
    NSMutableArray* items = [NSMutableArray array];
    if (_fogHubButton != nil) [items addObject:_fogHubButton];
    if (showUpButton && _upButtonStrong != nil && [FHMoonlightBridge shared].returnToFogHub == nil) {
        [items addObject:_upButtonStrong];
    }
    self.navigationItem.rightBarButtonItems = items;
#endif
}

- (void)disableUpButton {
#if !TARGET_OS_TV
    [self->_upButtonStrong setTitle:nil];
    [self rebuildRightBarItems:NO];
#endif
}

- (void)enableUpButton {
#if !TARGET_OS_TV
    [self->_upButtonStrong setTitle:@"Select New Host"];
    [self rebuildRightBarItems:YES];
#endif
}

- (void)updateTitle {
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"Searching for PCs on your network...";
    }
    else {
        self.title = @"Select Host";
    }
}

- (void)alreadyPaired {
    BOOL usingCachedAppList = false;
    
    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }
    
    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }
            
            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
#if !TARGET_OS_TV
            [self refreshActiveFogHubSession];
#endif
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];
        
        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];
        
        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Соединение прервано"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addHelpOptionToDialog:applistAlert];
                [applistAlert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, ^(UIAlertAction* action) {
#if !TARGET_OS_TV
                    if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
#endif
                })];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                
                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: nil];
#if !TARGET_OS_TV
                if (!usingCachedAppList) {
                    [self refreshActiveFogHubSession];
                }
#endif
            });
        }
    });
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;
            
            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}
    
- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];
    
    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }
    
    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;
        
        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.
                
                [newHostAppList removeObject:app];
                
                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];
                
                break;
            }
        }
        
        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);
    
    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];
    
    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
#if TARGET_OS_TV
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif
    
    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _selectedHost = nil;
    _sortedAppList = nil;
#if !TARGET_OS_TV
    _fogHubSessionToken++;
    _activeFogHubSession = nil;
    _isFogHubHostSession = NO;
    _gamepadAppIndex = 0;
#endif
    
    [self updateTitle];
    [self disableUpButton];
    
    [self.collectionView reloadData];
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self.collectionView setContentOffset:CGPointMake(-self.collectionView.adjustedContentInset.left, -self.collectionView.adjustedContentInset.top) animated:NO];
    }
#endif
    [self.view addSubview:hostScrollView];
    [self layoutHostScrollView];
#if !TARGET_OS_TV
    [self refreshGamepadFocusHighlight];
#endif
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.collectionView reloadData];
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Ошибка сети"
                                                                   message:@"Не удалось определить адрес игрового ПК."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
    
    Log(LOG_D, @"Clicked host: %@", host.name);
#if !TARGET_OS_TV
    if (_selectedHost != host) {
        _fogHubSessionToken++;
        _activeFogHubSession = nil;
        _isFogHubHostSession = NO;
        _gamepadAppIndex = 0;
    }
#endif
    _selectedHost = host;
    [self updateTitle];
    [self enableUpButton];
    [self disableNavigation];
    
#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif
    
    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && view != nil) {
        [self alreadyPaired];
        return;
    }
    
    [self showLoadingFrame: ^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Ограничиваем ожидание 15 секундами, иначе при остановленном discovery спиннер зависнет.
            int waitedSeconds = 0;
            while (host.state == StateUnknown && waitedSeconds++ < 15) {
                sleep(1);
            }
            
            if (host.state == StateOffline || host.state == StateUnknown) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }
            
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
            
            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];
            
            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    
                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Не удалось подключиться"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [applistAlert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
                    
                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];
                    
                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    @synchronized(self) {
                        self->_pairCancelledByUser = NO;
                        self->_activePairManager = pMan;
                    }
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    }];
}

- (UIViewController*) activeViewController {
    UIViewController *topController = [UIApplication sharedApplication].keyWindow.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;
    
    switch (host.state) {
        case StateOffline:
            message = @"Offline";
            break;
            
        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"Online - Paired";
            }
            else {
                message = @"Online - Not Paired";
            }
            break;
        
        case StateUnknown:
            message = @"Connecting";
            break;
            
        default:
            break;
    }
    
    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:FHMakeAlertAction(@"Wake PC", UIAlertActionStyleDefault, ^(UIAlertAction* action){
            UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-On-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
            [wolAlert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
            if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
                wolAlert.message = @"Host MAC unknown, unable to send WOL Packet";
            } else {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [WakeOnLanManager wakeHost:host];
                });
                wolAlert.message = @"Successfully sent wake-up request. It may take a few moments for the PC to wake. If it never wakes up, ensure it's properly configured for Wake-on-LAN.";
            }
            [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
        })];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:FHMakeAlertAction(@"View All Apps", UIAlertActionStyleDefault, ^(UIAlertAction* action){
            self->_showHiddenApps = YES;
            [self hostClicked:host view:view];
        })];
        
#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction fh_actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
            }]];
        }
#endif
    }
    [longClickAlert addAction:FHMakeAlertAction(@"Test Network", UIAlertActionStyleDefault, ^(UIAlertAction* action) {
        [self showLoadingFrame:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Perform the network test on a GCD worker thread. It may take a while.
                unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        NSString* message;
                        
                        if (portTestResult == 0) {
                            message = @"This network does not appear to be blocking Moonlight. If you still have trouble connecting, check your PC's firewall settings.\n\nVisit the Moonlight Setup Guide on GitHub for additional setup help and troubleshooting steps.";
                        }
                        else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                            message = @"The network test could not be performed because none of Moonlight's connection testing servers were reachable. Check your Internet connection or try again later.";
                        }
                        else {
                            char blockedPorts[512];
                            LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                            message = [NSString stringWithFormat:@"Your current network connection seems to be blocking Moonlight. Streaming may not work while connected to this network.\n\nThe following network ports were blocked:\n%s", blockedPorts];
                        }
                        
                        UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Network Test Complete" message:message preferredStyle:UIAlertControllerStyleAlert];
                        [netTestAlert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
                        [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                    }];
                });
            });
        }];
    })];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction fh_actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ"];
        }]];
        [longClickAlert addAction:[UIAlertAction fh_actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
        }]];
    }
#endif
    [longClickAlert addAction:FHMakeAlertAction(@"Remove Host", UIAlertActionStyleDestructive, ^(UIAlertAction* action) {
        [self->_discMan removeHostFromDiscovery:host];
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
        @synchronized(hostList) {
            [hostList removeObject:host];
            [self updateAllHosts:[hostList allObjects]];
        }
        
    })];
    [longClickAlert addAction:FHMakeAlertAction(@"Cancel", UIAlertActionStyleCancel, nil)];
    
    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;
    
    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

- (void) addHostClicked {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:@"If Moonlight doesn't find your local gaming PC automatically,\nenter the IP address of your PC" preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:FHMakeAlertAction(@"Cancel", UIAlertActionStyleCancel, nil)];
    [alertController addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, ^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        [self addHostWithAddress:hostAddress];
    })];
    [alertController addTextFieldWithConfigurationHandler:nil];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) addHostWithAddress:(NSString*)hostAddress {
    [self showLoadingFrame:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                if (host != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            @synchronized(hostList) {
                                [hostList addObject:host];
                            }
                            [self updateHosts];
                        }];
                    });
                } else {
                    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                            ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                    if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                        error = [error stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
                    }
                    
                    UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Add Host Manually" message:error preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:hostNotFoundAlert];
                    [hostNotFoundAlert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                        }];
                    });
                }
            }];
        });
    }];
}


- (void) prepareToStreamApp:(TemporaryApp *)app {
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;
    
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];
    
    _streamConfig.frameRate = [streamSettings.framerate intValue];
    if (@available(iOS 10.3, *)) {
        // Don't stream more FPS than the display can show
        if (_streamConfig.frameRate > [UIScreen mainScreen].maximumFramesPerSecond) {
            _streamConfig.frameRate = (int)[UIScreen mainScreen].maximumFramesPerSecond;
            Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
        }
    }
    
    _streamConfig.height = [streamSettings.height intValue];
    _streamConfig.width = [streamSettings.width intValue];
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif
    
    _streamConfig.bitRate = [streamSettings.bitrate intValue];
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
    NSInteger frameBufferDepth = streamSettings.frameBufferDepth;
    if (frameBufferDepth < 0 || frameBufferDepth > 3) {
        frameBufferDepth = streamSettings.useFramePacing ? 1 : 0;
    }
    _streamConfig.frameBufferDepth = (int)frameBufferDepth;
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;
    
    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];
    
    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);
    
    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }
    
    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    
    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AUTO:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) &&
                (app.host.serverCodecModeSupport & SCM_MASK_AV1) != 0) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
            
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through
            
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through
            
        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }
    
    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
        
        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }
    
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0 &&
        (streamSettings.preferredCodec != CODEC_PREF_AUTO || (app.host.serverCodecModeSupport & SCM_AV1_MAIN10) != 0)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif

    TemporaryApp* currentApp = [self findRunningApp:app.host];
    
    NSString* message;
    
    if (currentApp == nil || [app.id isEqualToString:currentApp.id]) {
        if (app.hidden) {
            message = @"Hidden";
        }
        else {
            message = @"";
        }
    }
    else {
        message = [NSString stringWithFormat:@"%@ is currently running", currentApp.name];
    }
    
    UIAlertController* alertController = [UIAlertController
                                          alertControllerWithTitle: app.name
                                          message:message
                                          preferredStyle:UIAlertControllerStyleActionSheet];
    
    [alertController addAction:FHMakeAlertAction(currentApp == nil ? @"Launch App" : ([app.id isEqualToString:currentApp.id] ? @"Resume App" : @"Resume Running App"), UIAlertActionStyleDefault, ^(UIAlertAction* action){
        if (currentApp != nil) {
            Log(LOG_I, @"Resuming application: %@", currentApp.name);
            [self prepareToStreamApp:currentApp];
        }
        else {
            Log(LOG_I, @"Launching application: %@", app.name);
            [self prepareToStreamApp:app];
        }

        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    })];
    
    if (currentApp != nil) {
        [alertController addAction:FHMakeAlertAction([app.id isEqualToString:currentApp.id] ? @"Quit App" : @"Quit Running App and Start", UIAlertActionStyleDestructive, ^(UIAlertAction* action){
                                        Log(LOG_I, @"Quitting application: %@", currentApp.name);
                                        [self showLoadingFrame: ^{
                                            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                                                HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
                                                HttpResponse* quitResponse = [[HttpResponse alloc] init];
                                                HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];
                                                
                                                // Exempt this host from discovery while handling the quit operation
                                                [self->_discMan pauseDiscoveryForHost:app.host];
                                                [hMan executeRequestSynchronously:quitRequest];
                                                if (quitResponse.statusCode == 200) {
                                                    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                                                    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                                                        fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                                                    if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                                                        // On newer GFE versions, the quit request succeeds even though the app doesn't
                                                        // really quit if another client tries to kill your app. We'll patch the response
                                                        // to look like the old error in that case, so the UI behaves.
                                                        quitResponse.statusCode = 599;
                                                    }
                                                    else if ([serverInfoResp isStatusOk]) {
                                                        // Update the host object with this info
                                                        [serverInfoResp populateHost:app.host];
                                                    }
                                                }
                                                [self->_discMan resumeDiscoveryForHost:app.host];

                                                // If it fails, display an error and stop the current operation
                                                if (quitResponse.statusCode != 200) {
                                                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Не удалось закрыть игру"
                                                                                                message:@"Не получилось закрыть приложение на удалённом ПК. Если оно запущено с другого устройства, закройте его там."
                                                                                         preferredStyle:UIAlertControllerStyleAlert];
                                                    [alert addAction:FHMakeAlertAction(@"OK", UIAlertActionStyleDefault, nil)];
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        [self updateAppsForHost:app.host];
                                                        [self hideLoadingFrame: ^{
                                                            [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                                                        }];
                                                    });
                                                }
                                                else {
                                                    app.host.currentGame = @"0";
                                                    dispatch_async(dispatch_get_main_queue(), ^{
                                                        // If it succeeds and we're to start streaming, segue to the stream
                                                        if (![app.id isEqualToString:currentApp.id]) {
                                                            [self prepareToStreamApp:app];
                                                            [self hideLoadingFrame: ^{
                                                                [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                                                            }];
                                                        }
                                                        else {
                                                            // Otherwise, just hide the loading icon
                                                            [self hideLoadingFrame:nil];
                                                        }
                                                    });
                                                }
                                            });
                                        }];
                                        
                                    })];
    }

    if (currentApp == nil || ![app.id isEqualToString:currentApp.id] || app.hidden) {
        [alertController addAction:FHMakeAlertAction(app.hidden ? @"Show App" : @"Hide App",
                                                       app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive,
                                                       ^(UIAlertAction* action) {
            app.hidden = !app.hidden;
            [self updateAppEntry:app forHost:app.host];
            
            // Don't call updateAppsForHost because that will nuke this
            // app immediately if we're not showing hidden apps.
        })];
    }
    
    [alertController addAction:FHMakeAlertAction(@"Cancel", UIAlertActionStyleCancel, nil)];

    // these two lines are required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;
    
    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);
    
    [_appManager stopRetrieving];
    
#if !TARGET_OS_TV
    if (currentPosition != FrontViewPositionLeft) {
        // This must not be animated because we need the position
        // to change (and notify our callback to save settings data)
        // before we call prepareToStreamApp.
        [[self revealViewController] revealToggleAnimated:NO];
    }
#endif
    
    if ([self findRunningApp:app.host]) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
    } else {
        [self prepareToStreamApp:app];
        [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
    }
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if !TARGET_OS_TV
- (void)revealController:(SWRevealViewController *)revealController didMoveToPosition:(FrontViewPosition)position {
    // If we moved back to the center position, we should save the settings
    if (position == FrontViewPositionLeft) {
        [(SettingsViewController*)[revealController rearViewController] saveSettings];
    }
    
    currentPosition = position;
}
#endif

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (@available(iOS 11.0, *)) {
        if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
            view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
        }
#if !TARGET_OS_TV
        else {
            view.contentInset = UIEdgeInsetsZero;
        }
#endif
    }
}

- (void)layoutHostScrollView {
#if !TARGET_OS_TV
    if (hostScrollView == nil) {
        return;
    }
    CGFloat top = self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height;
    if (@available(iOS 11.0, *)) {
        top = MAX(top, self.view.safeAreaInsets.top);
    }
    CGRect frame = CGRectMake(0, top, self.view.bounds.size.width, self.view.bounds.size.height / 2);
    if (CGRectEqualToRect(frame, hostScrollView.frame)) {
        return;
    }
    hostScrollView.frame = frame;
    if (hostScrollView.superview != nil) {
        [self updateHosts];
    }
#endif
}

- (void)updateRevealDrawerWidth {
#if !TARGET_OS_TV
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal == nil) {
        return;
    }
    CGFloat containerWidth = reveal.view.bounds.size.width;
    if (containerWidth <= 0) {
        containerWidth = self.view.bounds.size.width;
    }
    if (containerWidth <= 0) {
        return;
    }
    if (containerWidth < 570.0) {
        reveal.rearViewRevealWidth = containerWidth;
        reveal.rearViewRevealOverdraw = 0.0f;
    } else {
        reveal.rearViewRevealWidth = 510.0f;
        reveal.rearViewRevealOverdraw = 60.0f;
    }
#endif
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateRevealDrawerWidth];
    [self layoutHostScrollView];
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    
    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
}

#if !TARGET_OS_TV
- (void)showFogHub {
    void (^returnBlock)(void) = [FHMoonlightBridge shared].returnToFogHub;
    if (returnBlock) {
        returnBlock();
        return;
    }
    [FHViewController presentFrom:self];
}

- (void)openSettingsTapped:(id)sender {
    void (^openSettings)(void) = [FHMoonlightBridge shared].openMoonlightSettings;
    if (openSettings) {
        openSettings();
        return;
    }
    [self.revealViewController revealToggle:sender];
}

// На iOS 13+ цвет панели задаётся через UINavigationBarAppearance.
- (void)applyFogHubNavigationBarAppearance {
    UINavigationBar* bar = self.navigationController.navigationBar;
    if (bar == nil) {
        return;
    }
    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance* appearance = [[UINavigationBarAppearance alloc] init];
        [appearance configureWithOpaqueBackground];
        appearance.backgroundColor = self.view.backgroundColor ?: [UIColor darkGrayColor];
        appearance.shadowColor = [UIColor clearColor];
        appearance.titleTextAttributes = @{NSForegroundColorAttributeName: [UIColor whiteColor]};
        bar.standardAppearance = appearance;
        bar.scrollEdgeAppearance = appearance;
        bar.compactAppearance = appearance;
        if (@available(iOS 15.0, *)) {
            bar.compactScrollEdgeAppearance = appearance;
        }
    }
    else {
        bar.barTintColor = self.view.backgroundColor;
    }
}

- (NSArray<NSString*>*)fogHubAddressesForHost:(TemporaryHost*)host {
    NSMutableArray<NSString*>* result = [NSMutableArray array];
    NSArray* candidates = @[host.activeAddress ?: @"", host.address ?: @"", host.externalAddress ?: @"",
                            host.localAddress ?: @"", host.ipv6Address ?: @""];
    for (NSString* addr in candidates) {
        if (addr.length > 0 && ![result containsObject:addr]) {
            [result addObject:addr];
        }
    }
    return result;
}

// Только GET: проверяем активную сессию FogHub, чтобы показать карточку завершения.
- (void)refreshActiveFogHubSession {
    TemporaryHost* host = _selectedHost;
    if (host == nil || ![FHClient shared].hasStoredAuth) {
        return;
    }
    NSArray<NSString*>* addresses = [self fogHubAddressesForHost:host];
    if (addresses.count == 0) {
        return;
    }
    NSUInteger token = ++_fogHubSessionToken;
    __weak MainFrameViewController* weakSelf = self;
    [[FHClient shared] resolveActiveSessionForHostAddresses:addresses completion:^(FHSession * _Nullable session) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MainFrameViewController* strongSelf = weakSelf;
            if (strongSelf == nil || token != strongSelf->_fogHubSessionToken || strongSelf->_selectedHost != host) {
                return;
            }
            FHSession* active = (session != nil && session.sessionId > 0) ? session : nil;
            FHSession* previous = strongSelf->_activeFogHubSession;
            BOOL changed = (active == nil) != (previous == nil) ||
                           (active != nil && previous != nil && active.sessionId != previous.sessionId);
            strongSelf->_activeFogHubSession = active;
            if (changed) {
                if (strongSelf->_sortedAppList != nil) {
                    [strongSelf updateAppsForHost:host];
                } else {
                    [strongSelf.collectionView reloadData];
                }
            }
        });
    }];
}

// Apollo отдаёт встроенную запись как «Virtual Display» (картинка virtual_desktop.png), Sunshine — «Desktop».
// Сравниваем по имени без регистра, диакритики и разделителей.
static BOOL FHIsDesktopApp(TemporaryApp* app) {
    NSString* folded = [app.name stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                                                     locale:nil];
    if (folded.length == 0) {
        return NO;
    }
    NSCharacterSet* separators = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    NSString* key = [[folded componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@""];
    for (NSString* marker in @[@"desktop", @"рабочийстол", @"virtualdisplay", @"virtualmonitor"]) {
        if ([key containsString:marker]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isFogHubHost:(TemporaryHost*)host {
    if (host == nil) {
        return NO;
    }
    if ((_activeFogHubSession != nil || _isFogHubHostSession) && host == _selectedHost) {
        return YES;
    }
    for (NSString* addr in [self fogHubAddressesForHost:host]) {
        if ([[FHClient shared] pcIdForMoonlightAddress:addr] > 0) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)hasActiveFogHubSessionForSelectedHost {
    return _selectedHost != nil && _activeFogHubSession != nil;
}

- (BOOL)showsFogHubEndSessionCard {
    return [self hasActiveFogHubSessionForSelectedHost] && _sortedAppList != nil;
}

- (UIView*)fogHubEndSessionCardWithSize:(CGSize)size {
    UIButton* card = [UIButton buttonWithType:UIButtonTypeCustom];
    card.frame = CGRectMake(0, 0, size.width, size.height);
    card.tag = kFHEndSessionCardTag;
    card.backgroundColor = [UIColor colorWithRed:0.55 green:0.12 blue:0.12 alpha:1.0];
    card.clipsToBounds = YES;
    card.isAccessibilityElement = YES;
    card.accessibilityLabel = @"Завершить сессию FogHub";
    card.accessibilityTraits = UIAccessibilityTraitButton;

    CGFloat iconSide = size.width / 2.5;
    UIImageView* icon = [[UIImageView alloc] initWithFrame:CGRectMake((size.width - iconSide) / 2, size.height * 0.2, iconSide, iconSide)];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = [UIColor whiteColor];
    icon.userInteractionEnabled = NO;
    if (@available(iOS 13.0, *)) {
        icon.image = [UIImage systemImageNamed:@"power"];
    }
    [card addSubview:icon];

    CGFloat padding = 4;
    CGFloat labelY = CGRectGetMaxY(icon.frame) + padding;
    UILabel* label = [[UILabel alloc] initWithFrame:CGRectMake(padding, labelY, size.width - 2 * padding, size.height - labelY - padding)];
    label.text = @"Завершить сессию";
    label.textColor = [UIColor whiteColor];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.7;
    label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    label.userInteractionEnabled = NO;
    [card addSubview:label];

    [card addTarget:self action:@selector(fogHubEndSessionCardTapped:) forControlEvents:UIControlEventPrimaryActionTriggered];
    return card;
}

// Запрос session/close идёт без автоповтора и только после подтверждения в confirmCloseSession.
- (void)fogHubEndSessionCardTapped:(id)sender {
    FHSession* session = _activeFogHubSession;
    if (session == nil) {
        return;
    }
    NSInteger sessionId = session.sessionId;
    __weak MainFrameViewController* weakSelf = self;
    [FHActions confirmCloseSession:session from:[self activeViewController] completion:^(BOOL ok) {
        MainFrameViewController* strongSelf = weakSelf;
        if (strongSelf == nil || !ok) {
            return;
        }
        if (strongSelf->_activeFogHubSession != nil && strongSelf->_activeFogHubSession.sessionId == sessionId) {
            [strongSelf showHostSelectionView];
            void (^returnBlock)(void) = [FHMoonlightBridge shared].returnToFogHub;
            if (returnBlock) {
                returnBlock();
            }
        }
    }];
}

- (TemporaryHost*)fhHostForAddress:(NSString*)address {
    @synchronized(hostList) {
        for (TemporaryHost* h in hostList) {
            if ([h.address isEqualToString:address] || [h.activeAddress isEqualToString:address] ||
                [h.externalAddress isEqualToString:address] || [h.localAddress isEqualToString:address]) {
                return h;
            }
        }
    }
    return nil;
}

- (void)setUpFogHubBridge {
    __weak MainFrameViewController* weakMain = self;
    FHMoonlightBridge* bridge = [FHMoonlightBridge shared];
    bridge.clientCert = _clientCert;
    // Если хост уже сохранён с тем же uuid, discoverHost обновляет его адрес и возвращает nil.
    bridge.discover = ^(NSString* address, void (^done)(TemporaryHost*, NSString*)) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MainFrameViewController* m = weakMain;
            if (m == nil) { done(nil, @"Moonlight closed"); return; }
            [m->_discMan discoverHost:address withCallback:^(TemporaryHost* host, NSString* error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    MainFrameViewController* m2 = weakMain;
                    if (host != nil) {
                        @synchronized(hostList) { [hostList addObject:host]; }
                        [m2 updateHosts];
                        done(host, nil);
                        return;
                    }
                    TemporaryHost* existing = [m2 fhHostForAddress:address];
                    if (existing != nil) { done(existing, nil); return; }
                    done(nil, error);
                });
            }];
        });
    };
    bridge.pauseDiscovery = ^{   // Вызывается вне главного потока и ждёт остановки discovery.
        MainFrameViewController* m = weakMain;
        if (m == nil) return;
        @synchronized(m) {
            m->_fogHubDiscoveryPaused = YES;
        }
        [m->_discMan stopDiscoveryBlocking];
    };
    bridge.resumeDiscovery = ^{
        MainFrameViewController* m = weakMain;
        if (m == nil) return;
        BOOL activePair = NO;
        @synchronized(m) {
            m->_fogHubDiscoveryPaused = NO;
            activePair = (m->_activePairManager != nil);
        }
        if (!m->_background && !activePair) [m->_discMan startDiscovery];
    };
    bridge.hostPaired = ^(TemporaryHost* host) {
        MainFrameViewController* m = weakMain;
        if (m == nil) return;
        @synchronized(hostList) { [hostList addObject:host]; }
        [[[DataManager alloc] init] updateHost:host];
        [m updateHosts];
    };
    bridge.cancelPendingPair = ^{
        MainFrameViewController* m = weakMain;
        if (m == nil) return;
        m->_pairCancelledByUser = YES;
        m->_pairDeferredToFogHub = NO;
        [m cancelActivePairing];
        BOOL paused = NO;
        @synchronized(m) { paused = m->_fogHubDiscoveryPaused; }
        if (!m->_background && !paused) [m->_discMan startDiscovery];
        if (m->_selectedHost != nil && m->_selectedHost.pairState != PairStatePaired) {
            [m showHostSelectionView];
        }
    };
    // Закрываем весь модальный стек FogHub от корня окна, чтобы список приложений не оказался под ним.
    bridge.openHost = ^(TemporaryHost* host) {
        MainFrameViewController* m = weakMain;
        if (m == nil || host == nil) return;
        UIViewController* root = m.view.window.rootViewController ?: [UIApplication sharedApplication].keyWindow.rootViewController;
        NSUInteger depth = 0;
        for (UIViewController* vc = root.presentedViewController; vc != nil; vc = vc.presentedViewController) depth++;
        [[FHDiagLog shared] add:@"moonlight" text:[NSString stringWithFormat:@"Открыть ПК «%@»: закрываю экранов FogHub: %lu, затем список приложений",
                                                   host.name ?: @"?", (unsigned long)depth]];
        m->_openingHostFromFogHub = YES;
        void (^open)(void) = ^{
            MainFrameViewController* m2 = weakMain;
            if (m2 == nil) return;
            m2->_openingHostFromFogHub = NO;
            void (^showBlock)(void) = [FHMoonlightBridge shared].showMoonlight;
            if (showBlock) {
                showBlock();
            }
            if (m2.navigationController.topViewController != m2) [m2.navigationController popToViewController:m2 animated:NO];
            [[FHDiagLog shared] add:@"moonlight" text:[NSString stringWithFormat:@"openHostFromFogHub «%@» (state %d, pair %d, apps %lu)",
                                                       host.name ?: @"?", (int)host.state, (int)host.pairState, (unsigned long)host.appList.count]];
            [m2 openHostFromFogHub:host];
        };
        if (root.presentedViewController != nil) [root dismissViewControllerAnimated:YES completion:open];
        else open();
    };
    bridge.hostForAddress = ^TemporaryHost*(NSString* address) {
        return [weakMain fhHostForAddress:address];
    };
}

- (void)openHostFromFogHub:(TemporaryHost*)host {
    if (host == nil) return;
    Log(LOG_D, @"Opening FogHub host: %@", host.name);
    if (_selectedHost != host) {
        _gamepadAppIndex = 0;
    }
    _selectedHost = host;
    _isFogHubHostSession = YES;
    [self updateTitle];
    [self enableUpButton];
    [self disableNavigation];

    if (host.state == StateOnline && host.pairState == PairStatePaired && host.serverCert != nil && host.appList.count > 0) {
        [self alreadyPaired];
        return;
    }

    [self showLoadingFrame:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];

            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp
                                                                withUrlRequest:[hMan newServerInfoRequest:false]
                                                                 fallbackError:401
                                                               fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];

            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info for FogHub host: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    UIAlertController* errAlert = [UIAlertController alertControllerWithTitle:@"Не удалось подключиться"
                                                                                      message:serverInfoResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                    [errAlert addAction:[UIAlertAction fh_actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
                        if ([FHMoonlightBridge shared].returnToFogHub) [FHMoonlightBridge shared].returnToFogHub();
                    }]];
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                        [[self activeViewController] presentViewController:errAlert animated:YES completion:nil];
                    }];
                    host.state = StateOffline;
                });
                return;
            }

            host.state = StateOnline;
            [serverInfoResp populateHost:host];
            if (host.pairState == PairStatePaired && host.serverCert != nil) {
                Log(LOG_I, @"Already Paired (FogHub openHost)");
                [self alreadyPaired];
            } else {
                Log(LOG_I, @"Trying to pair (FogHub openHost)");
                [self->_discMan stopDiscoveryBlocking];
                PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                @synchronized(self) {
                    self->_pairCancelledByUser = NO;
                    self->_activePairManager = pMan;
                }
                [self->_opQueue addOperation:pMan];
            }
        });
    }];
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];
        
#if !TARGET_OS_TV
    _hostViewMap = [NSMapTable weakToStrongObjectsMapTable];

    UIBarButtonItem* settingsItem = [FHGamepadGlyphView barButtonItemWithTitle:@"Настройки"
                                                                   systemImage:nil
                                                                 gamepadAction:FHGamepadActionRefresh
                                                                        target:self
                                                                      selector:@selector(openSettingsTapped:)];
    settingsItem.accessibilityLabel = @"Настройки стрима";
    _settingsButtonStrong = settingsItem;
    self.navigationItem.leftBarButtonItem = settingsItem;
    _settingsButton = settingsItem;
    if (self.revealViewController != nil) {
        self.revealViewController.panGestureRecognizer.enabled = NO;
    }

    UIBarButtonItem* upItem = [FHGamepadGlyphView barButtonItemWithTitle:@"Select New Host"
                                                             systemImage:nil
                                                           gamepadAction:FHGamepadActionBack
                                                                  target:self
                                                                selector:@selector(showHostSelectionView)];
    _upButtonStrong = upItem;
    _upButton = upItem;

    _fogHubButton = [FHGamepadGlyphView barButtonItemWithTitle:@"FogHub"
                                                   systemImage:nil
                                                 gamepadAction:FHGamepadActionMenu
                                                        target:self
                                                      selector:@selector(showFogHub)];
    _fogHubButton.accessibilityLabel = @"FogHub: облачные ПК";
    [self disableUpButton];
    [self setUpFogHubBridge];
    __weak MainFrameViewController* weakMain = self;
    [FHActions setAddHostHandler:^(NSString* address) {
        MainFrameViewController* strongMain = weakMain;
        if (strongMain == nil) return;
        void (^runAdd)(void) = ^{
            MainFrameViewController* s = weakMain;
            if (s == nil) return;
            if (s.presentedViewController != nil) {
                [s dismissViewControllerAnimated:YES completion:^{
                    void (^showBlock)(void) = [FHMoonlightBridge shared].showMoonlight;
                    if (showBlock) showBlock();
                    [s addHostWithAddress:address];
                }];
            } else {
                void (^showBlock)(void) = [FHMoonlightBridge shared].showMoonlight;
                if (showBlock) showBlock();
                [s addHostWithAddress:address];
            }
        };
        if ([strongMain->_loadingFrame isShown]) {
            [strongMain hideLoadingFrame:runAdd];
        } else {
            runAdd();
        }
    }];
    
    // Set the gesture
    [self.view addGestureRecognizer:self.revealViewController.panGestureRecognizer];
    
    // Get callbacks associated with the viewController
    [self.revealViewController setDelegate:self];
    
    // Disable bounce-back on reveal VC otherwise the settings will snap closed
    // if the user drags all the way off the screen opposite the settings pane.
    self.revealViewController.bounceBackOnOverdraw = NO;
    [self updateRevealDrawerWidth];
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];
    
    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;
    
    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];
    
    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
#endif
    
    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];
    
    // Set the current position to the center
    currentPosition = FrontViewPositionLeft;
    
    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];
#if !TARGET_OS_TV
    [FHMoonlightBridge shared].clientCert = _clientCert;
#endif

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];
    
    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }
    
    _boxArtCache = [[NSCache alloc] init];
        
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = CGRectMake(0, self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height, self.view.frame.size.width, self.view.frame.size.height / 2);
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;
    
    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
#if !TARGET_OS_TV
    self.collectionView.multipleTouchEnabled = NO;
#else
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif
    
    [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];
        
    if ([hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
        [self.view addSubview:hostScrollView];
    }
}

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    
    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    BOOL pairingPaused = NO;
    BOOL activePair = NO;
    @synchronized(self) {
        pairingPaused = _fogHubDiscoveryPaused;
        activePair = (_activePairManager != nil);
    }
    if (!_background && !pairingPaused && !activePair && !_openingHostFromFogHub) {
        // This will kick off box art caching
        [self updateHosts];
        
        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];
        
        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad]) {
                matchingHost = host;
                break;
            }
        }
        
        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;
        
        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }
        
        if (matchingHost != nil && _selectedHost != matchingHost) {
            // Navigate to the host page
            [self hostClicked:matchingHost view:nil];
        }
    }
}

-(void)handleReturnToForeground
{
    _background = NO;
    
    [self beginForegroundRefresh];
    
    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;
    
    [_discMan stopDiscovery];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
    
    [self.navigationController setNavigationBarHidden:NO animated:YES];
    
    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
#if !TARGET_OS_TV
    [self applyFogHubNavigationBarAppearance];
#endif
    
    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
#if !TARGET_OS_TV
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(fh_gamepadStateDidChange)
                                                 name: FHGamepadServiceStateDidChangeNotification
                                               object: nil];
    [self refreshGamepadFocusHighlight];
#endif
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
#if !TARGET_OS_TV
    [self applyFogHubNavigationBarAppearance];
#endif
    
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];
    
    // Purge the box art cache
    [_boxArtCache removeAllObjects];
    
    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];
        
        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    NSMutableArray* quickActions = [[NSMutableArray alloc] init];
    
    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:nil
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }
    
    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
#if !TARGET_OS_TV
    [_hostViewMap removeAllObjects];
#endif
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
        for (TemporaryHost* comp in sortedHostList) {
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
#if !TARGET_OS_TV
            [_hostViewMap setObject:comp forKey:compView];
#endif
            
            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }
    
    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];
    
    // Update the title in case we now have a PC
    [self updateTitle];
    
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);
    
    [hostScrollView addSubview:addComp];
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
#if !TARGET_OS_TV
    [self refreshGamepadFocusHighlight];
#endif
}

- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding;
    
#if TARGET_OS_TV
    padding = 100;
#else
    padding = addComp.frame.size.width / 2;
#endif
    
    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;
    
    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData.length == 0) {
        // No box art on disk (or empty/corrupt file)
        return nil;
    }
    
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    if (source == NULL) {
        return nil;
    }
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    if (cgImage == NULL) {
        CFRelease(source);
        return nil;
    }
    
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);
    if (imageContext == NULL) {
        CGImageRelease(cgImage);
        CFRelease(source);
        return nil;
    }

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);
    
    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);
    if (outputImage == NULL) {
        CGContextRelease(imageContext);
        CGImageRelease(cgImage);
        CFRelease(source);
        return nil;
    }

    boxArt = [UIImage imageWithCGImage:outputImage];
    
    CGImageRelease(outputImage);
    CGContextRelease(imageContext);
    
    CGImageRelease(cgImage);
    CFRelease(source);
    
    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }
    
    _sortedAppList = [host.appList allObjects];
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareName:)];

#if !TARGET_OS_TV
    // То же условие, что и у карточки «Завершить сессию»: только при активной сессии FogHub.
    BOOL hideDesktop = [self hasActiveFogHubSessionForSelectedHost];
#else
    BOOL hideDesktop = NO;
#endif
    if (!_showHiddenApps || hideDesktop) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if ((_showHiddenApps || !app.hidden) && (!hideDesktop || !FHIsDesktopApp(app))) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }
    
    [hostScrollView removeFromSuperview];
    [self.collectionView reloadData];
#if !TARGET_OS_TV
    [self refreshGamepadFocusHighlight];
#endif
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];
    
#if !TARGET_OS_TV
    if ([self showsFogHubEndSessionCard] && indexPath.row == 0) {
        [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
        UIView* card = [self fogHubEndSessionCardWithSize:cell.bounds.size];
        [cell addSubview:card];
        UIBezierPath *cardShadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
        cell.layer.masksToBounds = NO;
        cell.layer.shadowColor = [UIColor blackColor].CGColor;
        cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
        cell.layer.shadowOpacity = 0.5f;
        cell.layer.shadowPath = cardShadowPath.CGPath;
        cell.layer.borderWidth = 1;
        cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
        cell.exclusiveTouch = YES;
        BOOL shouldHighlight = [self shouldShowGamepadFocus] && (_selectedHost != nil) && (indexPath.row == _gamepadAppIndex);
        [FHGamepadService applyFocusHighlight:shouldHighlight toView:card cornerRadius:12.0];
        return cell;
    }
    NSInteger appIndex = indexPath.row - ([self showsFogHubEndSessionCard] ? 1 : 0);
#else
    NSInteger appIndex = indexPath.row;
#endif
    TemporaryApp* app = _sortedAppList[appIndex];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];
    
    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }
    
    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];
    
    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;
    
#if !TARGET_OS_TV
    cell.layer.borderWidth = 1;
    cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
    cell.exclusiveTouch = YES;
    BOOL shouldHighlight = [self shouldShowGamepadFocus] && (_selectedHost != nil) && (indexPath.row == _gamepadAppIndex);
    [FHGamepadService applyFocusHighlight:shouldHighlight toView:appView cornerRadius:12.0];
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 1; // App collection only
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (_selectedHost != nil && _sortedAppList != nil) {
#if !TARGET_OS_TV
        return _sortedAppList.count + ([self showsFogHubEndSessionCard] ? 1 : 0);
#else
        return _sortedAppList.count;
#endif
    }
    else {
        return 0;
    }
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    
    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#if !TARGET_OS_TV
- (BOOL)shouldAutorotate {
    return YES;
}
#endif

- (void) setNavigationButtonsEnabled:(BOOL)enabled {
    void (^applyItem)(UIBarButtonItem*) = ^(UIBarButtonItem* item) {
        if (item == nil) return;
        item.enabled = enabled;
        if ([item.customView isKindOfClass:[UIControl class]]) {
            ((UIControl*)item.customView).enabled = enabled;
            item.customView.alpha = enabled ? 1.0 : 0.45;
        }
    };
    for (UIBarButtonItem* item in self.navigationItem.rightBarButtonItems) {
        applyItem(item);
    }
    for (UIBarButtonItem* item in self.navigationItem.leftBarButtonItems) {
        applyItem(item);
    }
    UINavigationItem* topItem = self.navigationController.navigationBar.topItem;
    if (topItem != nil && topItem != self.navigationItem) {
        for (UIBarButtonItem* item in topItem.rightBarButtonItems) {
            applyItem(item);
        }
        for (UIBarButtonItem* item in topItem.leftBarButtonItems) {
            applyItem(item);
        }
    }
#if !TARGET_OS_TV
    applyItem(_fogHubButton);
    applyItem(_upButtonStrong);
    applyItem(_settingsButtonStrong);
#endif
}

- (void) disableNavigation {
    [self setNavigationButtonsEnabled:NO];
}

- (void) enableNavigation {
    [self setNavigationButtonsEnabled:YES];
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    
#if !TARGET_OS_TV
    if (context.previouslyFocusedView != nil) {
        [FHGamepadService applyFocusHighlight:NO toView:context.previouslyFocusedView cornerRadius:0.0];
    }
    if ([FHGamepadService shared].isConnected && context.nextFocusedView != nil) {
        [FHGamepadService applyFocusHighlight:YES toView:context.nextFocusedView cornerRadius:12.0];
    }
#endif
}

#if !TARGET_OS_TV
#pragma mark - Навигация геймпадом

- (BOOL)shouldShowGamepadFocus {
    if (![FHGamepadService shared].isConnected) {
        return NO;
    }
    if (self.revealViewController != nil && self.revealViewController.frontViewPosition != FrontViewPositionLeft) {
        return NO;
    }
    return YES;
}

- (NSArray<UIComputerView*>*)visibleHostViews {
    NSMutableArray<UIComputerView*>* views = [NSMutableArray array];
    for (UIView* sub in hostScrollView.subviews) {
        if ([sub isKindOfClass:[UIComputerView class]] && !sub.hidden && sub.alpha > 0.01) {
            [views addObject:(UIComputerView*)sub];
        }
    }
    [views sortUsingComparator:^NSComparisonResult(UIComputerView* a, UIComputerView* b) {
        if (a.frame.origin.x < b.frame.origin.x) return NSOrderedAscending;
        if (a.frame.origin.x > b.frame.origin.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return views;
}

- (nullable UIView*)focusTargetViewForCollectionCell:(UICollectionViewCell*)cell {
    for (UIView* sub in cell.subviews) {
        if ([sub isKindOfClass:[UIAppView class]] || sub.tag == kFHEndSessionCardTag) {
            return sub;
        }
    }
    return nil;
}

- (void)refreshGamepadFocusHighlight {
    BOOL active = [self shouldShowGamepadFocus];

    NSArray<UIComputerView*>* hostViews = [self visibleHostViews];
    if (hostViews.count > 0) {
        if (_gamepadHostIndex < 0 || _gamepadHostIndex >= (NSInteger)hostViews.count) {
            _gamepadHostIndex = MAX(0, MIN((NSInteger)hostViews.count - 1, _gamepadHostIndex));
        }
        BOOL highlightHost = active && (_selectedHost == nil);
        for (NSInteger i = 0; i < (NSInteger)hostViews.count; i++) {
            [FHGamepadService applyFocusHighlight:(highlightHost && i == _gamepadHostIndex)
                                           toView:hostViews[(NSUInteger)i]
                                     cornerRadius:12.0];
        }
    }

    NSInteger totalItems = [self collectionView:self.collectionView numberOfItemsInSection:0];
    if (totalItems > 0) {
        _gamepadAppIndex = MAX(0, MIN(totalItems - 1, _gamepadAppIndex));
    } else {
        _gamepadAppIndex = 0;
    }
    BOOL highlightApp = active && (_selectedHost != nil) && (totalItems > 0);
    for (UICollectionViewCell* cell in self.collectionView.visibleCells) {
        UIView* target = [self focusTargetViewForCollectionCell:cell];
        if (target == nil) continue;
        NSIndexPath* ip = [self.collectionView indexPathForCell:cell];
        BOOL focused = highlightApp && (ip != nil) && (ip.row == _gamepadAppIndex);
        [FHGamepadService applyFocusHighlight:focused toView:target cornerRadius:12.0];
    }
}

- (NSInteger)gamepadGridColumnCountForTotalItems:(NSInteger)totalItems {
    if (totalItems <= 1) {
        return 1;
    }
    [self.collectionView layoutIfNeeded];
    UICollectionViewLayout* layout = self.collectionView.collectionViewLayout;
    UICollectionViewLayoutAttributes* first = [layout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
    if (first != nil) {
        CGFloat firstY = CGRectGetMidY(first.frame);
        NSInteger cols = 1;
        NSInteger limit = MIN(totalItems, 32);
        for (NSInteger i = 1; i < limit; i++) {
            UICollectionViewLayoutAttributes* attr = [layout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0]];
            if (attr == nil || fabs(CGRectGetMidY(attr.frame) - firstY) > 4.0) {
                break;
            }
            cols++;
        }
        if (cols >= 1) {
            return cols;
        }
    }
    if ([layout isKindOfClass:[UICollectionViewFlowLayout class]]) {
        UICollectionViewFlowLayout* flow = (UICollectionViewFlowLayout*)layout;
        CGFloat avail = self.collectionView.bounds.size.width - flow.sectionInset.left - flow.sectionInset.right;
        CGFloat step = flow.itemSize.width + flow.minimumInteritemSpacing;
        if (step > 0.0) {
            return MAX(1, (NSInteger)floor((avail + flow.minimumInteritemSpacing) / step));
        }
    }
    return 1;
}

- (void)fh_gamepadStateDidChange {
    [self refreshGamepadFocusHighlight];
}

- (BOOL)fh_handleGamepadDirection:(FHGamepadDirection)direction {
    if ([_loadingFrame isShown]) {
        return NO;
    }

    if (_selectedHost == nil) {
        NSArray<UIComputerView*>* hostViews = [self visibleHostViews];
        if (hostViews.count == 0) {
            return NO;
        }
        NSInteger count = (NSInteger)hostViews.count;
        NSInteger next = MAX(0, MIN(count - 1, _gamepadHostIndex));
        if (direction == FHGamepadDirectionLeft || direction == FHGamepadDirectionUp) {
            next = MAX(0, next - 1);
        } else {
            next = MIN(count - 1, next + 1);
        }
        _gamepadHostIndex = next;
        [self refreshGamepadFocusHighlight];
        UIComputerView* focused = hostViews[(NSUInteger)next];
        [hostScrollView scrollRectToVisible:CGRectInset(focused.frame, -16.0, 0.0) animated:YES];
        return YES;
    }

    NSInteger totalItems = [self collectionView:self.collectionView numberOfItemsInSection:0];
    if (totalItems <= 0) {
        return NO;
    }

    NSInteger cols = [self gamepadGridColumnCountForTotalItems:totalItems];
    NSInteger current = MAX(0, MIN(totalItems - 1, _gamepadAppIndex));
    NSInteger next = current;

    switch (direction) {
        case FHGamepadDirectionLeft:
            if (current > 0) next = current - 1;
            break;
        case FHGamepadDirectionRight:
            if (current + 1 < totalItems) next = current + 1;
            break;
        case FHGamepadDirectionUp:
            if (current - cols >= 0) next = current - cols;
            break;
        case FHGamepadDirectionDown:
            if (current + cols < totalItems) {
                next = current + cols;
            } else if ((current / cols) < ((totalItems - 1) / cols)) {
                next = totalItems - 1;
            }
            break;
    }

    _gamepadAppIndex = next;
    NSIndexPath* targetIP = [NSIndexPath indexPathForItem:next inSection:0];
    [self.collectionView scrollToItemAtIndexPath:targetIP atScrollPosition:UICollectionViewScrollPositionNone animated:YES];
    [self refreshGamepadFocusHighlight];
    return YES;
}

- (nullable UIView*)sourceViewForAppIndex:(NSInteger)itemIndex {
    NSIndexPath* ip = [NSIndexPath indexPathForItem:itemIndex inSection:0];
    UICollectionViewCell* cell = [self.collectionView cellForItemAtIndexPath:ip];
    if (cell == nil) {
        [self.collectionView scrollToItemAtIndexPath:ip atScrollPosition:UICollectionViewScrollPositionNone animated:NO];
        [self.collectionView layoutIfNeeded];
        cell = [self.collectionView cellForItemAtIndexPath:ip];
    }
    UIView* target = (cell != nil) ? [self focusTargetViewForCollectionCell:cell] : nil;
    return target ?: cell ?: self.collectionView;
}

- (BOOL)fh_handleGamepadAction:(FHGamepadAction)action {
    if ([_loadingFrame isShown]) {
        return NO;
    }

    if (action == FHGamepadActionRefresh) {
        [self openSettingsTapped:nil];
        return YES;
    }
    if (action == FHGamepadActionMenu) {
        [self showFogHub];
        return YES;
    }
    if (action == FHGamepadActionBack) {
        if (_selectedHost != nil) {
            [self showHostSelectionView];
            if ([FHMoonlightBridge shared].returnToFogHub != nil) {
                [self showFogHub];
            }
            return YES;
        }
        return NO;
    }

    if (_selectedHost == nil) {
        NSArray<UIComputerView*>* hostViews = [self visibleHostViews];
        if (hostViews.count == 0) {
            return NO;
        }
        NSInteger idx = MAX(0, MIN((NSInteger)hostViews.count - 1, _gamepadHostIndex));
        UIComputerView* focused = hostViews[(NSUInteger)idx];
        if (action == FHGamepadActionConfirm) {
            [focused sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            return YES;
        }
        if (action == FHGamepadActionSecondary) {
            TemporaryHost* host = [_hostViewMap objectForKey:focused];
            if (host != nil) {
                [self hostLongClicked:host view:focused];
            }
            return YES;
        }
        return NO;
    }

    NSInteger totalItems = [self collectionView:self.collectionView numberOfItemsInSection:0];
    if (totalItems <= 0) {
        return NO;
    }
    NSInteger idx = MAX(0, MIN(totalItems - 1, _gamepadAppIndex));
    BOOL hasEndCard = [self showsFogHubEndSessionCard];

    if (hasEndCard && idx == 0) {
        if (action == FHGamepadActionConfirm) {
            [self fogHubEndSessionCardTapped:nil];
            return YES;
        }
        if (action == FHGamepadActionSecondary) {
            return YES;
        }
        return NO;
    }

    NSInteger appIdx = idx - (hasEndCard ? 1 : 0);
    if (appIdx < 0 || appIdx >= (NSInteger)_sortedAppList.count) {
        return NO;
    }
    TemporaryApp* app = _sortedAppList[(NSUInteger)appIdx];
    UIView* sourceView = [self sourceViewForAppIndex:idx];

    if (action == FHGamepadActionConfirm) {
        [self appClicked:app view:sourceView];
        return YES;
    }
    if (action == FHGamepadActionSecondary) {
        [self appLongClicked:app view:sourceView];
        return YES;
    }
    return NO;
}
#endif

@end
