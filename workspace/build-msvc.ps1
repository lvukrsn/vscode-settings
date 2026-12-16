[CmdletBinding()]
param(
    [string]$Target = "all",
    [switch]$ConfigureOnly,
    [switch]$SeaBattle
)

$ErrorActionPreference = "Stop"

$workspaceRoot = Split-Path -Parent $PSScriptRoot
$projectRoot = $workspaceRoot

if ($SeaBattle) {
    $projectRoot = Join-Path $workspaceRoot "lab10_sea_battle"
    if (-not (Test-Path -LiteralPath (Join-Path $projectRoot "CMakeLists.txt") -PathType Leaf)) {
        throw "The separate SeaBattle CMake project was not found: $projectRoot"
    }
}

$buildDir = Join-Path $projectRoot "build"
$markerName = ".vscode-msvc-toolchain.json"

# Find the standalone Build Tools installation.
$vswherePath = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path -LiteralPath $vswherePath -PathType Leaf)) {
    throw "vswhere.exe was not found. Install Visual Studio Build Tools with the C++ workload."
}

$buildToolsPath = (& $vswherePath -latest -products Microsoft.VisualStudio.Product.BuildTools  -property installationPath | Select-Object -First 1)
if ([string]::IsNullOrWhiteSpace($buildToolsPath)) {
    throw "No Visual Studio Build Tools installation with the MSVC x64/x86 component was found."
}
$buildToolsPath = $buildToolsPath.Trim()

$vsDevCmdPath = Join-Path $buildToolsPath "Common7\Tools\VsDevCmd.bat"
$cmakePath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
$ninjaPath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"

foreach ($path in @($vsDevCmdPath, $cmakePath, $ninjaPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required Build Tools file is missing: $path. Add the C++ CMake tools component."
    }
}

# Select a complete MSVC toolset BEFORE initializing the developer environment.
$msvcRoot = Join-Path $buildToolsPath "VC\Tools\MSVC"

if (-not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
    throw "MSVC toolset directory was not found: $msvcRoot"
}

$toolsetDirectory = Get-ChildItem -LiteralPath $msvcRoot -Directory |
    Where-Object {
        $_.Name -match '^\d+(\.\d+)+$' -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
    } |
    Sort-Object { [version]$_.Name } -Descending |
    Select-Object -First 1

if (-not $toolsetDirectory) {
    throw "No complete MSVC x64 toolset was found under: $msvcRoot"
}

$toolsetVersion = $toolsetDirectory.Name
# Remove inherited developer variables from the PowerShell process as well.
# Variables cleared by VsDevCmd do not appear in its "set" output, so they
# must be removed before importing the fresh environment.
$variablesToReset = @(
    "VSCMD_VER", "VSCMD_ARG_HOST_ARCH", "VSCMD_ARG_TGT_ARCH",
    "VSINSTALLDIR", "VisualStudioVersion", "VCINSTALLDIR", "DevEnvDir",
    "VCToolsInstallDir", "VCToolsVersion", "WindowsSdkDir", "WindowsSDKVersion",
    "UniversalCRTSdkDir", "UCRTVersion", "INCLUDE", "LIB", "LIBPATH",
    "CL", "_CL_", "LINK", "_LINK_"
)

foreach ($variableName in $variablesToReset) {
    [Environment]::SetEnvironmentVariable($variableName, $null, [EnvironmentVariableTarget]::Process)
}

# Import the developer environment established by VsDevCmd into this PowerShell process.
$tempEnvironmentScript = Join-Path $env:TEMP ("vscode-msvc-env-" + [guid]::NewGuid().ToString("N") + ".cmd")
$environmentScriptContent = @"
@echo off
rem Start from a clean MSVC environment. VS Code may inherit stale variables
rem from another Visual Studio installation or a previously opened dev shell.
set "VSCMD_VER="
set "VSCMD_ARG_HOST_ARCH="
set "VSCMD_ARG_TGT_ARCH="
set "VSINSTALLDIR="
set "VisualStudioVersion="
set "VCINSTALLDIR="
set "DevEnvDir="
set "VCToolsInstallDir="
set "VCToolsVersion="
set "WindowsSdkDir="
set "WindowsSDKVersion="
set "UniversalCRTSdkDir="
set "UCRTVersion="
set "INCLUDE="
set "LIB="
set "LIBPATH="
set "CL="
set "_CL_="
set "LINK="
set "_LINK_="
call "$vsDevCmdPath" -arch=amd64 -host_arch=amd64 -vcvars_ver=$toolsetVersion >nul
if errorlevel 1 exit /b 1
set
"@

