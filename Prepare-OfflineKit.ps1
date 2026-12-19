#requires -Version 5.1
#requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutputPath
)

$ErrorActionPreference = "Stop"
$script:ownsOutputDirectory = $false
$script:kitBuildSucceeded = $false

try {
$repoRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$outputFull = [System.IO.Path]::GetFullPath($OutputPath).TrimEnd('\')
$repoPrefix = $repoRoot.TrimEnd('\') + '\'

if ($outputFull.StartsWith($repoPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputPath must be outside the Git repository so installers and layouts cannot be committed accidentally."
}

$detectedWindowsVersion = [Environment]::OSVersion.Version
$nativeArchitecture = $env:PROCESSOR_ARCHITEW6432
if ([string]::IsNullOrWhiteSpace($nativeArchitecture)) {
    $nativeArchitecture = $env:PROCESSOR_ARCHITECTURE
}
if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT -or
    -not [Environment]::Is64BitOperatingSystem -or
    $nativeArchitecture -ne "AMD64" -or
    $detectedWindowsVersion.Major -ne 10 -or
    $detectedWindowsVersion.Build -lt 22000) {
    throw "The offline kit builder requires Windows 11 x64. Detected build: $($detectedWindowsVersion.Build), architecture: $nativeArchitecture"
}

foreach ($required in @(
    "setup.ps1",
    "sync.ps1",
    "Test-OfflineKit.ps1",
    "install.bat",
    "install-offline.ps1",
    "extensions.txt",
    "user",
    "workspace"
)) {
    if (-not (Test-Path -LiteralPath (Join-Path $repoRoot $required))) {
        throw "Required repository item is missing: $required"
    }
}

$curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
if (-not $curl) {
    throw "curl.exe is required on the computer that prepares the offline kit."
}

$buildMarkerPath = Join-Path $outputFull ".mospolytech-offlinekit-incomplete"
$isResumingBuild = $false

if (Test-Path -LiteralPath $outputFull) {
    $existing = @(Get-ChildItem -LiteralPath $outputFull -Force)

    if (Test-Path -LiteralPath $buildMarkerPath -PathType Leaf) {
        $isResumingBuild = $true
        Write-Host "Resuming interrupted OfflineKit build: $outputFull" -ForegroundColor Yellow
    }
    elseif ($existing.Count -gt 0) {
        throw "Output folder is not empty and is not a resumable build. Choose a new folder: $outputFull"
    }

    $script:ownsOutputDirectory = $true
}
else {
    New-Item -ItemType Directory -Path $outputFull -Force | Out-Null
    $script:ownsOutputDirectory = $true
}

Set-Content -LiteralPath $buildMarkerPath -Value "Incomplete OfflineKit build. Keep this folder to resume." -Encoding ASCII

$payloadRoot = Join-Path $outputFull "payload"
$vsCodeDir = Join-Path $payloadRoot "vscode"
$gitDir = Join-Path $payloadRoot "git"
$clangdDir = Join-Path $payloadRoot "clangd"
$extensionsDir = Join-Path $payloadRoot "extensions"
$buildToolsDir = Join-Path $payloadRoot "buildtools"
$layoutDir = Join-Path $buildToolsDir "layout"

foreach ($directory in @($vsCodeDir, $gitDir, $clangdDir, $extensionsDir, $layoutDir)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

$driveRoot = [System.IO.Path]::GetPathRoot($outputFull)
$driveInfo = [System.IO.DriveInfo]::new($driveRoot)
$freeSpaceGB = [math]::Round($driveInfo.AvailableFreeSpace / 1GB, 1)
if ($freeSpaceGB -lt 20) {
    throw "At least 20 GB of free space is recommended for the offline kit build. $driveRoot has $freeSpaceGB GB available. Choose a drive with more space."
}
Write-Host "Available disk space: $freeSpaceGB GB" -ForegroundColor Green

if ($layoutDir.Length -ge 80) {
    throw "Visual Studio layout path must be shorter than 80 characters. Choose a shorter OutputPath: $layoutDir"
}

function Invoke-Download {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $partialDestination = "$Destination.partial"

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        if ((Get-Item -LiteralPath $Destination).Length -gt 0) {
            if (Test-Path -LiteralPath $partialDestination) {
                Remove-Item -LiteralPath $partialDestination -Force
            }
            Write-Host "Reusing previously downloaded file: $(Split-Path -Leaf $Destination)" -ForegroundColor Green
            return
        }
        Remove-Item -LiteralPath $Destination -Force
    }

    $maximumAttempts = 8
    $lastExitCode = -1

    for ($attempt = 1; $attempt -le $maximumAttempts; $attempt++) {
        $partialLength = 0

        if (Test-Path -LiteralPath $partialDestination -PathType Leaf) {
            $partialLength = (Get-Item -LiteralPath $partialDestination).Length
        }

        $curlArguments = @(
            "-fL",
            "--connect-timeout", "45",
            "--max-time", "7200",
            "--speed-limit", "1024",
            "--speed-time", "180",
            "--output", $partialDestination
        )

        if ($partialLength -gt 0) {
            $curlArguments += @("--continue-at", "-")
        }

        $progress = if ($partialLength -gt 0) {
            "Resuming at $([math]::Round($partialLength / 1MB, 1)) MB"
        }
        else {
            "Starting download"
        }

        Write-Host "$progress (attempt $attempt/$maximumAttempts): $(Split-Path -Leaf $Destination)" -ForegroundColor Cyan

        & $curl.Source @curlArguments $Uri
        $lastExitCode = $LASTEXITCODE

        if (
            $lastExitCode -eq 0 -and
            (Test-Path -LiteralPath $partialDestination -PathType Leaf) -and
            (Get-Item -LiteralPath $partialDestination).Length -gt 0
        ) {
            Move-Item -LiteralPath $partialDestination -Destination $Destination -Force
            Write-Host "Download completed: $(Split-Path -Leaf $Destination)" -ForegroundColor Green
            return
        }

        if ($lastExitCode -eq 33) {
            Write-Warning "The server rejected HTTP range resumption. Restarting this download from zero."
            if (Test-Path -LiteralPath $partialDestination) {
                Remove-Item -LiteralPath $partialDestination -Force
            }
        }
        else {
            $currentLength = 0
            if (Test-Path -LiteralPath $partialDestination -PathType Leaf) {
                $currentLength = (Get-Item -LiteralPath $partialDestination).Length
            }

            Write-Warning "Download interrupted (curl exit code $lastExitCode). Received $([math]::Round($currentLength / 1MB, 1)) MB."
        }

        if ($attempt -lt $maximumAttempts) {
            $delay = [Math]::Min(45, 5 * $attempt)
            Write-Host "Retrying in $delay seconds..." -ForegroundColor Yellow
            Start-Sleep -Seconds $delay
        }
    }

    throw "Download failed after $maximumAttempts attempts. Last curl exit code: $lastExitCode. Partial data is retained at $partialDestination"
}

function Assert-ValidSignature {
    param([Parameter(Mandatory = $true)][string]$Path)

    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "The downloaded installer does not have a valid Authenticode signature: $Path ($($signature.Status))"
    }
    Write-Host "Verified Authenticode signature: $(Split-Path -Leaf $Path)" -ForegroundColor Green
}

function Get-CodeCli {
    $command = Get-Command "code.cmd" -ErrorAction SilentlyContinue
    if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        return $command.Source
    }

    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
        (Join-Path $env:ProgramFiles "Microsoft VS Code\bin\code.cmd"),
        (Join-Path ([Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) "Microsoft VS Code\bin\code.cmd")
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return $candidate
        }
    }
    throw "VS Code CLI was not found. Run the existing setup once and install all extensions listed in extensions.txt before preparing the offline kit."
}

