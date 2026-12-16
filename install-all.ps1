#requires -Version 5.1
#requires -RunAsAdministrator

[CmdletBinding()]
param(
    [string]$WorkspacePath
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repositoryFullName = "lvukrsn/vscode-settings"
$repositoryBranch = "feature/one-click-offline-kit"
$repositoryUrl = "https://github.com/$repositoryFullName.git"
$localRepository = Join-Path $HOME "source\repos\vscode-settings"
$cacheRoot = Join-Path $env:LOCALAPPDATA "MosPolytech\InstallCache"
$logRoot = Join-Path $env:LOCALAPPDATA "MosPolytech\InstallLogs"
$transcriptStarted = $false

New-Item -ItemType Directory -Path $cacheRoot, $logRoot -Force | Out-Null
$logPath = Join-Path $logRoot ("install-all-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log")
$hostOsVersion = [Environment]::OSVersion.Version
$isWindows10Host = ($hostOsVersion.Major -eq 10 -and $hostOsVersion.Build -lt 22000)

try {
    Start-Transcript -Path $logPath -Force | Out-Null
    $transcriptStarted = $true
}
catch {
    Write-Warning "Could not start installation transcript: $($_.Exception.Message)"
}

function Write-Stage {
    param([string]$Message)
    Write-Host ""
    Write-Host ("=== {0} ===" -f $Message) -ForegroundColor Cyan
}

function Assert-SupportedWindowsX64 {
    $version = [Environment]::OSVersion.Version
    $architecture = $env:PROCESSOR_ARCHITEW6432
    if ([string]::IsNullOrWhiteSpace($architecture)) {
        $architecture = $env:PROCESSOR_ARCHITECTURE
    }

    if ([Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT -or
        -not [Environment]::Is64BitOperatingSystem -or
        $architecture -ne "AMD64" -or
        $version.Major -ne 10 -or
        $version.Build -lt 18363) {
        throw "This installer requires Windows 10 version 1909 (build 18363) or newer, or Windows 11, x64. Detected build: $($version.Build), architecture: $architecture."
    }

    if ($version.Build -lt 22000) {
        Write-Warning "Windows 10 detected. The installer will use Visual Studio 2022 Build Tools. Windows 10 Home/Pro reached end of standard support on October 14, 2025; keep the OS enrolled in ESU or consider upgrading to Windows 11."
    }
}

function Assert-AuthenticodeSignature {
    param([Parameter(Mandatory = $true)][string]$Path)

    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "Authenticode signature validation failed: $Path ($($signature.Status))."
    }

    Write-Host ("Verified digital signature: {0}" -f (Split-Path -Leaf $Path)) -ForegroundColor Green
}

function Get-VerifiedDownload {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        try {
            Assert-AuthenticodeSignature -Path $Destination
            Write-Host ("Reusing verified installer: {0}" -f (Split-Path -Leaf $Destination))
            return $Destination
        }
        catch {
            Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host ("Downloading {0}" -f $Uri) -ForegroundColor Cyan
    Invoke-WebRequest -Uri $Uri -OutFile $Destination -UseBasicParsing
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf) -or
        (Get-Item -LiteralPath $Destination).Length -le 0) {
        throw "Download produced no file: $Destination"
    }

    Assert-AuthenticodeSignature -Path $Destination
    return $Destination
}

