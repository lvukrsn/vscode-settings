param(
    [string]$WorkspacePath,
    [switch]$InstallExtensions,
    [switch]$PreflightOnly,
    [string]$OfflineRoot
)

$ErrorActionPreference = "Stop"

$repoRoot = $PSScriptRoot
$userSource = Join-Path $repoRoot "user"
$workspaceSource = Join-Path $repoRoot "workspace"
$buildScriptSource = Join-Path $workspaceSource "build-msvc.bat"
$buildPowerShellSource = Join-Path $workspaceSource "build-msvc.ps1"
$extensionsFile = Join-Path $repoRoot "extensions.txt"
$offlineManifestData = $null
$offlineExtensionMap = @{}
$offlineClangdArchivePath = $null

function Get-CurlExecutablePath {
    # Prefer the exact path resolved by the top-level installer.
    if (-not [string]::IsNullOrWhiteSpace($env:MOSPOLYTECH_CURL_PATH) -and
        (Test-Path -LiteralPath $env:MOSPOLYTECH_CURL_PATH -PathType Leaf)) {
        return (Resolve-Path -LiteralPath $env:MOSPOLYTECH_CURL_PATH).Path
    }

    $command = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        return (Resolve-Path -LiteralPath $command.Source).Path
    }

    $gitRoots = [System.Collections.Generic.List[string]]::new()
    $gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue
    if ($gitCommand -and $gitCommand.Source) {
        $gitCommandDirectory = Split-Path -Parent $gitCommand.Source
        $gitRoot = Split-Path -Parent $gitCommandDirectory
        if ((Split-Path -Leaf $gitRoot) -ieq "usr") {
            $gitRoot = Split-Path -Parent $gitRoot
        }
        if (-not [string]::IsNullOrWhiteSpace($gitRoot)) {
            $gitRoots.Add($gitRoot)
        }
    }

    $programFiles = [Environment]::GetFolderPath("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    foreach ($knownRoot in @(
        (Join-Path $programFiles "Git"),
        (Join-Path $programFilesX86 "Git"),
        (Join-Path $env:LOCALAPPDATA "Programs\Git")
    )) {
        if ($knownRoot -and (Test-Path -LiteralPath $knownRoot -PathType Container)) {
            $gitRoots.Add($knownRoot)
        }
    }

    foreach ($gitRoot in ($gitRoots | Select-Object -Unique)) {
        foreach ($relativePath in @(
            "ucrt64\bin\curl.exe",
            "mingw64\bin\curl.exe",
            "usr\bin\curl.exe",
            "bin\curl.exe"
        )) {
            $candidate = Join-Path $gitRoot $relativePath
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return (Resolve-Path -LiteralPath $candidate).Path
            }
        }
    }

    return $null
}


function ConvertTo-MosPolytechProcessArgument {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Argument)

    # Quote an argument using the Windows command-line escaping rules.
    $builder = New-Object System.Text.StringBuilder
    $backslash = [string][char]92
    $backslashCount = 0

    [void]$builder.Append('"')
    foreach ($character in $Argument.ToCharArray()) {
        if ([int]$character -eq 92) {
            $backslashCount++
            continue
        }

        if ([int]$character -eq 34) {
            if ($backslashCount -gt 0) {
                [void]$builder.Append($backslash * (2 * $backslashCount + 1))
            }
            else {
                [void]$builder.Append($backslash)
            }
            [void]$builder.Append('"')
            $backslashCount = 0
            continue
        }

        if ($backslashCount -gt 0) {
            [void]$builder.Append($backslash * $backslashCount)
            $backslashCount = 0
        }
        [void]$builder.Append($character)
    }

    if ($backslashCount -gt 0) {
        [void]$builder.Append($backslash * (2 * $backslashCount))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Invoke-MosPolytechProcess {
    param(
        [Parameter(Mandatory = $true)][string]$ExecutablePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $ExecutablePath
    $startInfo.Arguments = (($Arguments | ForEach-Object {
        ConvertTo-MosPolytechProcessArgument -Argument ([string]$_)
    }) -join " ")
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo

    try {
        if (-not $process.Start()) {
            throw "Could not start executable: $ExecutablePath"
        }

        # Read both redirected streams asynchronously to avoid pipe deadlocks.
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()

        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            StandardOutput = $stdoutTask.Result
            StandardError = $stderrTask.Result
        }
    }
    finally {
        $process.Dispose()
    }
}

$curlExePath = Get-CurlExecutablePath

if (-not [string]::IsNullOrWhiteSpace($OfflineRoot)) {
    $manifestPath = Join-Path $OfflineRoot "offline-manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "OfflineRoot must point to a complete offline kit containing offline-manifest.json: $OfflineRoot"
    }
    $OfflineRoot = (Resolve-Path -LiteralPath $OfflineRoot).Path
    $offlineManifestData = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($offlineManifestData.schemaVersion -ne 1 -or $offlineManifestData.architecture -ne "x64") {
        throw "Unsupported offline kit manifest or architecture."
    }
    if (-not $offlineManifestData.clangd -or -not $offlineManifestData.extensions) {
        throw "Offline kit manifest is missing clangd or extension records."
    }

    $offlineClangdArchivePath = Join-Path $OfflineRoot ($offlineManifestData.clangd.file.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $offlineClangdArchivePath -PathType Leaf)) {
        throw "Offline clangd archive is missing: $offlineClangdArchivePath"
    }

    foreach ($extensionRecord in $offlineManifestData.extensions) {
        $offlineExtensionMap[$extensionRecord.id.ToLowerInvariant()] = $extensionRecord
        $extensionAssetPath = Join-Path $OfflineRoot ($extensionRecord.file.Replace('/', '\'))
        if (-not (Test-Path -LiteralPath $extensionAssetPath -PathType Leaf)) {
            throw "Offline VSIX is missing for $($extensionRecord.id): $extensionAssetPath"
        }
    }
}

foreach ($requiredFile in @(
    (Join-Path $userSource "settings.json"),
    (Join-Path $userSource "keybindings.json"),
    $extensionsFile
)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        throw "Required configuration file was not found: $requiredFile"
    }
}

if ($WorkspacePath) {
    if (-not (Test-Path -LiteralPath $WorkspacePath -PathType Container)) {
        throw "Workspace folder does not exist: $WorkspacePath"
    }

    if (-not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
        throw "WorkspacePath must point to a project root containing CMakeLists.txt: $WorkspacePath"
    }

    foreach ($requiredFile in @($buildScriptSource, $buildPowerShellSource)) {
        if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
            throw "Shared workspace build script was not found: $requiredFile"
        }
    }

    $WorkspacePath = (Resolve-Path -LiteralPath $WorkspacePath).Path
}

# Detect the required Visual Studio Build Tools C++ toolchain.
# This script intentionally does not install Build Tools, MSVC, Windows SDK, CMake, or Ninja.
$missingComponents = [System.Collections.Generic.List[string]]::new()
$hostOsVersion = [Environment]::OSVersion.Version
$isWindows10Host = ($hostOsVersion.Major -eq 10 -and $hostOsVersion.Build -lt 22000)
$programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
    $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
}

