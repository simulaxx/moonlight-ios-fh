# Исправления по аудиту 20c8d15 — отчёт

База: `20c8d15`, дерево было чистым (предыдущих правок не было). Исправлены пункты 1–11
подтверждённого списка аудита `docs/bug-audit-20c8d15.md`; пункт из раздела «Ложные»
(VPS/SPS/PPS < 3 байт) не трогался. Изменения минимальные, поведение вне описанных
триггеров не менялось.

## 1. CRIT — FHDiagLog: self-deadlock на `dispatch_sync` (исправлено)

**Что изменилось** (`Limelight/FogHub/FHDiagLog.m`):
- Добавлен ключ очереди `kFHDiagLogQueueKey` (`:13-14`) и
  `dispatch_queue_set_specific(_ioQueue, …)` в `initWithPath:capacity:` (`:97`);
- выделен приватный метод `-writeNowOnIoQueue` (объявление в class extension `:66`,
  реализация `:146-150`): копирует элементы под `@synchronized`, сбрасывает
  `writeScheduled`, пишет снимок — предполагает, что уже выполняется на `ioQueue`;
- `add:` (`:130-134`): `dispatch_after(…, ioQueue)` вызывает `writeNowOnIoQueue`
  напрямую вместо `[weakSelf flush]`;
- `flush` (`:152-165`): если `dispatch_get_specific(&kFHDiagLogQueueKey)` — вызывает
  `writeNowOnIoQueue` напрямую, иначе `dispatch_sync` с **другого** потока
  (sync-семантика сохранена);
- `clear` (`:167-179`): очистка `items` под `@synchronized`, запись пустого снимка —
  через on-queue проверку (напрямую) либо `dispatch_async` (не `dispatch_sync`).

**Почему чинит триггер**: раньше `add:` через 0,5 с вызывал `flush` уже на `ioQueue`,
а `flush` делал `dispatch_sync` на ту же очередь → libdispatch аварийно завершал
процесс («dispatch_sync called on queue already owned by current thread») либо
вечный дедлок. Теперь на `ioQueue` никогда не делается `dispatch_sync` самой на себя.

