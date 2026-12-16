#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$WorkspacePath,
    [string]$OfflineRoot
)

$ErrorActionPreference = "Stop"

function Get-VSCodeCliPath {
    foreach ($commandName in @("code.cmd", "code")) {
        $command = Get-Command $commandName -ErrorAction SilentlyContinue
        if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
            return $command.Source
        }
    }

    $programFiles = [Environment]::GetFolderPath("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
        (Join-Path $programFiles "Microsoft VS Code\bin\code.cmd"),
        (Join-Path $programFilesX86 "Microsoft VS Code\bin\code.cmd")
    )

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    return $null
}

function Get-GitBashPath {
    $programFiles = [Environment]::GetFolderPath("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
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

    $gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue
    if ($gitCommand -and $gitCommand.Source) {
        $gitPath = $gitCommand.Source
        $gitDirectory = Split-Path -Parent $gitPath
        if ((Split-Path -Leaf $gitDirectory) -ieq "cmd") {
            $gitRoot = Split-Path -Parent $gitDirectory
            foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
                $candidate = Join-Path $gitRoot $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    return (Resolve-Path -LiteralPath $candidate).Path
                }
            }
        }

        # Resolve Git Bash from the Git executable's installation tree.
        # Avoid starting Git only to discover its exec-path.
        $gitRootCandidates = @(
            (Split-Path -Parent $gitDirectory),
            (Split-Path -Parent (Split-Path -Parent $gitDirectory))
        ) | Select-Object -Unique

        foreach ($gitRootCandidate in $gitRootCandidates) {
            foreach ($relativePath in @("bin\bash.exe", "usr\bin\bash.exe")) {
                $candidate = Join-Path $gitRootCandidate $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    return (Resolve-Path -LiteralPath $candidate).Path
                }
            }
        }
    }

    return $null
}

function Get-WinGetPath {
    $command = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if ($command -and $command.Source) {
        return $command.Source
    }

    $candidate = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        return $candidate
    }

    return $null
}

function Install-WinGetPackage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WinGetPath,

        [Parameter(Mandatory = $true)]
        [string]$PackageId
    )

    Write-Host ""
    Write-Host "Installing $PackageId through Windows Package Manager..." -ForegroundColor Cyan
    Write-Host "Git for Windows may request UAC administrator approval; approve it to continue."

    # Keep winget progress visible without adding native output to this function's success pipeline.
    & $WinGetPath install --id $PackageId --exact --source winget --silent --accept-source-agreements --accept-package-agreements | Out-Host
    $installExitCode = $LASTEXITCODE

    if ($installExitCode -ne 0) {
        throw "winget failed to install $PackageId (exit code $installExitCode). Check the Windows Package Manager log and rerun setup."
    }
}

Write-Host "=== Universal VS Code environment setup ===" -ForegroundColor Cyan

if (-not [Environment]::Is64BitOperatingSystem) {
    throw "This setup requires Windows 10/11 x64."
}

$nativeArchitecture = $env:PROCESSOR_ARCHITEW6432
if ([string]::IsNullOrWhiteSpace($nativeArchitecture)) {
    $nativeArchitecture = $env:PROCESSOR_ARCHITECTURE
}
if ($nativeArchitecture -ne "AMD64") {
    throw "This setup requires an AMD64 (x64) Windows installation. Detected: $nativeArchitecture"
}

if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
    throw "This setup supports Windows only."
}

$detectedWindowsVersion = [Environment]::OSVersion.Version
if ($detectedWindowsVersion.Major -ne 10 -or $detectedWindowsVersion.Build -lt 18363) {
    throw "This setup requires Windows 10 version 1909 (build 18363) or newer, or Windows 11 x64. Detected build: $($detectedWindowsVersion.Build)"
}

# The current OfflineKit contains the Visual Studio 2026 Build Tools layout and
# remains Windows 11-only. The online installer selects VS 2022 Build Tools on Windows 10.
if (-not [string]::IsNullOrWhiteSpace($OfflineRoot) -and $detectedWindowsVersion.Build -lt 22000) {
    throw "This OfflineKit currently supports Windows 11 only. On Windows 10, use the online install-all.ps1 launcher instead."
}