$vswhereCandidates = @(
    (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
    (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\vswhere.exe")
) | Select-Object -Unique

$vswherePath = $vswhereCandidates | Where-Object {
    Test-Path -LiteralPath $_ -PathType Leaf
} | Select-Object -First 1

$buildToolsPath = $null
if (-not $vswherePath) {
    $missingComponents.Add("Visual Studio Installer (vswhere.exe) was not found.")
    $missingComponents.Add("A Visual Studio C++ instance with the MSVC x64/x86 build tools component was not found.")
}
else {
    # Search all Visual Studio editions (Community, Professional, Enterprise, and Build Tools).
    # The required C++ component filter prevents selecting an instance without MSVC.
    # Search all Visual Studio editions. Windows 10 uses the supported VS 2022 (17.x) toolchain.
    $vswhereResult = Invoke-MosPolytechProcess -ExecutablePath $vswherePath -Arguments @(
        "-all", "-products", "*",
        "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
        "-format", "json"
    )

    if ($vswhereResult.ExitCode -eq 0 -and
        -not [string]::IsNullOrWhiteSpace([string]$vswhereResult.StandardOutput)) {
        try {
            $detectedInstances = @(([string]$vswhereResult.StandardOutput) | ConvertFrom-Json)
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

    foreach ($detectedInstance in $detectedInstances) {
        try {
            $instanceVersion = [version]$detectedInstance.installationVersion
        }
        catch {
            continue
        }

        if ($isWindows10Host -and $instanceVersion.Major -ne 17) {
            continue
        }

        if ([string]::IsNullOrWhiteSpace($detectedInstance.installationPath)) { continue }
        $candidateRoot = ([string]$detectedInstance.installationPath).Trim()
        $candidateVsDevCmd = Join-Path $candidateRoot "Common7\Tools\VsDevCmd.bat"
        $candidateCMake = Join-Path $candidateRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
        $candidateNinja = Join-Path $candidateRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
        $candidateMsvc = Join-Path $candidateRoot "VC\Tools\MSVC"

        if ((Test-Path -LiteralPath $candidateVsDevCmd -PathType Leaf) -and
            (Test-Path -LiteralPath $candidateCMake -PathType Leaf) -and
            (Test-Path -LiteralPath $candidateNinja -PathType Leaf) -and
            (Test-Path -LiteralPath $candidateMsvc -PathType Container)) {
            $candidateToolset = Get-ChildItem -LiteralPath $candidateMsvc -Directory |
                Where-Object {
                    $_.Name -match '^\d+(\.\d+)+' -and
                    (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
                    (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
                    (Test-Path -LiteralPath (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
                    (Test-Path -LiteralPath (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
                } |
                Sort-Object { [version]$_.Name } -Descending |
                Select-Object -First 1

            if ($candidateToolset) {
                $buildToolsPath = $candidateRoot
                break
            }
        }
    }
    if (-not $buildToolsPath) {
        $missingComponents.Add("A Visual Studio instance with MSVC x64/x86, CMake and Ninja was not found. Run install-all.ps1 to install or add the required C++ components.")
    }
}

$cmakePath = $null
$ninjaPath = $null
$vsDevCmdPath = $null
$toolsetDirectory = $null
$compilerPath = $null
$msvcLibraryPath = $null

if ($buildToolsPath) {
    $vsDevCmdPath = Join-Path $buildToolsPath "Common7\Tools\VsDevCmd.bat"
    $cmakePath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
    $ninjaPath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
    $msvcRoot = Join-Path $buildToolsPath "VC\Tools\MSVC"

    if (-not (Test-Path -LiteralPath $vsDevCmdPath -PathType Leaf)) {
        $missingComponents.Add("VsDevCmd.bat (Visual Studio Build Tools C++ workload).")
    }
    if (-not (Test-Path -LiteralPath $cmakePath -PathType Leaf)) {
        $missingComponents.Add("CMake for Windows (add the 'C++ CMake tools for Windows' component).")
    }
    if (-not (Test-Path -LiteralPath $ninjaPath -PathType Leaf)) {
        $missingComponents.Add("Ninja (add the 'C++ CMake tools for Windows' component).")
    }

    if (-not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
        $missingComponents.Add("MSVC toolset directory under $msvcRoot.")
    }
    else {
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
            $missingComponents.Add("An installed MSVC x64 toolset under $msvcRoot.")
        }
        else {
            $compilerPath = Join-Path $toolsetDirectory.FullName "bin\Hostx64\x64\cl.exe"
            $msvcLibraryPath = Join-Path $toolsetDirectory.FullName "lib\x64"

            if (-not (Test-Path -LiteralPath $compilerPath -PathType Leaf)) {
                $missingComponents.Add("MSVC x64 compiler cl.exe: $compilerPath.")
            }
            if (-not (Test-Path -LiteralPath (Join-Path $msvcLibraryPath "msvcrtd.lib") -PathType Leaf)) {
                $missingComponents.Add("MSVC x64 debug runtime library msvcrtd.lib under $msvcLibraryPath.")
            }
        }
    }
}

$sdkIncludeRoot = Join-Path $programFilesX86 "Windows Kits\10\Include"
$sdkRoot = Join-Path $programFilesX86 "Windows Kits\10"
$sdkDirectory = $null
$sdkLibraryRoot = $null
$sdkCandidates = @()
if (Test-Path -LiteralPath $sdkIncludeRoot -PathType Container) {
    $sdkCandidates = @(
        Get-ChildItem -LiteralPath $sdkIncludeRoot -Directory |
            Where-Object {
                $_.Name -match '^10\.0\.\d+\.\d+

if (-not $OfflineRoot -and -not $PreflightOnly -and -not $curlExePath) {
    $missingComponents.Add("curl.exe was not found in Windows or the Git for Windows runtime directories (ucrt64\\bin, mingw64\\bin, or usr\\bin).")
}

if ($missingComponents.Count -gt 0) {
    $missingText = ($missingComponents | ForEach-Object { "  - $_" }) -join [Environment]::NewLine
    $message = @"
Required C++ build components are missing or incomplete:
$missingText

Run install-all.ps1 to install or add the C++ build tools workload, MSVC x64/x86, a Windows 10/11 SDK, and C++ CMake tools to an existing Visual Studio installation (or install standalone Build Tools when Visual Studio is absent). Then rerun setup.ps1.
"@
    throw $message
}

Write-Host "Detected Visual Studio C++ instance: $buildToolsPath"
Write-Host "Detected MSVC: $($toolsetDirectory.Name)"
Write-Host "Detected Windows SDK: $sdkVersion"
Write-Host "Detected CMake: $cmakePath"
Write-Host "Detected Ninja: $ninjaPath"

if ($PreflightOnly) {
    Write-Host "Preflight completed successfully. No changes were made." -ForegroundColor Green
    return
}

# Install a pinned official clangd release and verify its publisher-provided SHA-256 digest.
$clangdVersion = "23.1.0"
$clangdArchiveUrl = "https://github.com/clangd/clangd/releases/download/$clangdVersion/clangd-windows-$clangdVersion.zip"
$clangdArchiveSha256 = "23412a240756a162e7b98a282f36aa2a23a88db5ce16a0cbc4fef7253768c810"
$clangdInstallRoot = Join-Path $env:LOCALAPPDATA "Programs\clangd\$clangdVersion"
$clangdExe = Join-Path $clangdInstallRoot "bin\clangd.exe"
$clangdBuiltinIncludes = Join-Path $clangdInstallRoot "lib\clang\23\include"
$clangdIsValid = $false

if (
    (Test-Path -LiteralPath $clangdExe -PathType Leaf) -and
    (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container)
) {
    # Capture the full native output; Select-Object -First 1 on a live
    # native pipeline can close stdout early and distort the process exit code.
    $installedClangdVersionOutput = @(& $clangdExe --version 2>&1)
    $installedClangdVersionExitCode = $LASTEXITCODE
    $installedClangdVersion = ($installedClangdVersionOutput | Select-Object -First 1)
    $clangdIsValid = (
        $installedClangdVersionExitCode -eq 0 -and
        $installedClangdVersion -match "clangd version $([regex]::Escape($clangdVersion))(\s|$)"
    )
}

if (-not $clangdIsValid) {
    $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-clangd-" + [guid]::NewGuid().ToString("N"))
    $extractPath = Join-Path $temporaryRoot "extracted"
    New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null

    try {
        if ($OfflineRoot) {
            $archivePath = $offlineClangdArchivePath
            $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
            if (-not [string]::Equals($actualSha256, $clangdArchiveSha256, [StringComparison]::OrdinalIgnoreCase) -or
                -not [string]::Equals($actualSha256, [string]$offlineManifestData.clangd.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Offline clangd archive SHA-256 verification failed."
            }
            Write-Host "Using local clangd archive from the offline kit."
        }
        else {
            if (-not $curlExePath) {
                throw "curl.exe was not found in Windows or the Git for Windows runtime directories."
            }
            $archivePath = Join-Path $temporaryRoot "clangd-windows-$clangdVersion.zip"
            Write-Host "Downloading official clangd $clangdVersion..."
            $curlResult = Invoke-MosPolytechProcess -ExecutablePath $curlExePath -Arguments @(
                "-fL", "--silent", "--show-error", "--retry", "2",
                "--connect-timeout", "20", "--max-time", "900",
                "-o", $archivePath, $clangdArchiveUrl
            )
            if ($curlResult.ExitCode -ne 0) {
                $curlError = ([string]$curlResult.StandardError).Trim()
                throw "clangd download failed with curl exit code $($curlResult.ExitCode). $curlError"
            }

            $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
            if (-not [string]::Equals($actualSha256, $clangdArchiveSha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "clangd archive SHA-256 mismatch. Expected $clangdArchiveSha256, received $actualSha256."
            }
        }

        Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
        $sourceExecutable = Get-ChildItem -LiteralPath $extractPath -Filter "clangd.exe" -File -Recurse |
            Select-Object -First 1

        if (-not $sourceExecutable) {
            throw "The verified clangd archive did not contain clangd.exe."
        }

        $sourceRoot = Split-Path -Parent (Split-Path -Parent $sourceExecutable.FullName)

        if (Test-Path -LiteralPath $clangdInstallRoot) {
            $backupPath = "{0}.incomplete-{1}" -f $clangdInstallRoot, (Get-Date -Format "yyyyMMdd-HHmmss")
            Move-Item -LiteralPath $clangdInstallRoot -Destination $backupPath
        }

        New-Item -ItemType Directory -Path $clangdInstallRoot -Force | Out-Null
        Copy-Item -Path (Join-Path $sourceRoot "*") -Destination $clangdInstallRoot -Recurse -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporaryRoot) {
            Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
        }
    }
}

if (
    (-not (Test-Path -LiteralPath $clangdExe -PathType Leaf)) -or
    (-not (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container))
) {
    throw "clangd installation is incomplete: expected clangd.exe and builtin headers under $clangdInstallRoot"
}

$clangdVersionOutputLines = @(& $clangdExe --version 2>&1)
$clangdVersionExitCode = $LASTEXITCODE
$clangdVersionOutput = ($clangdVersionOutputLines | Select-Object -First 1)
if ($clangdVersionExitCode -ne 0 -or
    $clangdVersionOutput -notmatch "clangd version $([regex]::Escape($clangdVersion))(\s|$)") {
    throw "Unexpected clangd binary version: $clangdVersionOutput"
}

Write-Host "Detected clangd: $clangdVersionOutput"

Write-Host "Detected Visual Studio C++ instance: $buildToolsPath"
Write-Host "Detected MSVC: $($toolsetDirectory.Name)"
Write-Host "Detected Windows SDK: $sdkVersion"


# Install and verify required extensions before changing any active VS Code settings.
if ($InstallExtensions) {
    # Find VS Code's CLI even when its bin directory is not on PATH.
    $codeCommandPath = $null
    $codeCommand = Get-Command "code" -ErrorAction SilentlyContinue
    if ($codeCommand -and $codeCommand.Source) {
        $codeCommandPath = $codeCommand.Source
    }

    if (-not $codeCommandPath) {
        $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
        $codeCandidates = @(
            (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
            (Join-Path $env:ProgramFiles "Microsoft VS Code\bin\code.cmd"),
            (Join-Path $programFilesX86 "Microsoft VS Code\bin\code.cmd")
        )

        foreach ($candidate in $codeCandidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $codeCommandPath = $candidate
                break
            }
        }
    }

    if (-not $codeCommandPath) {
        throw "VS Code CLI was not found. Add 'code' to PATH or install VS Code before installing extensions."
    }

    $installedExtensionLines = @(& $codeCommandPath --list-extensions --show-versions 2>$null)
    $listExitCode = $LASTEXITCODE
    if ($listExitCode -ne 0) {
        throw "VS Code CLI could not list installed extensions (exit code $listExitCode). Check that VS Code is installed and can start."
    }
    $installedExtensionVersions = @{}

    foreach ($line in $installedExtensionLines) {
        $parts = $line.Trim() -split "@", 2
        if ($parts.Count -eq 2) {
            $installedExtensionVersions[$parts[0].ToLowerInvariant()] = $parts[1]
        }
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    foreach ($extensionId in (Get-Content -LiteralPath $extensionsFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") })) {
        $extensionPublisher = $null
        $extensionName = $null
        $extensionVersion = $null

        if ($OfflineRoot) {
            $offlineRecord = $offlineExtensionMap[$extensionId.ToLowerInvariant()]
            if (-not $offlineRecord) {
                throw "Offline kit does not contain a package for required extension: $extensionId"
            }

            $offlineVsixPath = Join-Path $OfflineRoot ($offlineRecord.file.Replace('/', '\'))
            $offlineVsixHash = (Get-FileHash -LiteralPath $offlineVsixPath -Algorithm SHA256).Hash
            if (-not [string]::Equals($offlineVsixHash, [string]$offlineRecord.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Offline VSIX SHA-256 mismatch: $extensionId"
            }

            if ($installedExtensionVersions[$extensionId.ToLowerInvariant()] -eq [string]$offlineRecord.version) {
                Write-Host "Offline extension already installed: $extensionId@$($offlineRecord.version)"
                continue
            }

            $offlineArchive = [System.IO.Compression.ZipFile]::OpenRead($offlineVsixPath)
            try {
                $offlinePackageEntry = $offlineArchive.GetEntry("extension/package.json")
                if (-not $offlinePackageEntry) {
                    throw "Offline VSIX is missing extension/package.json: $extensionId"
                }
                $offlineReader = New-Object System.IO.StreamReader($offlinePackageEntry.Open())
                try {
                    $offlinePackage = $offlineReader.ReadToEnd() | ConvertFrom-Json
                }
                finally {
                    $offlineReader.Dispose()
                }
                $offlinePackageId = "$($offlinePackage.publisher).$($offlinePackage.name)"
                if ($offlinePackageId -ine $extensionId -or [string]$offlinePackage.version -ne [string]$offlineRecord.version) {
                    throw "Offline VSIX identity/version mismatch for $extensionId."
                }
            }
            finally {
                $offlineArchive.Dispose()
            }

            Write-Host "Installing offline extension: $extensionId@$($offlineRecord.version)"
            & $codeCommandPath --install-extension $offlineVsixPath --force
            if ($LASTEXITCODE -ne 0) {
                throw "VS Code failed to install offline extension $extensionId (exit code $LASTEXITCODE)."
            }
            $installedExtensionVersions[$extensionId.ToLowerInvariant()] = [string]$offlineRecord.version
            continue
        }

        # Pin the two essential C++ extensions; install them from a locally validated VSIX.
        if ($extensionId -eq "llvm-vs-code-extensions.vscode-clangd") {
            $extensionPublisher = "llvm-vs-code-extensions"
            $extensionName = "vscode-clangd"
            $extensionVersion = "0.6.0"
        }
        elseif ($extensionId -eq "ms-vscode.cpptools") {
            # Keep the native Windows debugger available even though clangd is the language server.
            $extensionPublisher = "ms-vscode"
            $extensionName = "cpptools"
            $extensionVersion = "1.35.6"
        }

        $extensionKey = $extensionId.ToLowerInvariant()
        $currentExtensionVersion = $installedExtensionVersions[$extensionKey]

        if ($extensionVersion) {
            if ($currentExtensionVersion -eq $extensionVersion) {
                Write-Host "Pinned extension already installed: $extensionId@$extensionVersion"
                continue
            }

            Write-Host "Installing or correcting pinned extension: $extensionId@$extensionVersion"
        }
        else {
            if ($installedExtensionVersions.ContainsKey($extensionKey)) {
                Write-Host "Extension already installed: $extensionId@$currentExtensionVersion"
                continue
            }

            Write-Host "Installing extension: $extensionId"
            & $codeCommandPath --install-extension $extensionId
            if ($LASTEXITCODE -eq 0) {
                $installedExtensionVersions[$extensionKey] = "installed"
            }
            else {
                Write-Warning "Marketplace installation failed for $extensionId (exit code $LASTEXITCODE). Re-run .\setup.ps1 when the connection is available."
            }
            continue
        }

        $extensionUrl = "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/$extensionPublisher/vsextensions/$extensionName/$extensionVersion/vspackage"
        if (-not $curlExePath) {
            throw "curl.exe was not found; cannot download the pinned VS Code extension $extensionId."
        }

        $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-vsix-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null
        $downloadPath = Join-Path $temporaryRoot "extension.download"
        $vsixPath = Join-Path $temporaryRoot "extension.vsix"
        $unpackedPath = Join-Path $temporaryRoot "extension-unpacked.vsix"

        try {
            Write-Host "Downloading $extensionId@$extensionVersion..."
            $curlResult = Invoke-MosPolytechProcess -ExecutablePath $curlExePath -Arguments @(
                "-fL", "--compressed", "--silent", "--show-error", "--retry", "2",
                "--connect-timeout", "20", "--max-time", "1800",
                "-o", $downloadPath, $extensionUrl
            )
            if ($curlResult.ExitCode -ne 0) {
                $curlError = ([string]$curlResult.StandardError).Trim()
                throw "Download failed for $extensionId (curl exit code $($curlResult.ExitCode)). $curlError"
            }

            $stream = [System.IO.File]::OpenRead($downloadPath)
            try {
                $signature = New-Object byte[] 2
                [void]$stream.Read($signature, 0, 2)
            }
            finally {
                $stream.Dispose()
            }

            if ($signature[0] -eq 0x1F -and $signature[1] -eq 0x8B) {
                $inputStream = [System.IO.File]::OpenRead($downloadPath)
                $outputStream = [System.IO.File]::Create($unpackedPath)
                try {
                    $gzip = New-Object System.IO.Compression.GZipStream(
                        $inputStream,
                        [System.IO.Compression.CompressionMode]::Decompress
                    )
                    try {
                        $gzip.CopyTo($outputStream)
                    }
                    finally {
                        $gzip.Dispose()
                    }
                }
                finally {
                    $outputStream.Dispose()
                    $inputStream.Dispose()
                }
                $vsixPath = $unpackedPath
            }
            else {
                Copy-Item -LiteralPath $downloadPath -Destination $vsixPath -Force
            }

            $archive = [System.IO.Compression.ZipFile]::OpenRead($vsixPath)
            try {
                $packageEntry = $archive.GetEntry("extension/package.json")
                $manifestEntry = $archive.GetEntry("extension.vsixmanifest")
                $contentTypesEntry = $archive.GetEntry("[Content_Types].xml")
                if (-not $packageEntry -or -not $manifestEntry -or -not $contentTypesEntry) {
                    throw "Downloaded VSIX for $extensionId is missing required package files."
                }

                $reader = New-Object System.IO.StreamReader($packageEntry.Open())
                try {
                    $extensionPackage = $reader.ReadToEnd() | ConvertFrom-Json
                }
                finally {
                    $reader.Dispose()
                }

                if (
                    $extensionPackage.publisher -ne $extensionPublisher -or
                    $extensionPackage.name -ne $extensionName -or
                    $extensionPackage.version -ne $extensionVersion
                ) {
                    throw "Downloaded VSIX identity/version does not match the pinned extension $extensionId@$extensionVersion."
                }
            }
            finally {
                $archive.Dispose()
            }

            & $codeCommandPath --install-extension $vsixPath --force
            if ($LASTEXITCODE -ne 0) {
                throw "VS Code failed to install $extensionId from the verified local VSIX (exit code $LASTEXITCODE)."
            }

            $installedExtensionVersions[$extensionKey] = $extensionVersion
            Write-Host "Installed $extensionId@$extensionVersion"
        }
        finally {
            if (Test-Path -LiteralPath $temporaryRoot) {
                Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
            }
        }
    }
}

Write-Host "Required extension installation stage completed." -ForegroundColor Green

if ($InstallExtensions) {
    $verifiedExtensions = @(& $codeCommandPath --list-extensions --show-versions 2>$null)
    $verifyListExitCode = $LASTEXITCODE
    if ($verifyListExitCode -ne 0) {
        throw "VS Code CLI failed while verifying installed extensions (exit code $verifyListExitCode)."
    }
    $verifiedMap = @{}
    foreach ($line in $verifiedExtensions) {
        $parts = $line.Trim() -split "@", 2
        if ($parts.Count -eq 2) {
            $verifiedMap[$parts[0].ToLowerInvariant()] = $parts[1]
        }
    }

    if ($OfflineRoot) {
        foreach ($requiredExtension in $offlineManifestData.extensions) {
            if ($verifiedMap[$requiredExtension.id.ToLowerInvariant()] -ne [string]$requiredExtension.version) {
                throw "Offline extension verification failed: $($requiredExtension.id)@$($requiredExtension.version). Active VS Code settings have not been changed."
            }
        }
    }
    else {
        foreach ($requiredExtension in @{
            "llvm-vs-code-extensions.vscode-clangd" = "0.6.0"
            "ms-vscode.cpptools" = "1.35.6"
        }.GetEnumerator()) {
            if ($verifiedMap[$requiredExtension.Key] -ne $requiredExtension.Value) {
                throw "Required extension verification failed: $($requiredExtension.Key)@$($requiredExtension.Value). Active VS Code settings have not been changed."
            }
        }
    }

    Write-Host "Required clangd and Microsoft C/C++ extensions verified before configuration changes." -ForegroundColor Green
}

$commonSettings = Get-Content -LiteralPath (Join-Path $userSource "settings.json") -Raw | ConvertFrom-Json

# Use one shared settings file on every machine; no device-specific profiles are applied.
$mergedSettings = [ordered]@{}
foreach ($property in $commonSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

# Resolve Git Bash from Git for Windows, including non-default installation directories.
$gitBashPath = $null
$gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue
$programFiles = [Environment]::GetFolderPath("ProgramFiles")
$programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")

$gitBashCandidates = @(
    (Join-Path $programFiles "Git\bin\bash.exe"),
    (Join-Path $programFiles "Git\usr\bin\bash.exe"),
    (Join-Path $programFilesX86 "Git\bin\bash.exe"),
    (Join-Path $programFilesX86 "Git\usr\bin\bash.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Git\bin\bash.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Git\usr\bin\bash.exe")
)

foreach ($candidate in $gitBashCandidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
        break
    }
}

if (-not $gitBashPath -and $gitCommand -and $gitCommand.Source) {
    $gitPath = $gitCommand.Source
    $gitDirectory = Split-Path -Parent $gitPath

    if ((Split-Path -Leaf $gitDirectory) -ieq "cmd") {
        $gitRoot = Split-Path -Parent $gitDirectory
        foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
            $candidate = Join-Path $gitRoot $relativePath
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
                break
            }
        }
    }

    if (-not $gitBashPath) {
        $execPathResult = Invoke-MosPolytechProcess -ExecutablePath $gitPath -Arguments @("--exec-path")
        $execPath = ([string]$execPathResult.StandardOutput).Trim()
        if ($execPathResult.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($execPath)) {
            $gitRoot = $execPath.Trim()
            for ($level = 0; $level -lt 3; $level++) {
                $gitRoot = Split-Path -Parent $gitRoot
            }

            foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
                $candidate = Join-Path $gitRoot $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
                    break
                }
            }
        }
    }
}

if (-not $gitBashPath) {
    throw "Git Bash was not found. Run .\setup.ps1 again to install Git for Windows."
}

$terminalProfiles = $mergedSettings["terminal.integrated.profiles.windows"]
if (-not $terminalProfiles) {
    throw "The shared VS Code settings do not define Windows terminal profiles."
}

$gitBashProperty = $terminalProfiles.PSObject.Properties["Git Bash"]
if (-not $gitBashProperty) {
    throw "The shared VS Code settings do not define the Git Bash terminal profile."
}

$gitBashProperty.Value | Add-Member -MemberType NoteProperty -Name "path" -Value $gitBashPath -Force
$mergedSettings["terminal.integrated.defaultProfile.windows"] = "Git Bash"

Write-Host "Detected Git Bash: $gitBashPath"

# Prepare a wrapper that starts clangd inside the selected MSVC environment.
$vsDevCmdPath = Join-Path $buildToolsPath "Common7\Tools\VsDevCmd.bat"
if (-not (Test-Path -LiteralPath $vsDevCmdPath -PathType Leaf)) {
    throw "VsDevCmd.bat was not found in the detected Build Tools installation: $vsDevCmdPath"
}
$clangdWrapperPath = Join-Path (Split-Path -Parent $clangdExe) "clangd-msvc.cmd"
$clangdWrapperContent = @"
@echo off
call "$vsDevCmdPath" -arch=amd64 -host_arch=amd64 -vcvars_ver=$($toolsetDirectory.Name) >NUL 2>NUL
if errorlevel 1 exit /b 1
"%~dp0clangd.exe" %*
"@

# Inject toolchain paths detected on this computer.
$mergedSettings["cmake.cmakePath"] = $cmakePath
$mergedSettings["cmake.ninjaPath"] = $ninjaPath
$mergedSettings["C_Cpp.default.compilerPath"] = $compilerPath
$mergedSettings["clangd.path"] = $clangdWrapperPath
$mergedSettings["clangd.useScriptAsExecutable"] = $true
$mergedSettings["clangd.arguments"] = @(
    "--background-index"
)

# Validate generated settings before touching the current VS Code profile.
$settingsJson = $mergedSettings | ConvertTo-Json -Depth 20
$null = $settingsJson | ConvertFrom-Json

$cppProperties = Get-Content -LiteralPath (Join-Path $workspaceSource "c_cpp_properties.json") -Raw | ConvertFrom-Json

foreach ($configuration in $cppProperties.configurations) {
    # Add or replace these properties safely; the template may not contain them yet.
    $configuration | Add-Member -MemberType NoteProperty -Name "compilerPath" -Value $compilerPath -Force
    $configuration | Add-Member -MemberType NoteProperty -Name "windowsSdkVersion" -Value $sdkVersion -Force
}

$cppPropertiesJson = $cppProperties | ConvertTo-Json -Depth 20
$null = $cppPropertiesJson | ConvertFrom-Json

$timestamp = "{0}-{1}" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"), ([guid]::NewGuid().ToString("N").Substring(0, 8))
$backupRoot = Join-Path $env:USERPROFILE "VSCode-Settings-Backups\$timestamp"
$userTarget = Join-Path $env:APPDATA "Code\User"
$userTargetExisted = Test-Path -LiteralPath $userTarget -PathType Container

if ((Test-Path -LiteralPath $userTarget) -and -not $userTargetExisted) {
    throw "The VS Code User settings path exists but is not a directory: $userTarget"
}

# Create a complete snapshot before changing any active VS Code configuration.
New-Item -ItemType Directory -Path $backupRoot -ErrorAction Stop | Out-Null
$clangdWrapperBackup = Join-Path $backupRoot "clangd-msvc.cmd"
if (Test-Path -LiteralPath $clangdWrapperPath) {
    if (-not (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf)) {
        throw "The clangd wrapper path exists but is not a file: $clangdWrapperPath"
    }
    Copy-Item -LiteralPath $clangdWrapperPath -Destination $clangdWrapperBackup -Force -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $clangdWrapperBackup -PathType Leaf)) {
        throw "Failed to verify the clangd wrapper backup: $clangdWrapperBackup"
    }
}


foreach ($fileName in @("settings.json", "keybindings.json")) {
    $currentFile = Join-Path $userTarget $fileName

    if (Test-Path -LiteralPath $currentFile) {
        if (-not (Test-Path -LiteralPath $currentFile -PathType Leaf)) {
            throw "Expected a file but found another item at: $currentFile"
        }

        $backupFile = Join-Path $backupRoot $fileName
        Copy-Item -LiteralPath $currentFile -Destination $backupFile -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $backupFile -PathType Leaf)) {
            throw "Failed to verify the backup copy: $backupFile"
        }
    }
}

if ($WorkspacePath) {
    $vscodeTarget = Join-Path $WorkspacePath ".vscode"
    $workspaceBackup = Join-Path $backupRoot "workspace"

    if (Test-Path -LiteralPath $vscodeTarget) {
        if (-not (Test-Path -LiteralPath $vscodeTarget -PathType Container)) {
            throw "The workspace .vscode path exists but is not a directory: $vscodeTarget"
        }

        New-Item -ItemType Directory -Path $workspaceBackup -Force -ErrorAction Stop | Out-Null
        $vscodeBackupTarget = Join-Path $workspaceBackup ".vscode"
        Copy-Item -LiteralPath $vscodeTarget -Destination $vscodeBackupTarget -Recurse -Force -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $vscodeBackupTarget -PathType Container)) {
            throw "Failed to verify the workspace .vscode backup: $vscodeBackupTarget"
        }
    }

    $buildScriptTarget = Join-Path $WorkspacePath "build-msvc.bat"

    if (Test-Path -LiteralPath $buildScriptTarget) {
        if (-not (Test-Path -LiteralPath $buildScriptTarget -PathType Leaf)) {
            throw "The workspace build-msvc.bat path exists but is not a file: $buildScriptTarget"
        }

        New-Item -ItemType Directory -Path $workspaceBackup -Force -ErrorAction Stop | Out-Null
        $buildScriptBackupTarget = Join-Path $workspaceBackup "build-msvc.bat"
        Copy-Item -LiteralPath $buildScriptTarget -Destination $buildScriptBackupTarget -Force -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $buildScriptBackupTarget -PathType Leaf)) {
            throw "Failed to verify the workspace launcher backup: $buildScriptBackupTarget"
        }
    }
}

Write-Host "Complete configuration backup created at: $backupRoot"

try {
    Set-Content -LiteralPath $clangdWrapperPath -Value $clangdWrapperContent -Encoding ASCII -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf)) {
        throw "Failed to create the clangd MSVC launcher: $clangdWrapperPath"
    }
    Write-Host "Applied clangd MSVC environment launcher: $clangdWrapperPath"

    New-Item -ItemType Directory -Path $userTarget -Force -ErrorAction Stop | Out-Null

    Set-Content -LiteralPath (Join-Path $userTarget "settings.json") -Value $settingsJson -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $userSource "keybindings.json") -Destination (Join-Path $userTarget "keybindings.json") -Force

    Write-Host "Applied shared VS Code user settings."

    if ($WorkspacePath) {
        $vscodeTarget = Join-Path $WorkspacePath ".vscode"
        New-Item -ItemType Directory -Path $vscodeTarget -Force | Out-Null

        foreach ($fileName in @("settings.json", "tasks.json", "launch.json")) {
            Copy-Item -LiteralPath (Join-Path $workspaceSource $fileName) -Destination (Join-Path $vscodeTarget $fileName) -Force
        }

        Set-Content -LiteralPath (Join-Path $vscodeTarget "c_cpp_properties.json") -Value $cppPropertiesJson -Encoding UTF8
        Copy-Item -LiteralPath $buildScriptSource -Destination (Join-Path $WorkspacePath "build-msvc.bat") -Force

        $buildPowerShellTarget = Join-Path $vscodeTarget "build-msvc.ps1"
        Copy-Item -LiteralPath $buildPowerShellSource -Destination $buildPowerShellTarget -Force

        # Prepare the root C++20 and nested SeaBattle C++17 compilation databases.
        # This configures CMake only; it does not compile or link programs.
        $windowsPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
            $windowsPowerShellCommand = Get-Command "powershell.exe" -ErrorAction SilentlyContinue
            if ($windowsPowerShellCommand) {
                $windowsPowerShell = $windowsPowerShellCommand.Source
            }
        }
        if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
            throw "Windows PowerShell was not found; cannot prepare CMake compilation databases."
        }

        Write-Host "Preparing root CMake compilation database..."
        & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly
        if ($LASTEXITCODE -ne 0) {
            throw "Root CMake configuration failed with exit code $LASTEXITCODE."
        }

        $seaBattleProject = Join-Path $WorkspacePath "lab10_sea_battle"
        if (Test-Path -LiteralPath (Join-Path $seaBattleProject "CMakeLists.txt") -PathType Leaf) {
            Write-Host "Preparing SeaBattle C++17 compilation database..."
            & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly -SeaBattle
            if ($LASTEXITCODE -ne 0) {
                throw "SeaBattle CMake configuration failed with exit code $LASTEXITCODE."
            }
        }

        Write-Host "Applied workspace configuration to: $vscodeTarget"
        Write-Host "Applied universal Build Tools launcher to: $(Join-Path $WorkspacePath 'build-msvc.bat')"
        Write-Host "Applied PowerShell build orchestrator to: $buildPowerShellTarget"
    }

    Write-Host "VS Code configuration changes completed successfully."
}
catch {
    $originalError = $_
    $rollbackErrors = [System.Collections.Generic.List[string]]::new()

    Write-Warning "Configuration application failed. Restoring the previous VS Code settings and workspace files..."

    $clangdWrapperBackup = Join-Path $backupRoot "clangd-msvc.cmd"
    try {
        if (Test-Path -LiteralPath $clangdWrapperBackup -PathType Leaf) {
            Copy-Item -LiteralPath $clangdWrapperBackup -Destination $clangdWrapperPath -Force -ErrorAction Stop
        }
        elseif (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf) {
            Remove-Item -LiteralPath $clangdWrapperPath -Force -ErrorAction Stop
        }
    }
    catch {
        $rollbackErrors.Add("Could not restore clangd MSVC launcher: $($_.Exception.Message)")
    }

    foreach ($fileName in @("settings.json", "keybindings.json")) {
        $targetFile = Join-Path $userTarget $fileName
        $backupFile = Join-Path $backupRoot $fileName

        try {
            if (Test-Path -LiteralPath $backupFile -PathType Leaf) {
                Copy-Item -LiteralPath $backupFile -Destination $targetFile -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $targetFile -PathType Leaf) {
                Remove-Item -LiteralPath $targetFile -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore $($fileName): $($_.Exception.Message)")
        }
    }

    if ($WorkspacePath) {
        $vscodeTarget = Join-Path $WorkspacePath ".vscode"
        $vscodeBackup = Join-Path $backupRoot "workspace\.vscode"

        try {
            if (Test-Path -LiteralPath $vscodeBackup -PathType Container) {
                if (Test-Path -LiteralPath $vscodeTarget) {
                    Remove-Item -LiteralPath $vscodeTarget -Recurse -Force -ErrorAction Stop
                }
                Copy-Item -LiteralPath $vscodeBackup -Destination $WorkspacePath -Recurse -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $vscodeTarget) {
                Remove-Item -LiteralPath $vscodeTarget -Recurse -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore the workspace .vscode directory: $($_.Exception.Message)")
        }

        $buildScriptTarget = Join-Path $WorkspacePath "build-msvc.bat"
        $buildScriptBackup = Join-Path $backupRoot "workspace\build-msvc.bat"

        try {
            if (Test-Path -LiteralPath $buildScriptBackup -PathType Leaf) {
                Copy-Item -LiteralPath $buildScriptBackup -Destination $buildScriptTarget -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $buildScriptTarget -PathType Leaf) {
                Remove-Item -LiteralPath $buildScriptTarget -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore build-msvc.bat: $($_.Exception.Message)")
        }
    }

    if ($rollbackErrors.Count -gt 0) {
        $rollbackDetails = $rollbackErrors -join [Environment]::NewLine
        Write-Warning "The rollback encountered errors:"
        foreach ($rollbackError in $rollbackErrors) {
            Write-Warning $rollbackError
        }

        throw "Configuration failed: $($originalError.Exception.Message) Rollback was incomplete: $rollbackDetails"
    }

    Write-Warning "The previous VS Code settings and workspace configuration were restored."
    Write-Warning "CMake build directories and compilation databases are intentionally preserved for diagnosis; they are not rolled back."
    throw $originalError
}
 -and
                ([version]$_.Name -ge [version]"10.0.19041.0")
            } |
            Sort-Object { [version]$_.Name } -Descending
    )
}

# Select the newest SDK with all required include and x64 library directories.
# A partially installed newer SDK must not hide a complete older SDK.
foreach ($sdkCandidate in $sdkCandidates) {
    $candidateLibraryRoot = Join-Path $sdkRoot "Lib\$($sdkCandidate.Name)"
    $requiredSdkPaths = @(
        (Join-Path $sdkCandidate.FullName "ucrt"),
        (Join-Path $sdkCandidate.FullName "shared"),
        (Join-Path $sdkCandidate.FullName "um"),
        (Join-Path $candidateLibraryRoot "ucrt\x64"),
        (Join-Path $candidateLibraryRoot "um\x64")
    )

    $candidateComplete = $true
    foreach ($requiredSdkPath in $requiredSdkPaths) {
        if (-not (Test-Path -LiteralPath $requiredSdkPath -PathType Container)) {
            $candidateComplete = $false
            break
        }
    }

    if ($candidateComplete) {
        $sdkDirectory = $sdkCandidate
        $sdkLibraryRoot = $candidateLibraryRoot
        break
    }
}

$sdkVersion = $null
if (-not $sdkDirectory) {
    $missingComponents.Add("A complete Windows 10/11 SDK 10.0.19041 or newer (headers and x64 libraries) was not found under $sdkRoot.")
}
else {
    $sdkVersion = $sdkDirectory.Name
}

if (-not $OfflineRoot -and -not $PreflightOnly -and -not $curlExePath) {
    $missingComponents.Add("curl.exe was not found in Windows or the Git for Windows runtime directories (ucrt64\\bin, mingw64\\bin, or usr\\bin).")
}

if ($missingComponents.Count -gt 0) {
    $missingText = ($missingComponents | ForEach-Object { "  - $_" }) -join [Environment]::NewLine
    $message = @"
Required C++ build components are missing or incomplete:
$missingText

Run install-all.ps1 to install or add the C++ build tools workload, MSVC x64/x86, a Windows 10/11 SDK, and C++ CMake tools to an existing Visual Studio installation (or install standalone Build Tools when Visual Studio is absent). Then rerun setup.ps1.
"@
    throw $message
}

Write-Host "Detected Visual Studio C++ instance: $buildToolsPath"
Write-Host "Detected MSVC: $($toolsetDirectory.Name)"
Write-Host "Detected Windows SDK: $sdkVersion"
Write-Host "Detected CMake: $cmakePath"
Write-Host "Detected Ninja: $ninjaPath"

if ($PreflightOnly) {
    Write-Host "Preflight completed successfully. No changes were made." -ForegroundColor Green
    return
}

# Install a pinned official clangd release and verify its publisher-provided SHA-256 digest.
$clangdVersion = "23.1.0"
$clangdArchiveUrl = "https://github.com/clangd/clangd/releases/download/$clangdVersion/clangd-windows-$clangdVersion.zip"
$clangdArchiveSha256 = "23412a240756a162e7b98a282f36aa2a23a88db5ce16a0cbc4fef7253768c810"
$clangdInstallRoot = Join-Path $env:LOCALAPPDATA "Programs\clangd\$clangdVersion"
$clangdExe = Join-Path $clangdInstallRoot "bin\clangd.exe"
$clangdBuiltinIncludes = Join-Path $clangdInstallRoot "lib\clang\23\include"
$clangdIsValid = $false

if (
    (Test-Path -LiteralPath $clangdExe -PathType Leaf) -and
    (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container)
) {
    # Capture the full native output; Select-Object -First 1 on a live
    # native pipeline can close stdout early and distort the process exit code.
    $installedClangdVersionOutput = @(& $clangdExe --version 2>&1)
    $installedClangdVersionExitCode = $LASTEXITCODE
    $installedClangdVersion = ($installedClangdVersionOutput | Select-Object -First 1)
    $clangdIsValid = (
        $installedClangdVersionExitCode -eq 0 -and
        $installedClangdVersion -match "clangd version $([regex]::Escape($clangdVersion))(\s|$)"
    )
}

if (-not $clangdIsValid) {
    $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-clangd-" + [guid]::NewGuid().ToString("N"))
    $extractPath = Join-Path $temporaryRoot "extracted"
    New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null

    try {
        if ($OfflineRoot) {
            $archivePath = $offlineClangdArchivePath
            $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
            if (-not [string]::Equals($actualSha256, $clangdArchiveSha256, [StringComparison]::OrdinalIgnoreCase) -or
                -not [string]::Equals($actualSha256, [string]$offlineManifestData.clangd.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Offline clangd archive SHA-256 verification failed."
            }
            Write-Host "Using local clangd archive from the offline kit."
        }
        else {
            if (-not $curlExePath) {
                throw "curl.exe was not found in Windows or the Git for Windows runtime directories."
            }
            $archivePath = Join-Path $temporaryRoot "clangd-windows-$clangdVersion.zip"
            Write-Host "Downloading official clangd $clangdVersion..."
            $curlResult = Invoke-MosPolytechProcess -ExecutablePath $curlExePath -Arguments @(
                "-fL", "--silent", "--show-error", "--retry", "2",
                "--connect-timeout", "20", "--max-time", "900",
                "-o", $archivePath, $clangdArchiveUrl
            )
            if ($curlResult.ExitCode -ne 0) {
                $curlError = ([string]$curlResult.StandardError).Trim()
                throw "clangd download failed with curl exit code $($curlResult.ExitCode). $curlError"
            }

            $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
            if (-not [string]::Equals($actualSha256, $clangdArchiveSha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "clangd archive SHA-256 mismatch. Expected $clangdArchiveSha256, received $actualSha256."
            }
        }

        Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
        $sourceExecutable = Get-ChildItem -LiteralPath $extractPath -Filter "clangd.exe" -File -Recurse |
            Select-Object -First 1

        if (-not $sourceExecutable) {
            throw "The verified clangd archive did not contain clangd.exe."
        }

        $sourceRoot = Split-Path -Parent (Split-Path -Parent $sourceExecutable.FullName)

        if (Test-Path -LiteralPath $clangdInstallRoot) {
            $backupPath = "{0}.incomplete-{1}" -f $clangdInstallRoot, (Get-Date -Format "yyyyMMdd-HHmmss")
            Move-Item -LiteralPath $clangdInstallRoot -Destination $backupPath
        }

        New-Item -ItemType Directory -Path $clangdInstallRoot -Force | Out-Null
        Copy-Item -Path (Join-Path $sourceRoot "*") -Destination $clangdInstallRoot -Recurse -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporaryRoot) {
            Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
        }
    }
}

if (
    (-not (Test-Path -LiteralPath $clangdExe -PathType Leaf)) -or
    (-not (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container))
) {
    throw "clangd installation is incomplete: expected clangd.exe and builtin headers under $clangdInstallRoot"
}

$clangdVersionOutputLines = @(& $clangdExe --version 2>&1)
$clangdVersionExitCode = $LASTEXITCODE
$clangdVersionOutput = ($clangdVersionOutputLines | Select-Object -First 1)
if ($clangdVersionExitCode -ne 0 -or
    $clangdVersionOutput -notmatch "clangd version $([regex]::Escape($clangdVersion))(\s|$)") {
    throw "Unexpected clangd binary version: $clangdVersionOutput"
}

Write-Host "Detected clangd: $clangdVersionOutput"

Write-Host "Detected Visual Studio C++ instance: $buildToolsPath"
Write-Host "Detected MSVC: $($toolsetDirectory.Name)"
Write-Host "Detected Windows SDK: $sdkVersion"


# Install and verify required extensions before changing any active VS Code settings.
if ($InstallExtensions) {
    # Find VS Code's CLI even when its bin directory is not on PATH.
    $codeCommandPath = $null
    $codeCommand = Get-Command "code" -ErrorAction SilentlyContinue
    if ($codeCommand -and $codeCommand.Source) {
        $codeCommandPath = $codeCommand.Source
    }

    if (-not $codeCommandPath) {
        $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
        $codeCandidates = @(
            (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
            (Join-Path $env:ProgramFiles "Microsoft VS Code\bin\code.cmd"),
            (Join-Path $programFilesX86 "Microsoft VS Code\bin\code.cmd")
        )

        foreach ($candidate in $codeCandidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $codeCommandPath = $candidate
                break
            }
        }
    }

    if (-not $codeCommandPath) {
        throw "VS Code CLI was not found. Add 'code' to PATH or install VS Code before installing extensions."
    }

    $installedExtensionLines = @(& $codeCommandPath --list-extensions --show-versions 2>$null)
    $listExitCode = $LASTEXITCODE
    if ($listExitCode -ne 0) {
        throw "VS Code CLI could not list installed extensions (exit code $listExitCode). Check that VS Code is installed and can start."
    }
    $installedExtensionVersions = @{}

    foreach ($line in $installedExtensionLines) {
        $parts = $line.Trim() -split "@", 2
        if ($parts.Count -eq 2) {
            $installedExtensionVersions[$parts[0].ToLowerInvariant()] = $parts[1]
        }
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    foreach ($extensionId in (Get-Content -LiteralPath $extensionsFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") })) {
        $extensionPublisher = $null
        $extensionName = $null
        $extensionVersion = $null

        if ($OfflineRoot) {
            $offlineRecord = $offlineExtensionMap[$extensionId.ToLowerInvariant()]
            if (-not $offlineRecord) {
                throw "Offline kit does not contain a package for required extension: $extensionId"
            }

            $offlineVsixPath = Join-Path $OfflineRoot ($offlineRecord.file.Replace('/', '\'))
            $offlineVsixHash = (Get-FileHash -LiteralPath $offlineVsixPath -Algorithm SHA256).Hash
            if (-not [string]::Equals($offlineVsixHash, [string]$offlineRecord.sha256, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Offline VSIX SHA-256 mismatch: $extensionId"
            }

            if ($installedExtensionVersions[$extensionId.ToLowerInvariant()] -eq [string]$offlineRecord.version) {
                Write-Host "Offline extension already installed: $extensionId@$($offlineRecord.version)"
                continue
            }

            $offlineArchive = [System.IO.Compression.ZipFile]::OpenRead($offlineVsixPath)
            try {
                $offlinePackageEntry = $offlineArchive.GetEntry("extension/package.json")
                if (-not $offlinePackageEntry) {
                    throw "Offline VSIX is missing extension/package.json: $extensionId"
                }
                $offlineReader = New-Object System.IO.StreamReader($offlinePackageEntry.Open())
                try {
                    $offlinePackage = $offlineReader.ReadToEnd() | ConvertFrom-Json
                }
                finally {
                    $offlineReader.Dispose()
                }
                $offlinePackageId = "$($offlinePackage.publisher).$($offlinePackage.name)"
                if ($offlinePackageId -ine $extensionId -or [string]$offlinePackage.version -ne [string]$offlineRecord.version) {
                    throw "Offline VSIX identity/version mismatch for $extensionId."
                }
            }
            finally {
                $offlineArchive.Dispose()
            }

            Write-Host "Installing offline extension: $extensionId@$($offlineRecord.version)"
            & $codeCommandPath --install-extension $offlineVsixPath --force
            if ($LASTEXITCODE -ne 0) {
                throw "VS Code failed to install offline extension $extensionId (exit code $LASTEXITCODE)."
            }
            $installedExtensionVersions[$extensionId.ToLowerInvariant()] = [string]$offlineRecord.version
            continue
        }

        # Pin the two essential C++ extensions; install them from a locally validated VSIX.
        if ($extensionId -eq "llvm-vs-code-extensions.vscode-clangd") {
            $extensionPublisher = "llvm-vs-code-extensions"
            $extensionName = "vscode-clangd"
            $extensionVersion = "0.6.0"
        }
        elseif ($extensionId -eq "ms-vscode.cpptools") {
            # Keep the native Windows debugger available even though clangd is the language server.
            $extensionPublisher = "ms-vscode"
            $extensionName = "cpptools"
            $extensionVersion = "1.35.6"
        }

        $extensionKey = $extensionId.ToLowerInvariant()
        $currentExtensionVersion = $installedExtensionVersions[$extensionKey]

        if ($extensionVersion) {
            if ($currentExtensionVersion -eq $extensionVersion) {
                Write-Host "Pinned extension already installed: $extensionId@$extensionVersion"
                continue
            }

            Write-Host "Installing or correcting pinned extension: $extensionId@$extensionVersion"
        }
        else {
            if ($installedExtensionVersions.ContainsKey($extensionKey)) {
                Write-Host "Extension already installed: $extensionId@$currentExtensionVersion"
                continue
            }

            Write-Host "Installing extension: $extensionId"
            & $codeCommandPath --install-extension $extensionId
            if ($LASTEXITCODE -eq 0) {
                $installedExtensionVersions[$extensionKey] = "installed"
            }
            else {
                Write-Warning "Marketplace installation failed for $extensionId (exit code $LASTEXITCODE). Re-run .\setup.ps1 when the connection is available."
            }
            continue
        }

        $extensionUrl = "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/$extensionPublisher/vsextensions/$extensionName/$extensionVersion/vspackage"
        if (-not $curlExePath) {
            throw "curl.exe was not found; cannot download the pinned VS Code extension $extensionId."
        }

        $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-vsix-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null
        $downloadPath = Join-Path $temporaryRoot "extension.download"
        $vsixPath = Join-Path $temporaryRoot "extension.vsix"
        $unpackedPath = Join-Path $temporaryRoot "extension-unpacked.vsix"

        try {
            Write-Host "Downloading $extensionId@$extensionVersion..."
            $curlResult = Invoke-MosPolytechProcess -ExecutablePath $curlExePath -Arguments @(
                "-fL", "--compressed", "--silent", "--show-error", "--retry", "2",
                "--connect-timeout", "20", "--max-time", "1800",
                "-o", $downloadPath, $extensionUrl
            )
            if ($curlResult.ExitCode -ne 0) {
                $curlError = ([string]$curlResult.StandardError).Trim()
                throw "Download failed for $extensionId (curl exit code $($curlResult.ExitCode)). $curlError"
            }

            $stream = [System.IO.File]::OpenRead($downloadPath)
            try {
                $signature = New-Object byte[] 2
                [void]$stream.Read($signature, 0, 2)
            }
            finally {
                $stream.Dispose()
            }

            if ($signature[0] -eq 0x1F -and $signature[1] -eq 0x8B) {
                $inputStream = [System.IO.File]::OpenRead($downloadPath)
                $outputStream = [System.IO.File]::Create($unpackedPath)
                try {
                    $gzip = New-Object System.IO.Compression.GZipStream(
                        $inputStream,
                        [System.IO.Compression.CompressionMode]::Decompress
                    )
                    try {
                        $gzip.CopyTo($outputStream)
                    }
                    finally {
                        $gzip.Dispose()
                    }
                }
                finally {
                    $outputStream.Dispose()
                    $inputStream.Dispose()
                }
                $vsixPath = $unpackedPath
            }
            else {
                Copy-Item -LiteralPath $downloadPath -Destination $vsixPath -Force
            }

            $archive = [System.IO.Compression.ZipFile]::OpenRead($vsixPath)
            try {
                $packageEntry = $archive.GetEntry("extension/package.json")
                $manifestEntry = $archive.GetEntry("extension.vsixmanifest")
                $contentTypesEntry = $archive.GetEntry("[Content_Types].xml")
                if (-not $packageEntry -or -not $manifestEntry -or -not $contentTypesEntry) {
                    throw "Downloaded VSIX for $extensionId is missing required package files."
                }

                $reader = New-Object System.IO.StreamReader($packageEntry.Open())
                try {
                    $extensionPackage = $reader.ReadToEnd() | ConvertFrom-Json
                }
                finally {
                    $reader.Dispose()
                }

                if (
                    $extensionPackage.publisher -ne $extensionPublisher -or
                    $extensionPackage.name -ne $extensionName -or
                    $extensionPackage.version -ne $extensionVersion
                ) {
                    throw "Downloaded VSIX identity/version does not match the pinned extension $extensionId@$extensionVersion."
                }
            }
            finally {
                $archive.Dispose()
            }

            & $codeCommandPath --install-extension $vsixPath --force
            if ($LASTEXITCODE -ne 0) {
                throw "VS Code failed to install $extensionId from the verified local VSIX (exit code $LASTEXITCODE)."
            }

            $installedExtensionVersions[$extensionKey] = $extensionVersion
            Write-Host "Installed $extensionId@$extensionVersion"
        }
        finally {
            if (Test-Path -LiteralPath $temporaryRoot) {
                Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
            }
        }
    }
}

Write-Host "Required extension installation stage completed." -ForegroundColor Green

if ($InstallExtensions) {
    $verifiedExtensions = @(& $codeCommandPath --list-extensions --show-versions 2>$null)
    $verifyListExitCode = $LASTEXITCODE
    if ($verifyListExitCode -ne 0) {
        throw "VS Code CLI failed while verifying installed extensions (exit code $verifyListExitCode)."
    }
    $verifiedMap = @{}
    foreach ($line in $verifiedExtensions) {
        $parts = $line.Trim() -split "@", 2
        if ($parts.Count -eq 2) {
            $verifiedMap[$parts[0].ToLowerInvariant()] = $parts[1]
        }
    }

    if ($OfflineRoot) {
        foreach ($requiredExtension in $offlineManifestData.extensions) {
            if ($verifiedMap[$requiredExtension.id.ToLowerInvariant()] -ne [string]$requiredExtension.version) {
                throw "Offline extension verification failed: $($requiredExtension.id)@$($requiredExtension.version). Active VS Code settings have not been changed."
            }
        }
    }
    else {
        foreach ($requiredExtension in @{
            "llvm-vs-code-extensions.vscode-clangd" = "0.6.0"
            "ms-vscode.cpptools" = "1.35.6"
        }.GetEnumerator()) {
            if ($verifiedMap[$requiredExtension.Key] -ne $requiredExtension.Value) {
                throw "Required extension verification failed: $($requiredExtension.Key)@$($requiredExtension.Value). Active VS Code settings have not been changed."
            }
        }
    }

    Write-Host "Required clangd and Microsoft C/C++ extensions verified before configuration changes." -ForegroundColor Green
}

$commonSettings = Get-Content -LiteralPath (Join-Path $userSource "settings.json") -Raw | ConvertFrom-Json

# Use one shared settings file on every machine; no device-specific profiles are applied.
$mergedSettings = [ordered]@{}
foreach ($property in $commonSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

# Resolve Git Bash from Git for Windows, including non-default installation directories.
$gitBashPath = $null
$gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue
$programFiles = [Environment]::GetFolderPath("ProgramFiles")
$programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")

$gitBashCandidates = @(
    (Join-Path $programFiles "Git\bin\bash.exe"),
    (Join-Path $programFiles "Git\usr\bin\bash.exe"),
    (Join-Path $programFilesX86 "Git\bin\bash.exe"),
    (Join-Path $programFilesX86 "Git\usr\bin\bash.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Git\bin\bash.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Git\usr\bin\bash.exe")
)

foreach ($candidate in $gitBashCandidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
        break
    }
}

if (-not $gitBashPath -and $gitCommand -and $gitCommand.Source) {
    $gitPath = $gitCommand.Source
    $gitDirectory = Split-Path -Parent $gitPath

    if ((Split-Path -Leaf $gitDirectory) -ieq "cmd") {
        $gitRoot = Split-Path -Parent $gitDirectory
        foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
            $candidate = Join-Path $gitRoot $relativePath
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
                break
            }
        }
    }

    if (-not $gitBashPath) {
        $execPathResult = Invoke-MosPolytechProcess -ExecutablePath $gitPath -Arguments @("--exec-path")
        $execPath = ([string]$execPathResult.StandardOutput).Trim()
        if ($execPathResult.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($execPath)) {
            $gitRoot = $execPath.Trim()
            for ($level = 0; $level -lt 3; $level++) {
                $gitRoot = Split-Path -Parent $gitRoot
            }

            foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
                $candidate = Join-Path $gitRoot $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
                    break
                }
            }
        }
    }
}

if (-not $gitBashPath) {
    throw "Git Bash was not found. Run .\setup.ps1 again to install Git for Windows."
}

$terminalProfiles = $mergedSettings["terminal.integrated.profiles.windows"]
if (-not $terminalProfiles) {
    throw "The shared VS Code settings do not define Windows terminal profiles."
}

$gitBashProperty = $terminalProfiles.PSObject.Properties["Git Bash"]
if (-not $gitBashProperty) {
    throw "The shared VS Code settings do not define the Git Bash terminal profile."
}

$gitBashProperty.Value | Add-Member -MemberType NoteProperty -Name "path" -Value $gitBashPath -Force
$mergedSettings["terminal.integrated.defaultProfile.windows"] = "Git Bash"

Write-Host "Detected Git Bash: $gitBashPath"

# Prepare a wrapper that starts clangd inside the selected MSVC environment.
$vsDevCmdPath = Join-Path $buildToolsPath "Common7\Tools\VsDevCmd.bat"
if (-not (Test-Path -LiteralPath $vsDevCmdPath -PathType Leaf)) {
    throw "VsDevCmd.bat was not found in the detected Build Tools installation: $vsDevCmdPath"
}
$clangdWrapperPath = Join-Path (Split-Path -Parent $clangdExe) "clangd-msvc.cmd"
$clangdWrapperContent = @"
@echo off
call "$vsDevCmdPath" -arch=amd64 -host_arch=amd64 -vcvars_ver=$($toolsetDirectory.Name) >NUL 2>NUL
if errorlevel 1 exit /b 1
"%~dp0clangd.exe" %*
"@

# Inject toolchain paths detected on this computer.
$mergedSettings["cmake.cmakePath"] = $cmakePath
$mergedSettings["cmake.ninjaPath"] = $ninjaPath
$mergedSettings["C_Cpp.default.compilerPath"] = $compilerPath
$mergedSettings["clangd.path"] = $clangdWrapperPath
$mergedSettings["clangd.useScriptAsExecutable"] = $true
$mergedSettings["clangd.arguments"] = @(
    "--background-index"
)

# Validate generated settings before touching the current VS Code profile.
$settingsJson = $mergedSettings | ConvertTo-Json -Depth 20
$null = $settingsJson | ConvertFrom-Json

$cppProperties = Get-Content -LiteralPath (Join-Path $workspaceSource "c_cpp_properties.json") -Raw | ConvertFrom-Json

foreach ($configuration in $cppProperties.configurations) {
    # Add or replace these properties safely; the template may not contain them yet.
    $configuration | Add-Member -MemberType NoteProperty -Name "compilerPath" -Value $compilerPath -Force
    $configuration | Add-Member -MemberType NoteProperty -Name "windowsSdkVersion" -Value $sdkVersion -Force
}

$cppPropertiesJson = $cppProperties | ConvertTo-Json -Depth 20
$null = $cppPropertiesJson | ConvertFrom-Json

$timestamp = "{0}-{1}" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"), ([guid]::NewGuid().ToString("N").Substring(0, 8))
$backupRoot = Join-Path $env:USERPROFILE "VSCode-Settings-Backups\$timestamp"
$userTarget = Join-Path $env:APPDATA "Code\User"
$userTargetExisted = Test-Path -LiteralPath $userTarget -PathType Container

if ((Test-Path -LiteralPath $userTarget) -and -not $userTargetExisted) {
    throw "The VS Code User settings path exists but is not a directory: $userTarget"
}

# Create a complete snapshot before changing any active VS Code configuration.
New-Item -ItemType Directory -Path $backupRoot -ErrorAction Stop | Out-Null
$clangdWrapperBackup = Join-Path $backupRoot "clangd-msvc.cmd"
if (Test-Path -LiteralPath $clangdWrapperPath) {
    if (-not (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf)) {
        throw "The clangd wrapper path exists but is not a file: $clangdWrapperPath"
    }
    Copy-Item -LiteralPath $clangdWrapperPath -Destination $clangdWrapperBackup -Force -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $clangdWrapperBackup -PathType Leaf)) {
        throw "Failed to verify the clangd wrapper backup: $clangdWrapperBackup"
    }
}


foreach ($fileName in @("settings.json", "keybindings.json")) {
    $currentFile = Join-Path $userTarget $fileName

    if (Test-Path -LiteralPath $currentFile) {
        if (-not (Test-Path -LiteralPath $currentFile -PathType Leaf)) {
            throw "Expected a file but found another item at: $currentFile"
        }

        $backupFile = Join-Path $backupRoot $fileName
        Copy-Item -LiteralPath $currentFile -Destination $backupFile -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $backupFile -PathType Leaf)) {
            throw "Failed to verify the backup copy: $backupFile"
        }
    }
}