function Get-GitBashPath {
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

function Invoke-MosPolytechCurl {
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
            throw "Could not start curl.exe: $ExecutablePath"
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

function Get-VSCodeCliPath {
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

function Get-CompleteBuildToolsPath {
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
    }

    $vswhereCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\vswhere.exe")
    ) | Select-Object -Unique

    $vswhere = $vswhereCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if (-not $vswhere) {
        return $null
    }

    $vswhereResult = Invoke-MosPolytechProcess -ExecutablePath $vswhere -Arguments @(
        "-all", "-products", "*", "-format", "json"
    )
    if ($vswhereResult.ExitCode -ne 0 -or
        [string]::IsNullOrWhiteSpace([string]$vswhereResult.StandardOutput)) {
        return $null
    }

    try {
        $instances = @(([string]$vswhereResult.StandardOutput) | ConvertFrom-Json)
    }
    catch {
        return $null
    }

    $instances = @($instances | Sort-Object {
        try { [version]$_.installationVersion } catch { [version]"0.0" }
    } -Descending)

    foreach ($instance in $instances) {
        try {
            $instanceVersion = [version]$instance.installationVersion
        }
        catch {
            continue
        }

        # Windows 10 uses the Visual Studio 2022 (17.x) toolchain for compatibility.
        if ($isWindows10Host -and $instanceVersion.Major -ne 17) {
            continue
        }

        $root = [string]$instance.installationPath
        if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root -PathType Container)) {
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
        $sdkCandidates = @()
        if (Test-Path -LiteralPath $sdkIncludeRoot -PathType Container) {
            $sdkCandidates = @(
                Get-ChildItem -LiteralPath $sdkIncludeRoot -Directory -ErrorAction SilentlyContinue |
                    Where-Object {
                        $_.Name -match '^10\.0\.\d+\.\d+
    }

    return $null
}
function Install-GitForWindows {
    if (Get-GitBashPath) {
        Write-Host "Git for Windows is already installed." -ForegroundColor Green
        return $true
    }

    Write-Stage "Installing Git for Windows"

    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/git-for-windows/git/releases/latest" -Headers @{
        "User-Agent" = "MosPolytech-OneClick-Installer"
        "Accept" = "application/vnd.github+json"
    }

    $asset = $release.assets |
        Where-Object { $_.name -match '^Git-.*-64-bit\.exe$' } |
        Select-Object -First 1

    if (-not $asset) {
        throw "Could not find the Git for Windows x64 installer in the latest release."
    }

    $gitInstaller = Join-Path $cacheRoot $asset.name
    Get-VerifiedDownload -Uri $asset.browser_download_url -Destination $gitInstaller | Out-Null

    $process = Start-Process -FilePath $gitInstaller -ArgumentList "/VERYSILENT /NORESTART /NOCANCEL /SP-" -Wait -PassThru

    if ($process.ExitCode -in @(3010, 1641)) {
        Write-Warning "Git installation requires a restart. Restart Windows, then repeat the one-command launcher from README.md."
        Write-Host "Installer source currently running: $PSCommandPath" -ForegroundColor Yellow
        return $false
    }
    if ($process.ExitCode -ne 0) {
        throw "Git for Windows installation failed with exit code $($process.ExitCode)."
    }

    if (-not (Get-GitBashPath)) {
        throw "Git installer finished, but Git Bash was not found."
    }

    Write-Host "Git for Windows installed successfully." -ForegroundColor Green
    return $true
}

function Install-VSCode {
    if (Get-VSCodeCliPath) {
        Write-Host "Visual Studio Code is already installed." -ForegroundColor Green
        return
    }

    Write-Stage "Installing Visual Studio Code"

    $installer = Join-Path $cacheRoot "VSCodeUserSetup-x64.exe"
    Get-VerifiedDownload -Uri "https://update.code.visualstudio.com/latest/win32-x64-user/stable" -Destination $installer | Out-Null

    $process = Start-Process -FilePath $installer -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /MERGETASKS=!runcode" -Wait -PassThru

    if ($process.ExitCode -ne 0) {
        throw "Visual Studio Code installation failed with exit code $($process.ExitCode)."
    }

    if (-not (Get-VSCodeCliPath)) {
        throw "VS Code installer finished, but code.cmd was not found."
    }

    Write-Host "Visual Studio Code installed successfully." -ForegroundColor Green
}

function Get-InstalledVisualStudioPath {
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
    }

    $vswhereCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\vswhere.exe")
    ) | Select-Object -Unique

    $vswhere = $vswhereCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if (-not $vswhere) {
        return $null
    }

    $vswhereResult = Invoke-MosPolytechProcess -ExecutablePath $vswhere -Arguments @(
        "-all", "-products", "*", "-format", "json"
    )
    if ($vswhereResult.ExitCode -ne 0 -or
        [string]::IsNullOrWhiteSpace([string]$vswhereResult.StandardOutput)) {
        return $null
    }

    try {
        $instances = @(([string]$vswhereResult.StandardOutput) | ConvertFrom-Json)
    }
    catch {
        return $null
    }

    $instances = @($instances | Sort-Object {
        try { [version]$_.installationVersion } catch { [version]"0.0" }
    } -Descending)

    foreach ($instance in $instances) {
        try {
            $instanceVersion = [version]$instance.installationVersion
        }
        catch {
            continue
        }

        # Do not try to modify a newer Visual Studio release on a Windows 10 host.
        # Install VS 2022 Build Tools side-by-side instead when no 17.x instance exists.
        if ($isWindows10Host -and $instanceVersion.Major -ne 17) {
            continue
        }

        $root = [string]$instance.installationPath
        if (-not [string]::IsNullOrWhiteSpace($root) -and (Test-Path -LiteralPath $root -PathType Container)) {
            return $root
        }
    }

    return $null
}
function Install-VisualStudioBuildTools {
    $completePath = Get-CompleteBuildToolsPath
    if ($completePath) {
        Write-Host "An existing Visual Studio installation already has the complete C++ toolchain: $completePath" -ForegroundColor Green
        return $completePath
    }

    $existingVisualStudioPath = Get-InstalledVisualStudioPath
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
    }

    $setupCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\setup.exe"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\setup.exe")
    ) | Select-Object -Unique

    $visualStudioInstaller = $setupCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if ($isWindows10Host) {
        $sdkComponent = "Microsoft.VisualStudio.Component.Windows10SDK.19041"
    }
    else {
        $sdkComponent = "Microsoft.VisualStudio.Component.Windows11SDK.26100"
    }

    if ($existingVisualStudioPath) {
        if (-not $visualStudioInstaller) {
            throw "Visual Studio 2022 was detected at '$existingVisualStudioPath', but Visual Studio Installer setup.exe was not found. Open Visual Studio Installer once, then rerun install-all.ps1."
        }

        Write-Stage "Adding the required C++ components to the existing Visual Studio installation"
        Write-Host "Existing Visual Studio will be modified in place; the IDE will not be removed or replaced." -ForegroundColor Yellow
        Write-Host "Target instance: $existingVisualStudioPath"

        $argumentLine = 'modify --installPath "{0}" --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.CMake.Project --add {1} --passive --norestart' -f $existingVisualStudioPath, $sdkComponent
        $process = Start-Process -FilePath $visualStudioInstaller -ArgumentList $argumentLine -Wait -PassThru
    }
    else {
        Write-Stage "Installing Visual Studio Build Tools with MSVC, Windows SDK, CMake and Ninja"

        if ($isWindows10Host) {
            # Visual Studio 2026 requires Windows 11. Use the VS 2022 17.x channel on Windows 10.
            $bootstrapperName = "vs_BuildTools_2022.exe"
            $bootstrapperUri = "https://aka.ms/vs/17/release/vs_BuildTools.exe"
            $installPath = Join-Path $programFilesX86 "Microsoft Visual Studio\2022\BuildTools"
            Write-Host "Windows 10 detected. Installing Visual Studio 2022 Build Tools (17.x)." -ForegroundColor Yellow
        }
        else {
            $bootstrapperName = "vs_BuildTools_2026.exe"
            $bootstrapperUri = "https://aka.ms/vs/stable/vs_buildtools.exe"
            $installPath = Join-Path $programFilesX86 "Microsoft Visual Studio\18\BuildTools"
            Write-Host "Windows 11 detected. Installing the current Visual Studio Build Tools release." -ForegroundColor Yellow
        }

        $bootstrapper = Join-Path $cacheRoot $bootstrapperName
        Get-VerifiedDownload -Uri $bootstrapperUri -Destination $bootstrapper | Out-Null

        $argumentLine = '--installPath "{0}" --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.CMake.Project --add {1} --addProductLang en-US --passive --norestart --wait' -f $installPath, $sdkComponent

        Write-Host "No compatible Visual Studio C++ instance was found. Installing standalone Build Tools." -ForegroundColor Yellow
        Write-Host "Do not close the Visual Studio Setup progress window." -ForegroundColor Yellow
        $process = Start-Process -FilePath $bootstrapper -ArgumentList $argumentLine -Wait -PassThru
    }

    if ($process.ExitCode -in @(3010, 1641)) {
        Write-Warning "Visual Studio components were installed or updated, but Windows requires a restart."
        Write-Host "Restart Windows, then run this same script again from an elevated PowerShell window:" -ForegroundColor Yellow
        Write-Host (Join-Path $localRepository "install-all.ps1")
        return $null
    }

    if ($process.ExitCode -ne 0) {
        throw "Visual Studio C++ component installation or modification failed with exit code $($process.ExitCode)."
    }

    $completePath = Get-CompleteBuildToolsPath
    if (-not $completePath) {
        throw "Visual Studio Setup completed, but a complete MSVC, Windows SDK 10.0.19041 or newer, CMake and Ninja toolchain was not detected. Check the Visual Studio Installer log."
    }

    Write-Host "Complete Visual Studio C++ toolchain verified: $completePath" -ForegroundColor Green
    return $completePath
}
function Invoke-MosPolytechProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    if ([string]::IsNullOrWhiteSpace($ExecutablePath) -or
        -not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        throw "The native executable is missing: '$ExecutablePath'."
    }

    $executablePath = $ExecutablePath

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $executablePath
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
            throw "Could not start executable: $executablePath"
        }

        # Drain both pipes asynchronously before reading the exit code.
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

