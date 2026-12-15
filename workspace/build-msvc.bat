@echo off
setlocal

set "POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%POWERSHELL%" (
    echo ERROR: Windows PowerShell was not found: "%POWERSHELL%"
    exit /b 20
)

"%POWERSHELL%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0.vscode\build-msvc.ps1" %*
exit /b %ERRORLEVEL%
