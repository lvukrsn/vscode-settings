[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceFile
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $SourceFile -PathType Leaf)) {
    throw "Active C++ source file was not found: $SourceFile"
}

$sourcePath = (Resolve-Path -LiteralPath $SourceFile).Path
$sourceExtension = [IO.Path]::GetExtension($sourcePath).ToLowerInvariant()
if ($sourceExtension -notin @(".cpp", ".cxx", ".cc", ".c++")) {
    throw "F5 supports C++ source files only. Active file: $sourcePath"
}

$sourceDirectory = Split-Path -Parent $sourcePath
$baseName = [IO.Path]::GetFileNameWithoutExtension($sourcePath)

# Build all translation units in the active file's folder. Keep each lab in its
# own folder to avoid accidentally linking multiple independent main() functions.
$sourceFiles = @(
    Get-ChildItem -LiteralPath $sourceDirectory -File |
        Where-Object { $_.Extension.ToLowerInvariant() -in @(".cpp", ".cxx", ".cc", ".c++") } |
        Sort-Object Name |
        ForEach-Object { $_.FullName }
)

if ($sourceFiles.Count -eq 0) {
    throw "No C++ source files were found beside the active file: $sourcePath"
}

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
    throw "vswhere.exe was not found. Repair Visual Studio Installer or the MSVC Build Tools installation."
}

$vswhereOutput = & $vswherePath -all -products "*" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json 2>$null
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($vswhereOutput -join ""))) {
    throw "vswhere could not find a Visual Studio instance with the MSVC x64/x86 component."
}

try {
    $instances = @(($vswhereOutput -join [Environment]::NewLine) | ConvertFrom-Json)
}
catch {
    throw "Could not parse the Visual Studio installation list: $($_.Exception.Message)"
}

$hostVersion = [Environment]::OSVersion.Version
$isWindows10 = ($hostVersion.Major -eq 10 -and $hostVersion.Build -lt 22000)
$selected = $null

foreach ($instance in ($instances | Sort-Object {
    try { [version]$_.installationVersion } catch { [version]"0.0" }
} -Descending)) {
    try {
        $instanceVersion = [version]$instance.installationVersion
    }
    catch {
        continue
    }

    if ($isWindows10 -and $instanceVersion.Major -ne 17) {
        continue
    }

    $instanceRoot = [string]$instance.installationPath
    if ([string]::IsNullOrWhiteSpace($instanceRoot)) {
        continue
    }

    $vsDevCmd = Join-Path $instanceRoot "Common7\Tools\VsDevCmd.bat"
    $msvcRoot = Join-Path $instanceRoot "VC\Tools\MSVC"
    if (-not (Test-Path -LiteralPath $vsDevCmd -PathType Leaf) -or
        -not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
        continue
    }

    $toolset = Get-ChildItem -LiteralPath $msvcRoot -Directory |
        Where-Object {
            $_.Name -match '^\d+(\.\d+)+' -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf)
        } |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -First 1

    if ($toolset) {
        $selected = [pscustomobject]@{
            VsDevCmd = $vsDevCmd
            Toolset = $toolset.Name
        }
        break
    }
}

if (-not $selected) {
    throw "No complete MSVC x64 compiler was found. Install the Desktop development with C++ workload."
}

# Import the developer environment selected by Visual Studio Installer.
$tempEnvironmentScript = Join-Path $env:TEMP ("mospolytech-msvc-env-" + [guid]::NewGuid().ToString("N") + ".cmd")
$environmentScript = @"
@echo off
call "$($selected.VsDevCmd)" -arch=amd64 -host_arch=amd64 -vcvars_ver=$($selected.Toolset) >nul 2>nul
if errorlevel 1 exit /b 1
set
"@

try {
    Set-Content -LiteralPath $tempEnvironmentScript -Value $environmentScript -Encoding ASCII
    $environmentCommand = '"' + $tempEnvironmentScript + '"'
    $environmentLines = & $env:ComSpec /d /c $environmentCommand
    $environmentExitCode = $LASTEXITCODE
}
finally {
    if (Test-Path -LiteralPath $tempEnvironmentScript) {
        Remove-Item -LiteralPath $tempEnvironmentScript -Force
    }
}

if ($environmentExitCode -ne 0) {
    throw "VsDevCmd failed to initialize the MSVC environment."
}

foreach ($line in $environmentLines) {
    $separator = $line.IndexOf("=")
    if ($separator -le 0) {
        continue
    }

    $name = $line.Substring(0, $separator)
    $value = $line.Substring($separator + 1)

    if ($name -match "^[A-Za-z_][A-Za-z0-9_]*$") {
        [Environment]::SetEnvironmentVariable($name, $value, [EnvironmentVariableTarget]::Process)
    }
}

$compilerCommand = Get-Command "cl.exe" -ErrorAction SilentlyContinue
if (-not $compilerCommand -or -not $compilerCommand.Source) {
    throw "cl.exe was not available after initializing the MSVC environment."
}

