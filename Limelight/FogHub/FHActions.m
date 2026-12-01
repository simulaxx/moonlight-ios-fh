//
//  FHActions.m
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import "FHActions.h"
#import "FHClient.h"
#import "FHKeychain.h"
#import "FH2FAViewController.h"
#import "FHRegisterViewController.h"
#import "FHBookingConfirmViewController.h"
#import "FHSessionsViewController.h"
#import "FHAutoPair.h"

static UIViewController * _Nullable FHUsablePresenter(UIViewController * _Nullable vc) {
    if (!vc) return nil;
    UIViewController *top = vc;
    while (top.presentedViewController &&
           !top.presentedViewController.isBeingDismissed &&
           ![top.presentedViewController isKindOfClass:[UIAlertController class]]) {
        top = top.presentedViewController;
    }
    if (top.view.window || top.navigationController.view.window) return top;
    if (vc.view.window || vc.navigationController.view.window) return vc;
    return nil;
}

static void FHPresentSafely(UIViewController * _Nullable vc,
                            UIViewController *modal,
                            NSInteger retries,
                            void (^ _Nullable onPresented)(void),
                            void (^ _Nullable onFailed)(void)) {
    UIViewController *target = FHUsablePresenter(vc);
    if (!target) {
        if (onFailed) onFailed();
        return;
    }
    BOOL busy = target.isBeingDismissed || target.isBeingPresented ||
        (target.presentedViewController != nil &&
         (target.presentedViewController.isBeingDismissed ||
          [target.presentedViewController isKindOfClass:[UIAlertController class]]));
    if (busy) {
        if (retries > 0) {
            __weak UIViewController *weakVc = vc;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                FHPresentSafely(weakVc, modal, retries - 1, onPresented, onFailed);
            });
            return;
        }
        if (target.presentedViewController != nil) {
            if (onFailed) onFailed();
            return;
        }
    }
    [target presentViewController:modal animated:YES completion:onPresented];
}