$repoRoot = $PSScriptRoot
$syncScript = Join-Path $repoRoot "sync.ps1"

if (-not [string]::IsNullOrWhiteSpace($OfflineRoot)) {
    if (-not (Test-Path -LiteralPath (Join-Path $OfflineRoot "offline-manifest.json") -PathType Leaf)) {
        throw "OfflineRoot must point to a complete offline kit containing offline-manifest.json: $OfflineRoot"
    }
    $OfflineRoot = (Resolve-Path -LiteralPath $OfflineRoot).Path
}

if (-not (Test-Path -LiteralPath $syncScript -PathType Leaf)) {
    throw "sync.ps1 was not found: $syncScript"
}

if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
    $candidatePaths = @(
        (Join-Path (Split-Path -Parent $repoRoot) "polytech_lab"),
        (Join-Path $HOME "source\repos\polytech_lab")
    ) | Select-Object -Unique

    foreach ($candidate in $candidatePaths) {
        if (Test-Path -LiteralPath (Join-Path $candidate "CMakeLists.txt") -PathType Leaf) {
            $WorkspacePath = (Resolve-Path -LiteralPath $candidate).Path
            break
        }
    }
}
elseif (-not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
    throw "WorkspacePath must point to a project root containing CMakeLists.txt: $WorkspacePath"
}

$syncParameters = @{
    InstallExtensions = $true
}
if (-not [string]::IsNullOrWhiteSpace($OfflineRoot)) {
    $syncParameters["OfflineRoot"] = $OfflineRoot
}

if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
    $syncParameters["WorkspacePath"] = (Resolve-Path -LiteralPath $WorkspacePath).Path
    Write-Host "Project workspace: $($syncParameters.WorkspacePath)" -ForegroundColor Green
}
else {
    Write-Warning "polytech_lab was not found. VS Code user settings and extensions will be configured; workspace-specific files and compilation databases will be skipped."
}
$preflightParameters = @{}
if (-not [string]::IsNullOrWhiteSpace($OfflineRoot)) {
    $preflightParameters["OfflineRoot"] = $OfflineRoot
}
if ($syncParameters.ContainsKey("WorkspacePath")) {
    $preflightParameters["WorkspacePath"] = $syncParameters["WorkspacePath"]
}
$preflightParameters["PreflightOnly"] = $true

Write-Host ""
Write-Host "Running read-only toolchain and configuration preflight..." -ForegroundColor Cyan
& $syncScript @preflightParameters

$codeCliPath = Get-VSCodeCliPath
$gitBashPath = Get-GitBashPath

$missingApps = @()
if (-not $codeCliPath) {
    $missingApps += "Microsoft.VisualStudioCode"
}
if (-not $gitBashPath) {
    $missingApps += "Git.Git"
}

if ($missingApps.Count -gt 0) {
    if (-not [string]::IsNullOrWhiteSpace($OfflineRoot)) {
        throw "VS Code or Git Bash is missing. Run install.bat from the offline kit so local installers can be applied; setup.ps1 does not install base applications in offline mode."
    }

    $winGetPath = Get-WinGetPath

    if (-not $winGetPath) {
        throw @"
Windows Package Manager (winget) is required to install missing applications:
$($missingApps -join ", ")

Install 'App Installer' from Microsoft Store or https://aka.ms/getwinget,
reopen PowerShell, and run .\setup.ps1 again.
"@
    }

    foreach ($packageId in $missingApps) {
        Install-WinGetPackage -WinGetPath $winGetPath -PackageId $packageId
    }

    # Refresh the current process PATH in case the installers added command shims.
    $machinePath = [Environment]::GetEnvironmentVariable("Path", [EnvironmentVariableTarget]::Machine)
    $userPath = [Environment]::GetEnvironmentVariable("Path", [EnvironmentVariableTarget]::User)
    $pathParts = @($machinePath, $userPath, $env:Path) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
    $env:Path = $pathParts -join ";"

    $codeCliPath = Get-VSCodeCliPath
    $gitBashPath = Get-GitBashPath
}

