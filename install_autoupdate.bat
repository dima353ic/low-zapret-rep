@echo off
chcp 65001 > nul
title Install Zapret Kruto Auto-Update

:: Self-elevate to Admin
net session >nul 2>&1
if not %errorlevel%==0 (
    echo Requesting administrator rights...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

set "DIR=%~dp0"
if "%DIR:~-1%"=="\" set "DIR=%DIR:~0,-1%"
set "SCRIPT=%DIR%\update.ps1"

if not exist "%SCRIPT%" (
    echo [ERROR] update.ps1 not found in "%DIR%"
    pause
    exit /b 1
)

echo Registering scheduled task ZapretKrutoAutoUpdate...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$task='ZapretKrutoAutoUpdate';" ^
  "$action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"\"%SCRIPT%\"\"' -WorkingDirectory '%DIR%';" ^
  "$t1=New-ScheduledTaskTrigger -AtStartup; $t1.Delay='PT20S';" ^
  "$t2=New-ScheduledTaskTrigger -AtLogOn; $t2.Delay='PT15S';" ^
  "$principal=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest;" ^
  "$settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 2);" ^
  "Register-ScheduledTask -TaskName $task -Action $action -Trigger @($t1,$t2) -Principal $principal -Settings $settings -Force | Out-Null;" ^
  "Write-Host 'Task registered OK.'"

if errorlevel 1 (
    echo [ERROR] Failed to register scheduled task.
    pause
    exit /b 1
)

echo.
echo Running initial update check now...
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
echo.
echo Done! Logs: "%DIR%\utils\update.log"
echo Auto-update will silently check GitHub on PC startup/logon.
pause