$outputExe = Join-Path $sourceDirectory ($baseName + ".exe")
$outputPdb = Join-Path $sourceDirectory ($baseName + ".pdb")
$tempObjectDirectory = Join-Path $env:TEMP ("MosPolytech-ActiveCpp-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempObjectDirectory -Force | Out-Null

# Add a startup translation unit that configures the Windows console
# code pages and the UCRT multibyte locale before user code starts.
# The "lib" initialization segment runs after CRT initialization but before
# ordinary user global constructors (MSVC init_seg ordering).
$consoleBootstrapPath = Join-Path $tempObjectDirectory "mospolytech_console_utf8.cpp"
$consoleBootstrapSource = @'
#include <Windows.h>
#include <clocale>

#pragma init_seg(lib)

namespace {
struct MosPolytechConsoleCodePageBootstrap {
    MosPolytechConsoleCodePageBootstrap() noexcept {
        HANDLE output = ::GetStdHandle(STD_OUTPUT_HANDLE);

        // A raster console font ignores SetConsoleOutputCP for extended
        // characters. Force a Unicode TrueType font with Cyrillic glyphs.
        if (output != INVALID_HANDLE_VALUE && output != nullptr) {
            CONSOLE_FONT_INFOEX fontInfo{};
            fontInfo.cbSize = sizeof(fontInfo);

            if (::GetCurrentConsoleFontEx(output, FALSE, &fontInfo)) {
                fontInfo.FontFamily = 0x04; // TMPF_TRUETYPE
                fontInfo.FontWeight = FW_NORMAL;
                ::lstrcpynW(fontInfo.FaceName, L"Consolas", LF_FACESIZE);
                (void)::SetCurrentConsoleFontEx(output, FALSE, &fontInfo);
            }
        }

        (void)::SetConsoleCP(CP_UTF8);
        (void)::SetConsoleOutputCP(CP_UTF8);
        (void)std::setlocale(LC_CTYPE, ".UTF8");
    }
};

MosPolytechConsoleCodePageBootstrap g_mospolytechConsoleCodePageBootstrap;
}
'@
Set-Content -LiteralPath $consoleBootstrapPath -Value $consoleBootstrapSource -Encoding ASCII
$sourceFiles += $consoleBootstrapPath

$compilerPdb = Join-Path $tempObjectDirectory ($baseName + ".compiler.pdb")

$compilerArguments = @(
    "/nologo",
    "/EHsc",
    "/Zi",
    "/Od",
    "/utf-8",
    "/std:c++20",
    ("/Fo" + $tempObjectDirectory + "\"),
    "/Fd$compilerPdb",
    "/Fe$outputExe"
)
$compilerArguments += $sourceFiles

# Link local import/static libraries. The EXE folder is also the runtime DLL search directory.
$localLibraries = @(
    Get-ChildItem -LiteralPath $sourceDirectory -Filter "*.lib" -File |
        ForEach-Object { $_.FullName }
)
$compilerArguments += $localLibraries

# cppvsdbg requires the LINKER PDB, which is distinct from the compiler PDB named by /Fd.
$compilerArguments += @(
    "/link",
    "/DEBUG",
    "/INCREMENTAL:NO",
    "/PDB:$outputPdb"
)

Push-Location -LiteralPath $sourceDirectory
try {
    Write-Host "Compiler: $($compilerCommand.Source)"
    Write-Host "Sources:"
    $sourceFiles | ForEach-Object { Write-Host "  $_" }
    Write-Host "Output: $outputExe"

    & $compilerCommand.Source @compilerArguments
    $compileExitCode = $LASTEXITCODE
}
finally {
    Pop-Location
    if (Test-Path -LiteralPath $tempObjectDirectory) {
        Remove-Item -LiteralPath $tempObjectDirectory -Recurse -Force
    }
}

if ($compileExitCode -ne 0) {
    throw "MSVC compilation failed with exit code $compileExitCode."
}

# Add a Windows Fusion manifest declaring UTF-8 as the process active code page.
# This is supported by Windows 10 version 1903 and newer (the setup requires 1909+).
# Create a sidecar manifest. If mt.exe is available, embed it into the EXE
# and remove the sidecar; otherwise Windows can load the external .manifest file.
$runtimeManifestPath = "$outputExe.manifest"
$runtimeManifest = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1"
          xmlns:asmv3="urn:schemas-microsoft-com:asm.v3"
          manifestVersion="1.0">
  <assemblyIdentity type="win32" name="MosPolytech.Lab" version="1.0.0.0"/>
  <asmv3:trustInfo>
    <asmv3:security>
      <asmv3:requestedPrivileges>
        <asmv3:requestedExecutionLevel level="asInvoker" uiAccess="false"/>
      </asmv3:requestedPrivileges>
    </asmv3:security>
  </asmv3:trustInfo>
  <application>
    <windowsSettings>
      <activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
    </windowsSettings>
  </application>
</assembly>
'@
Set-Content -LiteralPath $runtimeManifestPath -Value $runtimeManifest -Encoding ASCII

$manifestTool = Get-Command "mt.exe" -ErrorAction SilentlyContinue
if ($manifestTool -and $manifestTool.Source) {
    $manifestOutputResource = "-outputresource:$outputExe;#1"
    & $manifestTool.Source -manifest $runtimeManifestPath $manifestOutputResource
    if ($LASTEXITCODE -ne 0) {
        throw "mt.exe failed to embed the UTF-8 application manifest (exit code $LASTEXITCODE). The external manifest is preserved at: $runtimeManifestPath"
    }
    Remove-Item -LiteralPath $runtimeManifestPath -Force
    Write-Host "Embedded UTF-8 activeCodePage manifest." -ForegroundColor Green
}
else {
    Write-Warning "mt.exe was not found. The external UTF-8 manifest was created and will be used by Windows."
}

Write-Host "Build succeeded." -ForegroundColor Green
