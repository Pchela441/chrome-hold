# План переноса Chrome Hold на macOS

**Статус: проектирование будущего порта. Порта macOS в этом репозитории пока нет.** Реализован и проверен Windows-вариант. Mac для запуска и проверки этого плана не использовался. Наличие ссылки на API ниже означает, что API найден в первичном источнике, а не что интеграция с ним уже работает.

Документ предназначен разработчику и его ИИ-агенту. Его можно читать без исходных личных переписок. Начните с [README](../README.md), [инструкции пользователя](USAGE.md), [критериев приёмки](ACCEPTANCE.md) и регрессии [первого кадра с курсором](TEST_CURSOR_START.md). Затем прочитайте реальные исходники, а не только этот план.

## Что должен делать порт

В записи остаётся целое выбранное окно Chrome: вкладки, адресная строка, верхние кнопки и указатель. Перед переходом в отдельный ChatGPT пользователь удерживает последний безопасный кадр. Запись продолжается, страница в видео может временно не обновляться. Снимок удержанного браузера сохраняется в PNG и попадает в буфер изображением без системной панели снимка. Возврат к live разрешается только после восстановления безопасного окна.

Нельзя автоматически считать безопасными другое окно того же Chrome, соседнюю вкладку ChatGPT, окно с таким же заголовком или весь экран. Первый кадр новой записи должен уже содержать курсор. Начало записи из старого автоматически удержанного кадра запрещено: сначала проверка цели, стабильный фокус, **новый завершённый кадр браузера с курсором**, затем запрос записи.

Глобальная строка меню macOS, Dock и весь дисплей не становятся частью требований автоматически. Уточните, требуется ли именно строка меню ОС; вкладки и кнопки самого браузерного окна нужны обязательно. Сохранение непрерывных анимаций при удержании, HDR, Safari и Linux-захват — отдельные задачи. Звук для исходного сценария не нужен.

## Что в текущем коде привязано к Windows

| Файл | Текущая связь с Windows | Что требуется для macOS |
| --- | --- | --- |
| [chrome_hold.lua](../scripts/chrome_hold.lua) | Прямые `require('win_guard')`; `source_ok()` принимает только `window_capture`, `Chrome_WidgetWin_1`, `chrome.exe`, `priority=1`; строка окна кодируется через `#22`/`#3A`. `capture_matches()` вызывает Windows-процедуру `get_hooked`. В cursor draw передаётся `fg.hwnd`. | Вынести проверку источника, идентичность окна и доступ к capture-state в адаптер. Замена одних DLL не перенесёт основной скрипт. |
| [win_guard.lua](../scripts/win_guard.lua) | `user32`/`kernel32`, HWND/PID, `EnumWindows`, foreground, класс/путь процесса, уникальность заголовка; исключение собственного PID перед чтением GUI-заголовков. | macOS identity/focus provider с ограниченным временем ответа и отказом при неоднозначности. Не переносить синхронные межпоточные запросы UI в renderer. |
| [cursor_overlay.lua](../scripts/cursor_overlay.lua) | `GetCursorInfo`, `GetPhysicalCursorPos`, `CopyIcon`, `DrawIconEx`, DWM frame bounds, GDI bitmap; FFI-вызовы графики через библиотеку `obs`. Встроенный указатель Windows Capture отключён. | Либо доказать корректность встроенного курсора macOS capture, либо заменить получение формы/координат и загрузку native graphics. Не рисовать два указателя одновременно. |
| [clipboard.lua](../scripts/clipboard.lua) | GDI+, UTF-16 WinAPI, `GlobalAlloc`, `OpenClipboard`, формат `CF_DIB`, передача владения Windows. | Cocoa pasteboard с настоящими PNG-данными и проверкой результата. |
| [frontend_helpers.lua](../scripts/frontend_helpers.lua) | Запрет при `ffi.os ~= 'Windows'`; загрузка `obs-frontend-api`/`obs`, получение `char*` и освобождение через `bfree`. | Найти реальные загруженные macOS-библиотеки/символы и сохранить правила владения. |
| [Start-ChromeHold.cmd](../Start-ChromeHold.cmd), [Start-ChromeHold.ps1](../tools/Start-ChromeHold.ps1) | PowerShell, WinForms, P/Invoke, Windows-поиск OBS, локальная portable-копия, DWM-размеры, Windows JSON источника и сочетания клавиш. | Отдельный launcher/настройщик для существующего OBS.app и macOS source schema. |
| [Invoke-Lua.ps1](../tools/Invoke-Lua.ps1) | Windows runner загружает `lua51.dll` через .NET/WinAPI. | Обычный LuaJIT для переносимых mocks; отдельный macOS runner только там, где он действительно нужен. |