function Get-LocalRepository {
    $repositoryGitDirectory = Join-Path $localRepository ".git"

    if (Test-Path -LiteralPath $repositoryGitDirectory -PathType Container) {
        # Use ProcessStartInfo for Git. Windows PowerShell 5.1 can report
        # misleading native exit codes when stderr is redirected in a pipeline.
        $rootResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "rev-parse", "--show-toplevel"
        )
        if ($rootResult.ExitCode -ne 0) {
            $detail = ([string]$rootResult.StandardError).Trim()
            throw "The existing folder is not a readable Git working tree: $localRepository. Git exit code: $($rootResult.ExitCode). $detail"
        }

        $reportedRoot = ([string]$rootResult.StandardOutput).Trim()
        $expectedRoot = [IO.Path]::GetFullPath($localRepository).TrimEnd([IO.Path]::DirectorySeparatorChar)
        $resolvedReportedRoot = [IO.Path]::GetFullPath($reportedRoot).TrimEnd([IO.Path]::DirectorySeparatorChar)
        if (-not [string]::Equals(
            $resolvedReportedRoot,
            $expectedRoot,
            [StringComparison]::OrdinalIgnoreCase
        )) {
            throw "Git resolved an unexpected working-tree root. Expected '$expectedRoot', received '$reportedRoot'."
        }

        $remoteResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "remote", "get-url", "origin"
        )
        if ($remoteResult.ExitCode -ne 0) {
            $detail = ([string]$remoteResult.StandardError).Trim()
            throw "Could not read the origin URL of the existing configuration repository. Git exit code: $($remoteResult.ExitCode). $detail"
        }

        $remoteUrl = ([string]$remoteResult.StandardOutput).Trim()
        if ($remoteUrl.EndsWith("/", [StringComparison]::Ordinal)) {
            $remoteUrl = $remoteUrl.Substring(0, $remoteUrl.Length - 1)
        }
        $normalizedRemote = $remoteUrl
        if ($normalizedRemote.EndsWith(".git", [StringComparison]::OrdinalIgnoreCase)) {
            $normalizedRemote = $normalizedRemote.Substring(0, $normalizedRemote.Length - 4)
        }
        $allowedRemotes = @(
            "https://github.com/lvukrsn/vscode-settings",
            "http://github.com/lvukrsn/vscode-settings",
            "git@github.com:lvukrsn/vscode-settings"
        )
        if ($normalizedRemote -notin $allowedRemotes) {
            throw "The repository at '$localRepository' has an unexpected origin URL: '$remoteUrl'. Expected the public lvukrsn/vscode-settings repository."
        }

        $branchResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "branch", "--show-current"
        )
        if ($branchResult.ExitCode -ne 0) {
            $detail = ([string]$branchResult.StandardError).Trim()
            throw "Could not read the branch of the existing configuration repository: $localRepository (git exit code $($branchResult.ExitCode)). $detail"
        }

        $currentBranch = ([string]$branchResult.StandardOutput).Trim()
        if ([string]::IsNullOrWhiteSpace($currentBranch)) {
            throw "The existing configuration repository is in a detached-HEAD state. Check out '$repositoryBranch' before rerunning the installer."
        }
        if ($currentBranch -ne $repositoryBranch) {
            throw "A repository already exists at $localRepository on branch '$currentBranch'. Expected '$repositoryBranch'. Move it or choose another directory."
        }

        $statusResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "status", "--porcelain"
        )
        if ($statusResult.ExitCode -ne 0) {
            $detail = ([string]$statusResult.StandardError).Trim()
            throw "Could not inspect the existing configuration repository: $localRepository (git exit code $($statusResult.ExitCode)). $detail"
        }

        $workingTreeChanges = ([string]$statusResult.StandardOutput).Trim()
        if (-not [string]::IsNullOrWhiteSpace($workingTreeChanges)) {
            throw ("The existing configuration repository has local changes. Commit or move them before rerunning the installer: {0}{1}{2}" -f $localRepository, [Environment]::NewLine, $workingTreeChanges)
        }

        Write-Stage "Updating the existing public configuration repository"

        $fetchResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "fetch", "--depth", "1", "origin", $repositoryBranch
        )
        if (-not [string]::IsNullOrWhiteSpace($fetchResult.StandardOutput)) {
            Write-Host $fetchResult.StandardOutput.TrimEnd()
        }
        if (-not [string]::IsNullOrWhiteSpace($fetchResult.StandardError)) {
            Write-Host $fetchResult.StandardError.TrimEnd() -ForegroundColor DarkGray
        }
        if ($fetchResult.ExitCode -ne 0) {
            throw "Could not fetch the latest public configuration branch '$repositoryBranch' (git exit code $($fetchResult.ExitCode))."
        }

        $resetResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "reset", "--hard", ("origin/" + $repositoryBranch)
        )
        if (-not [string]::IsNullOrWhiteSpace($resetResult.StandardOutput)) {
            Write-Host $resetResult.StandardOutput.TrimEnd()
        }
        if (-not [string]::IsNullOrWhiteSpace($resetResult.StandardError)) {
            Write-Host $resetResult.StandardError.TrimEnd() -ForegroundColor DarkGray
        }
        if ($resetResult.ExitCode -ne 0) {
            throw "Could not update the existing configuration repository to origin/$repositoryBranch (git exit code $($resetResult.ExitCode))."
        }

        return $localRepository
    }

    if (Test-Path -LiteralPath $localRepository) {
        throw "The destination exists but is not a Git repository: $localRepository. Move it before continuing."
    }

    Write-Stage "Cloning the public configuration repository"

    $parent = Split-Path -Parent $localRepository
    New-Item -ItemType Directory -Path $parent -Force | Out-Null

    $cloneResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
        "clone", "--progress", "--depth", "1", "--branch", $repositoryBranch,
        "--single-branch", $repositoryUrl, $localRepository
    )
    if (-not [string]::IsNullOrWhiteSpace($cloneResult.StandardOutput)) {
        Write-Host $cloneResult.StandardOutput.TrimEnd()
    }
    if (-not [string]::IsNullOrWhiteSpace($cloneResult.StandardError)) {
        Write-Host $cloneResult.StandardError.TrimEnd() -ForegroundColor DarkGray
    }
    if ($cloneResult.ExitCode -ne 0) {
        if (Test-Path -LiteralPath $localRepository) {
            Remove-Item -LiteralPath $localRepository -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw "Could not clone the public GitHub repository: $repositoryUrl (git exit code $($cloneResult.ExitCode))."
    }

    if (-not (Test-Path -LiteralPath (Join-Path $localRepository ".git") -PathType Container)) {
        throw "Git clone did not produce the expected repository."
    }

    return $localRepository
}

