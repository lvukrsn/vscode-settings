#requires -Version 5.1
[CmdletBinding()]
param([string]$WorkspacePath)

$ErrorActionPreference = "Stop"
$kitRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$manifestPath = Join-Path $kitRoot "offline-manifest.json"
$payloadRoot = Join-Path $kitRoot "payload"

function Get-OfflineFile {
    param([Parameter(Mandatory = $true)][string]$RelativePath)

    $relative = $RelativePath.Replace('/', '\')
    $full = [System.IO.Path]::GetFullPath((Join-Path $kitRoot $relative))
    $rootPrefix = $kitRoot.TrimEnd('\') + '\'
    if (-not $full.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Manifest contains a path outside the offline kit: $RelativePath"
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Offline kit file is missing: $RelativePath"
    }
    return $full
}

function Find-VSCodeCli {
    $command = Get-Command "code.cmd" -ErrorAction SilentlyContinue
    if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        return (Resolve-Path -LiteralPath $command.Source).Path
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
    return $null
}

function Find-GitBash {
    $programFiles = [Environment]::GetFolderPath("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFilesX86")
    }

    $candidates = @(
        (Join-Path $programFiles "Git\bin\bash.exe"),
        (Join-Path $programFiles "Git\usr\bin\bash.exe"),
        (Join-Path $programFilesX86 "Git\bin\bash.exe"),
        (Join-Path $programFilesX86 "Git\usr\bin\bash.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Git\bin\bash.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Git\usr\bin\bash.exe")
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    # Also support non-default Git for Windows installation directories.
    $gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue
    if ($gitCommand -and $gitCommand.Source) {
        $gitDirectory = Split-Path -Parent $gitCommand.Source
        $gitRoot = $gitDirectory
        if ((Split-Path -Leaf $gitDirectory) -in @("cmd", "bin")) {
            $gitRoot = Split-Path -Parent $gitDirectory
        }
        foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
            $candidate = Join-Path $gitRoot $relativePath
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return (Resolve-Path -LiteralPath $candidate).Path
            }
        }
    }

    return $null
}
function Get-CompleteBuildToolsPath {
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFilesX86")
    }
    $programFiles = [Environment]::GetFolderPath("ProgramFiles")

    $vswhereCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
        (Join-Path $programFiles "Microsoft Visual Studio\Installer\vswhere.exe")
    ) | Select-Object -Unique

    $vswhere = $vswhereCandidates |
        Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
        Select-Object -First 1
    if (-not $vswhere) {
        return $null
    }

    $vswhereOutput = @(& $vswhere -all -products "*" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json 2>$null)
    $vswhereExitCode = $LASTEXITCODE
    if ($vswhereExitCode -ne 0 -or $vswhereOutput.Count -eq 0) {
        return $null
    }

    try {
        $instances = @(($vswhereOutput -join [Environment]::NewLine) | ConvertFrom-Json)
        $instances = @($instances | Sort-Object {
            try { [version]$_.installationVersion } catch { [version]"0.0" }
        } -Descending)
    }
    catch {
        return $null
    }

    foreach ($instance in $instances) {
        try {
            $instanceVersion = [version]$instance.installationVersion
        }
        catch {
            continue
        }
        if ($instanceVersion.Major -lt 17) {
            continue
        }

        $root = [string]$instance.installationPath
        if ([string]::IsNullOrWhiteSpace($root) -or
            -not (Test-Path -LiteralPath $root -PathType Container)) {
            continue
        }

        $vsDevCmd = Join-Path $root "Common7\Tools\VsDevCmd.bat"
        $cmake = Join-Path $root "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
        $ninja = Join-Path $root "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
        $msvcRoot = Join-Path $root "VC\Tools\MSVC"

        if (-not (Test-Path -LiteralPath $vsDevCmd -PathType Leaf) -or
            -not (Test-Path -LiteralPath $cmake -PathType Leaf) -or
            -not (Test-Path -LiteralPath $ninja -PathType Leaf) -or
            -not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
            continue
        }

        $toolset = Get-ChildItem -LiteralPath $msvcRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -match '^\d+(\.\d+)+$' -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
            } |
            Sort-Object { [version]$_.Name } -Descending |
            Select-Object -First 1

        if (-not $toolset) {
            continue
        }

        $sdkRoot = Join-Path $programFilesX86 "Windows Kits\10"
        $sdkIncludeRoot = Join-Path $sdkRoot "Include"
        if (-not (Test-Path -LiteralPath $sdkIncludeRoot -PathType Container)) {
            continue
        }

        $sdkCandidates = Get-ChildItem -LiteralPath $sdkIncludeRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -match '^\d+\.\d+\.\d+\.\d+$' -and
                ([version]$_.Name -ge [version]"10.0.19041.0")
            } |
            Sort-Object { [version]$_.Name } -Descending

        foreach ($sdk in $sdkCandidates) {
            $sdkLib = Join-Path $sdkRoot "Lib\$($sdk.Name)"
            $requiredSdkPaths = @(
                (Join-Path $sdk.FullName "ucrt"),
                (Join-Path $sdk.FullName "shared"),
                (Join-Path $sdk.FullName "um"),
                (Join-Path $sdkLib "ucrt\x64"),
                (Join-Path $sdkLib "um\x64")
            )

            $sdkIsComplete = $true
            foreach ($requiredPath in $requiredSdkPaths) {
                if (-not (Test-Path -LiteralPath $requiredPath -PathType Container)) {
                    $sdkIsComplete = $false
                    break
                }
            }

            if ($sdkIsComplete) {
                return $root
            }
        }
    }

    return $null
}