function Get-ExtensionPackageInfo {
    param([Parameter(Mandatory = $true)][string]$VsixPath)

    $zipPath = $VsixPath
    $bytes = [System.IO.File]::ReadAllBytes($VsixPath)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0x1F -and $bytes[1] -eq 0x8B) {
        $expandedPath = "$VsixPath.zip"
        $inputStream = [System.IO.File]::OpenRead($VsixPath)
        $outputStream = [System.IO.File]::Create($expandedPath)
        try {
            $gzip = New-Object System.IO.Compression.GZipStream(
                $inputStream,
                [System.IO.Compression.CompressionMode]::Decompress
            )
            try { $gzip.CopyTo($outputStream) }
            finally { $gzip.Dispose() }
        }
        finally {
            $outputStream.Dispose()
            $inputStream.Dispose()
        }
        $zipPath = $expandedPath
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $entry = $archive.GetEntry("extension/package.json")
        if (-not $entry) {
            throw "VSIX does not contain extension/package.json: $VsixPath"
        }
        $reader = New-Object System.IO.StreamReader($entry.Open())
        try { $package = $reader.ReadToEnd() | ConvertFrom-Json }
        finally { $reader.Dispose() }

        if ([string]::IsNullOrWhiteSpace($package.publisher) -or
            [string]::IsNullOrWhiteSpace($package.name) -or
            [string]::IsNullOrWhiteSpace($package.version)) {
            throw "VSIX package.json is missing publisher, name, or version: $VsixPath"
        }

        return [pscustomobject]@{
            Id = "$($package.publisher).$($package.name)"
            Version = [string]$package.version
        }
    }
    finally {
        $archive.Dispose()
        if ($zipPath -ne $VsixPath -and (Test-Path -LiteralPath $zipPath)) {
            $normalizedPath = "$VsixPath.normalized"
            Move-Item -LiteralPath $zipPath -Destination $normalizedPath -Force
            Move-Item -LiteralPath $normalizedPath -Destination $VsixPath -Force
        }
    }
}