try {
    Set-Content -LiteralPath $tempEnvironmentScript -Value $environmentScriptContent -Encoding ASCII
    $environmentCommand = 'call "' + $tempEnvironmentScript + '"'
    $environmentLines = & $env:ComSpec /d /c $environmentCommand
    $environmentExitCode = $LASTEXITCODE
}
finally {
    if (Test-Path -LiteralPath $tempEnvironmentScript) {
        Remove-Item -LiteralPath $tempEnvironmentScript -Force
    }
}

if ($environmentExitCode -ne 0) {
    throw "VsDevCmd.bat failed with exit code $environmentExitCode."
}

foreach ($line in $environmentLines) {
    $separator = $line.IndexOf("=")
    if ($separator -le 0) {
        continue
    }

    $name = $line.Substring(0, $separator)
    $value = $line.Substring($separator + 1)

    # Skip cmd.exe pseudo-variables such as =C: and import normal environment variables.
    if ($name -match "^[A-Za-z_][A-Za-z0-9_]*$") {
        [Environment]::SetEnvironmentVariable($name, $value, [EnvironmentVariableTarget]::Process)
    }
}

# Resolve the compiler from the Build Tools instance selected by vswhere.
# Do not trust VCToolsInstallDir blindly: a previously opened VS developer shell can
# leave stale Community/Insiders variables in the process environment.
$msvcRoot = Join-Path $buildToolsPath "VC\Tools\MSVC"
if (-not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
    throw "MSVC toolset directory was not found under the selected Build Tools instance: $msvcRoot"
}

$toolsetDirectory = Get-ChildItem -LiteralPath $msvcRoot -Directory |
    Where-Object {
        $_.Name -match '^\d+(\.\d+)+$' -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
    } |
    Sort-Object { [version]$_.Name } -Descending |
    Select-Object -First 1

if (-not $toolsetDirectory) {
    throw "No MSVC toolset version was found under: $msvcRoot"
}

$toolsetVersion = $toolsetDirectory.Name
$env:VCToolsInstallDir = Join-Path $toolsetDirectory.FullName ""
$env:VCToolsVersion = $toolsetVersion
$compilerPath = Join-Path $toolsetDirectory.FullName "bin\Hostx64\x64\cl.exe"

if (-not (Test-Path -LiteralPath $compilerPath -PathType Leaf)) {
    throw "MSVC compiler was not found in the selected Build Tools instance: $compilerPath"
}
$sdkVersion = $env:WindowsSDKVersion
if ([string]::IsNullOrWhiteSpace($sdkVersion)) {
    throw "VsDevCmd did not define WindowsSDKVersion."
}
if ([string]::IsNullOrWhiteSpace($env:WindowsSdkDir)) {
    throw "VsDevCmd did not define WindowsSdkDir."
}
$sdkVersion = [regex]::Replace($sdkVersion, "[\\/]+$", "")

# Build an explicit, deterministic x64 library search path. Do not rely on an
# inherited LIB value, which can point to a removed Community/Insiders instance.
$msvcLibraryPath = Join-Path $toolsetDirectory.FullName "lib\x64"
$sdkLibraryRoot = Join-Path $env:WindowsSdkDir "Lib\$sdkVersion"
$ucrtLibraryPath = Join-Path $sdkLibraryRoot "ucrt\x64"
$umLibraryPath = Join-Path $sdkLibraryRoot "um\x64"
$libraryPaths = @($msvcLibraryPath, $ucrtLibraryPath, $umLibraryPath)

foreach ($libraryPath in $libraryPaths) {
    if (-not (Test-Path -LiteralPath $libraryPath -PathType Container)) {
        throw "Required x64 library directory is missing: $libraryPath"
    }
}

