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

# Install a pinned official clangd release and verify its publisher-provided SHA-256 digest.
$clangdVersion = "23.1.0"
$clangdArchiveUrl = "https://github.com/clangd/clangd/releases/download/$clangdVersion/clangd-windows-$clangdVersion.zip"
$clangdArchiveSha256 = "23412a240756a162e7b98a282f36aa2a23a88db5ce16a0cbc4fef7253768c810"
$clangdInstallRoot = Join-Path $env:LOCALAPPDATA "Programs\clangd\$clangdVersion"
$clangdExe = Join-Path $clangdInstallRoot "bin\clangd.exe"
$clangdBuiltinIncludes = Join-Path $clangdInstallRoot "lib\clang\23\include"
$clangdIsValid = $false

if (
    (Test-Path -LiteralPath $clangdExe -PathType Leaf) -and
    (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container)
) {
    $installedClangdVersion = (& $clangdExe --version 2>&1 | Select-Object -First 1)
    $clangdIsValid = ($installedClangdVersion -match "clangd version $([regex]::Escape($clangdVersion))(\s|$)")
}

if (-not $clangdIsValid) {
    $curlCommand = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if (-not $curlCommand) {
        throw "curl.exe was not found. It is required to download the pinned clangd release."
    }

    $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-clangd-" + [guid]::NewGuid().ToString("N"))
    $archivePath = Join-Path $temporaryRoot "clangd-windows-$clangdVersion.zip"
    $extractPath = Join-Path $temporaryRoot "extracted"
    New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null

    try {
        Write-Host "Downloading official clangd $clangdVersion..."
        & $curlCommand.Source -fL --retry 2 --connect-timeout 20 --max-time 900 -o $archivePath $clangdArchiveUrl
        if ($LASTEXITCODE -ne 0) {
            throw "clangd download failed with curl exit code $LASTEXITCODE."
        }

        $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
        if (-not [string]::Equals($actualSha256, $clangdArchiveSha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "clangd archive SHA-256 mismatch. Expected $clangdArchiveSha256, received $actualSha256."
        }

        Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
        $sourceExecutable = Get-ChildItem -LiteralPath $extractPath -Filter "clangd.exe" -File -Recurse |
            Select-Object -First 1

        if (-not $sourceExecutable) {
            throw "The verified clangd archive did not contain clangd.exe."
        }

        $sourceRoot = Split-Path -Parent (Split-Path -Parent $sourceExecutable.FullName)

        if (Test-Path -LiteralPath $clangdInstallRoot) {
            $backupPath = "$clangdInstallRoot.incomplete-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            Move-Item -LiteralPath $clangdInstallRoot -Destination $backupPath
        }

        New-Item -ItemType Directory -Path $clangdInstallRoot -Force | Out-Null
        Copy-Item -Path (Join-Path $sourceRoot "*") -Destination $clangdInstallRoot -Recurse -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporaryRoot) {
            Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
        }
    }
}

if (
    (-not (Test-Path -LiteralPath $clangdExe -PathType Leaf)) -or
    (-not (Test-Path -LiteralPath $clangdBuiltinIncludes -PathType Container))
) {
    throw "clangd installation is incomplete: expected clangd.exe and builtin headers under $clangdInstallRoot"
}

$clangdVersionOutput = (& $clangdExe --version 2>&1 | Select-Object -First 1)
if ($clangdVersionOutput -notmatch "clangd version $([regex]::Escape($clangdVersion))(\s|$)") {
    throw "Unexpected clangd binary version: $clangdVersionOutput"
}

Write-Host "Detected clangd: $clangdVersionOutput"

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

# Resolve Git Bash for every device profile. Git Bash is the default integrated
# terminal on the main PC, laptop, and portable profile; do not hardcode its path.
$gitBashPath = $null
$gitCommand = Get-Command "git.exe" -ErrorAction SilentlyContinue