static NSMutableSet<NSNumber *> *FHClosingSessionIds(void) {
    static NSMutableSet<NSNumber *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

static NSMutableSet<NSNumber *> *FHResolvingPcIds(void) {
    static NSMutableSet<NSNumber *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

@implementation FHActions

+ (void)showError:(NSString *)message from:(UIViewController *)vc {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"FogHub" message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    FHPresentSafely(vc, a, 6, nil, nil);
}

+ (NSString *)extractRestoreToken:(nullable NSString *)raw {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([s containsString:@"://"] || [s containsString:@"token="]) {
        NSURLComponents *c = [NSURLComponents componentsWithString:s];
        for (NSURLQueryItem *it in c.queryItems) {
            if ([it.name isEqualToString:@"token"] && it.value.length > 0) return it.value;
        }
    }
    return s;
}

+ (void)presentLoginFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Вход в FogHub"
                                                               message:@"Логин и пароль от foghub.ru."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Логин";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.textContentType = UITextContentTypeUsername;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Пароль";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypePassword;
    }];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Войти" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *u = [wa.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *p = wa.textFields[1].text ?: @"";
        if (u.length == 0 || p.length == 0) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (s) [self showError:@"Введите логин и пароль" from:s];
            if (completion) completion(NO);
            return;
        }
        [[FHClient shared] apiLoginWithUsername:u password:p completion:^(FHLoginResult *res) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (res.outcome == FHLoginOutcomeSuccess) {
                if (completion) completion(YES);
            } else if (res.outcome == FHLoginOutcomeRequires2FA) {
                if (s) {
                    [self present2FAFrom:s token:res.twoFactorToken ?: @"" expiresIn:res.expiresIn message:res.message completion:completion];
                } else if (completion) {
                    completion(NO);
                }
            } else {
                if (s) [FHActions showError:res.error.localizedDescription ?: @"Вход не удался" from:s];
                if (completion) completion(NO);
            }
        }];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Забыли пароль?" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *u = [wa.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        UIViewController *s = FHUsablePresenter(weakVc);
        if (!s) {
            if (completion) completion(NO);
            return;
        }
        [self presentPasswordRestoreFrom:s initialLogin:u completion:^(BOOL changed) {
            if (completion) completion([FHClient shared].hasStoredAuth);
        }];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)present2FAFrom:(UIViewController *)vc
                 token:(NSString *)twoFactorToken
             expiresIn:(NSInteger)expiresIn
               message:(NSString *)message
            completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    FH2FAViewController *twoFA = [[FH2FAViewController alloc] initWithTwoFactorToken:twoFactorToken expiresIn:expiresIn message:message];
    twoFA.onSuccess = ^(FHUser *user) {
        if (completion) completion(YES);
    };
    twoFA.onRestartLogin = ^{
        UIViewController *s = FHUsablePresenter(weakVc);
        if (s) [self presentLoginFrom:s completion:completion];
        else if (completion) completion(NO);
    };
    twoFA.onCancel = ^{
        if (completion) completion(NO);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:twoFA];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentPasswordRestoreFrom:(UIViewController *)vc initialLogin:(NSString *)login completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Восстановление пароля"
                                                               message:@"Ссылка с токеном сброса придёт в подключённый Telegram или VK."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Логин";
        tf.text = login;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.textContentType = UITextContentTypeUsername;
    }];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Отправить ссылку" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *u = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (u.length == 0) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (s) [self showError:@"Укажите логин" from:s];
            if (completion) completion(NO);
            return;
        }
        [[FHClient shared] restorePasswordForLogin:u completion:^(BOOL ok, NSString *msg) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (!ok) {
                if (s) [self showError:msg ?: @"Не удалось отправить ссылку" from:s];
                if (completion) completion(NO);
                return;
            }
            if (!s) {
                if (completion) completion(NO);
                return;
            }
            UIAlertController *next = [UIAlertController alertControllerWithTitle:@"Восстановление пароля"
                                                                          message:msg
                                                                   preferredStyle:UIAlertControllerStyleAlert];
            [next addAction:[UIAlertAction actionWithTitle:@"Ввести токен и новый пароль" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                UIViewController *s2 = FHUsablePresenter(weakVc);
                if (s2) [self presentChangePasswordWithTokenFrom:s2 completion:completion];
                else if (completion) completion(NO);
            }]];
            [next addAction:[UIAlertAction actionWithTitle:@"Закрыть" style:UIAlertActionStyleCancel handler:^(UIAlertAction *y) {
                if (completion) completion(NO);
            }]];
            FHPresentSafely(weakVc, next, 6, nil, ^{ if (completion) completion(NO); });
        }];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Уже есть токен" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UIViewController *s = FHUsablePresenter(weakVc);
        if (s) [self presentChangePasswordWithTokenFrom:s completion:completion];
        else if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentChangePasswordWithTokenFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Новый пароль"
                                                               message:@"Вставьте токен (или полную ссылку) из Telegram/VK и задайте новый пароль (8-20 символов)."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Токен или ссылка из сообщения";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Новый пароль (8-20 символов)";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypeNewPassword;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Повторите пароль";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypeNewPassword;
    }];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Сменить пароль" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *tok = [self extractRestoreToken:wa.textFields[0].text];
        NSString *p1 = wa.textFields[1].text ?: @"";
        NSString *p2 = wa.textFields[2].text ?: @"";
        UIViewController *s = FHUsablePresenter(weakVc);
        if (tok.length == 0) { if (s) [self showError:@"Укажите токен сброса" from:s]; if (completion) completion(NO); return; }
        if (p1.length < 8 || p1.length > 20) { if (s) [self showError:@"Пароль должен быть от 8 до 20 символов" from:s]; if (completion) completion(NO); return; }
        if (![p1 isEqualToString:p2]) { if (s) [self showError:@"Пароли не совпадают" from:s]; if (completion) completion(NO); return; }
        [[FHClient shared] changePasswordWithToken:tok newPassword:p1 completion:^(BOOL ok, NSString *msg) {
            UIViewController *s2 = FHUsablePresenter(weakVc);
            if (!ok) {
                if (s2) [self showError:msg ?: @"Не удалось сменить пароль" from:s2];
                if (completion) completion(NO);
                return;
            }
            if (!s2) {
                if (completion) completion(YES);
                return;
            }
            UIAlertController *done = [UIAlertController alertControllerWithTitle:@"FogHub"
                                                                          message:msg ?: @"Пароль успешно изменён."
                                                                   preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction actionWithTitle:@"Войти" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                UIViewController *s3 = FHUsablePresenter(weakVc);
                if (s3) [self presentLoginFrom:s3 completion:completion];
                else if (completion) completion(YES);
            }]];
            [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:^(UIAlertAction *y) {
                if (completion) completion(YES);
            }]];
            FHPresentSafely(weakVc, done, 6, nil, ^{ if (completion) completion(YES); });
        }];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)presentRegistrationFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }
    FHRegisterViewController *reg = [FHRegisterViewController new];
    reg.onRegistered = ^(FHUser *user) {
        if (completion) completion(YES);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:reg];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (NSString *)plainAddress:(nullable NSString *)address {
    NSString *a = [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSRange r = [a rangeOfString:@"://"];
    return r.location == NSNotFound ? a : [a substringFromIndex:NSMaxRange(r)];
}

+ (void)confirmBookPcId:(NSInteger)pcId name:(NSString *)name priceKopecks:(int64_t)priceKopecks pin:(NSString *)pin
                   from:(UIViewController *)vc completion:(void (^)(BOOL, NSString *))completion {
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO, nil);
        return;
    }
    __weak UIViewController *weakVc = vc;
    if (![FHClient shared].hasStoredAuth) {
        [self presentLoginFrom:presenter completion:^(BOOL ok) {
            UIViewController *s = FHUsablePresenter(weakVc);
            if (ok && s) [self confirmBookPcId:pcId name:name priceKopecks:priceKopecks pin:pin from:s completion:completion];
            else if (completion) completion(NO, nil);
        }];
        return;
    }

    NSString *title = name.length ? name : [NSString stringWithFormat:@"ПК #%ld", (long)pcId];
    UIAlertController *loading = [UIAlertController alertControllerWithTitle:title
                                                                     message:@"Читаю параметры запуска…"
                                                              preferredStyle:UIAlertControllerStyleAlert];
    FHPresentSafely(vc, loading, 6, ^{
        [[FHClient shared] fetchPlayInfoForPc:pcId gameId:nil resume:NO completion:^(FHPlayInfo *info, NSError *err) {
            [loading dismissViewControllerAnimated:YES completion:^{
                UIViewController *s = FHUsablePresenter(weakVc);
                if (err || !info) {
                    if (s) [FHActions showError:err.localizedDescription ?: @"Не удалось получить параметры запуска" from:s];
                    if (completion) completion(NO, nil);
                    return;
                }
                if (!s) {
                    if (completion) completion(NO, nil);
                    return;
                }
                NSString *playInfoAddr = [FHActions plainAddress:info.urlMoonlight];
                if (playInfoAddr.length > 0) {
                    [[FHClient shared] rememberMoonlightAddress:playInfoAddr forPc:pcId];
                }
                FHBookingConfirmViewController *confirmVC = [[FHBookingConfirmViewController alloc] initWithPlayInfo:info
                                                                                                                pcId:pcId
                                                                                                              pcName:title
                                                                                                       manualPinMode:YES
                                                                                                          initialPin:pin];
                confirmVC.onCancel = ^{
                    if (completion) completion(NO, nil);
                };
                confirmVC.onConfirm = ^(BOOL useBonus, BOOL insecure, NSString *enteredPin, UINavigationController *nav) {
                    [nav dismissViewControllerAnimated:YES completion:^{
                        UIAlertController *booking = [UIAlertController alertControllerWithTitle:title
                                                                                         message:@"Запускаю сессию…"
                                                                                  preferredStyle:UIAlertControllerStyleAlert];
                        void (^startPlay)(void) = ^{
                            NSNumber *gid = info.gameId > 0 ? @(info.gameId) : nil;
                            [[FHClient shared] playPc:pcId gameId:gid resume:NO pin:enteredPin useBonus:useBonus insecure:insecure
                                           completion:^(FHPlaySuccess *ps, NSInteger httpStatus, NSError *playErr) {
                                void (^presentBookedAlert)(FHPlaySuccess *) = ^(FHPlaySuccess *finalPs) {
                                    void (^presentWithRawAddress)(NSString *) = ^(NSString *rawAddr) {
                                        void (^showBooked)(void) = ^{
                                            NSString *addr = [FHActions plainAddress:rawAddr];
                                            NSMutableArray *lines = [NSMutableArray array];
                                            if (finalPs.session.sessionId > 0) {
                                                [lines addObject:[NSString stringWithFormat:@"Сессия #%ld", (long)finalPs.session.sessionId]];
                                            }
                                            if (finalPs.session.dateStart.length) {
                                                [lines addObject:[NSString stringWithFormat:@"Начало: %@", finalPs.session.dateStart]];
                                            }
                                            if (addr.length) {
                                                [lines addObject:[NSString stringWithFormat:@"Адрес Moonlight: %@", addr]];
                                            }
                                            if (finalPs.message.length) {
                                                [lines addObject:finalPs.message];
                                            }
                                            [lines addObject:@"Если не подключитесь, завершите сессию на экране FogHub, чтобы не тратить баланс."];
                                            UIAlertController *done = [UIAlertController alertControllerWithTitle:@"Сессия началась"
                                                                                                          message:[lines componentsJoinedByString:@"\n"]
                                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                                            if (addr.length) {
                                                [done addAction:[UIAlertAction actionWithTitle:@"Добавить в Moonlight" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                                                    [FHActions addToMoonlight:addr pcId:pcId];
                                                }]];
                                            }
                                            [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                                            FHPresentSafely(weakVc, done, 6, nil, nil);
                                            if (completion) completion(YES, addr.length ? addr : nil);
                                        };
                                        if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showBooked];
                                        else showBooked();
                                    };

                                    if (playInfoAddr.length > 0) {
                                        presentWithRawAddress(playInfoAddr);
                                    } else {
                                        [[FHClient shared] resolveMoonlightAddressForPc:pcId completion:^(NSString *rawAddr, NSError *addrErr) {
                                            presentWithRawAddress(rawAddr);
                                        }];
                                    }
                                };

                                if (ps) {
                                    [[FHClient shared] fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                                        presentBookedAlert(confirmed ?: ps);
                                    }];
                                    return;
                                }

                                if (httpStatus == 0 || httpStatus >= 500) {
                                    booking.message = @"Ответ сервера неясен. Проверяю статус сессии…";
                                    [[FHClient shared] checkSessionForPc:pcId attempts:3 interval:2.5 completion:^(FHSessionCheck check, FHSession *session, NSString *note) {
                                        if (check == FHSessionCheckActive) {
                                            [[FHClient shared] fetchPlaySuccessForPc:pcId withResume:NO completion:^(FHPlaySuccess *confirmed, NSInteger st, NSError *e2) {
                                                FHPlaySuccess *fallback = [FHPlaySuccess new];
                                                fallback.session = session;
                                                presentBookedAlert(confirmed ?: fallback);
                                            }];
                                            return;
                                        }
                                        void (^showOutcome)(void) = ^{
                                            UIViewController *p = FHUsablePresenter(weakVc);
                                            if (check == FHSessionCheckNone) {
                                                NSString *errText = playErr.localizedDescription ?: @"Бронь не прошла";
                                                NSString *msg = note.length ? [NSString stringWithFormat:@"%@\n%@", errText, note] : errText;
                                                if (p) [FHActions showError:msg from:p];
                                            } else {
                                                NSString *errText = playErr.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus];
                                                NSString *msg = [NSString stringWithFormat:@"Не удалось подтвердить, началась ли сессия (%@).\n%@\nПроверьте раздел «Сессии» на экране FogHub и завершите её, если она идёт.",
                                                                 errText, note ?: @""];
                                                UIAlertController *warn = [UIAlertController alertControllerWithTitle:@"Результат брони неизвестен"
                                                                                                              message:msg
                                                                                                       preferredStyle:UIAlertControllerStyleAlert];
                                                [warn addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                                                FHPresentSafely(weakVc, warn, 6, nil, nil);
                                            }
                                            if (completion) completion(NO, nil);
                                        };
                                        if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showOutcome];
                                        else showOutcome();
                                    }];
                                    return;
                                }

                                void (^showFail)(void) = ^{
                                    UIViewController *p = FHUsablePresenter(weakVc);
                                    if (p) {
                                        [FHActions showError:playErr.localizedDescription ?: @"Бронь не прошла" from:p];
                                    }
                                    if (completion) completion(NO, nil);
                                };
                                if (booking.presentingViewController) [booking dismissViewControllerAnimated:YES completion:showFail];
                                else showFail();
                            }];
                        };
                        FHPresentSafely(weakVc, booking, 6, startPlay, startPlay);
                    }];
                };
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:confirmVC];
                nav.modalPresentationStyle = UIModalPresentationFormSheet;
                FHPresentSafely(weakVc, nav, 6, nil, ^{ if (completion) completion(NO, nil); });
            }];
        }];
    }, ^{
        if (completion) completion(NO, nil);
    });
}

