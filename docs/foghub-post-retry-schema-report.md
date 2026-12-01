# FogHub: запрет повторной отправки POST и валидация схем ответов

База: `master`, HEAD `d158016`. Работа только по пунктам 1–2 задания; тесты, тестовые таргеты и `.github/workflows/*` не добавлялись и не менялись.

## 1. POST больше не повторяется автоматически

### Причина

Ядро `-apiFullPath:method:query:body:authMode:retryOn401:completion:` в `Limelight/FogHub/FHClient.m` после ответа 401 повторно логинилось и **повторно отправляло исходный запрос**. Это касалось и POST `/gamer/pc/play`, `/gamer/pc/favorite`, `/gamer/session/close`, `/gamer/session/review`, `/gamer/user/regenerate-api-token`, PATCH `/gamer/user/update` и `/gamer/user/notifications`. Дополнительно повторяли запрос ветки «токен обновился» и «FHApiAuthOptional → без авторизации».

### Что сделано

- Добавлены `Limelight/FogHub/FHRequestPolicy.h` и `.m` (только Foundation):
  - `+isSafeMethod:` — GET/HEAD, регистронезависимо, nil → NO (`FHRequestPolicy.m:12`).
  - `+mayResendAfterAuthFailureForMethod:` — ровно `isSafeMethod:` (`FHRequestPolicy.m:18`).
  - `+isRetryableNetworkError:` — три кода `NSURLErrorDomain`: connection lost, timed out, not connected (перенесено из `FHClient`; `FHRequestPolicy.m:22`).
  - `+networkRetryCountForMethod:` — 1 только для GET, иначе 0 (`FHRequestPolicy.m:29`).
- В `FHClient.m`:
  - сетевой ретрай `send:` считает попытки через политику (`FHClient.m:279`), повторяет только безопасный метод (`FHClient.m:295`) и только для трёх сетевых ошибок (`FHClient.m:361`);
  - добавлен `-sessionRefreshedError` с кодом 401, `FHErrorDomain` и ключом `FHSessionRefreshedErrorKey` (`FHClient.m:411`);
  - добавлен единый guard `-resendIfSafeForMethod:path:reason:block:` (`FHClient.m:418`): для небезопасного метода пишет в `FHDiagLog` «повтор POST … заблокирован» и возвращает NO;
  - в 401-ветке вычисляется `mayResend` (`FHClient.m:512`). Для небезопасного метода сессия может обновиться, но исходный запрос не отправляется: возвращается ошибка 401 «Сессия обновлена — повторите действие» с `FHSessionRefreshedErrorKey=@YES`, либо «Нужен вход в FogHub» (в т.ч. при 2FA, флаг `FHRequires2FAErrorKey` сохранён);
  - все повторные отправки после ответа (токен обновился, вход по Keychain, 2FA/без авторизации, нет сохранённого входа) проходят только через `resendIfSafeForMethod:path:reason:block:` (`FHClient.m:554`, `:570`, `:580`, `:597`, `:610`, `:619`);
  - путь «токена ещё нет → login → первая отправка» сохранён: запрос до этого не отправлялся (`FHClient.m:441-465`);
  - в `FHClient.h:44` объявлен `FHSessionRefreshedErrorKey`.

### Все небезопасные запросы FogHub и их защита

