[CmdletBinding()]
param(
    [ValidateSet("portable", "main-pc", "laptop")]
    [string]$Profile = "portable",

    [string]$WorkspacePath,

    [switch]$InstallExtensions
)

$ErrorActionPreference = "Stop"

$repoRoot = $PSScriptRoot
$syncScript = Join-Path $repoRoot "sync.ps1"

if (-not (Test-Path -LiteralPath $syncScript -PathType Leaf)) {
    throw "sync.ps1 was not found: $syncScript"
}

# By convention, keep polytech_lab beside vscode-settings. Also support the
# standard source\\repos location when the settings repository is elsewhere.
if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
    $candidatePaths = @(
        (Join-Path (Split-Path -Parent $repoRoot) "polytech_lab"),
        (Join-Path $HOME "source\\repos\\polytech_lab")
    ) | Select-Object -Unique

    foreach ($candidate in $candidatePaths) {
        if (Test-Path -LiteralPath (Join-Path $candidate "CMakeLists.txt") -PathType Leaf) {
            $WorkspacePath = (Resolve-Path -LiteralPath $candidate).Path
            break
        }
    }
}

if ([string]::IsNullOrWhiteSpace($WorkspacePath)) {
    throw @"
Could not automatically locate the polytech_lab project.
Clone it beside this repository or pass its path explicitly:
  .\\setup.ps1 -WorkspacePath "D:\\Projects\\polytech_lab"
"@
}

if (-not (Test-Path -LiteralPath (Join-Path $WorkspacePath "CMakeLists.txt") -PathType Leaf)) {
    throw "WorkspacePath must point to the polytech_lab project root: $WorkspacePath"
}

$syncParameters = @{
    Profile = $Profile
    WorkspacePath = (Resolve-Path -LiteralPath $WorkspacePath).Path
}

if ($InstallExtensions) {
    $syncParameters["InstallExtensions"] = $true
}

Write-Host "Applying VS Code profile '$Profile'..."
Write-Host "Project workspace: $($syncParameters.WorkspacePath)"

& $syncScript @syncParameters