Write-Host "=== Preparing MosPolytech offline installation kit ===" -ForegroundColor Cyan
Write-Host "Output: $outputFull"
Write-Host "The Build Tools cache can be several gigabytes; keep the output on a drive with ample free space."

# Copy configuration files. On resume, replace configuration but preserve payload downloads.
foreach ($item in @("setup.ps1", "sync.ps1", "Test-OfflineKit.ps1", "install.bat", "install-offline.ps1", "extensions.txt", "README.md", "user", "workspace")) {
    $sourceItem = Join-Path $repoRoot $item
    $destinationItem = Join-Path $outputFull $item

    if (Test-Path -LiteralPath $sourceItem -PathType Container) {
        if (Test-Path -LiteralPath $destinationItem) {
            Remove-Item -LiteralPath $destinationItem -Recurse -Force
        }

        New-Item -ItemType Directory -Path $destinationItem -Force | Out-Null

        foreach ($child in Get-ChildItem -LiteralPath $sourceItem -Force) {
            Copy-Item -LiteralPath $child.FullName -Destination $destinationItem -Recurse -Force
        }
    }
    else {
        Copy-Item -LiteralPath $sourceItem -Destination $destinationItem -Force
    }
}

Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $outputFull "Prepare-OfflineKit.ps1") -Force

# VS Code User Installer (x64) from the official stable channel.
$vsCodeInstaller = Join-Path $vsCodeDir "VSCodeUserSetup-x64.exe"
Invoke-Download -Uri "https://update.code.visualstudio.com/latest/win32-x64-user/stable" -Destination $vsCodeInstaller
Assert-ValidSignature -Path $vsCodeInstaller

# Latest official Git for Windows x64 release.
Write-Host "Resolving the latest Git for Windows release..." -ForegroundColor Cyan
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/git-for-windows/git/releases/latest" -Headers @{ "User-Agent" = "MosPolytech-OfflineKit" }
$gitAsset = $release.assets |
    Where-Object { $_.name -match '^Git-.*-64-bit\.exe$' } |
    Select-Object -First 1
if (-not $gitAsset) {
    throw "Could not locate the Git for Windows x64 installer in the latest release."
}
$gitInstaller = Join-Path $gitDir $gitAsset.name
Invoke-Download -Uri $gitAsset.browser_download_url -Destination $gitInstaller
Assert-ValidSignature -Path $gitInstaller

# Pinned official clangd archive.
$clangdVersion = "23.1.0"
$clangdUrl = "https://github.com/clangd/clangd/releases/download/$clangdVersion/clangd-windows-$clangdVersion.zip"
$clangdExpectedSha256 = "23412a240756a162e7b98a282f36aa2a23a88db5ce16a0cbc4fef7253768c810"
$clangdArchive = Join-Path $clangdDir "clangd-windows-$clangdVersion.zip"
Invoke-Download -Uri $clangdUrl -Destination $clangdArchive
$clangdActualSha256 = (Get-FileHash -LiteralPath $clangdArchive -Algorithm SHA256).Hash
if (-not [string]::Equals($clangdActualSha256, $clangdExpectedSha256, [StringComparison]::OrdinalIgnoreCase)) {
    throw "clangd SHA-256 mismatch. Expected $clangdExpectedSha256, received $clangdActualSha256."
}
Write-Host "Verified clangd $clangdVersion SHA-256." -ForegroundColor Green