function Assert-RepositoryPowerShellSyntax {
    param([Parameter(Mandatory = $true)][string]$RepositoryRoot)

    # Parse every PowerShell entry point in the repository before installing
    # large external components, including the offline preparation/validation path.
    $scriptsToValidate = @(
        "install-all.ps1",
        "setup.ps1",
        "sync.ps1",
        "Prepare-OfflineKit.ps1",
        "Test-OfflineKit.ps1",
        "install-offline.ps1",
        "workspace\build-msvc.ps1"
    )

    foreach ($relativePath in $scriptsToValidate) {
        $scriptPath = Join-Path $RepositoryRoot $relativePath
        if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
            throw "Required PowerShell script is missing: $scriptPath"
        }

        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile(
            $scriptPath,
            [ref]$tokens,
            [ref]$parseErrors
        )

        if ($parseErrors -and $parseErrors.Count -gt 0) {
            $errorDetails = ($parseErrors | ForEach-Object {
                "line $($_.Extent.StartLineNumber): $($_.Message)"
            }) -join [Environment]::NewLine

            throw "PowerShell syntax validation failed for '$relativePath':$([Environment]::NewLine)$errorDetails"
        }

        Write-Host ("PowerShell syntax verified: {0}" -f $relativePath) -ForegroundColor Green
    }
}

try {
    Write-Stage "MosPolytech complete online installer"
    Write-Host "The installer downloads software directly from official providers."
    Write-Host "No OfflineKit, USB drive, winget or preinstalled Git is required."
    Write-Host "Log: $logPath"

    Assert-SupportedWindowsX64

    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        Write-Host "No WorkspacePath supplied. Existing polytech_lab folders will be detected automatically; otherwise only the user environment is configured."
    }
    elseif (-not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
        throw "WorkspacePath must point to a CMake project root: $WorkspacePath"
    }

    if (-not (Install-GitForWindows)) {
        return
    }

    $gitBashPath = Get-GitBashPath
    if (-not $gitBashPath) {
        throw "Git for Windows is installed, but Git Bash could not be located."
    }

    $gitBashDirectory = Split-Path -Parent $gitBashPath
    $gitRoot = Split-Path -Parent $gitBashDirectory
    if ((Split-Path -Leaf $gitRoot) -ieq "usr") {
        $gitRoot = Split-Path -Parent $gitRoot
    }

    $gitCommandDirectory = Join-Path $gitRoot "cmd"
    $gitBinDirectory = Join-Path $gitRoot "bin"
    $env:Path = (@($gitCommandDirectory, $gitBinDirectory, $env:Path) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Unique) -join ";"

    $gitExeCandidates = @(
        (Join-Path $gitRoot "cmd\git.exe"),
        (Join-Path $gitRoot "bin\git.exe")
    )
    $gitExePath = $gitExeCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if (-not $gitExePath) {
        throw "Git for Windows was found at '$gitRoot', but git.exe is missing from its cmd/bin directories. Check the Git installation."
    }

    $script:gitExePath = (Resolve-Path -LiteralPath $gitExePath).Path

    $gitVersionResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @("--version")
    if ($gitVersionResult.ExitCode -ne 0) {
        $gitDiagnostic = ([string]$gitVersionResult.StandardError).Trim()
        throw "Git could not be started successfully (exit code $($gitVersionResult.ExitCode)). $gitDiagnostic"
    }
    $gitVersionLines = ([string]$gitVersionResult.StandardOutput) -split "\r?\n"
    $gitVersionLine = $gitVersionLines |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1
    if ([string]::IsNullOrWhiteSpace($gitVersionLine)) {
        throw "Git returned an empty version string: $script:gitExePath"
    }
    Write-Host ("Detected Git: {0}" -f $gitVersionLine) -ForegroundColor Green

    # Resolve curl.exe without adding Git's private runtime directories to PATH.
    # Git for Windows 2.56+ moved its MINGW64 runtime to UCRT64.
    $curlExePath = $null
    $curlCommand = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curlCommand -and $curlCommand.Source -and (Test-Path -LiteralPath $curlCommand.Source -PathType Leaf)) {
        $curlExePath = (Resolve-Path -LiteralPath $curlCommand.Source).Path
    }

    if (-not $curlExePath) {
        $gitBashPath = Get-GitBashPath
        if ($gitBashPath) {
            $gitBashDirectory = Split-Path -Parent $gitBashPath
            $gitRoot = Split-Path -Parent $gitBashDirectory
            if ((Split-Path -Leaf $gitRoot) -ieq "usr") {
                $gitRoot = Split-Path -Parent $gitRoot
            }

            foreach ($relativePath in @(
                "ucrt64\bin\curl.exe",
                "mingw64\bin\curl.exe",
                "usr\bin\curl.exe",
                "bin\curl.exe"
            )) {
                $candidate = Join-Path $gitRoot $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $curlExePath = (Resolve-Path -LiteralPath $candidate).Path
                    break
                }
            }
        }
    }

    if (-not $curlExePath) {
        throw "curl.exe was not found in Windows or the Git for Windows runtime directories. Git installation succeeded, but its bundled curl could not be located."
    }

    $env:MOSPOLYTECH_CURL_PATH = $curlExePath
    $curlVersionResult = Invoke-MosPolytechCurl -ExecutablePath $curlExePath -Arguments @("--version")
    if ($curlVersionResult.ExitCode -ne 0) {
        $curlError = ([string]$curlVersionResult.StandardError).Trim()
        if ([string]::IsNullOrWhiteSpace($curlError)) {
            $curlError = "No diagnostic output was returned."
        }
        throw "The detected curl.exe could not start (exit code $($curlVersionResult.ExitCode)): $curlError"
    }

    $curlVersionOutput = $curlVersionResult.StandardOutput -split "\r?\n" |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1
    if (-not $curlVersionOutput) {
        throw "curl.exe exited successfully but did not return its version: $curlExePath"
    }
    Write-Host "Detected download tool: $curlVersionOutput ($curlExePath)" -ForegroundColor Green

    $repositoryResult = @(Get-LocalRepository)
    if ($repositoryResult.Count -ne 1 -or $repositoryResult[0] -isnot [string]) {
        $resultTypes = @($repositoryResult | ForEach-Object {
            if ($null -eq $_) { "<null>" } else { $_.GetType().FullName }
        }) -join ", "
        throw "Get-LocalRepository must return exactly one string path. Received $($repositoryResult.Count) pipeline item(s): $resultTypes. Native command output must be sent to the host, not returned from the function."
    }

    $resolvedRepository = $repositoryResult[0]
    if ([string]::IsNullOrWhiteSpace($resolvedRepository) -or
        -not (Test-Path -LiteralPath $resolvedRepository -PathType Container)) {
        throw "Get-LocalRepository returned an invalid repository path: '$resolvedRepository'"
    }

    Write-Stage "Validating the downloaded PowerShell setup scripts"
    Assert-RepositoryPowerShellSyntax -RepositoryRoot $resolvedRepository

    Install-VSCode

    $codeDirectory = Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin"
    $env:Path = (@($codeDirectory, $env:Path) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Unique) -join ";"

    if (-not (Get-VSCodeCliPath)) {
        throw "VS Code was installed but its CLI could not be located."
    }

    $buildToolsPath = Install-VisualStudioBuildTools
    if (-not $buildToolsPath) {
        return
    }

    Write-Stage "Applying clangd, extensions and shared VS Code configuration"

    $setupScript = Join-Path $resolvedRepository "setup.ps1"
    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
        throw "setup.ps1 is missing from the cloned repository."
    }

    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        & $setupScript
    }
    else {
        & $setupScript -WorkspacePath $WorkspacePath
    }

    if (-not $?) {
        throw "The shared VS Code configuration did not complete successfully."
    }

    Write-Host ""
    Write-Host "MOSPOLYTECH ENVIRONMENT INSTALLED SUCCESSFULLY." -ForegroundColor Green
    Write-Host "Installed or verified: Git for Windows, VS Code, a Visual Studio C++ toolchain (existing Visual Studio instance or standalone Build Tools), MSVC x64/x86, Windows SDK, CMake, Ninja, clangd and repository extensions."
    Write-Host "The shared settings, keybindings and Git Bash terminal profile have been applied."
    Write-Host "Repository clone: $resolvedRepository"
    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        Write-Host "No project source code was copied. To configure a lab project later, run:"
        Write-Host ('  .\setup.ps1 -WorkspacePath "D:\path\to\polytech_lab"')
    }
    Write-Host "Installation log: $logPath"
}
catch {
    Write-Host ""
    Write-Host ("INSTALLATION FAILED: {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host "Review the transcript before retrying: $logPath" -ForegroundColor Yellow
    throw
}
finally {
    if ($transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
}
 -and
                        ([version]$_.Name -ge [version]"10.0.19041.0")
                    } |
                    Sort-Object { [version]$_.Name } -Descending
            )
        }

        # Choose the newest SDK whose headers AND x64 libraries are present.
        # Do not let a newer partial SDK hide a complete 10.0.19041 installation.
        $sdk = $null
        foreach ($sdkCandidate in $sdkCandidates) {
            $candidateSdkLib = Join-Path $sdkRoot "Lib\$($sdkCandidate.Name)"
            $requiredSdkPaths = @(
                (Join-Path $sdkCandidate.FullName "ucrt"),
                (Join-Path $sdkCandidate.FullName "shared"),
                (Join-Path $sdkCandidate.FullName "um"),
                (Join-Path $candidateSdkLib "ucrt\x64"),
                (Join-Path $candidateSdkLib "um\x64")
            )

            $candidateComplete = $true
            foreach ($requiredSdkPath in $requiredSdkPaths) {
                if (-not (Test-Path -LiteralPath $requiredSdkPath -PathType Container)) {
                    $candidateComplete = $false
                    break
                }
            }

            if ($candidateComplete) {
                $sdk = $sdkCandidate
                break
            }
        }

        if (-not $sdk) { continue }

        return $root
    }

    return $null
}
function Install-GitForWindows {
    if (Get-GitBashPath) {
        Write-Host "Git for Windows is already installed." -ForegroundColor Green
        return $true
    }

    Write-Stage "Installing Git for Windows"

    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/git-for-windows/git/releases/latest" -Headers @{
        "User-Agent" = "MosPolytech-OneClick-Installer"
        "Accept" = "application/vnd.github+json"
    }

    $asset = $release.assets |
        Where-Object { $_.name -match '^Git-.*-64-bit\.exe$' } |
        Select-Object -First 1

    if (-not $asset) {
        throw "Could not find the Git for Windows x64 installer in the latest release."
    }

    $gitInstaller = Join-Path $cacheRoot $asset.name
    Get-VerifiedDownload -Uri $asset.browser_download_url -Destination $gitInstaller | Out-Null

    $process = Start-Process -FilePath $gitInstaller -ArgumentList "/VERYSILENT /NORESTART /NOCANCEL /SP-" -Wait -PassThru

    if ($process.ExitCode -in @(3010, 1641)) {
        Write-Warning "Git installation requires a restart. Restart Windows, then repeat the one-command launcher from README.md."
        Write-Host "Installer source currently running: $PSCommandPath" -ForegroundColor Yellow
        return $false
    }
    if ($process.ExitCode -ne 0) {
        throw "Git for Windows installation failed with exit code $($process.ExitCode)."
    }

    if (-not (Get-GitBashPath)) {
        throw "Git installer finished, but Git Bash was not found."
    }

    Write-Host "Git for Windows installed successfully." -ForegroundColor Green
    return $true
}