function Assert-ValidSignature {
    param([Parameter(Mandatory = $true)][string]$Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "Installer signature validation failed: $Path ($($signature.Status))"
    }
}

try {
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
        throw "The offline kit requires Windows 11 x64. Detected build: $($detectedWindowsVersion.Build), architecture: $nativeArchitecture"
    }

    Write-Host "=== MosPolytech offline installation ===" -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "offline-manifest.json is missing. Run Prepare-OfflineKit.ps1 on an internet-connected computer first."
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or $manifest.architecture -ne "x64") {
        throw "Unsupported offline kit manifest or architecture."
    }
    if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
        if (-not (Test-Path -LiteralPath $WorkspacePath -PathType Container)) {
            throw "WorkspacePath must point to an existing folder containing the user's labs: $WorkspacePath"
        }
        $WorkspacePath = (Resolve-Path -LiteralPath $WorkspacePath).Path
    }

    Write-Host "Verifying offline kit integrity..." -ForegroundColor Cyan
    foreach ($entry in $manifest.files) {
        $path = Get-OfflineFile -RelativePath $entry.path
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if (-not [string]::Equals($actual, [string]$entry.sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "SHA-256 mismatch: $($entry.path)"
        }
    }
    Write-Host "Offline kit integrity verified." -ForegroundColor Green

    $vsCodeInstaller = Get-OfflineFile -RelativePath $manifest.vscodeInstaller.file
    $gitInstaller = Get-OfflineFile -RelativePath $manifest.gitInstaller.file
    $clangdArchive = Get-OfflineFile -RelativePath $manifest.clangd.file
    $layoutRelative = $manifest.visualStudioBuildTools.layout
    $layoutSource = Get-OfflineFile -RelativePath "$layoutRelative/vs_BuildTools.exe"
    Assert-ValidSignature -Path $vsCodeInstaller
    Assert-ValidSignature -Path $gitInstaller
    Assert-ValidSignature -Path $layoutSource
    $layoutRoot = Join-Path $kitRoot ($layoutRelative.Replace("/", "\"))
    foreach ($requiredLayoutFile in @("Catalog.json", "ChannelManifest.json", "response.json")) {
        if (-not (Test-Path -LiteralPath (Join-Path $layoutRoot $requiredLayoutFile) -PathType Leaf)) {
            throw "Offline Build Tools layout is incomplete: $requiredLayoutFile is missing."
        }
    }
    $packagesRoot = Join-Path $layoutRoot "packages"
    if (-not (Test-Path -LiteralPath $packagesRoot -PathType Container)) {
        throw "Offline Build Tools packages directory is missing."
    }
    $packageFiles = @(Get-ChildItem -LiteralPath $packagesRoot -File -Recurse -Force)
    if ($packageFiles.Count -lt 10) { throw "Offline Build Tools layout contains too few packages." }
    $packageBytes = [long](($packageFiles | Measure-Object -Property Length -Sum).Sum)
    if ($packageBytes -lt 256MB) { throw "Offline Build Tools package payload is incomplete." }


    # Install Git for Windows from the local installer if Git Bash is absent.
    if (-not (Find-GitBash)) {
        Write-Host "Installing Git for Windows..." -ForegroundColor Cyan
        $gitOptionsPath = Join-Path $env:TEMP ("mospolytech-git-options-" + [guid]::NewGuid().ToString("N") + ".inf")
        $gitOptions = @"
[Setup]
Lang=default
Dir=C:\Program Files\Git
Group=Git
NoIcons=0
SetupType=default
Components=gitlfs,assoc,assoc_sh
Tasks=
EditorOption=VIM
CustomEditorPath=
DefaultBranchOption=main
PathOption=Cmd
SSHOption=OpenSSH
TortoiseOption=false
CURLOption=WinSSL
CRLFOption=CRLFCommitAsIs
BashTerminalOption=MinTTY
GitPullBehaviorOption=Merge
UseCredentialManager=Enabled
PerformanceTweaksFSCache=Enabled
EnableSymlinks=Disabled
EnablePseudoConsoleSupport=Disabled
EnableFSMonitor=Disabled
"@
        try {
            Set-Content -LiteralPath $gitOptionsPath -Value $gitOptions -Encoding ASCII
            $loadInfArgument = '/LOADINF="' + $gitOptionsPath + '"'
            $gitArguments = @(
                "/VERYSILENT", "/NORESTART", "/NOCANCEL", "/SP-",
                $loadInfArgument
            )
            $process = Start-Process -FilePath $gitInstaller -ArgumentList $gitArguments -Wait -PassThru
            if ($process.ExitCode -ne 0) {
                throw "Git for Windows installer failed with exit code $($process.ExitCode)."
            }
        }
        finally {
            if (Test-Path -LiteralPath $gitOptionsPath) {
                Remove-Item -LiteralPath $gitOptionsPath -Force
            }
        }
    }
    if (-not (Find-GitBash)) {
        throw "Git installed but Git Bash could not be located."
    }

    # Install VS Code for the current Windows user from the local installer.
    if (-not (Find-VSCodeCli)) {
        Write-Host "Installing Visual Studio Code..." -ForegroundColor Cyan
        $vsCodeArguments = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/MERGETASKS=!runcode")
        $process = Start-Process -FilePath $vsCodeInstaller -ArgumentList $vsCodeArguments -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "VS Code installer failed with exit code $($process.ExitCode)."
        }
    }
    if (-not (Find-VSCodeCli)) {
        throw "VS Code installation completed but code.cmd could not be located."
    }

    # Build Tools layout is copied to a stable local path. Visual Studio records the
    # source-layout path for future maintenance, so do not install directly from USB.
    $completeBuildToolsPath = Get-CompleteBuildToolsPath
    if (-not $completeBuildToolsPath) {
        # Keep the layout at a stable per-user path. Visual Studio records this
        # location and expects it to remain available for future component changes.
        $localLayout = Join-Path $env:LOCALAPPDATA "MosPolytech\BuildToolsLayout"
        $localLayoutExe = Join-Path $localLayout "vs_BuildTools.exe"

        if (-not (Test-Path -LiteralPath $localLayoutExe -PathType Leaf)) {
            $sourceLayoutRoot = Join-Path $kitRoot ($layoutRelative.Replace('/', '\'))
            $localLayoutParent = Split-Path -Parent $localLayout
            New-Item -ItemType Directory -Path $localLayoutParent -Force | Out-Null

            if (Test-Path -LiteralPath $localLayout) {
                $backup = "$localLayout.incomplete-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
                Move-Item -LiteralPath $localLayout -Destination $backup
            }

            New-Item -ItemType Directory -Path $localLayout -Force | Out-Null
            Write-Host "Copying the Visual Studio offline layout to $localLayout..." -ForegroundColor Cyan
            & robocopy.exe $sourceLayoutRoot $localLayout /E /COPY:DAT /DCOPY:DAT /R:2 /W:2
            $copyExitCode = $LASTEXITCODE
            if ($copyExitCode -ge 8) {
                throw "Failed to copy the Visual Studio layout (robocopy exit code $copyExitCode)."
            }
        }

        if (-not (Test-Path -LiteralPath $localLayoutExe -PathType Leaf)) {
            throw "Local Build Tools layout is incomplete: $localLayoutExe"
        }

        $buildToolsInstallPath = Join-Path ([Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) "Microsoft Visual Studio\18\BuildTools"
        Write-Host "Installing Visual Studio Build Tools from the local layout..." -ForegroundColor Cyan
        $buildToolsArguments = @(
            "--passive", "--wait", "--norestart", "--noWeb",
            "--installPath", $buildToolsInstallPath,
            "--add", "Microsoft.VisualStudio.Workload.VCTools",
            "--add", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "--add", "Microsoft.VisualStudio.Component.VC.CMake.Project",
            "--add", "Microsoft.VisualStudio.Component.Windows11SDK.26100",
            "--addProductLang", "en-US"
        )
        & $localLayoutExe @buildToolsArguments
        $buildToolsExitCode = $LASTEXITCODE
        if ($buildToolsExitCode -notin @(0, 3010, 1641)) {
            throw "Visual Studio Build Tools installation failed with exit code $buildToolsExitCode."
        }
        if ($buildToolsExitCode -in @(3010, 1641)) {
            Write-Warning "Build Tools installed successfully but requires a Windows restart. Restart Windows, then run install.bat again to finish VS Code configuration."
            exit 3010
        }

        $completeBuildToolsPath = Get-CompleteBuildToolsPath
        if (-not $completeBuildToolsPath) {
            throw "Build Tools installation did not produce a complete MSVC, Windows SDK, CMake, and Ninja toolchain. Check Visual Studio Installer logs."
        }
    }

    # Run the existing configuration engine in offline mode. It installs local clangd
    # and local VSIX packages and applies the same user/workspace settings as the laptop.
    $setupScript = Join-Path $kitRoot "setup.ps1"
    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
        throw "setup.ps1 is missing from the offline kit."
    }

    $windowsPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $setupArguments = @(
        "-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", $setupScript,
        "-OfflineRoot", $kitRoot
    )
    if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
        $setupArguments += @("-WorkspacePath", $WorkspacePath)
    }

    Write-Host "Applying the shared VS Code configuration from local files..." -ForegroundColor Cyan
    & $windowsPowerShell @setupArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Offline configuration failed with exit code $LASTEXITCODE."
    }

    Write-Host ""
    Write-Host "OFFLINE INSTALLATION COMPLETED SUCCESSFULLY." -ForegroundColor Green
    Write-Host "VS Code, Git Bash, Build Tools, clangd, extensions, and settings are installed."
    Write-Host "No internet connection was used during this installation."
    Write-Host "Open VS Code and run Developer: Reload Window."
}
catch {
    Write-Host ""
    Write-Error $_
    Write-Host "The installation did not finish. Fix the reported issue and run install.bat again."
    exit 1
}
 -and
                ([version]$_.Name -ge [version]"10.0.19041.0")
            } |
            Sort-Object { [version]$_.Name } -Descending

        foreach ($sdk in $sdkCandidates) {
            $sdkLib = Join-Path $sdkRoot "Lib\$($sdk.Name)"
            $requiredSdkPaths = @(
                (Join-Path $sdk.FullName "ucrt"),
                (Join-Path $sdk.FullName "shared"),
                (Join-Path $sdk.FullName "um"),
                (Join-Path $sdkLib "ucrt\x64"),
                (Join-Path $sdkLib "um\x64")
            )
            $complete = $true
            foreach ($path in $requiredSdkPaths) {
                if (-not (Test-Path -LiteralPath $path -PathType Container)) {
                    $complete = $false
                    break
                }
            }
            if ($complete) { return $root }
        }
    }

    return $null
}
function Assert-ValidSignature {
    param([Parameter(Mandatory = $true)][string]$Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "Installer signature validation failed: $Path ($($signature.Status))"
    }
}