| Запрос | Где | Защита |
|---|---|---|
| POST `/gamer/user/login` | `FHClient.m:894` | публичный вход, `retryOn401:NO`; сетевой ретрай 0; схема `LOGIN` |
| POST `/gamer/user/login-2fa` | `FHClient.m:932` | `retryOn401:NO`; ретрай 0; схема `LOGIN_2FA` |
| POST `/gamer/user/register` | `FHClient.m:978` | `retryOn401:NO`; ретрай 0; схема `REGISTER` |
| POST `/gamer/user/restore` | `FHClient.m:1000` | `retryOn401:NO`; ретрай 0; схема `RESTORE` |
| POST `/gamer/user/change-password` | `FHClient.m:1014` | `retryOn401:NO`; ретрай 0; схема `CHANGE_PASSWORD` |
| PATCH `/gamer/user/update` | `FHClient.m:1191` | `retryOn401:YES`, но `mayResend=NO`; при 401 только refresh сессии + ошибка «Сессия обновлена — повторите действие»; ретрай 0 |
| PATCH `/gamer/user/notifications` | `FHClient.m:1232` | то же; схема `UPDATE_NOTIFICATIONS` |
| POST `/gamer/user/regenerate-api-token` | `FHClient.m:1248` | то же; схема `REGENERATE_API_TOKEN` |
| POST `/gamer/pc/favorite` | `FHClient.m:1408` | то же; `mayResend=NO`; схема `SET_PC_FAVORITE` |
| POST `/gamer/pc/play` | `FHClient.m:1668` | то же; `mayResend=NO`; схема `PLAY`; после 401 бронь не повторяется |
| POST `/gamer/session/close` | `FHClient.m:1941` | то же; схема `CLOSE_SESSION` |
| POST `/gamer/session/review` | `FHClient.m:1983` | то же; схема `SAVE_SESSION_REVIEW` |
| POST `/site/login` (cookie-сессия сайта) | `FHClient.m:1101` | отдельный `postPath:` (`FHClient.m:396`), без Bearer и без 401-повтора; `send:` даёт 0 сетевых ретраев |

Других POST/PUT/PATCH/DELETE в `Limelight` нет (`grep 'HTTPMethod.*POST\|@"POST"\|@"PATCH"'` — только `FHClient.m`). GET-запросы, включая `/gamer/pc/play`, `/gamer/session`, `/gamer/session/review`, остаются безопасными: допускается один повтор после 401 и один сетевой ретрай.

UI-вызывающие не повторяют действие сами, а показывают `localizedDescription`: избранное `FHPcViewController.m:253,269`, перевыпуск токена `FHProfileViewController.m:533`, закрытие сессии `FHActions.m:534-545`, отзыв `FHSessionsViewController.m:933`, бронь `FHActions.m:452-476`.

Проверка логики политики (в уме, без тестовых файлов): GET/HEAD → true; GET → 1 ретрай; HEAD → 0; POST/PUT/PATCH/DELETE/nil → false; ошибка чужого домена или другой код → false. Guard вызывается на всех путях повторной отправки в ядре.

## 2. Валидация JSON-схем ответов

Добавлены `Limelight/FogHub/FHSchema.h` и `.m` (только Foundation), порт `Endpoint.accepts` и хелперов из `/workspace/mlfork/android-fh/app/src/main/java/com/limelight/foghub/FogHubApi.java`.

- `FHEndpoint` описывает используемые iOS API-методы; `+nameForEndpoint:` даёт короткое имя для ошибки/лога (`FHSchema.m:163-197`).
- Хелперы повторяют Java-семантику: `validItems` (`FHSchema.m:95`), `hasInteger`/`hasId` (`:31`, `:39`), `validToken` (`:47`), `optionalBoolean` (`:58`), `validSession` (`:86`), `validReview` (`:125`), `validPlayInfo` (`:135`), `validPlay` (`:151`), флаги уведомлений (`:108`).
- Проверяются: `result=="success"`, массивы `items` из словарей, `_meta.currentPage>=1` и `_meta.pageCount>=0`, `pagination.more` — настоящий boolean, положительные integer id, «настоящие» boolean через `CFBooleanGetTypeID`, nullable-поля, правила login/2FA, PLAY_INFO, PLAY/PLAY_SUCCESS, сессий/отзывов/избранного.
- Валидация встроена в ядро: после 2xx и успешного разбора JSON (`FHClient.m:635-647`). При провале completion получает ошибку «Некорректный ответ FogHub (<endpoint>)»; в `FHDiagLog` пишутся только метод, путь и имя endpoint, без тела ответа. Для валидных ответов поведение и парсинг не изменились.
- Каждый публичный API-метод передаёт свой endpoint: user/login-2fa/register/restore/change-password/me/update/notifications/regenerate, game/game-search/game-view, pc/favorite-pc/pc-view, pc/favorite, pc/play/play-success, session/session-view/session-close/session-review.

### Отклонения от Android (осознанные)