function Install-VSCode {
    if (Get-VSCodeCliPath) {
        Write-Host "Visual Studio Code is already installed." -ForegroundColor Green
        return
    }

    Write-Stage "Installing Visual Studio Code"

    $installer = Join-Path $cacheRoot "VSCodeUserSetup-x64.exe"
    Get-VerifiedDownload -Uri "https://update.code.visualstudio.com/latest/win32-x64-user/stable" -Destination $installer | Out-Null

    $process = Start-Process -FilePath $installer -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /MERGETASKS=!runcode" -Wait -PassThru

    if ($process.ExitCode -ne 0) {
        throw "Visual Studio Code installation failed with exit code $($process.ExitCode)."
    }

    if (-not (Get-VSCodeCliPath)) {
        throw "VS Code installer finished, but code.cmd was not found."
    }

    Write-Host "Visual Studio Code installed successfully." -ForegroundColor Green
}

function Get-InstalledVisualStudioPath {
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
    }

    $vswhereCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\vswhere.exe")
    ) | Select-Object -Unique

    $vswhere = $vswhereCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if (-not $vswhere) {
        return $null
    }

    $vswhereResult = Invoke-MosPolytechProcess -ExecutablePath $vswhere -Arguments @(
        "-all", "-products", "*", "-format", "json"
    )
    if ($vswhereResult.ExitCode -ne 0 -or
        [string]::IsNullOrWhiteSpace([string]$vswhereResult.StandardOutput)) {
        return $null
    }

    try {
        $instances = @(([string]$vswhereResult.StandardOutput) | ConvertFrom-Json)
    }
    catch {
        return $null
    }

    $instances = @($instances | Sort-Object {
        try { [version]$_.installationVersion } catch { [version]"0.0" }
    } -Descending)

    foreach ($instance in $instances) {
        try {
            $instanceVersion = [version]$instance.installationVersion
        }
        catch {
            continue
        }

        # Do not try to modify a newer Visual Studio release on a Windows 10 host.
        # Install VS 2022 Build Tools side-by-side instead when no 17.x instance exists.
        if ($isWindows10Host -and $instanceVersion.Major -ne 17) {
            continue
        }

        $root = [string]$instance.installationPath
        if (-not [string]::IsNullOrWhiteSpace($root) -and (Test-Path -LiteralPath $root -PathType Container)) {
            return $root
        }
    }

    return $null
}
function Install-VisualStudioBuildTools {
    $completePath = Get-CompleteBuildToolsPath
    if ($completePath) {
        Write-Host "An existing Visual Studio installation already has the complete C++ toolchain: $completePath" -ForegroundColor Green
        return $completePath
    }

    $existingVisualStudioPath = Get-InstalledVisualStudioPath
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) {
        $programFilesX86 = [Environment]::GetFolderPath("ProgramFiles")
    }

    $setupCandidates = @(
        (Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\setup.exe"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Microsoft Visual Studio\Installer\setup.exe")
    ) | Select-Object -Unique

    $visualStudioInstaller = $setupCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if ($isWindows10Host) {
        $sdkComponent = "Microsoft.VisualStudio.Component.Windows10SDK.19041"
    }
    else {
        $sdkComponent = "Microsoft.VisualStudio.Component.Windows11SDK.26100"
    }

    if ($existingVisualStudioPath) {
        if (-not $visualStudioInstaller) {
            throw "Visual Studio 2022 was detected at '$existingVisualStudioPath', but Visual Studio Installer setup.exe was not found. Open Visual Studio Installer once, then rerun install-all.ps1."
        }

        Write-Stage "Adding the required C++ components to the existing Visual Studio installation"
        Write-Host "Existing Visual Studio will be modified in place; the IDE will not be removed or replaced." -ForegroundColor Yellow
        Write-Host "Target instance: $existingVisualStudioPath"

        $argumentLine = 'modify --installPath "{0}" --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.CMake.Project --add {1} --passive --norestart' -f $existingVisualStudioPath, $sdkComponent
        $process = Start-Process -FilePath $visualStudioInstaller -ArgumentList $argumentLine -Wait -PassThru
    }
    else {
        Write-Stage "Installing Visual Studio Build Tools with MSVC, Windows SDK, CMake and Ninja"

        if ($isWindows10Host) {
            # Visual Studio 2026 requires Windows 11. Use the VS 2022 17.x channel on Windows 10.
            $bootstrapperName = "vs_BuildTools_2022.exe"
            $bootstrapperUri = "https://aka.ms/vs/17/release/vs_BuildTools.exe"
            $installPath = Join-Path $programFilesX86 "Microsoft Visual Studio\2022\BuildTools"
            Write-Host "Windows 10 detected. Installing Visual Studio 2022 Build Tools (17.x)." -ForegroundColor Yellow
        }
        else {
            $bootstrapperName = "vs_BuildTools_2026.exe"
            $bootstrapperUri = "https://aka.ms/vs/stable/vs_buildtools.exe"
            $installPath = Join-Path $programFilesX86 "Microsoft Visual Studio\18\BuildTools"
            Write-Host "Windows 11 detected. Installing the current Visual Studio Build Tools release." -ForegroundColor Yellow
        }

        $bootstrapper = Join-Path $cacheRoot $bootstrapperName
        Get-VerifiedDownload -Uri $bootstrapperUri -Destination $bootstrapper | Out-Null

        $argumentLine = '--installPath "{0}" --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.CMake.Project --add {1} --addProductLang en-US --passive --norestart --wait' -f $installPath, $sdkComponent

        Write-Host "No compatible Visual Studio C++ instance was found. Installing standalone Build Tools." -ForegroundColor Yellow
        Write-Host "Do not close the Visual Studio Setup progress window." -ForegroundColor Yellow
        $process = Start-Process -FilePath $bootstrapper -ArgumentList $argumentLine -Wait -PassThru
    }

    if ($process.ExitCode -in @(3010, 1641)) {
        Write-Warning "Visual Studio components were installed or updated, but Windows requires a restart."
        Write-Host "Restart Windows, then run this same script again from an elevated PowerShell window:" -ForegroundColor Yellow
        Write-Host (Join-Path $localRepository "install-all.ps1")
        return $null
    }

    if ($process.ExitCode -ne 0) {
        throw "Visual Studio C++ component installation or modification failed with exit code $($process.ExitCode)."
    }

    $completePath = Get-CompleteBuildToolsPath
    if (-not $completePath) {
        throw "Visual Studio Setup completed, but a complete MSVC, Windows SDK 10.0.19041 or newer, CMake and Ninja toolchain was not detected. Check the Visual Studio Installer log."
    }

    Write-Host "Complete Visual Studio C++ toolchain verified: $completePath" -ForegroundColor Green
    return $completePath
}
function Invoke-MosPolytechProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    if ([string]::IsNullOrWhiteSpace($ExecutablePath) -or
        -not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        throw "The native executable is missing: '$ExecutablePath'."
    }

    $executablePath = $ExecutablePath

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $executablePath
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
            throw "Could not start executable: $executablePath"
        }

        # Drain both pipes asynchronously before reading the exit code.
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

