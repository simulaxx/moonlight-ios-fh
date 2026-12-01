# Отчёт: карточка ПК, AV1, «Буфер кадров» — от `46447d1`

База: `46447d1` (master, чистое дерево). Сделан один локальный коммит, без push.
Сетевой код FogHub не менялся; аудио не трогалось.

## 1. Текст алерта входа

`Limelight/FogHub/FHActions.m` (`presentLoginFrom:`): сообщение заменено на
«Логин и пароль от foghub.ru.» Заголовок, алерт перегенерации токена в
`FHProfileViewController` и комментарии не менялись.

## 2. Карточка ПК: основное сразу, остальное под «Подробнее»

`Limelight/FogHub/FHPcViewController.m`:
- В `-rebuild` строки разделены на `primaryInfo` и `secondaryInfo`; условия и тексты
  строк сохранены, `self.info` — видимый список для таблицы.
- Основное: «Статус», «Запуск сейчас» (прежнее условие), «Цена», «Видеокарта», «ОЗУ»,
  «Разрешение», «Рейтинг» («общий X · железо Y»), «📶 Пинг до ПК (TCP)».
- Остальное в прежнем относительном порядке: «Цена insecure», «Кешбэк (бонусы/час)»,
  «Процессор», «Виртуальный дисплей», «Микрофон», «DLSS», «Бесплатная установка», «PS5»,
  «Мерчант», «Регион», «Избранное» / «В избранном у игроков», «Обновлено»,
  «Адрес Moonlight», «Пинг до сайта foghub.ru».
- Добавлено `BOOL detailsExpanded` (по умолчанию NO); `-rebuild` его не сбрасывает,
  поэтому обновления пинга не сворачивают список.
- В секции `FHPcSectionInfo` после основных строк показывается tappable-строка
  «Подробнее»/«Свернуть» (tintColor, default selection). В развёрнутом виде вторичные
  строки идут между основными и переключателем.
- Тап переключает флаг и обновляет только эту секцию через `performBatchUpdates`:
  `insertRowsAtIndexPaths`/`deleteRowsAtIndexPaths` + `reloadRowsAtIndexPaths`
  с `UITableViewRowAnimationFade`; полный `reloadData` на тап не вызывается.
- `numberOfRowsInSection`, `cellForRowAtIndexPath`, `didSelectRowAtIndexPath`
  согласованы; строки-данные остаются non-selectable, игры и действия не менялись.
- Других индексаций `self.info` нет (поиск по файлу); обновление пинг-строки на ~370
  относилось к играм и не затронуто.

## 3. AV1 — проверка и одна реальная ошибка

Проверено:
- `SettingsViewController.m` убирает сегмент AV1 (индекс 2) при
  `!VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)` и сегмент HEVC при отсутствии HEVC;
- `MainFrameViewController.m` в `CODEC_PREF_AUTO` включает AV1 только при наличии AV1 HW
  и поддержке хостом (`SCM_MASK_AV1`), а в `CODEC_PREF_AV1` — только при AV1 HW,
  с fall-through на HEVC/H.264; Main10 также под двойной проверкой.

Исправлено: сохранённый `preferredCodec=AV1` на устройстве без AV1 HW (и без HEVC) мог
дать `setSelectedSegmentIndex:2` при двух сегментах → индекс вне диапазона (`-1`), после
чего `getChosenCodecPreference` уходил в `default: abort()`. Теперь индекс ограничен
существующими сегментами (`MIN(2, numberOfSegments - 1)`): выбирается Auto, AV1 не
запрашивается. На устройстве с AV1 HW поведение прежнее (индекс 2 = AV1).

## 4. «Буфер кадров» 0/1/2/3

- Новая модель: `Limelight/Limelight.xcdatamodeld/Moonlight v1.11.xcdatamodel/contents`
  (копия v1.10 + `frameBufferDepth` Integer 16, default `-1`, scalar YES);
  `.xccurrentversion` переключён на v1.11; в `Moonlight.xcodeproj/project.pbxproj`
  добавлен file reference, child версии и `currentVersion` (новый уникальный 24-hex ID).
  Лёгкая миграция уже включена в `AppDelegate`, существующие установки получат `-1`.
- `TemporarySettings` (.h/.m): `NSInteger frameBufferDepth`; iOS-ветка копирует из
  `Settings`, tvOS-ветка оставляет `-1`.
- `DataManager saveSettings...`: новый параметр `frameBufferDepth:(NSInteger)`, запись в
  `Settings`; единственный вызов в `SettingsViewController` обновлён.
- `StreamConfiguration`: `@property int frameBufferDepth;`; в `MainFrameViewController`
  (`prepareToStreamApp:`) вычисляется эффективное значение 0..3: сохранённое 0..3, иначе
  `useFramePacing ? 1 : 0`.
- `StreamManager` передаёт значение в новый параметр
  `initWithView:...useFramePacing:frameBufferDepth:` у `VideoDecoderRenderer`;
  `Connection.m` правки не требовал — рендерер создаётся в `StreamManager`.
- `VideoDecoderRenderer`: значение зажато в 0..3; в `-displayLinkCallback:` при глубине
  `N > 0` и прежнем условии `displayRefreshRate >= frameRate * 0.9` стоит
  `if (LiGetPendingVideoFrames() <= N) break;`. При 0 разрыв не делается (слив сразу).
  Для N=1 поведение совпадает с прежним `== 1` (при 0 цикл всё равно завершается).
- UI: в `SettingsViewController` добавлен IBOutlet `frameBufferSelector`; в
  `iPhone.storyboard` и `iPad.storyboard` после строки Frame Pacing добавлены label
  «Буфер кадров» и UISegmentedControl 0/1/2/3 в том же стиле. Строки ниже сдвинуты на
  шаг сетки (iPhone +65, iPad +64), новые ID уникальны, outlet добавлен.
- Загрузка: сохранённое 0..3, иначе `useFramePacing ? 1 : 0`. Сохранение: выбранный
  индекс. При смене Frame Pacing буфер ставится в `pacing ? 1 : 0`, только если сейчас
  показано 0 или 1 (addTarget в коде, не в storyboard).
- Аудио (`Connection.m ArDecodeAndPlaySample`: порог `LiGetPendingAudioDuration() > 30`,
  очередь SDL ≤ 10 кадров) не менялось: это ограничения задержки, а не pre-buffer.

## Проверки перед коммитом

- `git diff --stat` и повторное чтение всех хунков; все вызовы изменённых сигнатур
  проверены grep по репозиторию (включая tvOS-ветки).
- Оба storyboard парсятся XML, дубликатов ID нет; новый `contents` парсится.
- `project.pbxproj`: скобки сбалансированы, модель подключена по образцу v1.10.
- `AGENTS.md`, `opencode.json`, `.opencode/` в коммит не попали.
- Сборка локально невозможна (нет Xcode/macOS SDK); проверка — CI.
