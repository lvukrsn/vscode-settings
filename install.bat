@echo off
setlocal
title MosPolytech VS Code Offline Installer
echo.
echo ================================================
echo   MosPolytech - One-click Offline Installation
echo ================================================
echo.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-offline.ps1"
set "INSTALL_EXIT=%ERRORLEVEL%"
echo.
if not "%INSTALL_EXIT%"=="0" (
    echo Installation failed with exit code %INSTALL_EXIT%.
    pause
)
exit /b %INSTALL_EXIT%