# Package the exact versions of all extensions installed on this computer.
$codeCli = Get-CodeCli
$installedLines = @(& $codeCli --list-extensions --show-versions 2>$null)
if ($LASTEXITCODE -ne 0) {
    throw "Could not query installed VS Code extensions."
}
$installed = @{}
foreach ($line in $installedLines) {
    $parts = $line.Trim() -split "@", 2
    if ($parts.Count -eq 2) {
        $installed[$parts[0].ToLowerInvariant()] = $parts[1]
    }
}

$extensionIds = @(Get-Content -LiteralPath (Join-Path $repoRoot "extensions.txt") |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith("#") })

$extensionManifest = [System.Collections.Generic.List[object]]::new()
foreach ($extensionId in $extensionIds) {
    $key = $extensionId.ToLowerInvariant()
    $version = $installed[$key]
    if ([string]::IsNullOrWhiteSpace($version)) {
        throw "Required extension is not installed on the kit-building computer: $extensionId. Install it first, then rerun this script."
    }

    $pinnedVersions = @{
        "llvm-vs-code-extensions.vscode-clangd" = "0.6.0"
        "ms-vscode.cpptools" = "1.35.6"
    }
    if ($pinnedVersions.ContainsKey($key) -and $version -ne $pinnedVersions[$key]) {
        throw "The extension $extensionId must be installed at pinned version $($pinnedVersions[$key]) before building the offline kit. Found: $version"
    }

    $separator = $extensionId.IndexOf(".")
    if ($separator -le 0 -or $separator -eq ($extensionId.Length - 1)) {
        throw "Invalid extension ID in extensions.txt: $extensionId"
    }
    $publisher = $extensionId.Substring(0, $separator)
    $name = $extensionId.Substring($separator + 1)

    $vsixName = "$extensionId-$version.vsix"
    $vsixPath = Join-Path $extensionsDir $vsixName
    $vsixUrl = "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/$publisher/vsextensions/$name/$version/vspackage"
    Invoke-Download -Uri $vsixUrl -Destination $vsixPath

    $packageInfo = Get-ExtensionPackageInfo -VsixPath $vsixPath
    if ($packageInfo.Id -ine $extensionId -or $packageInfo.Version -ne $version) {
        throw "Downloaded VSIX identity mismatch. Expected $extensionId@$version; received $($packageInfo.Id)@$($packageInfo.Version)."
    }

    $hash = (Get-FileHash -LiteralPath $vsixPath -Algorithm SHA256).Hash
    $extensionManifest.Add([pscustomobject]@{
        id = $extensionId
        version = $version
        file = "payload/extensions/$vsixName"
        sha256 = $hash
    })
    Write-Host "Packaged extension: $extensionId@$version" -ForegroundColor Green
}

# Create a minimal Visual Studio Build Tools layout containing only the components needed here.
$vsBootstrapper = Join-Path $buildToolsDir "vs_BuildTools.exe"
Invoke-Download -Uri "https://aka.ms/vs/stable/vs_buildtools.exe" -Destination $vsBootstrapper
Assert-ValidSignature -Path $vsBootstrapper

$layoutArguments = @(
    "--layout", $layoutDir,
    "--add", "Microsoft.VisualStudio.Workload.VCTools",
    "--add", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
    "--add", "Microsoft.VisualStudio.Component.VC.CMake.Project",
    "--add", "Microsoft.VisualStudio.Component.Windows11SDK.26100",
    "--lang", "en-US",
    "--wait",
    "--quiet"
)

Write-Host ""
Write-Host "Creating the offline Visual Studio Build Tools layout. This is the largest download." -ForegroundColor Cyan
& $vsBootstrapper @layoutArguments
$layoutExitCode = $LASTEXITCODE
if ($layoutExitCode -ne 0) {
    throw "Visual Studio Build Tools layout creation failed with exit code $layoutExitCode."
}

$layoutBootstrapper = Join-Path $layoutDir "vs_BuildTools.exe"
if (-not (Test-Path -LiteralPath $layoutBootstrapper -PathType Leaf)) {
    Copy-Item -LiteralPath $vsBootstrapper -Destination $layoutBootstrapper -Force
}
if (-not (Test-Path -LiteralPath $layoutBootstrapper -PathType Leaf)) {
    throw "The Visual Studio layout does not contain vs_BuildTools.exe."
}