function Get-LocalRepository {
    $repositoryGitDirectory = Join-Path $localRepository ".git"

    if (Test-Path -LiteralPath $repositoryGitDirectory -PathType Container) {
        # Use ProcessStartInfo for Git. Windows PowerShell 5.1 can report
        # misleading native exit codes when stderr is redirected in a pipeline.
        $rootResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "rev-parse", "--show-toplevel"
        )
        if ($rootResult.ExitCode -ne 0) {
            $detail = ([string]$rootResult.StandardError).Trim()
            throw "The existing folder is not a readable Git working tree: $localRepository. Git exit code: $($rootResult.ExitCode). $detail"
        }

        $reportedRoot = ([string]$rootResult.StandardOutput).Trim()
        $expectedRoot = [IO.Path]::GetFullPath($localRepository).TrimEnd([IO.Path]::DirectorySeparatorChar)
        $resolvedReportedRoot = [IO.Path]::GetFullPath($reportedRoot).TrimEnd([IO.Path]::DirectorySeparatorChar)
        if (-not [string]::Equals(
            $resolvedReportedRoot,
            $expectedRoot,
            [StringComparison]::OrdinalIgnoreCase
        )) {
            throw "Git resolved an unexpected working-tree root. Expected '$expectedRoot', received '$reportedRoot'."
        }

        $remoteResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "remote", "get-url", "origin"
        )
        if ($remoteResult.ExitCode -ne 0) {
            $detail = ([string]$remoteResult.StandardError).Trim()
            throw "Could not read the origin URL of the existing configuration repository. Git exit code: $($remoteResult.ExitCode). $detail"
        }

        $remoteUrl = ([string]$remoteResult.StandardOutput).Trim()
        if ($remoteUrl.EndsWith("/", [StringComparison]::Ordinal)) {
            $remoteUrl = $remoteUrl.Substring(0, $remoteUrl.Length - 1)
        }
        $normalizedRemote = $remoteUrl
        if ($normalizedRemote.EndsWith(".git", [StringComparison]::OrdinalIgnoreCase)) {
            $normalizedRemote = $normalizedRemote.Substring(0, $normalizedRemote.Length - 4)
        }
        $allowedRemotes = @(
            "https://github.com/lvukrsn/vscode-settings",
            "http://github.com/lvukrsn/vscode-settings",
            "git@github.com:lvukrsn/vscode-settings"
        )
        if ($normalizedRemote -notin $allowedRemotes) {
            throw "The repository at '$localRepository' has an unexpected origin URL: '$remoteUrl'. Expected the public lvukrsn/vscode-settings repository."
        }

        $branchResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "branch", "--show-current"
        )
        if ($branchResult.ExitCode -ne 0) {
            $detail = ([string]$branchResult.StandardError).Trim()
            throw "Could not read the branch of the existing configuration repository: $localRepository (git exit code $($branchResult.ExitCode)). $detail"
        }

        $currentBranch = ([string]$branchResult.StandardOutput).Trim()
        if ([string]::IsNullOrWhiteSpace($currentBranch)) {
            throw "The existing configuration repository is in a detached-HEAD state. Check out '$repositoryBranch' before rerunning the installer."
        }
        if ($currentBranch -ne $repositoryBranch) {
            throw "A repository already exists at $localRepository on branch '$currentBranch'. Expected '$repositoryBranch'. Move it or choose another directory."
        }

        $statusResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "status", "--porcelain"
        )
        if ($statusResult.ExitCode -ne 0) {
            $detail = ([string]$statusResult.StandardError).Trim()
            throw "Could not inspect the existing configuration repository: $localRepository (git exit code $($statusResult.ExitCode)). $detail"
        }

        $workingTreeChanges = ([string]$statusResult.StandardOutput).Trim()
        if (-not [string]::IsNullOrWhiteSpace($workingTreeChanges)) {
            throw ("The existing configuration repository has local changes. Commit or move them before rerunning the installer: {0}{1}{2}" -f $localRepository, [Environment]::NewLine, $workingTreeChanges)
        }

        Write-Stage "Updating the existing public configuration repository"

        $fetchResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "fetch", "--depth", "1", "origin", $repositoryBranch
        )
        if (-not [string]::IsNullOrWhiteSpace($fetchResult.StandardOutput)) {
            Write-Host $fetchResult.StandardOutput.TrimEnd()
        }
        if (-not [string]::IsNullOrWhiteSpace($fetchResult.StandardError)) {
            Write-Host $fetchResult.StandardError.TrimEnd() -ForegroundColor DarkGray
        }
        if ($fetchResult.ExitCode -ne 0) {
            throw "Could not fetch the latest public configuration branch '$repositoryBranch' (git exit code $($fetchResult.ExitCode))."
        }

        $resetResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
            "-C", $localRepository, "reset", "--hard", ("origin/" + $repositoryBranch)
        )
        if (-not [string]::IsNullOrWhiteSpace($resetResult.StandardOutput)) {
            Write-Host $resetResult.StandardOutput.TrimEnd()
        }
        if (-not [string]::IsNullOrWhiteSpace($resetResult.StandardError)) {
            Write-Host $resetResult.StandardError.TrimEnd() -ForegroundColor DarkGray
        }
        if ($resetResult.ExitCode -ne 0) {
            throw "Could not update the existing configuration repository to origin/$repositoryBranch (git exit code $($resetResult.ExitCode))."
        }

        return $localRepository
    }

    if (Test-Path -LiteralPath $localRepository) {
        throw "The destination exists but is not a Git repository: $localRepository. Move it before continuing."
    }

    Write-Stage "Cloning the public configuration repository"

    $parent = Split-Path -Parent $localRepository
    New-Item -ItemType Directory -Path $parent -Force | Out-Null

    $cloneResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @(
        "clone", "--progress", "--depth", "1", "--branch", $repositoryBranch,
        "--single-branch", $repositoryUrl, $localRepository
    )
    if (-not [string]::IsNullOrWhiteSpace($cloneResult.StandardOutput)) {
        Write-Host $cloneResult.StandardOutput.TrimEnd()
    }
    if (-not [string]::IsNullOrWhiteSpace($cloneResult.StandardError)) {
        Write-Host $cloneResult.StandardError.TrimEnd() -ForegroundColor DarkGray
    }
    if ($cloneResult.ExitCode -ne 0) {
        if (Test-Path -LiteralPath $localRepository) {
            Remove-Item -LiteralPath $localRepository -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw "Could not clone the public GitHub repository: $repositoryUrl (git exit code $($cloneResult.ExitCode))."
    }

    if (-not (Test-Path -LiteralPath (Join-Path $localRepository ".git") -PathType Container)) {
        throw "Git clone did not produce the expected repository."
    }

    return $localRepository
}