**Вызовы `flush`/`clear` по всему Limelight/**: `flush` — только внутренний вызов из
`add:` (внешних вызовов нет, `exportText` читает `entries` из памяти); `clear` —
`FHLogViewController.m:104` с main (теперь асинхронная запись пустого файла, UI не
зависает).

**Риски**: `clear` стал асинхронным относительно диска (список в памяти очищается
синхронно; файл допишется следующим блоком на `ioQueue`) — на чтение журнала не
влияет. `dispatch_sync` в `flush` с других потоков возможен только с потоков, не
являющихся `ioQueue`; `ioQueue` не ждёт этих потоков, дедлок исключён.

## 2. HIGH — выход во время старта стрима (исправлено)

**Что изменилось** (`Limelight/Stream/StreamManager.m`):
- ivar `BOOL _stopRequested` (`:43`), все обращения под `@synchronized(self)`;
- `-stopRequested` (`:62-67`, вспомогательный читатель под локом);
- `stopStream` (`:165-175`): под локом ставит `_stopRequested = YES`, забирает и
  обнуляет `_connection`, затем `[conn terminate]` уже вне лока;
- `main` (`:69-72`): проверка в начале (stop до старта HTTP);
- `main` (`:81-84`): проверка сразу после HTTP serverinfo — **до** любых
  `[_callbacks launchFailed:]`, выход без колбэков;
- `launchApp:` (`:180-182`) и `resumeApp:` (`:201-203`): проверка после их HTTP-шага,
  до колбэков, возврат `FALSE`;
- `main` (`:140-142`): проверка перед `dispatch_async(main)`;
- main-queue блок (`:145-162`): берёт сильную локальную копию callbacks ( bail out,
  если nil), затем под `@synchronized(self)` повторно проверяет `_stopRequested` и только
  создаёт renderer/`Connection`/`addOperation:`. Флаг и присваивание `_connection`
  атомарны относительно `stopStream` — «окно гонки» между проверкой и созданием
  закрыто локом: либо блок видит флаг и выходит, либо `stopStream` гарантированно
  забирает уже созданный `Connection` и гасит его.

**Почему чинит триггер**: во время HTTP-фазы `_connection` был nil и `stopStream` ничего
не делал, а поздний main-queue блок безусловно создавал и запускал `Connection` —
стрим стартовал после ухода пользователя. Теперь флаг стопа ставится в любом точке
выхода и проверяется перед каждым необратимым шагом (колбэки, создание Connection).

**Путь переподключения (`StreamFrameViewController.m`)**: каждый реконнект создаёт
новый `StreamManager` через `startStreamManager` (`:237-243`) только в main-queue
блоке `performReconnectAttempt` (`:611-628`) с проверкой `generation != _reconnectGeneration
|| !_reconnecting`. Выход (`returnToMainFrame` `:426` и `willMoveToParentViewController`
`:329`) вызывает `cancelPathMonitoringAndReconnect` (`:573-577`): `_reconnectGeneration++`,
`_reconnecting = NO` — отложенный создание нового менеджера отменяется, значит
`_streamMan` при выходе всегда указывает на последний созданный (или ещё старый,
уже получивший `stopStream`) менеджер, и `stopStream` в `willMoveToParentViewController`
(`:338`) попадает в нужный экземпляр. Гонка main/main исключена: создание и выход
оба на main-потоке, сериализованы.

**Риски**: если stop пришёл во время launch/resume POST, сессия на хосте уже может
быть запущена — но отменить POST нельзя (HARD RULE: не вызывать session/close
автоматически), поэтому, как и раньше, ничего не делаем; новым является лишь то, что
`Connection`/таймеры не стартуют. Подавление `launchFailed` после стопа —
намеренно (пользователь уже ушёл, колбэки ему не нужны).

## 3. MED — порядок бит IPv6-маски (исправлено)

`Limelight/Network/MDNSManager.m:95`: `uint8_t mask = 1 << (7 - (i % 8));`.

**Почему чинит триггер**: биты префикса идут от старшего; для `fc00::/7` сравнивался
бит 0 первого байта (младший) — у `fd..` он 1, у `fc` 0, поэтому все реальные ULA
`fd00::/8` считались глобальными и могли выбираться как «лучший» внешний IPv6.
Проверено по логике: для `/10` (`fe80::`) и `/7` (`fc00::`) новый маскинг даёт
корректное совпадение префикса (см. «Логические проверки»).

## 4. MED — длины ответов сопряжения (исправлено)

`Limelight/Network/PairManager.m`:
- после расшифровки `challengeresponse` (`:179-185`): `encServerChallengeResp` пустой
  → не расшифровываем; `decServerChallengeResp.length < hashLength + 16` →
  `finishPairing:bgId forResponse:challengeResp withFallbackError:@"Pairing stage #2 failed"`;
- `pairingsecret` (`:218-224`): `serverSecretResp.length <= 16` (нужно 16 байт secret
  + хотя бы 1 байт подписи) → `finishPairing:… @"Pairing stage #3 failed"`.

**Почему чинит триггер**: `subdataWithRange:` на коротком/nil NSData бросал
`NSRangeException` в фоновом потоке → краш. Теперь все 4 `subdataWithRange:` на данных
хоста (`:187-188`, `:225-226`) гарантированно валидны (grep по файлу — других нет).
Ошибка идёт через существующий паттерн `finishPairing:forResponse:withFallbackError:`
(сначала отпар, затем `pairFailed`).

**Риски**: при ошибочно корректном, но нестандартном ответе (ровно 16 байт в
`pairingsecret` без подписи) сопряжение завершится ошибкой стадии №3 вместо исключения
— это и есть цель.

## 5. LOW — пустой `appversion` (исправлено)

`Limelight/Network/PairManager.m:60`: `if ([appversion length] == 0)` вместо
`appversion == nil`. `substringToIndex:1` на пустой строке больше не вызывается;
`nil` тоже покрыт (`[nil length] == 0`). Ошибка та же — `pairFailed @"Missing XML element"`.

## 6. LOW — `(null):47989` в IPv6 (исправлено)

`Limelight/Database/TemporaryHost.m:39`: нормализация только при
`self.ipv6Address.length > 0 && ![… containsString:@"["]`. `nil` остаётся `nil`,
`propagateChangesToParent:` больше не пишет в БД заведомо несуществующий адрес.

## 7. Retain cycle StreamFrameViewController ↔ StreamManager (исправлено)

**Что изменилось** (`Limelight/Stream/StreamManager.m`):
- ivar `__weak id<ConnectionCallbacks> _callbacks` (`:39`) — вместо сильного;
- в main-queue блоке (`:146-149`): сильная локальная `id<ConnectionCallbacks> callbacks
  = self->_callbacks; if (callbacks == nil) return;` — именно она передаётся в
  `VideoDecoderRenderer` и `Connection` (`:156-157`).

**Почему чинит триггер**: цикл `VC → _streamMan → _callbacks → VC` разорван; если VC
уже освобождён, `launchFailed:`/создание Connection просто не происходят (nil-мессадж).

**Семантика удержания остальных объектов (объяснение)**: `Connection` сильно держит
callbacks через `_instanceCallbacks` (`Connection.m:576`), `VideoDecoderRenderer` — через
свой ivar (`VideoDecoderRenderer.m:114`); сознательно не менял (минимальность). Цепочка
`VC → _streamMan → _connection → Connection → VC` дополнительно разрывается на этапе
окончания стрима: `stopStream` обнуляет `_connection` (`StreamManager.m:170-172`) после
`terminate`. `terminate` (`Connection.m:450`) асинхронно гасит статические
`_callbacks`/`renderer`/`activeConnection`; когда завершатся блоки terminate и операция,
`Connection` освобождается (его больше никто не удерживает — `activeConnection` слабый)
и отпускает `_instanceCallbacks` → VC, рендерер и StreamManager освобождаются после
завершения стрима (в `dealloc` вызываются уже имеющаяся очистка
`cancelPathMonitoringAndReconnect` и остановка `FHStreamBalanceMonitor`).
Дополнительно `getStatsOverlayText` (`:223-227`) читает `_connection` в сильную
локальную копию под локом — иначе обнуление из `stopStream` на другом потоке могло бы
дать use-after-free.

**Риски**: пока стрим активен, `Connection` по-прежнему удерживает VC (как и раньше) —
это штатно. Если `stopStream` вызван до создания `Connection`, VC теперь может
освободиться сразу после выхода (раньше утекал навсегда) — слабые колбэки корректно
обнуляются.

## 8. MED/LOW — утечка CMBlockBuffer при ошибке append (исправлено)

`Limelight/Stream/VideoDecoderRenderer.m:651-656`: перед `return DR_NEED_IDR` в ветке
неуспеха `CMBlockBufferAppendBufferReference` добавлены `CFRelease(dataBlockBuffer)` и
`CFRelease(frameBlockBuffer)` — как в соседней ветке `CMSampleBufferCreateReady`
(`:669-673`). `data` не освобождается отдельно: после
`CMBlockBufferCreateWithMemoryBlock(…, kCFAllocatorDefault, …)` владение переходит к
блоку (тот же паттерн, что в существующих ветках).

## 9. AV1 — nil в словарном литерале (исправлено)

`Limelight/Stream/VideoDecoderRenderer.m:440-448`: результат
`getAv1CodecConfigurationBox:` кладётся в локальную `av1cBox`; при nil — лог,
`ff_cbs_fragment_free`/`ff_cbs_close` (как на других путях выхода) и `return NULL`.
Вставка nil в `@{…}` больше не происходит → `NSInvalidArgumentException` исключён.

**Обработка NULL вызывающим** (`VideoDecoderRenderer.m:589-593`): сразу после создания
формат-дескриптора стоит `if (formatDesc == NULL) { free(data); return DR_NEED_IDR; }`
— битый IDR запросит повтор, краша нет.

## 10. Кэш обложек (исправлено)

- `Limelight/Network/AppAssetRetriever.m:26-33`: запись в кэш только если
  `data.length > 0 && [UIImage imageWithData:data] != nil`. HTTP-статус **не**
  добавлял: для asset-ответов он недоступен дёшево — `AppAssetResponse.m:17`
  всегда ставит `statusCode = -1`, а `HttpManager.m:458` прокидывает в
  `populateWithData:` только тело; требовать 200 означало бы менять
  `HttpManager`/`Response`-протокол (не минимально). Проверка декодируемости
  отсекает тело ошибки (HTML) и пустой файл — подтверждённый эффект аудита
  («вечно» отсутствующая обложка) устраняется.
- `Limelight/ViewControllers/MainFrameViewController.m` `loadBoxArtForCaching:`
  (`:1615-1666`): `imageData.length == 0` → nil; NULL-проверки `source` (`:1625`),
  `cgImage` (`:1629`), `imageContext` (`:1641`), `outputImage` (`:1650`) с
  корректными `CFRelease`/`CGImageRelease`/`CGContextRelease` на каждом пути выхода.

**Риски**: `UIImage imageWithData:` дополнительно декодирует картинку на этапе кэширования
(фоновый поток `AppAssetRetriever.main`) — приемлемо; в худшем случае кэширование
отложится до следующего запроса ассета.

## 11. Бесконечное ожидание `StateUnknown` (исправлено)

`Limelight/ViewControllers/MainFrameViewController.m:463-473`:
`while (host.state == StateUnknown && waitedSeconds++ < 15) sleep(1);` — ожидание
ограничено 15 с; после таймаута условие офлайн-ветки расширено до
`host.state == StateOffline || host.state == StateUnknown`, т.е. используется та же
существующая ветка (`hideLoadingFrame` → `showHostSelectionView`) вместо вечного
спиннера и занятого потока. Логика: 15 итераций максимум (`waitedSeconds` 0…14),
при раннем известном состоянии — выход без сна.

## Логические проверки (без Xcode)

- **IPv6-маска** — вспомогательная C-функциия, воспроизводящая `isAddress:inSubnet:netmask:`,
  проверена `gcc` на боксе (см. ниже): `/7 fc00::` vs `fd..` → YES (раньше NO);
  `fe80::` `/10` → YES; глобальный `2606:` → NO для ULA-префикса.
- **Ожидание 15 с**: `waitedSeconds++ < 15` — ровно 15 с максимум, 0 при известном
  состоянии; после — ветка offline. Просмотрено построчно.
- **Гонка stop/создание**: оба участка под одним `@synchronized(self)` — исключены
  интерливинги «проверил флаг → создал после стопа» и «стоп не увидел Connection».
- Синтаксис: сборка невозможна (нет macOS SDK); правки проверены построчным
  перечитыванием диффа (скобки, объявления, ARC-слабые ссылки, `#if` не нарушены,
  новые методы определены в том же `@implementation`).

## Что не удалось проверить

- Сборка/линковка и unit-поведение — на боксе нет Xcode/macOS SDK; CI соберёт после
  пуша супервизора.
- Рантайм-сценарии (выход во время launch, переподключение, AV1-битый IDR) — только
  рассуждение по коду.

## Сводка file:line (итоговое дерево)

| № | Файл:строка |
|---|---|
| 1 | Limelight/FogHub/FHDiagLog.m:14, 66, 97, 133, 146, 152-179 |
| 2 | Limelight/Stream/StreamManager.m:43, 62-67, 70, 82, 140-162, 165-175, 180, 201 |
| 3 | Limelight/Network/MDNSManager.m:95 |
| 4 | Limelight/Network/PairManager.m:179-188, 218-226 |
| 5 | Limelight/Network/PairManager.m:60 |
| 6 | Limelight/Database/TemporaryHost.m:39 |
| 7 | Limelight/Stream/StreamManager.m:39, 146-149, 170-172, 223-227 |
| 8 | Limelight/Stream/VideoDecoderRenderer.m:651-656 |
| 9 | Limelight/Stream/VideoDecoderRenderer.m:440-448 |
| 10 | Limelight/Network/AppAssetRetriever.m:30; Limelight/ViewControllers/MainFrameViewController.m:1615-1666 |
| 11 | Limelight/ViewControllers/MainFrameViewController.m:463-473 |
