@echo off
rem SPDX-License-Identifier: GPL-2.0-or-later
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0tools\Start-ChromeHold.ps1" %*
set "chromeHoldExitCode=%errorlevel%"
if not "%chromeHoldExitCode%"=="0" (
    echo.
    echo Chrome Hold could not start. Read the error above, then press any key.
    pause >nul
)
exit /b %chromeHoldExitCode%