if ($WorkspacePath) {
    $vscodeTarget = Join-Path $WorkspacePath ".vscode"
    $workspaceBackup = Join-Path $backupRoot "workspace"

    if (Test-Path -LiteralPath $vscodeTarget) {
        if (-not (Test-Path -LiteralPath $vscodeTarget -PathType Container)) {
            throw "The workspace .vscode path exists but is not a directory: $vscodeTarget"
        }

        New-Item -ItemType Directory -Path $workspaceBackup -Force -ErrorAction Stop | Out-Null
        $vscodeBackupTarget = Join-Path $workspaceBackup ".vscode"
        Copy-Item -LiteralPath $vscodeTarget -Destination $vscodeBackupTarget -Recurse -Force -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $vscodeBackupTarget -PathType Container)) {
            throw "Failed to verify the workspace .vscode backup: $vscodeBackupTarget"
        }
    }

    $buildScriptTarget = Join-Path $WorkspacePath "build-msvc.bat"

    if (Test-Path -LiteralPath $buildScriptTarget) {
        if (-not (Test-Path -LiteralPath $buildScriptTarget -PathType Leaf)) {
            throw "The workspace build-msvc.bat path exists but is not a file: $buildScriptTarget"
        }

        New-Item -ItemType Directory -Path $workspaceBackup -Force -ErrorAction Stop | Out-Null
        $buildScriptBackupTarget = Join-Path $workspaceBackup "build-msvc.bat"
        Copy-Item -LiteralPath $buildScriptTarget -Destination $buildScriptBackupTarget -Force -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $buildScriptBackupTarget -PathType Leaf)) {
            throw "Failed to verify the workspace launcher backup: $buildScriptBackupTarget"
        }
    }
}