| Endpoint | Отличие | Причина |
|---|---|---|
| `pc/view` | используется мягкое правило `PC` (`pc.id`), а не строгое `PC_FAVORITE_INFO` (`is_favorite`+`favorite_comment`) | запрос идёт с `FHApiAuthOptional`; iOS-парсер допускает отсутствие полей избранного у гостя |
| `pc/play` (PLAY_INFO) | `game_id` допускает отсутствие/null/0, `url_moonlight` — отсутствие/null/пустую или любую строку | iOS штатно вызывает `fetchPlayInfoForPc:gameId:nil` и поддерживает пустой `url_moonlight`; остальные проверки как в Android |
| `user/regenerate-api-token` | правила нет в Android; своё: `token` обязателен, `user` — опциональный словарь, `token_type` — опционально Bearer | ответ `AuthResponse`; не ломаем сценарий, где сервер не вернул `user` |

## 3. Xcode-проект

`FHRequestPolicy.m` и `FHSchema.m` добавлены в таргет `Moonlight` (единственный, где компилируется `FHClient.m`): PBXBuildFile `project.pbxproj:141-142`, PBXFileReference `:351-354`, группа FogHub `:768-771`, Sources `:1018-1019`. ID `F0C2B001A001000100010001`…`006` проверены на уникальность. Заголовки в Sources не добавлялись.

## 4. Изменённые файлы

- `Limelight/FogHub/FHRequestPolicy.h`, `FHRequestPolicy.m` — новые.
- `Limelight/FogHub/FHSchema.h`, `FHSchema.m` — новые.
- `Limelight/FogHub/FHClient.h` — ключ `FHSessionRefreshedErrorKey`.
- `Limelight/FogHub/FHClient.m` — политика ретраев, guard, 401-логика, endpoint-параметр, валидация.
- `Moonlight.xcodeproj/project.pbxproj` — новые файлы в проекте.
- `docs/foghub-post-retry-schema-report.md` — этот отчёт.

## 5. Риски и что проверяется только CI/устройством

- Здесь нет Xcode/macOS SDK/Foundation, поэтому сборка и запуск невозможны. Проверены только структура, баланс скобок, отсутствие старых вызовов и `git diff --check`; компиляцию и линковку подтвердит CI на macOS.
- Схема стала строже Android-совместимой: если реальный сервер пришлёт, например, `_meta` строками или `null` вместо boolean, ответ будет отклонён с понятной ошибкой. При массовых ложных срабатываниях правило нужно ослабить по логам `FHDiagLog` (тела не логируются).
- Для небезопасного запроса после 401 сессия обновляется, но действие нужно повторить вручную — это и есть защита от двойной платной брони. При 2FA пользователь увидит «Нужен вход в FogHub».
- `NSURLSession` может сам обрабатывать HTTP-редиректы (не является повтором на уровне приложения); поведение POST при редиректах задаётся системой и не менялось.
- Валидация покрывает официальный JSON API `/gamer/*`; старые HTML-страницы `/pc/list`, `/pc/preview`, `/site/login` идут другим путём и в схему не входят.
- Существующий UI после ошибки POST `/gamer/pc/play` до трёх раз опрашивает **GET** `checkSessionForPc`, чтобы понять, началась ли сессия. Это не повтор POST и не создаёт вторую бронь; сам POST не повторяется.

## Правки супервизора после ревью

- `FHSchema.m`, списки (`pc`, `pc?mode=4`, `game`, `session`): `_meta` стал необязательным (если есть — проверяется
  `currentPage>=1`, `pageCount>=0`). Причина: iOS-клиент берёт пагинацию и из заголовков `X-Pagination-*`, строгое правило
  Android могло бы ломать списки при ответе без `_meta`.
- `FHSchema.m`, `pc/play` (GET, параметры запуска): `balance` необязателен (если есть — целое). Причина: `FHClient.m`
  явно допускает его отсутствие (`FHHasNumericValue(json[@"balance"])`).
- Остальные правила совпадают с Android (`FogHubApi.java`, `Endpoint.accepts`) или мягче. Типы проверяются строго
  (булевы — только JSON true/false, id — целые числа), тогда как парсеры iOS терпят строки; если сервер где-то шлёт строки,
  это проявится как «Некорректный ответ FogHub (...)» — проверить на устройстве.
- Тестов и правок workflow в этом изменении нет (по решению пользователя).