$runtimeLibrary = Join-Path $msvcLibraryPath "msvcrtd.lib"
if (-not (Test-Path -LiteralPath $runtimeLibrary -PathType Leaf)) {
    throw "MSVC debug runtime library was not found: $runtimeLibrary"
}

$env:LIB = $libraryPaths -join ";"

Write-Host "Build Tools: $buildToolsPath"
Write-Host "MSVC: $toolsetVersion"
Write-Host "Compiler: $compilerPath"
Write-Host "CMake: $cmakePath"
Write-Host "Ninja: $ninjaPath"
Write-Host "Windows SDK: $sdkVersion"
Write-Host "MSVC libraries: $msvcLibraryPath"

# The marker belongs to this launcher. A build folder without a matching marker is treated
# as a cache from another toolchain and is preserved under a timestamped backup name.
$toolchainMarker = [ordered]@{
    LauncherVersion = 3
    BuildTools = $buildToolsPath
    MSVC = $toolsetVersion
    Compiler = $compilerPath
    CMake = $cmakePath
    Ninja = $ninjaPath
    WindowsSDK = $sdkVersion
} | ConvertTo-Json -Compress

$markerPath = Join-Path $buildDir $markerName
$needsConfigure = $true

if (Test-Path -LiteralPath $buildDir -PathType Container) {
    $markerMatches = $false

    if ((Test-Path -LiteralPath $markerPath -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $buildDir "CMakeCache.txt") -PathType Leaf)) {
        $existingMarker = (Get-Content -LiteralPath $markerPath -Raw).Trim()
        $markerMatches = [string]::Equals($existingMarker, $toolchainMarker, [StringComparison]::OrdinalIgnoreCase)
    }

    if ($markerMatches) {
        $needsConfigure = $false
    }
    else {
        $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $backupRoot = Join-Path $env:LOCALAPPDATA "polytech_lab-build-backups"
        New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
        $projectName = Split-Path -Leaf $projectRoot
        $backupBuildDir = Join-Path $backupRoot "$projectName-build-$timestamp"
        $suffix = 1

        while (Test-Path -LiteralPath $backupBuildDir) {
            $backupBuildDir = Join-Path $backupRoot "$projectName-build-$timestamp-$suffix"
            $suffix++
        }

        Write-Host "The existing build directory has no matching toolchain marker."
        Write-Host "Preserving it outside the Git repository as: $backupBuildDir"
        Move-Item -LiteralPath $buildDir -Destination $backupBuildDir
    }
}

if ($needsConfigure) {
    New-Item -ItemType Directory -Path $buildDir -Force | Out-Null

    $configureArguments = @(
        "-S", $projectRoot,
        "-B", $buildDir,
        "-G", "Ninja",
        "-DCMAKE_MAKE_PROGRAM:FILEPATH=$ninjaPath",
        "-DCMAKE_CXX_COMPILER:FILEPATH=$compilerPath",
        "-DCMAKE_BUILD_TYPE:STRING=Debug",
        "-DCMAKE_EXPORT_COMPILE_COMMANDS:BOOL=ON"
    )

    Write-Host "Configuring the project with the detected MSVC Build Tools..."
    & $cmakePath @configureArguments

    if ($LASTEXITCODE -ne 0) {
        throw "CMake configure failed with exit code $LASTEXITCODE. The build directory is preserved for diagnosis."
    }

    Set-Content -LiteralPath $markerPath -Value $toolchainMarker -Encoding UTF8
}

$compileDatabasePath = Join-Path $buildDir "compile_commands.json"
if (-not (Test-Path -LiteralPath $compileDatabasePath -PathType Leaf)) {
    throw "CMake did not generate compile_commands.json: $compileDatabasePath"
}

if ($ConfigureOnly) {
    Write-Host "Compilation database ready: $compileDatabasePath"
    exit 0
}

$buildArguments = @("--build", $buildDir, "--config", "Debug")
if (-not [string]::IsNullOrWhiteSpace($Target)) {
    $buildArguments += @("--target", $Target)
}

Write-Host "Building target: $Target"
& $cmakePath @buildArguments
$buildExitCode = $LASTEXITCODE

if ($buildExitCode -ne 0) {
    exit $buildExitCode
}

exit 0