if (-not $codeCliPath) {
    throw "VS Code installation completed, but its CLI (code.cmd) could not be located. Reinstall Visual Studio Code and ensure the command-line tools are installed."
}

if (-not $gitBashPath) {
    throw "Git for Windows installation completed, but Git Bash (bash.exe) could not be located. Reopen PowerShell and rerun setup."
}

Write-Host "VS Code CLI: $codeCliPath" -ForegroundColor Green
Write-Host "Git Bash:    $gitBashPath" -ForegroundColor Green



Write-Host ""
Write-Host "Checking the MSVC / Windows SDK / CMake / Ninja toolchain and applying configuration..." -ForegroundColor Cyan
& $syncScript @syncParameters

if ($syncParameters.ContainsKey("WorkspacePath")) {
    $configuredWorkspacePath = [string]$syncParameters["WorkspacePath"]
    $workspaceLaunchPath = Join-Path $configuredWorkspacePath ".vscode\launch.json"

    if (-not (Test-Path -LiteralPath $workspaceLaunchPath -PathType Leaf)) {
        throw "Workspace setup completed, but the launch configuration is missing: $workspaceLaunchPath"
    }

    # Create a per-user shortcut that always opens the actual project root,
    # rather than its parent folder (for example, source\repos).
    try {
        $desktopPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
        if ([string]::IsNullOrWhiteSpace($desktopPath)) {
            $desktopPath = Join-Path $HOME "Desktop"
        }
        if (-not (Test-Path -LiteralPath $desktopPath -PathType Container)) {
            New-Item -ItemType Directory -Path $desktopPath -Force | Out-Null
        }

        $codeBinDirectory = Split-Path -Parent $codeCliPath
        $codeInstallDirectory = Split-Path -Parent $codeBinDirectory
        $codeExecutablePath = Join-Path $codeInstallDirectory "Code.exe"

        $shortcutTarget = if (Test-Path -LiteralPath $codeExecutablePath -PathType Leaf) {
            $codeExecutablePath
        }
        else {
            $codeCliPath
        }

        $shortcutPath = Join-Path $desktopPath "MosPolytech C++ Labs.lnk"
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = $shortcutTarget
        $shortcut.Arguments = '--new-window "' + $configuredWorkspacePath + '"'
        $shortcut.WorkingDirectory = $configuredWorkspacePath
        $shortcut.Description = "Open the MosPolytech C++ labs in the configured VS Code workspace."
        if (Test-Path -LiteralPath $codeExecutablePath -PathType Leaf) {
            $shortcut.IconLocation = "$codeExecutablePath,0"
        }
        $shortcut.Save()

        Write-Host "Desktop shortcut created: $shortcutPath" -ForegroundColor Green
    }
    catch {
        Write-Warning "Could not create the desktop shortcut: $($_.Exception.Message)"
    }

    # Open the configured project in its own VS Code window so F5 loads
    # this project's .vscode\launch.json instead of asking for GDB/Windows
    # from a parent workspace such as %USERPROFILE%\source\repos.
    Write-Host ""
    Write-Host "Opening the configured project workspace in a new VS Code window..." -ForegroundColor Cyan
    & $codeCliPath --new-window $configuredWorkspacePath
    $openWorkspaceExitCode = $LASTEXITCODE

    if ($openWorkspaceExitCode -eq 0) {
        Write-Host "Opened VS Code workspace: $configuredWorkspacePath" -ForegroundColor Green
        Write-Host "Use the new window titled polytech_lab for F5 debugging." -ForegroundColor Green
    }
    else {
        Write-Warning "VS Code CLI returned exit code $openWorkspaceExitCode. Use the desktop shortcut 'MosPolytech C++ Labs' to open the configured workspace."
    }
}

Write-Host ""
Write-Host "Universal setup completed successfully." -ForegroundColor Green
