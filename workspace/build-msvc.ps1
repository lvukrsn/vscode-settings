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

# Find a complete Visual Studio C++ instance (Community, Professional,
# Enterprise, or standalone Build Tools). Do not require the Build Tools edition:
# the MSVC compiler and CMake/Ninja components are also installed in full VS editions.
$programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
    $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
}

$vswhereCandidates = @(
    (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
    (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\vswhere.exe")
) | Select-Object -Unique

$vswherePath = $vswhereCandidates |
    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
    Select-Object -First 1

if (-not $vswherePath) {
    throw "vswhere.exe was not found. Install Visual Studio 2022/2026 or Visual Studio Build Tools with the C++ workload."
}

$hostOsVersion = [Environment]::OSVersion.Version
$isWindows10Host = ($hostOsVersion.Major -eq 10 -and $hostOsVersion.Build -lt 22000)

$vswhereStartInfo = New-Object System.Diagnostics.ProcessStartInfo
$vswhereStartInfo.FileName = $vswherePath
$vswhereStartInfo.Arguments = '-all -products "*" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json'
$vswhereStartInfo.UseShellExecute = $false
$vswhereStartInfo.RedirectStandardOutput = $true
$vswhereStartInfo.RedirectStandardError = $true
$vswhereStartInfo.CreateNoWindow = $true
$vswhereProcess = New-Object System.Diagnostics.Process
$vswhereProcess.StartInfo = $vswhereStartInfo

try {
    if (-not $vswhereProcess.Start()) {
        throw "Could not start vswhere.exe: $vswherePath"
    }
    $vswhereStdoutTask = $vswhereProcess.StandardOutput.ReadToEndAsync()
    $vswhereStderrTask = $vswhereProcess.StandardError.ReadToEndAsync()
    $vswhereProcess.WaitForExit()
    $vswhereExitCode = $vswhereProcess.ExitCode
    $detectedOutput = $vswhereStdoutTask.Result
    $vswhereErrorOutput = $vswhereStderrTask.Result
}
finally {
    $vswhereProcess.Dispose()
}

if ($vswhereExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($detectedOutput)) {
    try {
        $detectedInstances = @(([string]$detectedOutput) | ConvertFrom-Json)
        $detectedInstances = @($detectedInstances | Sort-Object {
            try { [version]$_.installationVersion } catch { [version]"0.0" }
        } -Descending)
    }
    catch {
        $detectedInstances = @()
    }
}
else {
    $detectedInstances = @()
}

# Windows 10 uses the known VS 2022 Build Tools path as a deterministic
# fallback if vswhere output cannot be parsed by this PowerShell host.
if ($isWindows10Host) {
    $knownVs2022Root = Join-Path $programFilesX86 "Microsoft Visual Studio\2022\BuildTools"
    if (Test-Path -LiteralPath $knownVs2022Root -PathType Container) {
        $knownVs2022Instance = [pscustomobject]@{
            installationVersion = "17.0.0.0"
            installationPath = $knownVs2022Root
        }
        $detectedInstances = @($knownVs2022Instance) + @($detectedInstances)
    }
}

$visualStudioInstances = foreach ($detectedInstance in $detectedInstances) {
    try {
        $instanceVersion = [version]$detectedInstance.installationVersion
    }
    catch {
        continue
    }

    # Windows 10 must use the VS 2022 (17.x) toolchain. Windows 11 can use VS 2026 too.
    if ($instanceVersion.Major -lt 17 -or ($isWindows10Host -and $instanceVersion.Major -ne 17)) {
        continue
    }

    if ([string]::IsNullOrWhiteSpace($detectedInstance.installationPath)) {
        continue
    }

    $candidateRoot = ([string]$detectedInstance.installationPath).Trim()
    $candidateVsDevCmd = Join-Path $candidateRoot "Common7\Tools\VsDevCmd.bat"
    $candidateCMake = Join-Path $candidateRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    $candidateNinja = Join-Path $candidateRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
    $candidateMsvcRoot = Join-Path $candidateRoot "VC\Tools\MSVC"

    if (
        -not (Test-Path -LiteralPath $candidateVsDevCmd -PathType Leaf) -or
        -not (Test-Path -LiteralPath $candidateCMake -PathType Leaf) -or
        -not (Test-Path -LiteralPath $candidateNinja -PathType Leaf) -or
        -not (Test-Path -LiteralPath $candidateMsvcRoot -PathType Container)
    ) {
        continue
    }

    $candidateToolset = Get-ChildItem -LiteralPath $candidateMsvcRoot -Directory |
        Where-Object {
            $_.Name -match '^\d+(\.\d+)+' -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
        } |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -First 1

    if (-not $candidateToolset) {
        continue
    }

    [PSCustomObject]@{
        InstallationPath = $candidateRoot
        VsDevCmdPath = $candidateVsDevCmd
        CMakePath = $candidateCMake
        NinjaPath = $candidateNinja
        MsvcRoot = $candidateMsvcRoot
        ToolsetDirectory = $candidateToolset
    }
}

$selectedInstance = $visualStudioInstances | Select-Object -First 1
if (-not $selectedInstance) {
    throw "No complete Visual Studio C++ instance was found. Install the MSVC x64/x86 component and the C++ CMake tools (CMake and Ninja) in Visual Studio Installer."
}

$buildToolsPath = $selectedInstance.InstallationPath
$vsDevCmdPath = $selectedInstance.VsDevCmdPath
$cmakePath = $selectedInstance.CMakePath
$ninjaPath = $selectedInstance.NinjaPath

# Select a complete MSVC toolset BEFORE initializing the developer environment.
# Reuse the complete toolset already verified for the selected Visual Studio instance.
$msvcRoot = Join-Path $buildToolsPath "VC\Tools\MSVC"
$toolsetDirectory = $selectedInstance.ToolsetDirectory

if (-not (Test-Path -LiteralPath $msvcRoot -PathType Container) -or -not $toolsetDirectory) {
    throw "The selected Visual Studio instance does not contain a complete MSVC x64 toolset: $buildToolsPath"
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

# Resolve the compiler from the Visual Studio instance selected by vswhere.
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

Write-Host "Visual Studio instance: $buildToolsPath"
Write-Host "MSVC: $toolsetVersion"
Write-Host "Compiler: $compilerPath"
Write-Host "CMake: $cmakePath"
Write-Host "Ninja: $ninjaPath"
Write-Host "Windows SDK: $sdkVersion"
Write-Host "MSVC libraries: $msvcLibraryPath"

# The marker belongs to this launcher. A build folder without a matching marker is treated
# as a cache from another toolchain and is preserved under a timestamped backup name.
$toolchainMarker = [ordered]@{
    LauncherVersion = 4
    VisualStudio = $buildToolsPath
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

    Write-Host "Configuring the project with the detected Visual Studio MSVC toolchain..."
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