if ($gitCommand -and $gitCommand.Source) {
    $searchDirectory = Split-Path -Parent $gitCommand.Source

    for ($depth = 0; $depth -lt 8 -and -not [string]::IsNullOrWhiteSpace($searchDirectory); $depth++) {
        foreach ($relativePath in @("bash.exe", "bin\bash.exe", "usr\bin\bash.exe")) {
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
        if ([string]::IsNullOrWhiteSpace($parentDirectory) -or $parentDirectory -eq $searchDirectory) {
            break
        }
        $searchDirectory = $parentDirectory
    }
}

if (-not $gitBashPath) {
    throw "Git Bash was not found. Install Git for Windows and ensure git.exe is available on PATH."
}

$terminalProfiles = $mergedSettings["terminal.integrated.profiles.windows"]
if (-not $terminalProfiles) {
    throw "The shared VS Code settings do not define Windows terminal profiles."
}

$gitBashProperty = $terminalProfiles.PSObject.Properties["Git Bash"]
if (-not $gitBashProperty) {
    throw "The shared VS Code settings do not define the Git Bash terminal profile."
}

$gitBashProperty.Value | Add-Member -MemberType NoteProperty -Name "path" -Value $gitBashPath -Force
$mergedSettings["terminal.integrated.defaultProfile.windows"] = "Git Bash"

Write-Host "Detected Git Bash: $gitBashPath"

# Inject toolchain paths detected on this computer.
$mergedSettings["cmake.cmakePath"] = $cmakePath
$mergedSettings["cmake.ninjaPath"] = $ninjaPath
$mergedSettings["C_Cpp.default.compilerPath"] = $compilerPath
$mergedSettings["clangd.path"] = $clangdExe
$mergedSettings["clangd.arguments"] = @(
    "--background-index",
    "--query-driver=$compilerPath"
)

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

    # Prepare the root C++20 and nested SeaBattle C++17 compilation databases.
    # This configures CMake only; it does not compile or link programs.
    $windowsPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
        $windowsPowerShellCommand = Get-Command "powershell.exe" -ErrorAction SilentlyContinue
        if ($windowsPowerShellCommand) {
            $windowsPowerShell = $windowsPowerShellCommand.Source
        }
    }
    if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
        throw "Windows PowerShell was not found; cannot prepare CMake compilation databases."
    }

    Write-Host "Preparing root CMake compilation database..."
    & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly
    if ($LASTEXITCODE -ne 0) {
        throw "Root CMake configuration failed with exit code $LASTEXITCODE."
    }

    $seaBattleProject = Join-Path $WorkspacePath "lab10_sea_battle"
    if (Test-Path -LiteralPath (Join-Path $seaBattleProject "CMakeLists.txt") -PathType Leaf) {
        Write-Host "Preparing SeaBattle C++17 compilation database..."
        & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $buildPowerShellTarget -ConfigureOnly -SeaBattle
        if ($LASTEXITCODE -ne 0) {
            throw "SeaBattle CMake configuration failed with exit code $LASTEXITCODE."
        }
    }

    Write-Host "Applied workspace configuration to: $vscodeTarget"
    Write-Host "Applied universal Build Tools launcher to: $buildScriptTarget"
    Write-Host "Applied PowerShell build orchestrator to: $buildPowerShellTarget"
}