function Assert-RepositoryPowerShellSyntax {
    param([Parameter(Mandatory = $true)][string]$RepositoryRoot)

    # Parse every PowerShell entry point in the repository before installing
    # large external components, including the offline preparation/validation path.
    $scriptsToValidate = @(
        "install-all.ps1",
        "setup.ps1",
        "sync.ps1",
        "Prepare-OfflineKit.ps1",
        "Test-OfflineKit.ps1",
        "install-offline.ps1",
        "workspace\build-msvc.ps1"
    )

    foreach ($relativePath in $scriptsToValidate) {
        $scriptPath = Join-Path $RepositoryRoot $relativePath
        if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
            throw "Required PowerShell script is missing: $scriptPath"
        }

        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile(
            $scriptPath,
            [ref]$tokens,
            [ref]$parseErrors
        )

        if ($parseErrors -and $parseErrors.Count -gt 0) {
            $errorDetails = ($parseErrors | ForEach-Object {
                "line $($_.Extent.StartLineNumber): $($_.Message)"
            }) -join [Environment]::NewLine

            throw "PowerShell syntax validation failed for '$relativePath':$([Environment]::NewLine)$errorDetails"
        }

        Write-Host ("PowerShell syntax verified: {0}" -f $relativePath) -ForegroundColor Green
    }
}

