param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("main-pc", "laptop")]
    [string]$Profile,

    [string]$WorkspacePath,

    [switch]$InstallExtensions
)

$ErrorActionPreference = "Stop"

$repoRoot = $PSScriptRoot
$userSource = Join-Path $repoRoot "user"
$machineRoot = Join-Path $repoRoot "machines"
$machineFile = Join-Path $machineRoot "$Profile.json"
$buildScriptSource = Join-Path $machineRoot "$Profile.build-msvc.bat"
$workspaceSource = Join-Path $repoRoot "workspace"
$extensionsFile = Join-Path $repoRoot "extensions.txt"

if (-not (Test-Path -LiteralPath $machineFile)) {
    throw "Machine profile not found: $machineFile"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath $WorkspacePath -PathType Container)) {
    throw "Workspace folder does not exist: $WorkspacePath"
}

if ($WorkspacePath -and -not (Test-Path -LiteralPath $buildScriptSource -PathType Leaf)) {
    throw "Machine-specific build script not found: $buildScriptSource"
}

$commonSettings = Get-Content -LiteralPath (Join-Path $userSource "settings.json") -Raw | ConvertFrom-Json
$machineSettings = Get-Content -LiteralPath $machineFile -Raw | ConvertFrom-Json

# Merge common settings first; machine-specific values take precedence.
$mergedSettings = [ordered]@{}

foreach ($property in $commonSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

foreach ($property in $machineSettings.PSObject.Properties) {
    $mergedSettings[$property.Name] = $property.Value
}

# Validate the generated JSON before touching the current VS Code profile.
$settingsJson = $mergedSettings | ConvertTo-Json -Depth 20
$null = $settingsJson | ConvertFrom-Json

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

    foreach ($fileName in @("settings.json", "tasks.json", "launch.json", "c_cpp_properties.json")) {
        Copy-Item -LiteralPath (Join-Path $workspaceSource $fileName) -Destination (Join-Path $vscodeTarget $fileName) -Force
    }

    Copy-Item -LiteralPath $buildScriptSource -Destination $buildScriptTarget -Force

    Write-Host "Applied workspace configuration to: $vscodeTarget"
    Write-Host "Applied machine-specific build launcher: $buildScriptTarget"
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
