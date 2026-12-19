#requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()

function Pass([string]$Message) {
    $script:passed++
    Write-Host ("PASS  " + $Message) -ForegroundColor Green
}

function Fail([string]$Message) {
    $script:failed++
    $script:failures.Add($Message)
    Write-Host ("FAIL  " + $Message) -ForegroundColor Red
}

function Assert-Contains {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$Value,
        [Parameter(Mandatory = $true)][string]$Description
    )
    if ($Text.Contains($Value)) { Pass $Description }
    else { Fail ($Description + " (missing: " + $Value + ")") }
}

Write-Host "=== MosPolytech repository validation ===" -ForegroundColor Cyan

$requiredFiles = @(
    "README.md",
    "extensions.txt",
    "install-all.ps1",
    "install.bat",
    "setup.ps1",
    "sync.ps1",
    "install-offline.ps1",
    "Prepare-OfflineKit.ps1",
    "Test-OfflineKit.ps1",
    "workspace\build-msvc.ps1",
    "workspace\generic\build-active-cpp.ps1",
    "workspace\generic\launch.json",
    "workspace\generic\tasks.json",
    "user\settings.json",
    "workspace\settings.json",
    ".github\workflows\validation.yml"
)
foreach ($relative in $requiredFiles) {
    if (Test-Path -LiteralPath (Join-Path $repoRoot $relative) -PathType Leaf) {
        Pass ("Required file: " + $relative)
    }
    else {
        Fail ("Required file missing: " + $relative)
    }
}

$powerShellFiles = @(Get-ChildItem -LiteralPath $repoRoot -Filter "*.ps1" -File -Recurse |
    Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })
foreach ($file in $powerShellFiles) {
    $tokens = $null
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
        $file.FullName,
        [ref]$tokens,
        [ref]$parseErrors
    )
    if ($parseErrors.Count -eq 0) {
        Pass ("PowerShell syntax: " + $file.FullName.Substring($repoRoot.Length).TrimStart('\'))
    }
    else {
        foreach ($parseError in $parseErrors) {
            Fail ("PowerShell syntax " + $file.Name + " line " + $parseError.Extent.StartLineNumber + ": " + $parseError.Message)
        }
    }
}

$jsonFiles = @(Get-ChildItem -LiteralPath $repoRoot -Filter "*.json" -File -Recurse |
    Where-Object { $_.Name -ne "keybindings.json" -and $_.FullName -notmatch '[\\/]\.git[\\/]' })
foreach ($file in $jsonFiles) {
    try {
        $null = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
        Pass ("JSON syntax: " + $file.FullName.Substring($repoRoot.Length).TrimStart('\'))
    }
    catch {
        Fail ("JSON syntax " + $file.FullName + ": " + $_.Exception.Message)
    }
}

$keybindingsPath = Join-Path $repoRoot "user\keybindings.json"
if (Test-Path -LiteralPath $keybindingsPath -PathType Leaf) {
    try {
        $keybindings = Get-Content -LiteralPath $keybindingsPath -Raw
        $keybindings = [regex]::Replace($keybindings, '(?m)^\s*//.*(?:\r?\n|$)', '')
        $null = $keybindings | ConvertFrom-Json
        Pass "JSONC syntax: user/keybindings.json"
    }
    catch {
        Fail ("JSONC syntax user/keybindings.json: " + $_.Exception.Message)
    }
}

$installAllPath = Join-Path $repoRoot "install-all.ps1"
$installAll = Get-Content -LiteralPath $installAllPath -Raw
$offlinePath = Join-Path $repoRoot "install-offline.ps1"
$offline = Get-Content -LiteralPath $offlinePath -Raw
$setup = Get-Content -LiteralPath (Join-Path $repoRoot "setup.ps1") -Raw
$sync = Get-Content -LiteralPath (Join-Path $repoRoot "sync.ps1") -Raw
$genericBuild = Get-Content -LiteralPath (Join-Path $repoRoot "workspace\generic\build-active-cpp.ps1") -Raw
$batch = Get-Content -LiteralPath (Join-Path $repoRoot "install.bat") -Raw
$extensions = @(Get-Content -LiteralPath (Join-Path $repoRoot "extensions.txt") |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith("#") })

Assert-Contains -Text $installAll -Value '$repositoryBranch = "main"' -Description "Online installer clones the stable main branch"
Assert-Contains -Text $installAll -Value '$localRepository = Join-Path $cacheRoot "repository"' -Description "Installer repository is isolated in LocalAppData"
Assert-Contains -Text $installAll -Value '"merge", "--ff-only"' -Description "Installer cache updates use fast-forward-only merge"
if ($installAll -match 'reset\s+["'']?--hard') { Fail "Online installer must not hard-reset a repository" }
else { Pass "Online installer contains no destructive hard reset" }
if ($installAll -match 'source\\repos\\vscode-settings') { Fail "Online installer must not use the user's development clone path" }
else { Pass "Online installer does not target the user's development clone" }
Assert-Contains -Text $installAll -Value '$version.Build -lt 19045' -Description "Online installer requires Windows 10 22H2 or Windows 11"
Assert-Contains -Text $offline -Value '[string]$WorkspacePath' -Description "Offline installer accepts WorkspacePath"
if ($offline -match 'polytech_lab') { Fail "Offline installer must not hardcode a project folder name" }
else { Pass "Offline installer does not hardcode a project folder" }
Assert-Contains -Text $batch -Value '%*' -Description "Batch entry point forwards all parameters"
Assert-Contains -Text $sync -Value 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' -Description "Workspace preflight validates the MSVC C++ component"
Assert-Contains -Text $setup -Value '$detectedWindowsVersion.Build -lt 19045' -Description "Setup enforces the same Windows 10 baseline"
Assert-Contains -Text $genericBuild -Value '$variablesToReset = @(' -Description "Generic builds clear inherited Visual Studio environment variables"
Assert-Contains -Text $genericBuild -Value 'set "VSCMD_VER="' -Description "Generic builds initialize a fresh MSVC command environment"

if ($extensions -contains "llvm-vs-code-extensions.vscode-clangd" -and
    $extensions -contains "ms-vscode.cpptools") {
    Pass "Required C++ extensions are declared"
}
else {
    Fail "clangd and Microsoft C/C++ must be declared in extensions.txt"
}
if ($extensions -contains "ms-vscode.cpptools-extension-pack") {
    Fail "C/C++ extension pack must not be installed after the pinned cpptools version"
}
else {
    Pass "Extension list does not contain a pack that can replace pinned cpptools"
}

if ($failed -gt 0) {
    Write-Host ""
    Write-Host ("VALIDATION FAILED: {0} failure(s), {1} passed." -f $failed, $passed) -ForegroundColor Red
    $failures | ForEach-Object { Write-Host (" - " + $_) -ForegroundColor Red }
    exit 1
}

Write-Host ""
Write-Host ("VALIDATION PASSED: {0} checks." -f $passed) -ForegroundColor Green
exit 0
