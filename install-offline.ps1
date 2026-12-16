#requires -Version 5.1
[CmdletBinding()]
param()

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
    $candidates = @(
        (Join-Path $env:ProgramFiles "Git\bin\bash.exe"),
        (Join-Path $env:ProgramFiles "Git\usr\bin\bash.exe"),
        (Join-Path ([Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) "Git\bin\bash.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Git\bin\bash.exe")
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return $candidate
        }
    }
    return $null
}

function Get-CompleteBuildToolsPath {
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        return $null
    }

    $vswhere = Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
        return $null
    }

    $instances = @(& $vswhere -all -products Microsoft.VisualStudio.Product.BuildTools -property installationPath 2>$null)
    foreach ($instance in $instances) {
        if ([string]::IsNullOrWhiteSpace($instance)) { continue }
        $root = $instance.Trim()
        $vsDevCmd = Join-Path $root "Common7\Tools\VsDevCmd.bat"
        $cmake = Join-Path $root "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
        $ninja = Join-Path $root "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
        $msvcRoot = Join-Path $root "VC\Tools\MSVC"

        if (-not (Test-Path $vsDevCmd -PathType Leaf) -or
            -not (Test-Path $cmake -PathType Leaf) -or
            -not (Test-Path $ninja -PathType Leaf) -or
            -not (Test-Path $msvcRoot -PathType Container)) {
            continue
        }

        $toolset = Get-ChildItem -LiteralPath $msvcRoot -Directory |
            Where-Object {
                $_.Name -match '^\d+(\.\d+)+$' -and
                (Test-Path (Join-Path $_.FullName "bin\Hostx64\x64\cl.exe") -PathType Leaf) -and
                (Test-Path (Join-Path $_.FullName "bin\Hostx64\x64\link.exe") -PathType Leaf) -and
                (Test-Path (Join-Path $_.FullName "lib\x64\msvcrtd.lib") -PathType Leaf) -and
                (Test-Path (Join-Path $_.FullName "include\vcruntime.h") -PathType Leaf)
            } |
            Sort-Object { [version]$_.Name } -Descending |
            Select-Object -First 1

        if (-not $toolset) { continue }

        $sdkRoot = Join-Path $programFilesX86 "Windows Kits\10"
        $sdkIncludeRoot = Join-Path $sdkRoot "Include"
        $sdk = Get-ChildItem -LiteralPath $sdkIncludeRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -match '^10\.0\.\d+\.\d+$' -and
                (Test-Path (Join-Path $_.FullName "ucrt") -PathType Container) -and
                (Test-Path (Join-Path $_.FullName "shared") -PathType Container) -and
                (Test-Path (Join-Path $_.FullName "um") -PathType Container)
            } |
            Sort-Object { [version]$_.Name } -Descending |
            Select-Object -First 1

        if (-not $sdk) { continue }
        $sdkLib = Join-Path $sdkRoot "Lib\$($sdk.Name)"
        if (-not (Test-Path (Join-Path $sdkLib "ucrt\x64") -PathType Container) -or
            -not (Test-Path (Join-Path $sdkLib "um\x64") -PathType Container)) {
            continue
        }

        return $root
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
    if (-not [Environment]::Is64BitOperatingSystem -or
        $detectedWindowsVersion.Major -lt 10 -or
        ($detectedWindowsVersion.Major -eq 10 -and $detectedWindowsVersion.Build -lt 22000)) {
        throw "The offline kit requires Windows 11 x64 or newer. Detected build: $($detectedWindowsVersion.Build)"
    }

    Write-Host "=== MosPolytech offline installation ===" -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "offline-manifest.json is missing. Run Prepare-OfflineKit.ps1 on an internet-connected computer first."
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or $manifest.architecture -ne "x64") {
        throw "Unsupported offline kit manifest or architecture."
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
    $projectCandidate = Join-Path $HOME "source\repos\polytech_lab"
    if (Test-Path -LiteralPath (Join-Path $projectCandidate "CMakeLists.txt") -PathType Leaf) {
        $setupArguments += @("-WorkspacePath", $projectCandidate)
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
