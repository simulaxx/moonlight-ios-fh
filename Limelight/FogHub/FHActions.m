//
//  FHActions.m
//  Moonlight (форк FogHub)
//

#import "FHActions.h"
#import "FHClient.h"
#import "FHKeychain.h"

@implementation FHActions

+ (void)showError:(NSString *)message from:(UIViewController *)vc {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"FogHub" message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}

+ (void)presentLoginFrom:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Вход в FogHub"
                                                               message:@"Логин и пароль от foghub.ru. Хранятся только в Keychain этого устройства."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Логин или e-mail";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.textContentType = UITextContentTypeUsername;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Пароль";
        tf.secureTextEntry = YES;
        tf.textContentType = UITextContentTypePassword;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Войти" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *u = [wa.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *p = wa.textFields[1].text ?: @"";
        if (u.length == 0 || p.length == 0) { if (completion) completion(NO); return; }
        [[FHClient shared] loginWithUsername:u password:p completion:^(BOOL ok, NSString *err) {
            if (!ok) [FHActions showError:err ?: @"Вход не удался" from:vc];
            if (completion) completion(ok);
        }];
    }]];
    [vc presentViewController:a animated:YES completion:nil];
}

+ (NSString *)plainAddress:(NSString *)address {
    NSString *a = address ?: @"";
    NSRange r = [a rangeOfString:@"://"];
    return r.location == NSNotFound ? a : [a substringFromIndex:NSMaxRange(r)];
}

+ (void)confirmBookPcId:(NSInteger)pcId name:(NSString *)name price:(NSInteger)price pin:(NSString *)pin
                   from:(UIViewController *)vc completion:(void (^)(BOOL, NSString *))completion {
    if (![FHKeychain hasCredentials] && ![FHClient shared].loggedIn) {
        [self presentLoginFrom:vc completion:^(BOOL ok) {
            if (ok) [self confirmBookPcId:pcId name:name price:price pin:pin from:vc completion:completion];
            else if (completion) completion(NO, nil);
        }];
        return;
    }
    NSString *priceText = price > 0 ? [NSString stringWithFormat:@"%ld ₽/час", (long)price] : @"по тарифу ПК";
    NSString *msg = [NSString stringWithFormat:@"%@ · %@\n\nНачнётся платная сессия, списания идут с баланса FogHub. "
                     "Введите PIN, который показал Moonlight при добавлении ПК (можно пусто - тогда PIN введёте на сайте).",
                     name.length ? name : [NSString stringWithFormat:@"ПК #%ld", (long)pcId], priceText];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Забронировать ПК?" message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"PIN из Moonlight (4 цифры)";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = pin;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO, nil);
    }]];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Забронировать" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        NSString *p = wa.textFields.firstObject.text ?: @"";
        [[FHClient shared] bookPc:pcId pin:p completion:^(BOOL ok, NSString *message) {
            if (!ok) {
                [FHActions showError:message ?: @"Бронь не прошла" from:vc];
                if (completion) completion(NO, nil);
                return;
            }
            NSString *addr = [FHActions plainAddress:message];
            UIAlertController *done = [UIAlertController alertControllerWithTitle:@"Сессия началась"
                message:[NSString stringWithFormat:@"Адрес Moonlight: %@\nЕсли не подключитесь, завершите сессию на вкладке FogHub, чтобы не тратить баланс.", addr]
                preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction actionWithTitle:@"Добавить в Moonlight" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
                [FHActions addToMoonlight:addr pcId:pcId];
            }]];
            [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [vc presentViewController:done animated:YES completion:nil];
            if (completion) completion(YES, addr);
        }];
    }]];
    [vc presentViewController:a animated:YES completion:nil];
}

+ (void)confirmCloseSession:(FHSession *)session from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Завершить сессию?"
        message:[NSString stringWithFormat:@"%@ · сессия %ld", session.pcName, (long)session.sessionId]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Завершить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [[FHClient shared] closeSession:session.sessionId completion:^(BOOL ok, NSString *message) {
            if (!ok) {
                [FHActions showError:message ?: @"Не удалось завершить" from:vc];
                if (completion) completion(NO);
                return;
            }
            [FHActions askRateSession:session.sessionId title:session.pcName from:vc completion:^(BOOL rated) {
                if (completion) completion(YES);
            }];
        }];
    }]];
    [vc presentViewController:a animated:YES completion:nil];
}

+ (void)askRateSession:(NSInteger)sessionId title:(NSString *)title from:(UIViewController *)vc completion:(void (^)(BOOL))completion {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Оценить сессию"
        message:[NSString stringWithFormat:@"%@ · сессия %ld (необязательно)", title ?: @"", (long)sessionId]
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *labels = @[@"★★★★★ Отлично", @"★★★★ Хорошо", @"★★★ Так себе", @"★★ Плохо", @"★ Ужасно"];
    for (NSInteger i = 0; i < 5; i++) {
        NSInteger stars = 5 - i;
        [a addAction:[UIAlertAction actionWithTitle:labels[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [[FHClient shared] rateSession:sessionId stars:stars message:@"" completion:^(BOOL ok, NSString *message) {
                if (!ok) [FHActions showError:message ?: @"Оценка не сохранилась" from:vc];
                if (completion) completion(ok);
            }];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"Не сейчас" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        if (completion) completion(NO);
    }]];
    a.popoverPresentationController.sourceView = vc.view;
    a.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
    a.popoverPresentationController.permittedArrowDirections = 0;
    [vc presentViewController:a animated:YES completion:nil];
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
