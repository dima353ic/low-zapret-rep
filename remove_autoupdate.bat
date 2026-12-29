@echo off
chcp 65001 > nul
title Remove Zapret Kruto Auto-Update

net session >nul 2>&1
if not %errorlevel%==0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -Command "Unregister-ScheduledTask -TaskName 'ZapretKrutoAutoUpdate' -Confirm:$false -ErrorAction SilentlyContinue; Write-Host 'ZapretKrutoAutoUpdate task removed (if existed).'"
pause
