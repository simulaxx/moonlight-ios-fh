# Moonlight FH (форк для FogHub)

Этот форк [moonlight-stream/moonlight-ios](https://github.com/moonlight-stream/moonlight-ios) добавляет в клиент поддержку сервиса облачного гейминга [foghub.ru](https://foghub.ru). Проект распространяется под лицензией **GNU GPL v3** (см. [LICENSE.txt](LICENSE.txt)). Права на оригинальный код сохраняются за авторами Moonlight Stream, вся история апстрима оставлена на месте.

Приложение собирается для iOS и iPadOS под отдельным именем «Moonlight FH» и Bundle ID `io.github.simulaxx.moonlight-foghub`, поэтому ставится рядом с официальным Moonlight и не затирает его. Версию для tvOS форк не затрагивает. Через App Store и TestFlight сборка не распространяется.

## Как устроена интеграция с FogHub

Кнопка **FogHub** в правом верхнем углу главного экрана открывает встроенный клиент `foghub.ru`, написанный на Objective-C в каталоге `Limelight/FogHub/`.

Внутри открывается список серверов со вкладками «FH», «Все» и «Избранные», поиск по имени ПК и постраничная догрузка. Для каждого компьютера показаны статус, цена за час, железо, город и задержка. Если открыть карточку ПК, там дополнительно видны наличие PS5, список установленных игр и кнопка перехода на страницу компьютера на `foghub.ru`. Игры можно искать и в общем каталоге сайта, чтобы отфильтровать только подходящие компьютеры. Обложки игр подгружаются с сайта и кэшируются в памяти и в `Library/Caches/FogHubLogos`.

На самом сайте в общем списке серверов стоит статичная заглушка вроде `~10 мс`. Чтобы показывать реальную задержку, приложение само замеряет время TCP-подключения от телефона к порту Moonlight каждого видимого ПК (ICMP в песочнице iOS не работает). До входа в аккаунт адрес берётся со страницы `/pc/preview` (порт веб-интерфейса Sunshine минус 1), а после входа используется адрес из `/pc/play`. Повторно каждый ПК замеряется не чаще раза в 30 секунд.

Чтобы не вводить пароль каждый раз заново, логин и пароль от `foghub.ru` сохраняются только в системный Keychain этого устройства (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, без переноса на другие устройства). Cookie-сессия живёт только в оперативной памяти. Сбросить вход и удалить пароль можно кнопкой в самом низу экрана FogHub.

В карточке свободного ПК кнопка «Забронировать и подключить…» запускает автоматический сценарий после явного подтверждения платной сессии. Приложение сначала читает форму `/pc/play` без брони. Если на этом компьютере вы уже играли, сайт отдаёт вариант «Продолжить» без поля PIN: когда ПК уже сопряжён в этом же приложении, бронь уходит через «Продолжить», и клиент до 90 секунд ждёт ответа хоста. Если ПК ещё не сопряжён, приложение запрашивает полную форму по ссылке `&resume=0`, добавляет хост в Moonlight, приостанавливает фоновый поиск (иначе он срывает сопряжение) и начинает обмен с генерацией PIN. Когда сайт спрашивает о бонусных минутах, можно выбрать, накапливать их (по умолчанию) или списать. Сразу после отправки `getservercert` на хост уходит ровно один `POST`-запрос брони с этим PIN. Перенаправления при этом отключены, чтобы точно разобрать ответ сайта. Если бронь не подтвердилась сразу в ответе на запрос, приложение до трёх раз проверяет `/session/list`, и только потом решает, началась ли сессия. Если сессия уже пошла, но сопряжение не завершилось, на экране сразу появляется кнопка, чтобы её закрыть. После успешной настройки кнопка «Открыть ПК» закрывает экраны FogHub и сразу открывает список приложений компьютера.

Для ручного сценария в карточке есть кнопка «Только добавить в Moonlight», а в стандартном диалоге ввода PIN в Moonlight появляется кнопка «FogHub: забронировать с этим PIN…». На главном экране FogHub также выводятся баланс, активные сессии (можно открыть ПК или закрыть сессию с подтверждением) и ссылки, чтобы оценить прошлые сессии от 1 до 5 звёзд.

В разделе аккаунта и на экране брони открывается «Журнал диагностики». Он хранит в файле `Library/Application Support/FogHubDiag.json` до 600 последних записей: HTTP-запросы, заголовки, выжимки страниц, этапы сопряжения, версию приложения и хэш коммита. Перед записью маскируются пароли, логин, значения cookie, CSRF-токены, `_identity`, почта, имя пользователя и PIN (остаётся только длина). Журнал можно скопировать, отправить файлом или очистить.

## Отличия в коде Moonlight

В конфигурации `Release` убран макрос `ENABLE_APP_STORE_RESTRICTIONS`, потому что официальная сборка для App Store пропускает только хосты из локальной сети, а серверы FogHub работают через интернет.

На главном экране кнопка «Select New Host» теперь полностью убирается с панели навигации, когда хост не выбран (в iOS 26 кнопка с пустым заголовком остаётся видимой подложкой), поэтому справа остаётся только кнопка «FogHub».

## Установка (Unsigned IPA)

GitHub Actions собирает неподписанный `.ipa`, который нужно подписать своим Apple ID при установке:

1. Откройте вкладку **Actions** → workflow **Build unsigned IPA** → последний успешный запуск, скачайте артефакт **Moonlight-FogHub-unsigned-ipa** и распакуйте `.ipa`.
2. Установите файл через **Sideloadly** (перетащите `.ipa`, укажите Apple ID и нажмите Start) или **AltStore** («My Apps» → «+» → выберите `.ipa`).
3. На iPhone или iPad доверьтесь сертификату в «Настройки» → «Основные» → «VPN и управление устройством» (на iOS 16 и новее включите ещё «Режим разработчика» в «Конфиденциальность и безопасность»).
4. При бесплатном Apple ID подпись действует 7 дней, затем приложение нужно переподписать в AltStore или Sideloadly.

## Изменённые файлы

Основной код интеграции лежит в `Limelight/FogHub/`. Изменения вне этого каталога затронули `Limelight/ViewControllers/MainFrameViewController.m`, `Limelight/Network/PairManager.h`, `Limelight/Network/PairManager.m`, `Limelight/Limelight-Info.plist`, `Moonlight.xcodeproj/project.pbxproj`, а также `.github/workflows/build-ipa.yml` (сборка неподписанного IPA) и `.github/workflows/ci.yml` (оригинальный CI симуляторов переведён в ручной запуск, чтобы экономить минуты macOS).

---

# Moonlight iOS/tvOS

[![CI](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml)

[Moonlight for iOS/tvOS](https://moonlight-stream.org) is an open source client for [Sunshine](https://github.com/LizardByte/Sunshine) and NVIDIA GameStream. Moonlight for iOS/tvOS allows you to stream your full collection of games and apps from your powerful desktop computer to your iOS device or Apple TV.

Moonlight also has a [PC client](https://github.com/moonlight-stream/moonlight-qt) and [Android client](https://github.com/moonlight-stream/moonlight-android).

Check out [the Moonlight wiki](https://github.com/moonlight-stream/moonlight-docs/wiki) for more detailed project information, setup guide, or troubleshooting steps.

[![Moonlight for iOS and tvOS](https://moonlight-stream.org/images/App_Store_Badge_135x40.svg)](https://apps.apple.com/us/app/moonlight-game-streaming/id1000551566)

## Building
* Install Xcode from the [App Store page](https://apps.apple.com/us/app/xcode/id497799835)
* Run `git clone --recursive https://github.com/moonlight-stream/moonlight-ios.git`
  *  If you've already clone the repo without `--recursive`, run `git submodule update --init --recursive`
* Open Moonlight.xcodeproj in Xcode
* To run on a real device, you will need to locally modify the signing options:
    * Click on "Moonlight" at the top of the left sidebar
    * Click on the "Signing & Capabilities" tab
    * Under "Targets", select "Moonlight" (for iOS/iPadOS) or "Moonlight TV" (for tvOS)
    * In the "Team" dropdown, select your name. If your name doesn't appear, you may need to sign into Xcode with your Apple account.
    * Change the "Bundle Identifier" to something different. You can add your name or some random letters to make it unique.
    * Now you can select your Apple device in the top bar as a target and click the Play button to run.
