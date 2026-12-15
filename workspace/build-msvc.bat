@echo off
setlocal EnableExtensions EnableDelayedExpansion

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

if not defined VCToolsInstallDir (
    echo ERROR: VsDevCmd did not set VCToolsInstallDir.
    exit /b 16
)

set "COMPILER=%VCToolsInstallDir%bin\Hostx64\x64\cl.exe"
set "NINJA=%NINJADIR%\ninja.exe"
if not exist "%COMPILER%" (
    echo ERROR: MSVC compiler was not found: "%COMPILER%"
    exit /b 17
)

set "PATH=%NINJADIR%;%PATH%"
set "COMPILER_FORWARD=%COMPILER:\=/%"
set "NINJA_FORWARD=%NINJA:\=/%"

rem If the build cache belongs to another MSVC/Ninja installation, preserve it and create a clean cache.
if exist "%~dp0build\CMakeCache.txt" (
    set "RESET_BUILD=0"
    findstr /I /C:"%COMPILER_FORWARD%" "%~dp0build\CMakeCache.txt" >nul
    if errorlevel 1 set "RESET_BUILD=1"
    findstr /I /C:"%NINJA_FORWARD%" "%~dp0build\CMakeCache.txt" >nul
    if errorlevel 1 set "RESET_BUILD=1"

    if "!RESET_BUILD!"=="1" (
        set "OLD_BUILD=%~dp0build.previous-toolchain-%RANDOM%"
        echo Existing CMake cache belongs to another toolchain.
        echo Preserving old build directory as "!OLD_BUILD!"
        move "%~dp0build" "!OLD_BUILD!" >nul
        if errorlevel 1 exit /b 18
    )
)

if not exist "%~dp0build\CMakeCache.txt" (
    echo Configuring project with the detected MSVC Build Tools...
    "%CMAKE%" -S "%~dp0" -B "%~dp0build" -G Ninja -DCMAKE_BUILD_TYPE=Debug
    if errorlevel 1 exit /b 19
)

if "%~1"=="" (
    set "BUILD_TARGET=all"
) else (
    set "BUILD_TARGET=%*"
)

"%CMAKE%" --build "%~dp0build" --config Debug --target %BUILD_TARGET%
exit /b %errorlevel%
