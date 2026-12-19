@echo off
setlocal
title MosPolytech VS Code Offline Installer
echo.
echo ================================================
echo   MosPolytech - One-click Offline Installation
echo ================================================
echo.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-offline.ps1" %*
set "INSTALL_EXIT=%ERRORLEVEL%"
echo.
if "%INSTALL_EXIT%"=="3010" (
    echo.
    echo Visual Studio Build Tools were installed successfully.
    echo Windows restart is required. Restart, then run install.bat again.
    pause
    exit /b 3010
)
if not "%INSTALL_EXIT%"=="0" (
    echo Installation failed with exit code %INSTALL_EXIT%.
    pause
)
exit /b %INSTALL_EXIT%