try {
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
        throw "The offline kit requires Windows 11 x64. Detected build: $($detectedWindowsVersion.Build), architecture: $nativeArchitecture"
    }

    Write-Host "=== MosPolytech offline installation ===" -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "offline-manifest.json is missing. Run Prepare-OfflineKit.ps1 on an internet-connected computer first."
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or $manifest.architecture -ne "x64") {
        throw "Unsupported offline kit manifest or architecture."
    }
    if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
        if (-not (Test-Path -LiteralPath $WorkspacePath -PathType Container)) {
            throw "WorkspacePath must point to an existing folder containing the user's labs: $WorkspacePath"
        }
        $WorkspacePath = (Resolve-Path -LiteralPath $WorkspacePath).Path
    }

    Write-Host "Verifying offline kit integrity..." -ForegroundColor Cyan
    foreach ($entry in $manifest.files) {
        $path = Get-OfflineFile -RelativePath $entry.path
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if (-not [string]::Equals($actual, [string]$entry.sha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "SHA-256 mismatch: $($entry.path)"
        }
    }
    Write-Host "Offline kit integrity verified." -ForegroundColor Green

    $vsCodeInstaller = Get-OfflineFile -RelativePath $manifest.vscodeInstaller.file
    $gitInstaller = Get-OfflineFile -RelativePath $manifest.gitInstaller.file
    $clangdArchive = Get-OfflineFile -RelativePath $manifest.clangd.file
    $layoutRelative = $manifest.visualStudioBuildTools.layout
    $layoutSource = Get-OfflineFile -RelativePath "$layoutRelative/vs_BuildTools.exe"
    Assert-ValidSignature -Path $vsCodeInstaller
    Assert-ValidSignature -Path $gitInstaller
    Assert-ValidSignature -Path $layoutSource
    $layoutRoot = Join-Path $kitRoot ($layoutRelative.Replace("/", "\"))
    foreach ($requiredLayoutFile in @("Catalog.json", "ChannelManifest.json", "response.json")) {
        if (-not (Test-Path -LiteralPath (Join-Path $layoutRoot $requiredLayoutFile) -PathType Leaf)) {
            throw "Offline Build Tools layout is incomplete: $requiredLayoutFile is missing."
        }
    }
    $packagesRoot = Join-Path $layoutRoot "packages"
    if (-not (Test-Path -LiteralPath $packagesRoot -PathType Container)) {
        throw "Offline Build Tools packages directory is missing."
    }
    $packageFiles = @(Get-ChildItem -LiteralPath $packagesRoot -File -Recurse -Force)
    if ($packageFiles.Count -lt 10) { throw "Offline Build Tools layout contains too few packages." }
    $packageBytes = [long](($packageFiles | Measure-Object -Property Length -Sum).Sum)
    if ($packageBytes -lt 256MB) { throw "Offline Build Tools package payload is incomplete." }


    # Install Git for Windows from the local installer if Git Bash is absent.
    if (-not (Find-GitBash)) {
        Write-Host "Installing Git for Windows..." -ForegroundColor Cyan
        $gitOptionsPath = Join-Path $env:TEMP ("mospolytech-git-options-" + [guid]::NewGuid().ToString("N") + ".inf")
        $gitOptions = @"
[Setup]
Lang=default
Dir=C:\Program Files\Git
Group=Git
NoIcons=0
SetupType=default
Components=gitlfs,assoc,assoc_sh
Tasks=
EditorOption=VIM
CustomEditorPath=
DefaultBranchOption=main
PathOption=Cmd
SSHOption=OpenSSH
TortoiseOption=false
CURLOption=WinSSL
CRLFOption=CRLFCommitAsIs
BashTerminalOption=MinTTY
GitPullBehaviorOption=Merge
UseCredentialManager=Enabled
PerformanceTweaksFSCache=Enabled
EnableSymlinks=Disabled
EnablePseudoConsoleSupport=Disabled
EnableFSMonitor=Disabled
"@
        try {
            Set-Content -LiteralPath $gitOptionsPath -Value $gitOptions -Encoding ASCII
            $loadInfArgument = '/LOADINF="' + $gitOptionsPath + '"'
            $gitArguments = @(
                "/VERYSILENT", "/NORESTART", "/NOCANCEL", "/SP-",
                $loadInfArgument
            )
            $process = Start-Process -FilePath $gitInstaller -ArgumentList $gitArguments -Wait -PassThru
            if ($process.ExitCode -ne 0) {
                throw "Git for Windows installer failed with exit code $($process.ExitCode)."
            }
        }
        finally {
            if (Test-Path -LiteralPath $gitOptionsPath) {
                Remove-Item -LiteralPath $gitOptionsPath -Force
            }
        }
    }
    if (-not (Find-GitBash)) {
        throw "Git installed but Git Bash could not be located."
    }

    # Install VS Code for the current Windows user from the local installer.
    if (-not (Find-VSCodeCli)) {
        Write-Host "Installing Visual Studio Code..." -ForegroundColor Cyan
        $vsCodeArguments = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/MERGETASKS=!runcode")
        $process = Start-Process -FilePath $vsCodeInstaller -ArgumentList $vsCodeArguments -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "VS Code installer failed with exit code $($process.ExitCode)."
        }
    }
    if (-not (Find-VSCodeCli)) {
        throw "VS Code installation completed but code.cmd could not be located."
    }

    # Build Tools layout is copied to a stable local path. Visual Studio records the
    # source-layout path for future maintenance, so do not install directly from USB.
    $completeBuildToolsPath = Get-CompleteBuildToolsPath
    if (-not $completeBuildToolsPath) {
        # Keep the layout at a stable per-user path. Visual Studio records this
        # location and expects it to remain available for future component changes.
        $localLayout = Join-Path $env:LOCALAPPDATA "MosPolytech\BuildToolsLayout"
        $localLayoutExe = Join-Path $localLayout "vs_BuildTools.exe"

        if (-not (Test-Path -LiteralPath $localLayoutExe -PathType Leaf)) {
            $sourceLayoutRoot = Join-Path $kitRoot ($layoutRelative.Replace('/', '\'))
            $localLayoutParent = Split-Path -Parent $localLayout
            New-Item -ItemType Directory -Path $localLayoutParent -Force | Out-Null

            if (Test-Path -LiteralPath $localLayout) {
                $backup = "$localLayout.incomplete-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
                Move-Item -LiteralPath $localLayout -Destination $backup
            }

            New-Item -ItemType Directory -Path $localLayout -Force | Out-Null
            Write-Host "Copying the Visual Studio offline layout to $localLayout..." -ForegroundColor Cyan
            & robocopy.exe $sourceLayoutRoot $localLayout /E /COPY:DAT /DCOPY:DAT /R:2 /W:2
            $copyExitCode = $LASTEXITCODE
            if ($copyExitCode -ge 8) {
                throw "Failed to copy the Visual Studio layout (robocopy exit code $copyExitCode)."
            }
        }

        if (-not (Test-Path -LiteralPath $localLayoutExe -PathType Leaf)) {
            throw "Local Build Tools layout is incomplete: $localLayoutExe"
        }

        $buildToolsInstallPath = Join-Path ([Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) "Microsoft Visual Studio\18\BuildTools"
        Write-Host "Installing Visual Studio Build Tools from the local layout..." -ForegroundColor Cyan
        $buildToolsArguments = @(
            "--passive", "--wait", "--norestart", "--noWeb",
            "--installPath", $buildToolsInstallPath,
            "--add", "Microsoft.VisualStudio.Workload.VCTools",
            "--add", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "--add", "Microsoft.VisualStudio.Component.VC.CMake.Project",
            "--add", "Microsoft.VisualStudio.Component.Windows11SDK.26100",
            "--addProductLang", "en-US"
        )
        & $localLayoutExe @buildToolsArguments
        $buildToolsExitCode = $LASTEXITCODE
        if ($buildToolsExitCode -notin @(0, 3010, 1641)) {
            throw "Visual Studio Build Tools installation failed with exit code $buildToolsExitCode."
        }
        if ($buildToolsExitCode -in @(3010, 1641)) {
            Write-Warning "Build Tools installed successfully but requires a Windows restart. Restart Windows, then run install.bat again to finish VS Code configuration."
            exit 3010
        }

        $completeBuildToolsPath = Get-CompleteBuildToolsPath
        if (-not $completeBuildToolsPath) {
            throw "Build Tools installation did not produce a complete MSVC, Windows SDK, CMake, and Ninja toolchain. Check Visual Studio Installer logs."
        }
    }

    # Run the existing configuration engine in offline mode. It installs local clangd
    # and local VSIX packages and applies the same user/workspace settings as the laptop.
    $setupScript = Join-Path $kitRoot "setup.ps1"
    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
        throw "setup.ps1 is missing from the offline kit."
    }

    $windowsPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $setupArguments = @(
        "-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", $setupScript,
        "-OfflineRoot", $kitRoot
    )
    if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
        $setupArguments += @("-WorkspacePath", $WorkspacePath)
    }

    Write-Host "Applying the shared VS Code configuration from local files..." -ForegroundColor Cyan
    & $windowsPowerShell @setupArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Offline configuration failed with exit code $LASTEXITCODE."
    }

    Write-Host ""
    Write-Host "OFFLINE INSTALLATION COMPLETED SUCCESSFULLY." -ForegroundColor Green
    Write-Host "VS Code, Git Bash, Build Tools, clangd, extensions, and settings are installed."
    Write-Host "No internet connection was used during this installation."
    Write-Host "Open VS Code and run Developer: Reload Window."
}
catch {
    Write-Host ""
    Write-Error $_
    Write-Host "The installation did not finish. Fix the reported issue and run install.bat again."
    exit 1
}
