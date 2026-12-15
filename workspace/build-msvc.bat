@echo off
setlocal EnableExtensions

set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
    echo ERROR: vswhere.exe was not found.
    echo Install Visual Studio Build Tools with the C++ workload first.
    exit /b 10
)

for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products Microsoft.VisualStudio.Product.BuildTools -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSINSTALL=%%i"

if not defined VSINSTALL (
    echo ERROR: No Visual Studio Build Tools installation with MSVC was found.
    exit /b 11
)

set "VSDEVCMD=%VSINSTALL%\Common7\Tools\VsDevCmd.bat"
set "CMAKE=%VSINSTALL%\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
set "NINJADIR=%VSINSTALL%\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"

if not exist "%VSDEVCMD%" (
    echo ERROR: VsDevCmd.bat was not found: "%VSDEVCMD%"
    exit /b 12
)
if not exist "%CMAKE%" (
    echo ERROR: CMake was not found. Add the C++ CMake tools component in Build Tools Installer.
    exit /b 13
)
if not exist "%NINJADIR%\ninja.exe" (
    echo ERROR: Ninja was not found. Add the C++ CMake tools component in Build Tools Installer.
    exit /b 14
)

call "%VSDEVCMD%" -arch=amd64 -host_arch=amd64
if errorlevel 1 exit /b 15

set "PATH=%NINJADIR%;%PATH%"

if "%~1"=="" (
    set "BUILD_TARGET=all"
) else (
    set "BUILD_TARGET=%*"
)

"%CMAKE%" --build "%~dp0build" --config Debug --target %BUILD_TARGET%
exit /b %errorlevel%
