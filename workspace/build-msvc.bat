@echo off
setlocal

set "POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%POWERSHELL%" (
    echo ERROR: Windows PowerShell was not found: "%POWERSHELL%"
    exit /b 20
)

"%POWERSHELL%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0.vscode\build-msvc.ps1" %*
set "BUILD_EXIT_CODE=%ERRORLEVEL%"

if not "%BUILD_EXIT_CODE%"=="0" (
    echo.
    echo Build failed. Review the compiler output above.
    echo Press any key to close this task terminal...
    pause >nul
)

exit /b %BUILD_EXIT_CODE%
