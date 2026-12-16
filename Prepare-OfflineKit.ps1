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
if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT -or
    -not [Environment]::Is64BitOperatingSystem -or
    $detectedWindowsVersion.Major -lt 10 -or
    ($detectedWindowsVersion.Major -eq 10 -and $detectedWindowsVersion.Build -lt 22000)) {
    throw "The offline kit builder requires Windows 11 x64 or newer."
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

if (Test-Path -LiteralPath $outputFull) {
    $existing = @(Get-ChildItem -LiteralPath $outputFull -Force)
    if ($existing.Count -gt 0) {
        throw "Output folder is not empty. Choose a new folder or move the existing kit first: $outputFull"
    }
    $script:ownsOutputDirectory = $true
}
else {
    New-Item -ItemType Directory -Path $outputFull -Force | Out-Null
    $script:ownsOutputDirectory = $true
}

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
$driveInfo = New-Object System.IO.DriveInfo($driveRoot)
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

    Write-Host "Downloading $([System.IO.Path]::GetFileName($Destination))..." -ForegroundColor Cyan
    & $curl.Source -fL --retry 3 --connect-timeout 30 --max-time 7200 -o $Destination $Uri
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $Destination -PathType Leaf)) {
        throw "Download failed: $Uri"
    }
    if ((Get-Item -LiteralPath $Destination).Length -le 0) {
        throw "Downloaded file is empty: $Destination"
    }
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

# Copy the configuration repository into the kit. Do not copy .git or project source code.
foreach ($item in @("setup.ps1", "sync.ps1", "Test-OfflineKit.ps1", "install.bat", "install-offline.ps1", "extensions.txt", "README.md", "user", "workspace")) {
    Copy-Item -LiteralPath (Join-Path $repoRoot $item) -Destination $outputFull -Recurse -Force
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

Write-Host "Verifying the Visual Studio Build Tools layout..." -ForegroundColor Cyan
& $layoutBootstrapper --layout $layoutDir --verify --quiet
$verifyExitCode = $LASTEXITCODE
if ($verifyExitCode -ne 0) {
    throw "Visual Studio Build Tools layout verification failed with exit code $verifyExitCode."
}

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
& $testScript -KitPath $outputFull
if ($LASTEXITCODE -ne 0) {
    throw "The consolidated OfflineKit validation failed."
}

Write-Host "Copy the entire folder to an external drive. Run install.bat on the clean Windows computer."
$script:kitBuildSucceeded = $true
}
catch {
    if ($script:ownsOutputDirectory -and -not $script:kitBuildSucceeded -and $outputFull -and (Test-Path -LiteralPath $outputFull)) {
        Remove-Item -LiteralPath $outputFull -Recurse -Force -ErrorAction SilentlyContinue
        Write-Warning "Removed incomplete temporary OfflineKit output after failure: $outputFull"
    }
    throw
}