try {
    Write-Stage "MosPolytech complete online installer"
    Write-Host "The installer downloads software directly from official providers."
    Write-Host "No OfflineKit, USB drive, winget or preinstalled Git is required."
    Write-Host "Log: $logPath"

    Assert-SupportedWindowsX64

    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        Write-Host "No WorkspacePath supplied. Existing polytech_lab folders will be detected automatically; otherwise only the user environment is configured."
    }
    elseif (-not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
        throw "WorkspacePath must point to a CMake project root: $WorkspacePath"
    }

    if (-not (Install-GitForWindows)) {
        return
    }

    $gitBashPath = Get-GitBashPath
    if (-not $gitBashPath) {
        throw "Git for Windows is installed, but Git Bash could not be located."
    }

    $gitBashDirectory = Split-Path -Parent $gitBashPath
    $gitRoot = Split-Path -Parent $gitBashDirectory
    if ((Split-Path -Leaf $gitRoot) -ieq "usr") {
        $gitRoot = Split-Path -Parent $gitRoot
    }

    $gitCommandDirectory = Join-Path $gitRoot "cmd"
    $gitBinDirectory = Join-Path $gitRoot "bin"
    $env:Path = (@($gitCommandDirectory, $gitBinDirectory, $env:Path) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Unique) -join ";"

    $gitExeCandidates = @(
        (Join-Path $gitRoot "cmd\git.exe"),
        (Join-Path $gitRoot "bin\git.exe")
    )
    $gitExePath = $gitExeCandidates |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1

    if (-not $gitExePath) {
        throw "Git for Windows was found at '$gitRoot', but git.exe is missing from its cmd/bin directories. Check the Git installation."
    }

    $script:gitExePath = (Resolve-Path -LiteralPath $gitExePath).Path

    $gitVersionResult = Invoke-MosPolytechProcess -ExecutablePath $script:gitExePath -Arguments @("--version")
    if ($gitVersionResult.ExitCode -ne 0) {
        $gitDiagnostic = ([string]$gitVersionResult.StandardError).Trim()
        throw "Git could not be started successfully (exit code $($gitVersionResult.ExitCode)). $gitDiagnostic"
    }
    $gitVersionLines = ([string]$gitVersionResult.StandardOutput) -split "\r?\n"
    $gitVersionLine = $gitVersionLines |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1
    if ([string]::IsNullOrWhiteSpace($gitVersionLine)) {
        throw "Git returned an empty version string: $script:gitExePath"
    }
    Write-Host ("Detected Git: {0}" -f $gitVersionLine) -ForegroundColor Green

    # Resolve curl.exe without adding Git's private runtime directories to PATH.
    # Git for Windows 2.56+ moved its MINGW64 runtime to UCRT64.
    $curlExePath = $null
    $curlCommand = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curlCommand -and $curlCommand.Source -and (Test-Path -LiteralPath $curlCommand.Source -PathType Leaf)) {
        $curlExePath = (Resolve-Path -LiteralPath $curlCommand.Source).Path
    }

    if (-not $curlExePath) {
        $gitBashPath = Get-GitBashPath
        if ($gitBashPath) {
            $gitBashDirectory = Split-Path -Parent $gitBashPath
            $gitRoot = Split-Path -Parent $gitBashDirectory
            if ((Split-Path -Leaf $gitRoot) -ieq "usr") {
                $gitRoot = Split-Path -Parent $gitRoot
            }

            foreach ($relativePath in @(
                "ucrt64\bin\curl.exe",
                "mingw64\bin\curl.exe",
                "usr\bin\curl.exe",
                "bin\curl.exe"
            )) {
                $candidate = Join-Path $gitRoot $relativePath
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $curlExePath = (Resolve-Path -LiteralPath $candidate).Path
                    break
                }
            }
        }
    }

    if (-not $curlExePath) {
        throw "curl.exe was not found in Windows or the Git for Windows runtime directories. Git installation succeeded, but its bundled curl could not be located."
    }

    $env:MOSPOLYTECH_CURL_PATH = $curlExePath
    $curlVersionResult = Invoke-MosPolytechCurl -ExecutablePath $curlExePath -Arguments @("--version")
    if ($curlVersionResult.ExitCode -ne 0) {
        $curlError = ([string]$curlVersionResult.StandardError).Trim()
        if ([string]::IsNullOrWhiteSpace($curlError)) {
            $curlError = "No diagnostic output was returned."
        }
        throw "The detected curl.exe could not start (exit code $($curlVersionResult.ExitCode)): $curlError"
    }

    $curlVersionOutput = $curlVersionResult.StandardOutput -split "\r?\n" |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1
    if (-not $curlVersionOutput) {
        throw "curl.exe exited successfully but did not return its version: $curlExePath"
    }
    Write-Host "Detected download tool: $curlVersionOutput ($curlExePath)" -ForegroundColor Green

    $repositoryResult = @(Get-LocalRepository)
    if ($repositoryResult.Count -ne 1 -or $repositoryResult[0] -isnot [string]) {
        $resultTypes = @($repositoryResult | ForEach-Object {
            if ($null -eq $_) { "<null>" } else { $_.GetType().FullName }
        }) -join ", "
        throw "Get-LocalRepository must return exactly one string path. Received $($repositoryResult.Count) pipeline item(s): $resultTypes. Native command output must be sent to the host, not returned from the function."
    }

    $resolvedRepository = $repositoryResult[0]
    if ([string]::IsNullOrWhiteSpace($resolvedRepository) -or
        -not (Test-Path -LiteralPath $resolvedRepository -PathType Container)) {
        throw "Get-LocalRepository returned an invalid repository path: '$resolvedRepository'"
    }

    Write-Stage "Validating the downloaded PowerShell setup scripts"
    Assert-RepositoryPowerShellSyntax -RepositoryRoot $resolvedRepository

    Install-VSCode

    $codeDirectory = Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin"
    $env:Path = (@($codeDirectory, $env:Path) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Unique) -join ";"

    if (-not (Get-VSCodeCliPath)) {
        throw "VS Code was installed but its CLI could not be located."
    }

    $buildToolsPath = Install-VisualStudioBuildTools
    if (-not $buildToolsPath) {
        return
    }

    Write-Stage "Applying clangd, extensions and shared VS Code configuration"

    $setupScript = Join-Path $resolvedRepository "setup.ps1"
    if (-not (Test-Path -LiteralPath $setupScript -PathType Leaf)) {
        throw "setup.ps1 is missing from the cloned repository."
    }

    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        & $setupScript
    }
    else {
        & $setupScript -WorkspacePath $WorkspacePath
    }

    if (-not $?) {
        throw "The shared VS Code configuration did not complete successfully."
    }

    Write-Host ""
    Write-Host "MOSPOLYTECH ENVIRONMENT INSTALLED SUCCESSFULLY." -ForegroundColor Green
    Write-Host "Installed or verified: Git for Windows, VS Code, a Visual Studio C++ toolchain (existing Visual Studio instance or standalone Build Tools), MSVC x64/x86, Windows SDK, CMake, Ninja, clangd and repository extensions."
    Write-Host "The shared settings, keybindings and Git Bash terminal profile have been applied."
    Write-Host "Repository clone: $resolvedRepository"
    if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
        Write-Host "No project source code was copied. To configure a lab project later, run:"
        Write-Host ('  .\setup.ps1 -WorkspacePath "D:\path\to\polytech_lab"')
    }
    Write-Host "Installation log: $logPath"
}
catch {
    Write-Host ""
    Write-Host ("INSTALLATION FAILED: {0}" -f $_.Exception.Message) -ForegroundColor Red
    Write-Host "Review the transcript before retrying: $logPath" -ForegroundColor Yellow
    throw
}
finally {
    if ($transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
}
