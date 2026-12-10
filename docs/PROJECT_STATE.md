# Состояние Chrome Hold

Обновлено: 2026-12-10.

## Готово

Windows реализация завершена для Chrome / OBS33.0.1 / Windows11 / SDR. Это Lua-фильтр и Windows launcher, без собственной сборки C++. **Mac-версии пока нет**: доступен проверяемый план переноса в [MACOS_PORT.md](MACOS_PORT.md).

Рабочий сценарий: отдельный записываемый Chrome с уникальным заголовком; ChatGPT в другом окне/приложении; Ctrl+Alt+8 до ухода, Ctrl+Alt+9 после возвращения; Ctrl+Alt+0 начинает запись только с нового полного кадра с курсором, останавливает из любого окна. Звук не нужен. Соседняя вкладка ChatGPT в записываемом окне не поддерживается.

[README](../README.md) — запуск, [USAGE](USAGE.md) — подробности, [ARCHITECTURE](ARCHITECTURE.md) — карта кода, [CONTRIBUTING](../CONTRIBUTING.md) — разработка, [NEXT_AGENT_PROMPT](../NEXT_AGENT_PROMPT.md) — начало следующего чата.

## Реализация

- Launcher выбирает существующее окно Chrome и готовит отдельную portable-копию установленного OBS в .runtime/obs. Обычная AppData-конфигурация не заменяется; папка установки OBS обнаруживается или передаётся параметром -ObsRoot.
- WGC2, cursor=false, client_area=false, priority1, force_sdr=true, capture_audio=false. Один источник и один Chrome Hold filter, audio devices отключены. Видео/PNG в recordings/.
- scripts/chrome_hold.lua — front/back GPU, pin/foreground/get_hooked, start queue, hold/resume, PNG/clipboard. Win32 guard, курсор и буфер разделены по модулям, но main тоже содержит Windows-привязки.
- Публичные tests/ и tools/ содержат воспроизводимые проверки. Test runtime driver в рабочую коллекцию не включён.

## Проверки и пределы доказательства

- 31 поведенческий тест hold_spec PASS; cursor cold/zero-pass/native suites PASS, 60 native извлечений/fallback без GDI/USER утечек; clipboard и frontend ownership проверки PASS на Windows.
- Исходная приёмка:347,40с,10421decoded/packetкадр;12пар PNG и9верхних панелей побитно совпали. Проверены настоящий ChatGPT отдельно, возврат, реальные resize/minimize/close и RGB CF_DIB. AAC содержит тишину.
- Последняя регрессия старта: два MKV832/389decodedкадров, видимый курсор с первого кадра. Hold PNG точны; resume и start после auto-hold меняют только две области указателя (506пикселей). Отчёты [TEST_REPORT_FINAL](TEST_REPORT_FINAL.md) и [TEST_CURSOR_START](TEST_CURSOR_START.md).
- Исходные видео, снимки, runtime-конфиги и журналы локальны и **не поставляются в GitHub**. Отчёт фиксирует выполненные проверки, а не утверждает, что читатель может скачать исходные доказательства. Повторяйте приёмку на своей системе.
- Mac, HDR, произвольные downstream-фильтры и универсальная незаметность не проверялись. Обновление OBS/Chrome может требовать повторной приёмки.

## Публикация и следующие шаги

Опубликован самостоятельный публичный репозиторий [Pchela441/chrome-hold](https://github.com/Pchela441/chrome-hold), ветка main: исходники, GPL-2.0-or-later, инструкции пользователя/разработчика, переносимый контекст агентов и план Mac-порта. Первый коммит13e3535 успешно отправлен; анонимное клонирование проверено. В чистом клоне повторно прошли31state tests и cursor native/mock suite. Публикационный аудит43файлов: нет личных путей/чатов/типовых credential patterns;73относительные Markdown-ссылки разрешаются, BOM Windows launcher сохранён. Локальные записи/конфиги/checkpoint исключены.

Windows разработка завершена. Первое действие следующего агента — восстановить контекст по AGENTS.md и выполнить **новый запрос** пользователя. Для запроса Mac-порта сначала проверить среду/OBS/архитектуру на реальном Mac и определить первый минимальный эксперимент; не начинать с массовой замены WinAPI.

## Локальная память

Необязательный docs/LOCAL_STATE.md игнорируется Git и может содержать точный путь checkpoint разработчика. В чужом клоне его отсутствие нормально. Личные чаты/пути не нужны для понимания проекта.