Write-Host "Complete configuration backup created at: $backupRoot"

try {
    Set-Content -LiteralPath $clangdWrapperPath -Value $clangdWrapperContent -Encoding ASCII -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf)) {
        throw "Failed to create the clangd MSVC launcher: $clangdWrapperPath"
    }
    Write-Host "Applied clangd MSVC environment launcher: $clangdWrapperPath"

    New-Item -ItemType Directory -Path $userTarget -Force -ErrorAction Stop | Out-Null

    Set-Content -LiteralPath (Join-Path $userTarget "settings.json") -Value $settingsJson -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $userSource "keybindings.json") -Destination (Join-Path $userTarget "keybindings.json") -Force

    Write-Host "Applied shared VS Code user settings."

    if ($WorkspacePath) {
        $vscodeTarget = Join-Path $WorkspacePath ".vscode"
        New-Item -ItemType Directory -Path $vscodeTarget -Force | Out-Null

        foreach ($fileName in @("settings.json", "tasks.json", "launch.json")) {
            Copy-Item -LiteralPath (Join-Path $workspaceSource $fileName) -Destination (Join-Path $vscodeTarget $fileName) -Force
        }

        Set-Content -LiteralPath (Join-Path $vscodeTarget "c_cpp_properties.json") -Value $cppPropertiesJson -Encoding UTF8
        Copy-Item -LiteralPath $buildScriptSource -Destination (Join-Path $WorkspacePath "build-msvc.bat") -Force

        $buildPowerShellTarget = Join-Path $vscodeTarget "build-msvc.ps1"
        Copy-Item -LiteralPath $buildPowerShellSource -Destination $buildPowerShellTarget -Force

        # Prepare the root C++20 and nested SeaBattle C++17 compilation databases.
        # This configures CMake only; it does not compile or link programs.
        $windowsPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
            $windowsPowerShellCommand = Get-Command "powershell.exe" -ErrorAction SilentlyContinue
            if ($windowsPowerShellCommand) {
                $windowsPowerShell = $windowsPowerShellCommand.Source
            }
        }
        if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
            throw "Windows PowerShell was not found; cannot prepare CMake compilation databases."
        }

        Write-Host "Preparing root CMake compilation database..."
        & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly
        if ($LASTEXITCODE -ne 0) {
            throw "Root CMake configuration failed with exit code $LASTEXITCODE."
        }

        $seaBattleProject = Join-Path $WorkspacePath "lab10_sea_battle"
        if (Test-Path -LiteralPath (Join-Path $seaBattleProject "CMakeLists.txt") -PathType Leaf) {
            Write-Host "Preparing SeaBattle C++17 compilation database..."
            & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly -SeaBattle
            if ($LASTEXITCODE -ne 0) {
                throw "SeaBattle CMake configuration failed with exit code $LASTEXITCODE."
            }
        }

        Write-Host "Applied workspace configuration to: $vscodeTarget"
        Write-Host "Applied universal Build Tools launcher to: $(Join-Path $WorkspacePath 'build-msvc.bat')"
        Write-Host "Applied PowerShell build orchestrator to: $buildPowerShellTarget"
    }

    Write-Host "VS Code configuration changes completed successfully."
}
catch {
    $originalError = $_
    $rollbackErrors = [System.Collections.Generic.List[string]]::new()

    Write-Warning "Configuration application failed. Restoring the previous VS Code settings and workspace files..."

    $clangdWrapperBackup = Join-Path $backupRoot "clangd-msvc.cmd"
    try {
        if (Test-Path -LiteralPath $clangdWrapperBackup -PathType Leaf) {
            Copy-Item -LiteralPath $clangdWrapperBackup -Destination $clangdWrapperPath -Force -ErrorAction Stop
        }
        elseif (Test-Path -LiteralPath $clangdWrapperPath -PathType Leaf) {
            Remove-Item -LiteralPath $clangdWrapperPath -Force -ErrorAction Stop
        }
    }
    catch {
        $rollbackErrors.Add("Could not restore clangd MSVC launcher: $($_.Exception.Message)")
    }

    foreach ($fileName in @("settings.json", "keybindings.json")) {
        $targetFile = Join-Path $userTarget $fileName
        $backupFile = Join-Path $backupRoot $fileName

        try {
            if (Test-Path -LiteralPath $backupFile -PathType Leaf) {
                Copy-Item -LiteralPath $backupFile -Destination $targetFile -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $targetFile -PathType Leaf) {
                Remove-Item -LiteralPath $targetFile -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore $($fileName): $($_.Exception.Message)")
        }
    }

    if ($WorkspacePath) {
        $vscodeTarget = Join-Path $WorkspacePath ".vscode"
        $vscodeBackup = Join-Path $backupRoot "workspace\.vscode"

        try {
            if (Test-Path -LiteralPath $vscodeBackup -PathType Container) {
                if (Test-Path -LiteralPath $vscodeTarget) {
                    Remove-Item -LiteralPath $vscodeTarget -Recurse -Force -ErrorAction Stop
                }
                Copy-Item -LiteralPath $vscodeBackup -Destination $WorkspacePath -Recurse -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $vscodeTarget) {
                Remove-Item -LiteralPath $vscodeTarget -Recurse -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore the workspace .vscode directory: $($_.Exception.Message)")
        }

        $buildScriptTarget = Join-Path $WorkspacePath "build-msvc.bat"
        $buildScriptBackup = Join-Path $backupRoot "workspace\build-msvc.bat"

        try {
            if (Test-Path -LiteralPath $buildScriptBackup -PathType Leaf) {
                Copy-Item -LiteralPath $buildScriptBackup -Destination $buildScriptTarget -Force -ErrorAction Stop
            }
            elseif (Test-Path -LiteralPath $buildScriptTarget -PathType Leaf) {
                Remove-Item -LiteralPath $buildScriptTarget -Force -ErrorAction Stop
            }
        }
        catch {
            $rollbackErrors.Add("Could not restore build-msvc.bat: $($_.Exception.Message)")
        }
    }

    if ($rollbackErrors.Count -gt 0) {
        $rollbackDetails = $rollbackErrors -join [Environment]::NewLine
        Write-Warning "The rollback encountered errors:"
        foreach ($rollbackError in $rollbackErrors) {
            Write-Warning $rollbackError
        }

        throw "Configuration failed: $($originalError.Exception.Message) Rollback was incomplete: $rollbackDetails"
    }

    Write-Warning "The previous VS Code settings and workspace configuration were restored."
    Write-Warning "CMake build directories and compilation databases are intentionally preserved for diagnosis; they are not rolled back."
    throw $originalError
}