$requiredLayoutFiles = @("Catalog.json", "ChannelManifest.json", "response.json")
foreach ($requiredLayoutFile in $requiredLayoutFiles) {
    $requiredLayoutPath = Join-Path $layoutDir $requiredLayoutFile
    if (-not (Test-Path -LiteralPath $requiredLayoutPath -PathType Leaf)) {
        throw "Incomplete Visual Studio layout: missing $requiredLayoutFile"
    }
}
$layoutPackagesDir = $layoutDir
if (-not (Test-Path -LiteralPath $layoutPackagesDir -PathType Container)) {
    throw "Visual Studio layout has no packages directory."
}
$layoutPackageFiles = @(Get-ChildItem -LiteralPath $layoutPackagesDir -File -Recurse -Force)
if ($layoutPackageFiles.Count -lt 10) {
    throw "Visual Studio layout contains too few package files: $($layoutPackageFiles.Count)."
}
$layoutPackageBytes = [long](($layoutPackageFiles | Measure-Object -Property Length -Sum).Sum)
if ($layoutPackageBytes -lt 256MB) {
    throw "Visual Studio layout packages are unexpectedly small: $([math]::Round($layoutPackageBytes / 1MB)) MB."
}
Write-Host ("Verified Build Tools payload: {0} files, {1:N2} GB." -f $layoutPackageFiles.Count, ($layoutPackageBytes / 1GB)) -ForegroundColor Green

# Record hashes for every payload file so the target computer can verify USB transfer integrity.
$payloadFiles = @(Get-ChildItem -LiteralPath $payloadRoot -File -Recurse)
$fileManifest = foreach ($file in $payloadFiles) {
    $relative = $file.FullName.Substring($outputFull.Length).TrimStart('\').Replace('\', '/')
    [pscustomobject]@{
        path = $relative
        size = [long]$file.Length
        sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }
}

$manifest = [ordered]@{
    schemaVersion = 1
    createdUtc = [DateTime]::UtcNow.ToString("o")
    architecture = "x64"
    clangd = [ordered]@{
        version = $clangdVersion
        sha256 = $clangdActualSha256
        file = "payload/clangd/clangd-windows-$clangdVersion.zip"
    }
    visualStudioBuildTools = [ordered]@{
        workload = "Microsoft.VisualStudio.Workload.VCTools"
        components = @(
            "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "Microsoft.VisualStudio.Component.VC.CMake.Project",
            "Microsoft.VisualStudio.Component.Windows11SDK.26100"
        )
        layout = "payload/buildtools/layout"
    }
    gitInstaller = [ordered]@{
        file = "payload/git/$($gitAsset.name)"
        version = [string]$release.tag_name
    }
    vscodeInstaller = [ordered]@{
        file = "payload/vscode/VSCodeUserSetup-x64.exe"
        channel = "stable"
    }
    extensions = @($extensionManifest)
    files = @($fileManifest)
}

$manifestPath = Join-Path $outputFull "offline-manifest.json"
$manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

Write-Host ""
Write-Host "OFFLINE KIT PREPARED SUCCESSFULLY" -ForegroundColor Green
Write-Host "Location: $outputFull"
Write-Host "Extensions: $($extensionManifest.Count)"
Write-Host "Payload files: $($fileManifest.Count)"
Write-Host "Manifest: $manifestPath"

Write-Host ""
Write-Host "Running the consolidated OfflineKit validation..." -ForegroundColor Cyan
$testScript = Join-Path $outputFull "Test-OfflineKit.ps1"
try {
    & $testScript -KitPath $outputFull
}
catch {
    throw "The consolidated OfflineKit validation failed: $($_.Exception.Message)"
}

Write-Host "Copy the entire folder to an external drive. Run install.bat on the clean Windows computer."
if (Test-Path -LiteralPath $buildMarkerPath) { Remove-Item -LiteralPath $buildMarkerPath -Force }
$script:kitBuildSucceeded = $true
}
catch {
    if ($script:ownsOutputDirectory -and -not $script:kitBuildSucceeded -and $outputFull -and (Test-Path -LiteralPath $outputFull)) {
        if ($buildMarkerPath -and -not (Test-Path -LiteralPath $buildMarkerPath)) { Set-Content -LiteralPath $buildMarkerPath -Value "Incomplete OfflineKit build." -Encoding ASCII }
        Write-Warning "Incomplete OfflineKit retained for resuming: $outputFull"
        Write-Host "Partial downloads and completed payloads were preserved." -ForegroundColor Yellow
    }
    throw
}