+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    NSInteger sessionId = session.sessionId;
    NSMutableSet<NSNumber *> *closingIds = FHClosingSessionIds();
    if (sessionId <= 0 || [closingIds containsObject:@(sessionId)]) {
        if (completion) completion(NO);
        return;
    }
    UIViewController *presenter = FHUsablePresenter(vc);
    if (!presenter) {
        if (completion) completion(NO);
        return;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *pcTitle = session.pcName.length ? session.pcName : (session.pcId > 0 ? [NSString stringWithFormat:@"ПК #%ld", (long)session.pcId] : nil);
    if (pcTitle.length) [parts addObject:pcTitle];
    if (session.gameName.length) [parts addObject:session.gameName];
    [parts addObject:[NSString stringWithFormat:@"сессия #%ld", (long)sessionId]];

    __weak UIViewController *weakVc = vc;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Завершить сессию?"
                                                               message:[parts componentsJoinedByString:@" · "]
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Завершить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        if ([closingIds containsObject:@(sessionId)]) {
            if (completion) completion(NO);
            return;
        }
        [closingIds addObject:@(sessionId)];

        UIAlertController *progress = [UIAlertController alertControllerWithTitle:@"Завершение сессии"
                                                                          message:@"Закрываю сессию…"
                                                                   preferredStyle:UIAlertControllerStyleAlert];
        void (^runClose)(void) = ^{
            [[FHClient shared] closeSessionWithResult:sessionId completion:^(FHSession *closedSession, BOOL ok, NSString *message) {
                void (^finish)(void) = ^{
                    [closingIds removeObject:@(sessionId)];
                    void (^afterDismiss)(void) = ^{
                        UIViewController *target = FHUsablePresenter(weakVc);
                        if (!ok) {
                            if (target) [FHActions showError:message ?: @"Не удалось завершить сессию" from:target];
                            if (completion) completion(NO);
                            return;
                        }
                        BOOL alreadyReviewed = session.hasReview || closedSession.hasReview || (session.review != nil) || (closedSession.review != nil);
                        if (!alreadyReviewed && target) {
                            NSString *rateTitle = closedSession.pcName.length ? closedSession.pcName : pcTitle;
                            [FHActions askRateSession:sessionId title:rateTitle from:target completion:^(BOOL rated) {
                                if (completion) completion(YES);
                            }];
                        } else {
                            if (completion) completion(YES);
                        }
                    };
                    if (progress.presentingViewController) {
                        [progress dismissViewControllerAnimated:YES completion:afterDismiss];
                    } else {
                        afterDismiss();
                    }
                };
                if ([NSThread isMainThread]) finish();
                else dispatch_async(dispatch_get_main_queue(), finish);
            }];
        };

        FHPresentSafely(weakVc, progress, 6, runClose, runClose);
    }]];
    FHPresentSafely(vc, a, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)askRateSession:(NSInteger)sessionId title:(NSString *)title from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIViewController *target = FHUsablePresenter(vc);
    if (!target) {
        if (completion) completion(NO);
        return;
    }
    FHReviewViewController *rev = [[FHReviewViewController alloc] initWithSessionId:sessionId title:title];
    rev.onSaved = ^(FHReview *saved) {
        if (completion) completion(YES);
    };
    rev.onCancel = ^{
        if (completion) completion(NO);
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:rev];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    FHPresentSafely(vc, nav, 6, nil, ^{ if (completion) completion(NO); });
}

