#requires -Version 5.1
[CmdletBinding()]
param([string]$KitPath, [switch]$DeleteTestKit)
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$scratchRoot = Join-Path $env:TEMP ('MosPolytech-OfflineKit-Verification-' + [guid]::NewGuid().ToString('N'))
$passed = 0
$failed = 0
$verificationSucceeded = $false
$failures = [System.Collections.Generic.List[string]]::new()

function Pass([string]$Message) {
    $script:passed++
    Write-Host ('PASS  ' + $Message) -ForegroundColor Green
}
function Fail([string]$Message) {
    $script:failed++
    $script:failures.Add($Message)
    Write-Host ('FAIL  ' + $Message) -ForegroundColor Red
}

try {
    Write-Host '=== MosPolytech OfflineKit consolidated verification ===' -ForegroundColor Cyan
    $required = @('setup.ps1','sync.ps1','Test-OfflineKit.ps1','install-offline.ps1','install.bat','extensions.txt','README.md','user/settings.json','user/keybindings.json','workspace/settings.json','workspace/c_cpp_properties.json','workspace/build-msvc.bat','workspace/build-msvc.ps1','workspace/generic/settings.json','workspace/generic/tasks.json','workspace/generic/launch.json','workspace/generic/build-active-cpp.ps1')
    $isOfflineKitRoot = Test-Path -LiteralPath (Join-Path $repoRoot 'offline-manifest.json') -PathType Leaf
    if ($isOfflineKitRoot) {
        $required += @('offline-manifest.json','Prepare-OfflineKit.ps1')
    }
    else {
        $required += @('install-all.ps1','Prepare-OfflineKit.ps1','Test-Repository.ps1','.github/workflows/validation.yml')
    }
    foreach ($relative in $required) {
        if (Test-Path -LiteralPath (Join-Path $repoRoot $relative)) { Pass ('Repository file: ' + $relative) }
        else { Fail ('Repository file missing: ' + $relative) }
    }
    $powerShellFiles = @(Get-ChildItem -LiteralPath $repoRoot -Filter '*.ps1' -File -Recurse | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })
    foreach ($file in $powerShellFiles) {
        $tokens = $null; $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
        if ($parseErrors.Count -eq 0) { Pass ('PowerShell syntax: ' + $file.Name) }
        else { foreach ($parseError in $parseErrors) { Fail ('Syntax ' + $file.Name + ' line ' + $parseError.Extent.StartLineNumber + ': ' + $parseError.Message) } }
    }
    $bat = Get-Content -LiteralPath (Join-Path $repoRoot 'install.bat') -Raw
    $installer = Get-Content -LiteralPath (Join-Path $repoRoot 'install-offline.ps1') -Raw
    $setup = Get-Content -LiteralPath (Join-Path $repoRoot 'setup.ps1') -Raw
    $sync = Get-Content -LiteralPath (Join-Path $repoRoot 'sync.ps1') -Raw
    $builder = Get-Content -LiteralPath (Join-Path $repoRoot 'Prepare-OfflineKit.ps1') -Raw
    $checks = @(
        [pscustomobject]@{ Text = $bat; Token = 'install-offline.ps1'; Label = 'BAT entry point' },
        [pscustomobject]@{ Text = $bat; Token = '3010'; Label = 'BAT restart-required handling' },
        [pscustomobject]@{ Text = $installer; Token = '--noWeb'; Label = 'Build Tools offline mode' },
        [pscustomobject]@{ Text = $installer; Token = '/LOADINF='; Label = 'Git unattended options' },
        [pscustomobject]@{ Text = $setup; Token = 'OfflineRoot'; Label = 'Setup offline parameter' },
        [pscustomobject]@{ Text = $sync; Token = 'OfflineRoot'; Label = 'Sync offline parameter' },
        [pscustomobject]@{ Text = $sync; Token = 'Using local clangd archive from the offline kit.'; Label = 'Local clangd source' },
        [pscustomobject]@{ Text = $sync; Token = 'Installing offline extension:'; Label = 'Local extension source' },
        [pscustomobject]@{ Text = $sync; Token = 'clangd.useScriptAsExecutable'; Label = 'clangd MSVC wrapper' },
        [pscustomobject]@{ Text = (Get-Content -LiteralPath $PSCommandPath -Raw); Token = '--verify'; Label = 'Visual Studio layout verification' }
    )
    foreach ($check in $checks) {
        if ($check.Text.Contains($check.Token)) { Pass $check.Label }
        else { Fail ($check.Label + ' missing token: ' + $check.Token) }
    }
    $components = @('Microsoft.VisualStudio.Component.VC.Tools.x86.x64','Microsoft.VisualStudio.Component.VC.CMake.Project','Microsoft.VisualStudio.Component.Windows11SDK.26100')
    foreach ($component in $components) {
        if ($builder.Contains($component) -and $installer.Contains($component)) { Pass ('Build Tools component: ' + $component) }
        else { Fail ('Build Tools component is inconsistent: ' + $component) }
    }

    $forbiddenOfflineNetworkTokens = @('https://','http://','Invoke-WebRequest','Invoke-RestMethod','curl.exe','winget')
    foreach ($token in $forbiddenOfflineNetworkTokens) {
        if ($installer.Contains($token)) { Fail ('Offline installer contains a network dependency: ' + $token) }
    }
    if ($installer.Contains('https://') -or $installer.Contains('Invoke-WebRequest') -or $installer.Contains('Invoke-RestMethod') -or $installer.Contains('curl.exe') -or $installer.Contains('winget')) {
        Fail 'Offline installation script must not use web downloads or package managers.'
    }
    else {
        Pass 'Offline installer has no direct network/package-manager dependency'
    }

    $gitDiff = Get-Command 'git.exe' -ErrorAction SilentlyContinue
    if ($gitDiff -and (Test-Path -LiteralPath (Join-Path $repoRoot '.git'))) {
        & $gitDiff.Source -C $repoRoot diff --check
        if ($LASTEXITCODE -eq 0) { Pass 'git diff --check' }
        else { Fail 'git diff --check' }
    }

    if ($KitPath) {
        $kitRoot = (Resolve-Path -LiteralPath $KitPath).Path
        $manifestPath = Join-Path $kitRoot 'offline-manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'KitPath has no offline-manifest.json.' }
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($manifest.schemaVersion -ne 1 -or $manifest.architecture -ne 'x64') { throw 'Unsupported offline kit manifest.' }
        New-Item -ItemType Directory -Path $scratchRoot -Force | Out-Null
        foreach ($entry in $manifest.files) {
            $relative = $entry.path.Replace('/', [IO.Path]::DirectorySeparatorChar)
            $path = [IO.Path]::GetFullPath((Join-Path $kitRoot $relative))
            if (-not $path.StartsWith($kitRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw ('Manifest path escapes kit: ' + $entry.path) }
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw ('Missing payload: ' + $entry.path) }
            $item = Get-Item -LiteralPath $path
            if ($item.Length -ne [long]$entry.size) { throw ('Size mismatch: ' + $entry.path) }
            $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            if (-not [string]::Equals($hash, [string]$entry.sha256, [StringComparison]::OrdinalIgnoreCase)) { throw ('Hash mismatch: ' + $entry.path) }
        }
        Pass ('Payload integrity: ' + $manifest.files.Count + ' files')
        foreach ($record in @($manifest.vscodeInstaller, $manifest.gitInstaller)) {
            $path = Join-Path $kitRoot $record.file.Replace('/', [IO.Path]::DirectorySeparatorChar)
            $sig = Get-AuthenticodeSignature -LiteralPath $path
            if ($sig.Status -ne [System.Management.Automation.SignatureStatus]::Valid) { throw ('Invalid signature: ' + $record.file) }
        }
        Pass 'VS Code and Git installer signatures'
        $layoutPath = Join-Path $kitRoot $manifest.visualStudioBuildTools.layout.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $vsInstaller = Join-Path $layoutPath 'vs_BuildTools.exe'
        if (-not (Test-Path -LiteralPath $vsInstaller -PathType Leaf)) { throw 'Build Tools layout bootstrapper is missing.' }
        $sig = Get-AuthenticodeSignature -LiteralPath $vsInstaller
        if ($sig.Status -ne [System.Management.Automation.SignatureStatus]::Valid) { throw 'Build Tools bootstrapper signature is invalid.' }
        Pass 'Build Tools layout bootstrapper signature'
        $requiredLayoutFiles = @("Catalog.json", "ChannelManifest.json", "response.json")
        foreach ($requiredLayoutFile in $requiredLayoutFiles) {
            if (-not (Test-Path -LiteralPath (Join-Path $layoutPath $requiredLayoutFile) -PathType Leaf)) {
                throw ("Build Tools layout metadata is missing: " + $requiredLayoutFile)
            }
        }
        $packagesPath = $layoutPath
        if (-not (Test-Path -LiteralPath $packagesPath -PathType Container)) { throw "Build Tools packages directory is missing." }
        $packageFiles = @(Get-ChildItem -LiteralPath $packagesPath -File -Recurse -Force)
        if ($packageFiles.Count -lt 10) { throw "Build Tools layout contains too few package files." }
        $packageBytes = [long](($packageFiles | Measure-Object -Property Length -Sum).Sum)
        if ($packageBytes -lt 256MB) { throw "Build Tools offline payload is smaller than 256 MB." }
        & $vsInstaller --layout $layoutPath --verify --wait --quiet
        if ($LASTEXITCODE -ne 0) { throw "Visual Studio Build Tools layout verification failed." }
        Pass ("Complete Build Tools layout: {0} files, {1:N2} GB" -f $packageFiles.Count, ($packageBytes / 1GB))
        $clangdArchive = Join-Path $kitRoot $manifest.clangd.file.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $clangdExtract = Join-Path $scratchRoot 'clangd'
        Expand-Archive -LiteralPath $clangdArchive -DestinationPath $clangdExtract -Force
        $clangdExe = Get-ChildItem -LiteralPath $clangdExtract -Filter 'clangd.exe' -File -Recurse | Select-Object -First 1
        if (-not $clangdExe) { throw 'clangd.exe is missing from the archive.' }
        $clangdRoot = Split-Path -Parent (Split-Path -Parent $clangdExe.FullName)
        if (-not (Test-Path (Join-Path $clangdRoot 'lib/clang/23/include') -PathType Container)) { throw 'clangd built-in headers are missing.' }
        # Capture the complete native output before selecting its first line.
        # Early termination of a native pipeline can close the stdout pipe and
        # cause an otherwise successful process to report exit code -1.
        $versionOutputLines = @(& $clangdExe.FullName --version 2>&1)
        $versionExitCode = $LASTEXITCODE
        $version = ($versionOutputLines | Select-Object -First 1)
        if ($versionExitCode -ne 0 -or
            $version -notmatch ('clangd version ' + [regex]::Escape([string]$manifest.clangd.version))) {
            throw ('Unexpected clangd version or process exit code (' + $versionExitCode + '): ' + $version)
        }
        Pass ('clangd archive and headers: ' + $manifest.clangd.version)
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        foreach ($extension in $manifest.extensions) {
            $path = Join-Path $kitRoot $extension.file.Replace('/', [IO.Path]::DirectorySeparatorChar)
            $archive = [IO.Compression.ZipFile]::OpenRead($path)
            try {
                $entry = $archive.GetEntry('extension/package.json')
                if (-not $entry) { throw ('VSIX package.json missing: ' + $extension.id) }
                $reader = New-Object IO.StreamReader($entry.Open())
                try { $package = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
                $packageId = $package.publisher + '.' + $package.name
                if ($packageId -ine $extension.id -or [string]$package.version -ne [string]$extension.version) { throw ('VSIX identity mismatch: ' + $extension.id) }
            } finally { $archive.Dispose() }
        }
        Pass ('VSIX package identity: ' + $manifest.extensions.Count + ' extensions')
    }

    if ($DeleteTestKit) {
        if (-not $KitPath) { throw '-DeleteTestKit requires -KitPath.' }
        $allowedTempRoots = @(
            [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\'),
            'C:\Temp'
        )
        $kitFull = [IO.Path]::GetFullPath($KitPath).TrimEnd('\')
        $kitParent = [IO.Path]::GetDirectoryName($kitFull).TrimEnd('\')
        $isAllowedTempPath = $false
        foreach ($root in $allowedTempRoots) {
            if ([string]::Equals($kitParent, $root, [StringComparison]::OrdinalIgnoreCase)) {
                $isAllowedTempPath = $true
                break
            }
        }
        if (-not $isAllowedTempPath -or (Split-Path -Leaf $kitFull) -notlike 'MosPolytech-OfflineKit-Test-*') {
            throw 'Safety guard: deletion is limited to direct MosPolytech-OfflineKit-Test-* child folders of TEMP or C:\Temp.'
        }
    }
    if ($failed -gt 0) { throw ($failed.ToString() + ' check(s) failed.') }
    Write-Host ('VERIFICATION PASSED: ' + $passed + ' checks.') -ForegroundColor Green
    $script:verificationSucceeded = $true
}
catch {
    Write-Host ('VERIFICATION FAILED: ' + $_.Exception.Message) -ForegroundColor Red
    $failures | ForEach-Object { Write-Host (' - ' + $_) -ForegroundColor Red }
    throw
}
finally {
    if (Test-Path -LiteralPath $scratchRoot) {
        Remove-Item -LiteralPath $scratchRoot -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host ('Removed temporary verification files: ' + $scratchRoot) -ForegroundColor DarkGray
    }
    if ($DeleteTestKit -and $KitPath -and $script:verificationSucceeded) {
        $kitFull = [IO.Path]::GetFullPath($KitPath).TrimEnd('\')
        if (Test-Path -LiteralPath $kitFull) {
            Remove-Item -LiteralPath $kitFull -Recurse -Force
            Write-Host ('Removed temporary test OfflineKit: ' + $kitFull) -ForegroundColor DarkGray
        }
    }
}
