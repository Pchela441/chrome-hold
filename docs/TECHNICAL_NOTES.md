# Техническое решение Chrome Hold

Обновлено: 2026-12-10. Рабочий сценарий и приёмка — [USAGE.md](USAGE.md), [TEST_REPORT_FINAL.md](TEST_REPORT_FINAL.md).

## Захват и удержание

Используется Lua-фильтр OBS SDR, без отдельной сборки C++. Window Capture WGC получает полный Chrome. Два `gs_texrender`: новый кадр рисуется в back, а front заменяется только после успешного рендера браузера **и собственного курсора**. Hold прекращает обновление front; запись OBS не приостанавливается. При ошибке остаётся предыдущий полный кадр, при отсутствии такого кадра — чёрный вывод.

Явный resume требует 350мс стабильного фокуса, совпадения закреплённого HWND/PID, уникального заголовка и действительного `get_hooked` Window Capture с теми же title/class/exe. Настройки проверяются перед каждым новым захватом. Заголовки читаются через WinAPI. При EnumWindows пропускаются окна собственного процесса **до GetWindowTextW**, иначе синхронный WM_GETTEXT может создать deadlock между GUI и graphics thread OBS.

## Курсор

Встроенный cursor capture отключён. `cursor_overlay.lua` получает форму Win32, hotspot и физические координаты относительно DWM extended frame bounds, рисует BGRA-текстуру через native graphics API OBS. Вне окна остаются последние координаты/форма. При прозрачном системном курсоре используются stock arrow, затем генерируемая контрастная стрелка; восстановление системной формы перепроверяется каждые60кадров. Курсор компонуется до сохранения front, поэтому PNG/запись удерживают его вместе с браузером. Цветные alpha-курсоры и монохромная inversion mask обработаны отдельно; яркость XOR в linear SDR может отличаться от побитовой Windows sRGB.

## PNG и буфер

Ctrl+Alt+0 ставит ограниченный пятью секундами запрос старта: проверяет выбранное/закреплённое окно, ждёт 350мс стабильного фокуса и WGC hook, включает live и требует новый `frame_serial` после успешной отрисовки браузера и курсора. Только затем таймер вызывает запись. Старый held-кеш не считается готовым начальным кадром. Потеря фокуса, изменение источника, ошибка рендера, hold и повторный0 отменяют запрос; остановка действующей записи доступна при любом фокусе.

Main timer запрашивает screenshot parent уже после hold. Глобальное событие SCREENSHOT_TAKEN переводит локальный PNG в CF_DIB через GDI+/GDI, без Win+Shift+S, процессов оболочки и панели снимка. Пока снимок/буфер pending, resume отклоняется. Timeout/ошибка не снимает hold.

`frontend_helpers.lua` копирует char* пути и освобождает его `bfree`: у Lua binding OBS33.0.1 отсутствует владение возвращаемой строкой. OBS также подменяет глобальный Lua `error()` на логгер; код отказа использует `assert`, что отдельно проверено тестами. GPU, GDI, clipboard memory и callback освобождаются; оба успешных runtime shutdown показали `Number of memory leaks: 0`.

## Подготовленный запуск

`Start-ChromeHold.cmd` запускает Windows PowerShell5 STA и выбор обычного окна Chrome. Подготовка read-only перечисляет окна, исключает ChatGPT/дубликаты/свёрнутые окна и пишет только собственные portable profile/collection ChromeHold. Native размер DWM округляется до чётного, источник помещается SCALE_INNER в холст. Все audio devices отсутствуют, источник muted/mixers0/capture_audio=false. Комбинации цифрами0/8/9 не зависят от Fn.

## Первичные источники

Реализация сверена с установленным OBS33.0.1, а не только с изменяемой веткой master:

- [Lua sources/scripting](https://docs.obsproject.com/scripting).
- [GPU delay render pipeline](https://github.com/obsproject/obs-studio/blob/33.0.1/plugins/obs-filters/gpu-delay.c).
- [Window Capture / get_hooked](https://github.com/obsproject/obs-studio/blob/33.0.1/plugins/win-capture/window-capture.c).
- [Window priority enum](https://github.com/obsproject/obs-studio/blob/33.0.1/libobs/util/windows/window-helpers.h): TITLE=1; [кодирование заголовков](https://github.com/obsproject/obs-studio/blob/33.0.1/libobs/util/windows/window-helpers.c): #22 для #, #3A для двоеточия.
- [ScreenshotObj](https://github.com/obsproject/obs-studio/blob/33.0.1/frontend/utility/ScreenshotObj.cpp), [frontend API](https://github.com/obsproject/obs-studio/blob/33.0.1/frontend/api/obs-frontend-api.h).
- [Lua error hook](https://github.com/obsproject/obs-studio/blob/33.0.1/shared/obs-scripting/obs-scripting-lua.c).
- [Microsoft GetWindowTextW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getwindowtextw).
- [Portable OBS](https://obsproject.com/kb/portable-mode).

Исследование 2026-12-09 предлагало только гипотезу отдельного Chrome и предварительно сохранённого кадра. 2026-12-10 этот путь реализован и проверен; собственный cursor compositor добавлен после фактической проверки, а не предположения о галочке Capture Cursor. Автоудержание при потере фокуса является дополнительной защитой; основной сценарий требует Ctrl+Alt+8 **до** переключения.
