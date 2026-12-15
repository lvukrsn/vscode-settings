param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("portable", "main-pc", "laptop")]
    [string]$Profile,

    [string]$WorkspacePath,

    [switch]$InstallExtensions
)

$ErrorActionPreference = "Stop"

$repoRoot = $PSScriptRoot
$userSource = Join-Path $repoRoot "user"
$machineFile = Join-Path (Join-Path $repoRoot "machines") "$Profile.json"
$workspaceSource = Join-Path $repoRoot "workspace"
$buildScriptSource = Join-Path $workspaceSource "build-msvc.bat"
$buildPowerShellSource = Join-Path $workspaceSource "build-msvc.ps1"
$extensionsFile = Join-Path $repoRoot "extensions.txt"

if (-not (Test-Path -LiteralPath $machineFile -PathType Leaf)) {
    throw "Machine profile not found: $machineFile"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath $WorkspacePath -PathType Container)) {
    throw "Workspace folder does not exist: $WorkspacePath"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
    throw "WorkspacePath must point to the polytech_lab project root (CMakeLists.txt was not found): $WorkspacePath"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath $buildScriptSource -PathType Leaf)) {
    throw "Shared build launcher not found: $buildScriptSource"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath $buildPowerShellSource -PathType Leaf)) {
    throw "PowerShell build orchestrator not found: $buildPowerShellSource"
}

# Detect a standalone Visual Studio Build Tools installation.
# The same logic works on both computers regardless of the installation directory or toolset version.
$vswherePath = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"

if (-not (Test-Path -LiteralPath $vswherePath -PathType Leaf)) {
    throw "vswhere.exe was not found. Install Visual Studio Build Tools with the C++ workload first."
}

$buildToolsPath = (& $vswherePath -latest -products Microsoft.VisualStudio.Product.BuildTools -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)

if ([string]::IsNullOrWhiteSpace($buildToolsPath)) {
    throw "No Visual Studio Build Tools installation with the MSVC x64/x86 component was found."
}

$buildToolsPath = $buildToolsPath.Trim()
$cmakePath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
$ninjaPath = Join-Path $buildToolsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
$vsDevCmdPath = Join-Path $buildToolsPath "Common7\Tools\VsDevCmd.bat"
$msvcRoot = Join-Path $buildToolsPath "VC\Tools\MSVC"

foreach ($requiredPath in @($cmakePath, $ninjaPath, $vsDevCmdPath)) {
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
        throw "A required Build Tools component is missing: $requiredPath. Modify Build Tools and add C++ CMake tools."
    }
}

if (-not (Test-Path -LiteralPath $msvcRoot -PathType Container)) {
    throw "MSVC toolset directory was not found: $msvcRoot"
}

$toolsetDirectory = Get-ChildItem -LiteralPath $msvcRoot -Directory |
    Sort-Object { [version]$_.Name } -Descending |
    Select-Object -First 1

if (-not $toolsetDirectory) {
    throw "No MSVC toolset version was found in: $msvcRoot"
}

$compilerPath = Join-Path $toolsetDirectory.FullName "bin\Hostx64\x64\cl.exe"

if (-not (Test-Path -LiteralPath $compilerPath -PathType Leaf)) {
    throw "MSVC compiler was not found: $compilerPath"
}

$msvcLibraryPath = Join-Path $toolsetDirectory.FullName "lib\x64"
if (-not (Test-Path -LiteralPath (Join-Path $msvcLibraryPath "msvcrtd.lib") -PathType Leaf)) {
    throw "MSVC x64 debug libraries are missing. Modify Build Tools and install the MSVC x64/x86 build tools component."
}

$sdkIncludeRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\Include"
$sdkDirectory = Get-ChildItem -LiteralPath $sdkIncludeRoot -Directory |
    Where-Object { $_.Name -match '^10\.0\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Name } -Descending |
    Select-Object -First 1

if (-not $sdkDirectory) {
    throw "No Windows 10/11 SDK include directory was found under: $sdkIncludeRoot"
}

$sdkVersion = $sdkDirectory.Name
$sdkLibraryRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\Lib\$sdkVersion"
foreach ($sdkLibraryPath in @((Join-Path $sdkLibraryRoot "ucrt\x64"), (Join-Path $sdkLibraryRoot "um\x64"))) {
    if (-not (Test-Path -LiteralPath $sdkLibraryPath -PathType Container)) {
        throw "Windows SDK x64 library directory is missing: $sdkLibraryPath"
    }
}

Write-Host "Detected Build Tools: $buildToolsPath"
Write-Host "Detected MSVC: $($toolsetDirectory.Name)"
Write-Host "Detected Windows SDK: $sdkVersion"

$commonSettings = Get-Content -LiteralPath (Join-Path $userSource "settings.json") -Raw | ConvertFrom-Json
$machineSettings = Get-Content -LiteralPath $machineFile -Raw | ConvertFrom-Json

# Merge common preferences first; machine-specific preferences take precedence.
$mergedSettings = [ordered]@{}

foreach ($property in $commonSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

foreach ($property in $machineSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

# Resolve Git Bash dynamically for the laptop profile instead of assuming
# Git for Windows is installed in C:\\Program Files\\Git.
if ($Profile -eq "laptop") {
    $gitBashPath = $null
    $gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue

    if ($gitCommand) {
        $searchDirectory = Split-Path -Parent $gitCommand.Source

        for ($depth = 0; $depth -lt 6 -and -not [string]::IsNullOrWhiteSpace($searchDirectory); $depth++) {
            foreach ($relativePath in @("bash.exe", "bin\\bash.exe", "usr\\bin\\bash.exe")) {
                $candidate = Join-Path $searchDirectory $relativePath

                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $gitBashPath = (Resolve-Path -LiteralPath $candidate).Path
                    break
                }
            }

            if ($gitBashPath) {
                break
            }

            $parentDirectory = Split-Path -Parent $searchDirectory
            if ($parentDirectory -eq $searchDirectory) {
                break
            }
            $searchDirectory = $parentDirectory
        }
    }

    if (-not $gitBashPath) {
        throw "Git Bash was not found. Install Git for Windows or use the portable profile."
    }

    $terminalProfiles = $mergedSettings["terminal.integrated.profiles.windows"]
    $gitBashProperty = $terminalProfiles.PSObject.Properties["Git Bash"]
    if (-not $gitBashProperty) {
        throw "The laptop profile does not define a Git Bash terminal profile."
    }

    $gitBashProperty.Value | Add-Member -MemberType NoteProperty -Name "path" -Value $gitBashPath -Force
}

# Inject toolchain paths detected on this computer.
$mergedSettings["cmake.cmakePath"] = $cmakePath
$mergedSettings["cmake.ninjaPath"] = $ninjaPath
$mergedSettings["C_Cpp.default.compilerPath"] = $compilerPath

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

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$backupRoot = Join-Path $env:USERPROFILE "VSCode-Settings-Backups\$timestamp"
$userTarget = Join-Path $env:APPDATA "Code\User"

New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
New-Item -ItemType Directory -Path $userTarget -Force | Out-Null

foreach ($fileName in @("settings.json", "keybindings.json")) {
    $currentFile = Join-Path $userTarget $fileName

    if (Test-Path -LiteralPath $currentFile) {
        Copy-Item -LiteralPath $currentFile -Destination (Join-Path $backupRoot $fileName)
    }
}

Set-Content -LiteralPath (Join-Path $userTarget "settings.json") -Value $settingsJson -Encoding UTF8
Copy-Item -LiteralPath (Join-Path $userSource "keybindings.json") -Destination (Join-Path $userTarget "keybindings.json") -Force

Write-Host "Applied shared VS Code user settings for profile: $Profile"
Write-Host "Backup created at: $backupRoot"

if ($WorkspacePath) {
    $vscodeTarget = Join-Path $WorkspacePath ".vscode"
    $workspaceBackup = Join-Path $backupRoot "workspace"

    if (Test-Path -LiteralPath $vscodeTarget) {
        New-Item -ItemType Directory -Path $workspaceBackup -Force | Out-Null
        Copy-Item -LiteralPath $vscodeTarget -Destination (Join-Path $workspaceBackup ".vscode") -Recurse -Force
    }

    $buildScriptTarget = Join-Path $WorkspacePath "build-msvc.bat"

    if (Test-Path -LiteralPath $buildScriptTarget) {
        New-Item -ItemType Directory -Path $workspaceBackup -Force | Out-Null
        Copy-Item -LiteralPath $buildScriptTarget -Destination (Join-Path $workspaceBackup "build-msvc.bat") -Force
    }

    New-Item -ItemType Directory -Path $vscodeTarget -Force | Out-Null

    foreach ($fileName in @("settings.json", "tasks.json", "launch.json")) {
        Copy-Item -LiteralPath (Join-Path $workspaceSource $fileName) -Destination (Join-Path $vscodeTarget $fileName) -Force
    }

    Set-Content -LiteralPath (Join-Path $vscodeTarget "c_cpp_properties.json") -Value $cppPropertiesJson -Encoding UTF8
    Copy-Item -LiteralPath $buildScriptSource -Destination $buildScriptTarget -Force
    $buildPowerShellTarget = Join-Path $vscodeTarget "build-msvc.ps1"
    Copy-Item -LiteralPath $buildPowerShellSource -Destination $buildPowerShellTarget -Force

    Write-Host "Applied workspace configuration to: $vscodeTarget"
    Write-Host "Applied universal Build Tools launcher to: $buildScriptTarget"
    Write-Host "Applied PowerShell build orchestrator to: $buildPowerShellTarget"
}

if ($InstallExtensions) {
    $codeCommand = Get-Command "code" -ErrorAction SilentlyContinue

    if (-not $codeCommand) {
        Write-Warning "The 'code' command was not found in PATH. Skipping extension installation."
    }
    else {
        Get-Content -LiteralPath $extensionsFile |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith("#") } |
            ForEach-Object {
                Write-Host "Installing extension: $_"
                & $codeCommand.Source --install-extension $_ --force

                if ($LASTEXITCODE -ne 0) {
                    Write-Warning "Extension installation returned exit code $LASTEXITCODE for $_"
                }
            }
    }
}

Write-Host "Done. Restart VS Code or run 'Developer: Reload Window' to reload the configuration."