if ($InstallExtensions) {
    # Find VS Code's CLI even when its bin directory is not on PATH.
    $codeCommandPath = $null
    $codeCommand = Get-Command "code" -ErrorAction SilentlyContinue
    if ($codeCommand -and $codeCommand.Source) {
        $codeCommandPath = $codeCommand.Source
    }

    if (-not $codeCommandPath) {
        $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
        $codeCandidates = @(
            (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\bin\code.cmd"),
            (Join-Path $env:ProgramFiles "Microsoft VS Code\bin\code.cmd"),
            (Join-Path $programFilesX86 "Microsoft VS Code\bin\code.cmd")
        )

        foreach ($candidate in $codeCandidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $codeCommandPath = $candidate
                break
            }
        }
    }

    if (-not $codeCommandPath) {
        throw "VS Code CLI was not found. Add 'code' to PATH or install VS Code before installing extensions."
    }

    $installedExtensionLines = @(& $codeCommandPath --list-extensions --show-versions 2>$null)
    $installedExtensionIds = @(
        $installedExtensionLines |
            ForEach-Object { ($_ -split "@")[0].Trim().ToLowerInvariant() }
    )

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    foreach ($extensionId in (Get-Content -LiteralPath $extensionsFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") })) {
        if ($installedExtensionIds -contains $extensionId.ToLowerInvariant()) {
            Write-Host "Extension already installed: $extensionId"
            continue
        }

        # Pin the two essential C++ extensions and install from a validated local VSIX.
        if ($extensionId -eq "llvm-vs-code-extensions.vscode-clangd") {
            $extensionPublisher = "llvm-vs-code-extensions"
            $extensionName = "vscode-clangd"
            $extensionVersion = "0.6.0"
        }
        elseif ($extensionId -eq "ms-vscode.cpptools") {
            # Keep the native Windows debugger available even though clangd is the language server.
            $extensionPublisher = "ms-vscode"
            $extensionName = "cpptools"
            $extensionVersion = "1.35.6"
        }
        else {
            Write-Host "Installing extension: $extensionId"
            & $codeCommandPath --install-extension $extensionId
            if ($LASTEXITCODE -eq 0) {
                $installedExtensionIds += $extensionId.ToLowerInvariant()
            }
            else {
                Write-Warning "Marketplace installation failed for $extensionId (exit code $LASTEXITCODE). Re-run setup when the connection is available."
            }
            continue
        }

        $extensionUrl = "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/$extensionPublisher/vsextensions/$extensionName/$extensionVersion/vspackage"
        $curlCommand = Get-Command "curl.exe" -ErrorAction SilentlyContinue
        if (-not $curlCommand) {
            throw "curl.exe was not found; cannot download the pinned VS Code extension $extensionId."
        }

        $temporaryRoot = Join-Path $env:TEMP ("vscode-settings-vsix-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $temporaryRoot -Force | Out-Null
        $downloadPath = Join-Path $temporaryRoot "extension.download"
        $vsixPath = Join-Path $temporaryRoot "extension.vsix"
        $unpackedPath = Join-Path $temporaryRoot "extension-unpacked.vsix"

        try {
            Write-Host "Downloading $extensionId@$extensionVersion..."
            & $curlCommand.Source -fL --compressed --retry 2 --connect-timeout 20 --max-time 1800 -o $downloadPath $extensionUrl
            if ($LASTEXITCODE -ne 0) {
                throw "Download failed for $extensionId (curl exit code $LASTEXITCODE)."
            }

            $stream = [System.IO.File]::OpenRead($downloadPath)
            try {
                $signature = New-Object byte[] 2
                [void]$stream.Read($signature, 0, 2)
            }
            finally {
                $stream.Dispose()
            }

            if ($signature[0] -eq 0x1F -and $signature[1] -eq 0x8B) {
                $inputStream = [System.IO.File]::OpenRead($downloadPath)
                $outputStream = [System.IO.File]::Create($unpackedPath)
                try {
                    $gzip = New-Object System.IO.Compression.GZipStream(
                        $inputStream,
                        [System.IO.Compression.CompressionMode]::Decompress
                    )
                    try {
                        $gzip.CopyTo($outputStream)
                    }
                    finally {
                        $gzip.Dispose()
                    }
                }
                finally {
                    $outputStream.Dispose()
                    $inputStream.Dispose()
                }
                $vsixPath = $unpackedPath
            }
            else {
                Copy-Item -LiteralPath $downloadPath -Destination $vsixPath -Force
            }

            $archive = [System.IO.Compression.ZipFile]::OpenRead($vsixPath)
            try {
                $packageEntry = $archive.GetEntry("extension/package.json")
                $manifestEntry = $archive.GetEntry("extension.vsixmanifest")
                $contentTypesEntry = $archive.GetEntry("[Content_Types].xml")
                if (-not $packageEntry -or -not $manifestEntry -or -not $contentTypesEntry) {
                    throw "Downloaded VSIX for $extensionId is missing required package files."
                }

                $reader = New-Object System.IO.StreamReader($packageEntry.Open())
                try {
                    $extensionPackage = $reader.ReadToEnd() | ConvertFrom-Json
                }
                finally {
                    $reader.Dispose()
                }

                if (
                    $extensionPackage.publisher -ne $extensionPublisher -or
                    $extensionPackage.name -ne $extensionName -or
                    $extensionPackage.version -ne $extensionVersion
                ) {
                    throw "Downloaded VSIX identity/version does not match the pinned extension $extensionId@$extensionVersion."
                }
            }
            finally {
                $archive.Dispose()
            }

            & $codeCommandPath --install-extension $vsixPath --force
            if ($LASTEXITCODE -ne 0) {
                throw "VS Code failed to install $extensionId from the verified local VSIX (exit code $LASTEXITCODE)."
            }

            $installedExtensionIds += $extensionId.ToLowerInvariant()
            Write-Host "Installed $extensionId@$extensionVersion"
        }
        finally {
            if (Test-Path -LiteralPath $temporaryRoot) {
                Remove-Item -LiteralPath $temporaryRoot -Recurse -Force
            }
        }
    }
}

Write-Host "Done. Restart VS Code or run 'Developer: Reload Window' to reload the configuration."
