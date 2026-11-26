//
//  FHModels.h
//  Moonlight (форк FogHub)
//
//  Интеграция с FogHub для moonlight-ios. Лицензия GPLv3, как и у остального Moonlight.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Карточка ПК со страницы /pc/list или /pc/preview.
@interface FHPc : NSObject
@property (nonatomic) NSInteger pcId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *status;          // Текст бейджа: "Онлайн", "Занят" и т. д.
@property (nonatomic, copy) NSString *fhLabel;         // Пример: "Играть FH 28₽/час", "Занят", "FH не доступен"
@property (nonatomic, copy, nullable) NSString *playPath; // "/pc/play?id=N", если ПК сейчас можно забронировать через FH
@property (nonatomic) NSInteger priceRubPerHour;       // 0, если цена неизвестна
@property (nonatomic, copy, nullable) NSString *specs; // Пример: "i7-14700F, 64ГБ, RTX 5080 16 Gb"
@property (nonatomic, copy, nullable) NSString *city;
@property (nonatomic) NSInteger siteLatencyMs;         // В списке на сайте это заглушка вроде "~10 мс", поэтому в пинге не показываем (-1, если нет)
@property (nonatomic) BOOL playStation;                // Известно только со страницы /pc/preview (по списку игр)
@property (nonatomic, readonly) BOOL bookable;
@property (nonatomic, readonly) BOOL busy;
@end

/// Строка таблицы сессий (/session/list).
@interface FHSession : NSObject
@property (nonatomic) NSInteger sessionId;
@property (nonatomic) NSInteger pcId;                  // 0, если неизвестен
@property (nonatomic, copy) NSString *pcName;
@property (nonatomic) BOOL active;
@property (nonatomic, copy, nullable) NSString *closePath;
@property (nonatomic, copy, nullable) NSString *reviewPath;
@property (nonatomic, copy, nullable) NSString *rating;
@end

/// Ссылка вида "Оценить <код>" на главной странице.
@interface FHRateLink : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic) NSInteger sessionId;
@property (nonatomic, copy) NSString *text;
@end

/// Игра из каталога /game/list или со списка игр на /pc/preview.
@interface FHGame : NSObject
@property (nonatomic) NSInteger gameId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *logoURL;   // Обложка из Steam, если указана на сайте
@property (nonatomic) NSInteger fhPcCount;                 // Число ПК из кнопки "Играть FH N" на /game/list (-1, если нет)
@property (nonatomic) NSInteger pcCount;                   // Общее число ПК из кнопки "Играть N" (-1, если нет)
@end

NS_ASSUME_NONNULL_END