Полезная переносимая часть уже есть: front/back texrender, удержание готового кадра, явный resume, `frame_serial`, очередь начала записи, таймауты и pending screenshot/clipboard. Но сейчас она смешана с Windows-валидацией; полноценного `platform`-слоя ещё нет.

## Сначала зафиксировать среду, затем выбирать реализацию

Запишите версию macOS, модель CPU, архитектуру **процесса OBS**, версию OBS и Chrome, SDK/deployment target для native-кода, число мониторов и Retina scale. Apple Silicon с нативным arm64 OBS и Intel/x86_64 OBS — разные проверяемые конфигурации. Запуск x86_64 через Rosetta не доказывает работу arm64.

OBS документирует LuaJIT scripting и регистрацию источников именно из Lua; Python не является автоматической заменой Lua-фильтра. Проверьте в настоящем OBS `jit.version`, `jit.os`, `jit.arch`, `require('ffi')`, `require('bit')`, регистрацию тестового фильтра и доступность нужных `obslua` функций. Успех внешнего `luajit` не доказывает состав bindings внутри приложения. [OBS Scripting](https://docs.obsproject.com/scripting)

LuaJIT поддерживает macOS и ARM64 в ветке 2.1, но это не определяет версию, включённую в конкретную сборку OBS. Проверять нужно фактический bundled runtime. В его обозначениях ОС может называться `OSX`, а не `macOS`. [LuaJIT Status](https://luajit.org/status.html), [jit.os / jit.arch](https://luajit.org/ext_jit.html)

Предлагаемая первая цель — одна явно названная версия OBS на macOS 13+ с SDR и одним обычным окном Chrome. Это **предложение для матрицы тестов**, не заявленная минимальная поддерживаемая версия продукта. Apple помечает ряд ScreenCaptureKit API как доступные с macOS 12.3, а проверенный код OBS 33.0.1 содержит дополнительные ограничения доступности. Выбранный минимум надо сверить с целевой сборкой OBS и SDK. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit), [OBS macOS capture 33.0.1](https://github.com/obsproject/obs-studio/blob/33.0.1/plugins/mac-capture/mac-sck-video-capture.m)

## Захват конкретного окна

Первый кандидат — встроенный источник **macOS Screen Capture**, режим **Window Capture**. OBS описывает его как источник на ScreenCaptureKit с режимами дисплея, окна и приложения. Выбор всего приложения может включить другое окно Chrome с ChatGPT; для исходного сценария нужен режим одного окна. [OBS macOS Screen Capture Source](https://obsproject.com/kb/macos-screen-capture-source)

В исходниках OBS **33.0.1** этот источник имеет ID `screen_capture`; `type=1` выбирает окно, `window` содержит `CGWindowID`, `show_cursor` управляет указателем. Для окна создаётся `SCContentFilter` через `initWithDesktopIndependentWindow:`. Это справка по конкретному тегу, **не стабильный публичный контракт JSON для всех версий OBS**. Windows-процедуры `get_hooked` там нет; проверку `capture_matches()` надо спроектировать заново. [Исходник OBS](https://github.com/obsproject/obs-studio/blob/33.0.1/plugins/mac-capture/mac-sck-video-capture.m)

`SCShareableContent` предоставляет список доступных дисплеев, приложений и окон. `SCContentFilter(desktopIndependentWindow:)` задаёт захват указанного окна, а `SCWindow.windowID` — его Core Graphics ID. При собственном capture backend это подходящие публичные строительные блоки. Самостоятельно создавать второй SCStream, когда подходящий источник OBS уже существует, без причины не требуется. [SCShareableContent](https://developer.apple.com/documentation/screencapturekit/scshareablecontent), [SCContentFilter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init(desktopindependentwindow:)), [SCWindow.windowID](https://developer.apple.com/documentation/screencapturekit/scwindow/windowid)

Практический порядок:

1. Создать тестовую сцену с единственным выбранным окном, без display/application capture и посторонних источников под ним. Проверить вкладки, toolbar, кнопки, края и тени окна, неактивное оформление и отсутствие окон поверх Chrome в сохранённой записи.
2. Сохранить выбор как `windowID` вместе с PID, bundle identifier приложения и идентификатором текущей сессии выбора. Заголовок оставить для отображения и дополнительной проверки. Не считать ID вечным и не восстанавливать привязку автоматически после закрытия окна/перезапуска процесса.
3. Сверить ID выбранного окна с настройками **реального** capture source. Настройки подтверждают выбор, но сами по себе не доказывают, что поток уже отдаёт корректные кадры. Ошибка/отзыв разрешения/потеря окна должны удерживать старый кадр либо начальный чёрный, без перехода на дисплей или другое окно.
4. Если целевая OBS не открывает нужное состояние потока через публичные source API, отдельно решить: достаточно ли строго проверяемого адаптера поверх неё или нужен небольшой native OBS-компонент, который сообщает выбранный ID, готовность и ошибки. Не выдавать чтение JSON за аналог `get_hooked`.

### Фокус и два окна одного Chrome

`NSWorkspace.frontmostApplication` сообщает приложение, получающее клавиатурные события. Это не ID активного окна. Одного PID/bundle identifier недостаточно, когда у Chrome открыто несколько окон. [NSWorkspace.frontmostApplication](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication)

Кандидат для проверки фокуса — публичный Accessibility API: приложение через `AXUIElementCreateApplication`, его focused window и доступные title/position/size attributes. Проверка доверия — `AXIsProcessTrustedWithOptions`; вызовы AX могут возвращать ошибки и иметь timeout. Данные надо получать вне graphics callback, публикуя renderer готовый snapshot. [Apple AXUIElement API](https://developer.apple.com/documentation/applicationservices/axuielement_h)

**Открытый инженерный вопрос:** универсальная прямая публичная связь между AX window и `SCWindow.windowID` здесь не реализована и не доказана. Не использовать private SPI вроде `_AXUIElementGetWindow` как обязательную основу. Сопоставление по PID, заголовку и геометрии допустимо исследовать, но при одинаковых окнах оно может быть неоднозначным. Неоднозначность означает hold, а не выбор первого элемента. Сценарий «второе окно того же Chrome с тем же заголовком» обязателен для проверки.

Один только анализ заголовка на слово ChatGPT не защищает от другой страницы в записываемом окне. Поддерживаемый сценарий сохраняет ChatGPT в отдельном окне/приложении; перед уходом пользователь явно удерживает кадр.

## Курсор, Retina и сохранённый кадр

Для первого эксперимента можно проверить встроенный курсор: `SCStreamConfiguration.showsCursor` включает его в поток; по документации Apple он включён по умолчанию. Но свойство не доказывает корректность первого кадра, формы указателя и поведения при потере фокуса на конкретном Mac. [showsCursor](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/showscursor)

Выберите **один** путь композиции:

| Вариант | Что проверять |
| --- | --- |
| Курсор уже входит в кадр macOS source | Не рисовать второй overlay. Убедиться, что кадр до freeze действительно содержит указатель; отдельно проверить холодный старт и первый кадр записи. |
| Source cursor отключён; собственный macOS overlay | Получать форму/hotspot/координаты, хранить последнюю безопасную форму и позицию, иметь видимую резервную стрелку. Текстура браузера и указателя коммитятся вместе. |

Для собственного overlay `NSCursor.currentSystem` — кандидат, возвращающий системную форму и hotspot независимо от приложения, которое установило курсор. Однако его доступность/возможная deprecated-замена должны проверяться в целевом SDK; это не реализация готового `mac_cursor.lua`. Windows GDI/DWM код сюда не подходит. [NSCursor.currentSystem](https://developer.apple.com/documentation/appkit/nscursor/currentsystem)

Не смешивайте AppKit points, координаты Core Graphics, пиксели capture buffer и canvas OBS. Проверяйте направление оси Y, origin каждого монитора, рамку/тени, масштаб и hotspot. `SCContentFilter.pointPixelScale` есть с macOS 14 и описывает перевод points в pixels; для других целевых версий нужен явно проверенный путь. У кадров ScreenCaptureKit есть metadata `contentRect`, `contentScale`, `scaleFactor` и status; нельзя всю геометрию сводить к константе Retina×2. [pointPixelScale](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/pointpixelscale), [SCStreamFrameInfo](https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo)

Сохраните правила существующего фильтра:

- Удерживать **предыдущий завершённый** front buffer до смены фокуса. Не захватывать «последний кадр» уже после Cmd+Tab.
- Рисовать новый браузер и курсор в back buffer. После успеха всех операций и окончания texrender менять front/back и увеличивать `frame_serial`. Ошибка не должна оставлять половину обновлённого кадра.
- При freeze, потере/сворачивании окна и resize удерживать старую текстуру **с её размерами**, не заменять её нулевым source size.
- Не считать отсутствие Lua-исключения доказательством рисования: нулевое число shader passes — тоже неуспех. Проверить холодный first draw без предварительного прогрева курсора.
- Начало записи проходит очередь: валидная выбранная цель → стабильный фокус → новый завершённый cursor frame → вызов frontend start вне render. Повторная команда отменяет очередь; stop работает в любом фокусе. Не auto-resume внутри уже идущей записи.

Удержание frame не равно pause recording. Видео продолжает идти, хотя анимации страницы останавливаются. Случайный Cmd+Tab без предварительного hold не следует объявлять невидимым по одному удачному опыту.

## Предлагаемый platform contract — ещё не реализован

Сначала выделить переносимую state machine, затем подключить Windows и macOS через один интерфейс. Возможные имена ниже — **проект интерфейса**, в текущих файлах таких функций нет.

```lua
-- Предлагаемый интерфейс, НЕ существующий API репозитория.
platform.capabilities()                  -- поддерживаемые capture/cursor/clipboard режимы
platform.validate_source(filter)         -- snapshot выбора + generation либо nil, reason
platform.focus_snapshot(selection)       -- identity, eligible, observed_at либо nil, reason
platform.capture_matches(selection, fg)  -- готовность/совпадение цели либо false, reason
platform.cursor.new()
platform.cursor.draw(state, selection, width, height) -- true лишь при готовом cursor frame
platform.cursor.destroy(state)
platform.clipboard.set_png(path)         -- true либо nil, reason
platform.frontend.get_last_screenshot()  -- string либо nil, reason; освобождение внутри
platform.close()
```

Семантика важнее названий. Snapshot должен включать поколение выбора и признак свежести; просроченный snapshot не разрешает resume. Не хранить borrowed `obs_source_t*` через асинхронную границу без корректного ref/release. Ошибки разрешений, неоднозначности, несовместимого source и отсутствия кадра должны отличаться в диагностике, но одинаково запрещать небезопасное обновление.

AppKit/AX/SCShareableContent и clipboard выполняются на подходящей для них очереди, а renderer использует подготовленные данные и графические операции. Не ждать синхронно main queue, удерживая graphics/script mutex. Ошибка Windows с взаимной блокировкой UI и renderer — полезная регрессия для новой архитектуры, а не рецепт запроса macOS UI из каждого render.

## Native ABI и библиотеки OBS

Не заменяйте строку `obs.dll` на угаданное имя `.dylib`. В фактическом `OBS.app` проверьте расположение framework/dylib, exported symbols, архитектуры и зависимости инструментами `file`, `lipo`, `otool`, `nm`. Предпочтителен уже загруженный runtime OBS; не загружайте вторую независимую копию libobs ради FFI. Все native-компоненты должны иметь архитектуру процесса OBS.

В LuaJIT FFI допустимы только точные C-прототипы. Win32 `long`, `BOOL`, UTF-16 структуры и `__stdcall` нельзя механически переносить в Darwin ABI; размеры и layout зависят от платформы. SWIG userdata из `obslua` не является обычным FFI `void*`, который можно безопасно получить через произвольный cast. [LuaJIT FFI semantics](https://luajit.org/ext_ffi_semantics.html)

Практичный кандидат — небольшой Objective-C/Objective-C++ bridge с простым C ABI: снимок focus/window identity, PNG pasteboard и при необходимости cursor bitmap. Он скрывает Objective-C messaging, autorelease pools, ARC/retain/release и struct-return ABI. Это ещё не выбор обязательного собственного плагина: сравните сложность bridge и native OBS filter после прототипа. Прямой вызов `objc_msgSend` с угаданными сигнатурами особенно опасен на arm64.

OBS frontend screenshot можно сохранить как основу. В теге 33.0.1 есть `obs_frontend_take_source_screenshot` и `obs_frontend_get_last_screenshot`; последний возвращает выделенную C-строку, которую текущий Windows helper копирует и освобождает через `bfree`. Сверить экспорт, владение и Lua binding надо **по версии Mac OBS**, а не по наличию имени в Windows. Не возвращаться автоматически к binding с неизвестным ownership. [Frontend header](https://github.com/obsproject/obs-studio/blob/33.0.1/frontend/api/obs-frontend-api.h), [реализация строки](https://github.com/obsproject/obs-studio/blob/33.0.1/frontend/OBSStudioAPI.cpp)

Ещё одна проверка совместимости: в OBS 33.0.1 глобальная Lua `error()` заменяется hook-функцией журнала. Код очистки ресурсов, рассчитывающий на `pcall`, должен действительно прерывать выполнение; текущий проект использует `assert`. Проверить это и на выбранной Mac-сборке. [Lua scripting implementation](https://github.com/obsproject/obs-studio/blob/33.0.1/shared/obs-scripting/obs-scripting-lua.c)

## PNG в буфер macOS

Снимок получать из **удержанного отфильтрованного источника OBS**, а не через Cmd+Shift+4/5. Сначала дождаться завершения записи PNG; только затем копировать его данные. Поддерживать одну незавершённую операцию: существующее глобальное событие screenshot не следует ошибочно связывать с чужим параллельным снимком.

Для буфера кандидат — `NSPasteboard.general`: прочитать PNG в `Data`, подготовить `NSPasteboardItem`, задать representation `.png`, затем очистить/записать pasteboard и проверить результат. `.png` означает байты изображения, а не текст пути к файлу. [NSPasteboard](https://developer.apple.com/documentation/appkit/nspasteboard), [NSPasteboardItem.setData](https://developer.apple.com/documentation/appkit/nspasteboarditem/setdata(_:fortype:)), [PNG type](https://developer.apple.com/documentation/appkit/nspasteboard/pasteboardtype/png), [writeObjects](https://developer.apple.com/documentation/appkit/nspasteboard/writeobjects(_:))

Это предложенный алгоритм, не готовый проверенный bridge. Учтите исключения Cocoa и конкуренцию за владение буфером; завершение clipboard failure не должно снимать hold. До очистки старого pasteboard проверить читаемость и тип файла. В отдельном тесте прочитать PNG representation обратно, сравнить размеры/RGB и вставить изображение в обычное принимающее приложение. `pbcopy` текста/имени файла не заменяет проверку вставки изображения. Отправка снимков на сайт для такого теста не требуется.

## Разрешения и launcher

OBS требует Screen Recording для захвата окон; его инструкция также указывает Accessibility для сочетаний клавиш, когда OBS не находится на переднем плане. Названия разделов меняются: в новых macOS встречается Screen & System Audio Recording. Следовать стандартному пользовательскому диалогу/настройкам целевой ОС. [OBS Permissions Guide](https://obsproject.com/kb/macos-permissions-guide), [Apple Screen Recording permissions](https://support.apple.com/en-euro/guide/mac-help/mchld6aa7d23/27/mac/27)

AX-проверка фокуса может потребовать отдельного Accessibility-доступа. Если часть логики выполняется отдельным helper app, проверить, **какой процесс** должен получить разрешение; разрешение OBS не считать автоматически разрешением другого приложения. Отказ/отзыв разрешения — штатный сценарий с hold и понятной причиной. Не отключать TCC/SIP, не сбрасывать чужие разрешения и не подавлять системные индикаторы. Не обещать отсутствия индикатора захвата на дисплее: отдельно проверяется только содержимое сохранённого видео.

Вместо Windows launcher предложен небольшой macOS-настройщик либо документированная ручная настройка для первого прототипа:

1. Найти установленный пользователем OBS.app и показать выбираемые окна Chrome по реальным capture IDs. Не запускать отдельный скрытый профиль браузера и не выбирать первое окно молча.
2. Сначала использовать отдельные профиль/scene collection OBS с резервным копированием затрагиваемых файлов. Не копировать Windows `bin/core/obs-plugins`, не переподписывать OBS.app и не редактировать его bundle. Возможность полностью отдельного config root/portable режима проверить в конкретной Mac-сборке; Windows `portable_mode.txt` и layout не переносить как обещание.
3. Записать macOS source schema только после сверки её свойств. Согласовать canvas с пикселями capture, отключить ненужное аудио, сохранить путь вывода, добавить один Hold filter.
4. Подобрать OBS hotkeys на верхних цифрах, без обязательной Fn. Ctrl+Alt на Windows не равен автоматически Command+Option: проверить конфликты системных/браузерных сочетаний, раскладки и работу при фокусе Chrome. Не устанавливать глобальный keyboard hook, если подходят штатные OBS hotkeys.
5. Проверить отказ при уже работающем экземпляре OBS, повторный запуск, пробелы/Unicode в путях и восстановление прежней конфигурации. Получение прав и установка native helper не должны происходить скрыто.

## Какие тесты уже можно запускать без Windows

| Проверка | Реальная переносимость сейчас |
| --- | --- |
| [hold_spec.lua](../tests/hold_spec.lua) | Behavioral mocks подменяют native helpers и OBS. Можно запускать на macOS/Linux через **LuaJIT** с `bit`; это проверяет state machine, а не macOS capture. |
| [cursor_overlay_spec.lua](../tests/cursor_overlay_spec.lua), [clipboard_test.lua](../tests/clipboard_test.lua), [frontend_helpers_spec.lua](../tests/frontend_helpers_spec.lua), [guard_spec.lua](../tests/guard_spec.lua) | Смешивают mocks с WinAPI/Windows ABI и/или real DLL. Их нельзя выдавать за Mac-тесты; сначала разделить portable mocks и платформенные native suites. |
| [analyze_video.py](../tools/analyze_video.py) | Анализ файлов потенциально переносим с Pillow, numpy, imageio-ffmpeg; проверить наличие зависимостей/FFmpeg под архитектуру хоста. Анализ не требует захвата GUI. |
| [check_clipboard.py](../tools/check_clipboard.py) | Читает Windows clipboard через ctypes; для Mac нужен отдельный NSPasteboard reader. |
| [Invoke-Lua.ps1](../tools/Invoke-Lua.ps1), тестовые PowerShell launchers | Это Windows tooling. Наличие PowerShell на Mac не предоставляет `lua51.dll` и WinAPI. |

Из корня checkout, если LuaJIT уже доступен:

```sh
luajit tests/hold_spec.lua
```

Добавить portable CI для state machine можно до появления Mac. Настоящие native macOS/arm64 и capture tests требуют соответствующей машины и пользовательских разрешений; headless CI не заменяет эту часть. Не отмечать пропущенный native suite как PASS.

## Последовательность разработки и приёмки

1. **Диагностика без изменений приложений.** Версии/архитектуры, scripting smoke, source properties, permissions и место загрузки библиотек. Результат — короткая таблица подтверждённых возможностей и открытых вопросов.
2. **Выделение platform contract.** Сохранить Windows поведение и запустить его существующие regression tests. Добавить macOS/Linux mocks без загрузки Windows helpers при старте модуля.
3. **Минимальный Mac захват и identity.** Одно окно, правильный ID, отказ при другом окне/двойниках и при недоступном focus snapshot. До решения этой части не объявлять безопасный resume.
4. **Транзакционный browser+cursor кадр.** Cold first draw, видимая форма/hotspot, freeze/return, Retina и переход между мониторами. Проверка renderer не должна зависеть от открытия окна свойств/предварительного screenshot.
5. **PNG/pasteboard и запуск записи.** Сохранение PNG без UI, обратное чтение/вставка, очереди/отмена/таймауты и первый кадр видео.
6. **Launcher и документация.** Только после работающего прототипа; затем отдельный чистый запуск по инструкции человеком или агентом, не знакомым с отладочной сессией.

Приёмка на Mac дополняет [общие критерии](ACCEPTANCE.md):

| Сценарий | Что должно быть в доказательствах |
| --- | --- |
| Холодный запуск → сразу Start без предварительных Hold/Resume | Курсор виден в самом первом decoded кадре; нет чёрного прогрева или записи старого cache. |
| Auto-arm → потеря фокуса → возврат → Start | Новый кадр с новой позицией курсора до начала записи; старт из чужого окна отвергнут. |
| Hold → движение мыши/ChatGPT в другом окне | RGB исходного PNG и удержанного кадра с курсором совпадает; в видео нет Cmd+Tab, ChatGPT, неактивных кнопок и системного интерфейса снимка. |
| Resume | Первые переходные кадры уже безопасны; указатель ровно один, форма/позиция корректны. |
| Двойники окон и смена ID/PID | Ни один не выбирается по первому совпадению имени; закрытая цель не заменяется другим окном автоматически. |
| Minimize, fullscreen/Spaces, Mission Control, screen lock, sleep/wake | Для каждого явно описать результат; неподдерживаемые случаи удерживают безопасный кадр. Отдельно проверить разрешение/запрет возврата. |
| Retina 1×/2×/scaled, перенос окна между мониторами | Нет систематического смещения cursor/hotspot, непокрытых областей и перехода к чужому контенту. |
| Снимок и pasteboard | Настоящая PNG representation; размеры и RGB после обратного чтения; успешная вставка изображением. |
| Ошибки и ресурсы | Отказ/отзыв разрешений, source/render/cursor/clipboard failure и timeout оставляют hold; stop доступен независимо от фокуса; repeated start отменяет очередь. Проверены GPU/CF/Cocoa ownership и штатный shutdown. |

Для отчёта сохранить версии, конфигурацию, последовательность действий, относительные пути к тестовому видео/PNG, число реально декодированных кадров, первые/последние кадры каждого перехода и ограничения. PNG сравнивать по декодированному RGB, видео оценивать с учётом сжатия. Не выдавать одинаковые хеши маленького grayscale preview за полное RGB-сравнение или доказательство корректного курсора.

Тестовые страницы и окна должны быть безопасными для публикации. Личные вкладки, config dump, снимки буфера и записи не добавлять в публичный Git по умолчанию. Реальные Mac-артефакты можно хранить локально, публикуя обезличенный отчёт; исходная Windows-приёмка не является Mac-приёмкой.

## Готовое задание следующему ИИ-агенту

```text
Разработай macOS-порт Chrome Hold в этом checkout. Сначала прочитай инструкции
репозитория, README.md, docs/MACOS_PORT.md, docs/USAGE.md, docs/ACCEPTANCE.md,
docs/TEST_CURSOR_START.md и реальные scripts/*, tests/*, tools/*, относящиеся к задаче.
Недоступную личную историю не объявляй прочитанной и не проси секреты: требования
и ограничения для переноса сохранены в публичных файлах. Проверь git status.

Сейчас реализован Windows-вариант; macOS адаптера, bridge и launcher нет.
Предложенный platform contract из MACOS_PORT.md не считай существующим API.
Сначала проверь фактические версии/архитектуры Mac, OBS, LuaJIT/FFI и Chrome,
разрешения и source schema установленного OBS. Сверяй API с первичными OBS/Apple
источниками под эту версию. Не копируй Windows DLL/JSON/ABI в macOS.

Цель: запись всего выбранного Chrome с вкладками/кнопками/курсором; отдельный
ChatGPT и переключение к нему не попадают в запись. Перед уходом разрешено
удерживать предыдущий завершённый browser+cursor кадр; запись продолжает идти.
PNG всего браузера и буфер изображением без системной панели снимка. Звук не нужен.
Старт записи обязан дождаться нового безопасного кадра с курсором и не брать
старый auto-held cache. Ошибки, неоднозначный target, отсутствие разрешения или
кадра оставляют hold. Stop работает при любом фокусе.

Сохрани Windows-работоспособность. Выдели переносимую state machine и native
адаптеры, покрывая их отдельными mocks/native tests. Используй независимые
субагенты для исследования/проверки, если среда поддерживает их, разделяя файлы.
Не выполняй синхронные AX/AppKit запросы из renderer. Не обходи TCC/SIP и
не меняй рабочие профили/разрешения молча; системные разрешения даёт пользователь.
Native bridge/OBS plugin выбирай по проверенным ограничениям, а не по названию проекта.

Проверь cold start без предварительных 8/9 или окна свойств, auto-held restart,
переходы к другому окну/ChatGPT, курсор/hotspot, Retina, duplicate windows,
close/minimize и PNG/pasteboard. Сохрани тестовое видео и проверь первые и
переходные кадры, а не только OBS preview. Без доступного Mac не объявляй
native проверки пройденными: выполни независимые подготовительные шаги и
зафиксируй точный оставшийся runtime этап.

Обнови документацию, состояние/передачу согласно доступным правилам репозитория.
Отдельно перечисли реализованное, фактически проверенное, предложенное и
непроверенное. Не публикуй личные конфигурации, clipboard, скриншоты или видео.
```

При обновлении этого документа заменяйте предложения подтверждёнными результатами только вместе с исходниками и воспроизводимой Mac-проверкой. Сохраняйте ссылки на проверенные версии API и отдельно отмечайте каждую поддержанную архитектуру/версию ОС.
