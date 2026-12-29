# low-zapret-rep

Автообновление конфигов, списков, `lua`-скриптов и `.bin`-фейков для `zapret_kruto` (Windows-служба `zapret`).

## Для друзей (один раз)
1. Скопируйте `update.ps1`, `install_autoupdate.bat` и `remove_autoupdate.bat` в вашу папку `zapret_kruto\` (где лежит `service.bat`).
2. Запустите `install_autoupdate.bat` (от имени администратора).
3. Готово — при каждом запуске/входе в Windows скрипт тихо:
   - скачивает маленький `manifest.json`,
   - сверяет `SHA-256` локальных файлов,
   - если ничего не менялось — сразу выходит (~0.2 сек),
   - если что-то обновилось (или поменялся `activeConfig`) — докачивает **только изменённые файлы**, проверяет хэш, делает бэкап, обновляет службу `zapret` и проверяет, что `winws2.exe` запустился (при сбое сам откатывает бэкап).
   - если запущена игра с античитом (`DeadByDaylight`, `Fortnite`, `EasyAntiCheat`) — откладывает перезапуск до следующего раза.

Логи: `utils\update.log`.  
Удалить автообновление: `remove_autoupdate.bat`.

## Что обновляется
- Активный конфиг (`activeConfig` в `manifest.json`, сейчас `general (ULTRA).bat`)
- Все `lists\*.txt` (без `*.bak*`)
- Все `lua\*.lua`
- Все `bin\*.bin` (бинарники `winws2.exe` / `WinDivert*.dll/.sys` **не** затрагиваются)

Локальные переключатели друзей (`Game Filter`, `YouTube WS`) при пересборке `ImagePath` сохраняются.