+ (void)openPcInMoonlight:(NSInteger)pcId from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    NSMutableSet<NSNumber *> *resolving = FHResolvingPcIds();
    if (pcId <= 0 || [resolving containsObject:@(pcId)]) {
        if (completion) completion(NO);
        return;
    }
    [resolving addObject:@(pcId)];
    __weak UIViewController *weakVc = vc;
    [[FHClient shared] resolveMoonlightAddressForPc:pcId completion:^(NSString *addr, NSError *err) {
        void (^finish)(void) = ^{
            [resolving removeObject:@(pcId)];
            NSString *plain = [FHActions plainAddress:addr];
            if (plain.length > 0) {
                FHMoonlightBridge *b = [FHMoonlightBridge shared];
                TemporaryHost *h = b.hostForAddress ? b.hostForAddress(plain) : nil;
                if (h && b.openHost) b.openHost(h);
                else [FHActions addToMoonlight:plain pcId:pcId];
                if (completion) completion(YES);
            } else {
                UIViewController *s = FHUsablePresenter(weakVc);
                if (s) [FHActions showError:err.localizedDescription ?: @"Адрес Moonlight не найден" from:s];
                if (completion) completion(NO);
            }
        };
        if ([NSThread isMainThread]) finish();
        else dispatch_async(dispatch_get_main_queue(), finish);
    }];
}

static void (^sAddHostHandler)(NSString *);

+ (void)setAddHostHandler:(void (^)(NSString *))handler {
    sAddHostHandler = [handler copy];
}

+ (void)addToMoonlight:(NSString *)address pcId:(NSInteger)pcId {
    if (sAddHostHandler) {
        sAddHostHandler([self plainAddress:address]);
        return;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:FHAddMoonlightHostNotification object:nil
                                                      userInfo:@{@"address": [self plainAddress:address], @"pcId": @(pcId)}];
}

@end
