# Universal VS Code + MSVC + clangd setup

This repository contains one shared Windows configuration for the MosPolytech C++ labs. There are no per-device profiles: the same `setup.ps1` entry point detects the local environment and applies the same configuration on every supported computer.

## Installation modes

There are three installation paths:

- **One-command online install (recommended for a clean PC):** run the GitHub launcher below. It installs Git for Windows, VS Code, Visual Studio 2026 Build Tools, MSVC x64/x86, the Windows 11 SDK, CMake, Ninja, clangd, all repository extensions, and the shared settings. It downloads directly from the official providers; no prebuilt OfflineKit or USB drive is needed.
- **Existing toolchain setup:** run `setup.ps1` on a computer that already has Git, VS Code, and a complete Visual Studio Build Tools C++ toolchain. This path does not install Build Tools.
- **Offline setup:** prepare a complete OfflineKit once on an internet-connected Windows computer, copy it to an external drive, then run `install.bat` on a clean Windows x64 computer. The target computer installs from local files and does not need internet access.

## What the configuration does

1. Detects Visual Studio Build Tools and selects the newest complete MSVC x64 toolset by validating its compiler, linker, runtime library, and headers.
2. Installs or uses the pinned official clangd 23.1.0 release and verifies its SHA-256 digest.
3. Installs all extensions listed in `extensions.txt`. The required clangd extension 0.6.0 and Microsoft C/C++ 1.35.6 are verified before active settings change.
4. Creates a `clangd-msvc.cmd` launcher beside clangd. It initializes the selected MSVC environment through `VsDevCmd.bat` so clangd can find MSVC standard library headers. After installation, clangd and its headers run locally without internet access.
5. Applies shared user settings, keybindings, themes, and Git Bash as the default integrated terminal.
6. Applies workspace files and prepares C++20 and SeaBattle C++17 compilation databases when a `polytech_lab` workspace is supplied. CMake configuration is performed; programs are not compiled.
7. Backs up existing user and workspace configuration before replacement and restores it if configuration application fails.
8. Does not copy or modify project source code. Sign in to GitHub and Copilot separately on each computer.

Existing VS Code `settings.json`, `keybindings.json`, and workspace `.vscode` files are backed up under `%USERPROFILE%\VSCode-Settings-Backups\<timestamp>` before replacement. The shared user settings and keybindings are authoritative, so add personal preferences to this repository if they should be reproduced on every device.

The repository never stores project source code, build output, caches, downloaded toolchain binaries, passwords, authentication tokens, VS Code global storage, or session databases. Sign in to GitHub and Copilot separately on each computer.

## Requirements

- Windows 11 x64 or newer and an internet connection for the online installer.
- The one-command installer must be run from an elevated Windows PowerShell 5.1 window. It does not require Git, VS Code, `winget`, or Visual Studio to be preinstalled.
- The repository is private. The person installing the environment must have read access to it and a fine-grained GitHub token scoped to this repository with **Contents: Read-only** permission. The token is entered securely and is not written to disk.
- Visual Studio Build Tools downloads the selected MSVC x64/x86, Windows 11 SDK 10.0.26100, CMake, Ninja, and `VsDevCmd.bat` directly from Microsoft. The full Visual Studio IDE is not installed.
- The online Build Tools installation downloads several gigabytes and needs sufficient free disk space. The offline mode instead requires preparing the full layout in advance.

## One-command online installation on a clean Windows 11 PC

This is the recommended path when the target computer has internet access. It installs the entire development environment directly on the target computer; it does not create or copy an OfflineKit.

1. Add the friend’s GitHub account as a collaborator with **Read** access to this private repository.
2. On that account, create a fine-grained personal access token restricted to this repository with **Contents: Read-only** permission. Do not use a token with write or administration permissions.
3. On the clean computer, open **Windows PowerShell as Administrator**. Paste the following block. PowerShell asks for the token using a secure prompt; the token is used only in memory for the initial download and private Git clone.

```powershell
$ErrorActionPreference = "Stop"
$repository = "lvukrsn/vscode-settings"
$branch = "feature/one-click-offline-kit"

$secureToken = Read-Host "GitHub fine-grained token (Contents: Read-only)" -AsSecureString
$tokenPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)
$bootstrapPath = Join-Path $env:TEMP "MosPolytech-Install-All.ps1"

try {
    $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($tokenPointer)
    $headers = @{
        Authorization = "Bearer $token"
        Accept = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
    }

    $uri = "https://api.github.com/repos/$repository/contents/install-all.ps1?ref=$branch"
    $response = Invoke-RestMethod -Uri $uri -Headers $headers
    $scriptBytes = [Convert]::FromBase64String(($response.content -replace "\s", ""))
    [IO.File]::WriteAllBytes($bootstrapPath, $scriptBytes)

    $env:MOSPOLYTECH_GITHUB_TOKEN = $token
    & $bootstrapPath
    if (-not $?) {
        throw "The MosPolytech installer returned an error."
    }
}
finally {
    Remove-Item Env:MOSPOLYTECH_GITHUB_TOKEN -ErrorAction SilentlyContinue
    if ($tokenPointer -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($tokenPointer)
    }
    $token = $null
}
```

The installer then:

- downloads and verifies the official Git for Windows and VS Code installers;
- clones this private repository into `%USERPROFILE%\source\repos\vscode-settings`;
- downloads and installs Visual Studio 2026 Build Tools with MSVC, Windows SDK 10.0.26100, CMake, and Ninja directly from Microsoft;
- runs `setup.ps1` to install the pinned clangd release, all extensions in `extensions.txt`, Git Bash as the VS Code terminal, and the shared user settings/keybindings.

No source project is copied. If the target computer already has a `polytech_lab` folder in one of the standard locations, setup detects it automatically. Otherwise, user-level settings and tools are installed, and a project can be configured later with `setup.ps1 -WorkspacePath "D:\Projects\polytech_lab"`.

If the Git installer requests a restart before the repository has been cloned, restart Windows and repeat the launcher block above. If Visual Studio Setup requests a restart, restart Windows and run `%USERPROFILE%\source\repos\vscode-settings\install-all.ps1` again from an elevated PowerShell window. The script detects already installed components and continues with the remaining configuration. The installation log is saved under `%LOCALAPPDATA%\MosPolytech\InstallLogs`.

The one-command installer requires the friend to have access to the private repository. If you need a no-token public installer, the repository (or a separate public bootstrap repository) must be made public deliberately; do not embed a personal access token in a script.

## Offline one-click deployment

Prepare the complete offline kit on an internet-connected Windows x64 computer. All extensions from `extensions.txt` must already be installed in its VS Code profile.

Open an elevated PowerShell window and run:

```powershell
.\Prepare-OfflineKit.ps1 -OutputPath "D:\MosPolytech-OfflineKit"
```

The script downloads the VS Code and Git installers, the pinned clangd archive, the installed VSIX versions, and a Visual Studio Build Tools offline layout. It verifies signatures and hashes, then writes `offline-manifest.json`. The Visual Studio layout can be several gigabytes; choose a drive with ample free space and keep the folder path short.

The builder automatically runs `Test-OfflineKit.ps1` after packaging. It checks every payload hash, installer signature, clangd headers, and VSIX package identity, and removes its temporary extraction folder. The verified payload is kept because it is the actual offline installer set needed by the target computer. To rerun the consolidated checks later:

```powershell
.\Test-OfflineKit.ps1 -KitPath "D:\MosPolytech-OfflineKit"
```

On the clean target computer, copy the complete kit folder to an external drive and run `install.bat`. Confirm UAC prompts. If Build Tools reports that a restart is required, restart Windows and run `install.bat` again to finish the configuration. The Visual Studio layout is copied to a stable per-user path under `%LOCALAPPDATA%\MosPolytech\BuildToolsLayout` and should not be moved afterwards.

For a disposable kit created only for testing, use a short path such as `C:\Temp\MosPolytech-OfflineKit-Test-01`. After successful verification, remove it with:

```powershell
.\Test-OfflineKit.ps1 -KitPath "C:\Temp\MosPolytech-OfflineKit-Test-01" -DeleteTestKit
```

Temporary extraction files created by the test script are always removed. A failed verification preserves the test kit for diagnosis. Incomplete output created by the builder is removed automatically after a build or validation failure.

## First-time setup

### Get this repository

The repository is private. The GitHub account used on the computer must have read access.

If Git is already installed:

```powershell
New-Item -ItemType Directory -Force "$HOME\source\repos" | Out-Null
Set-Location "$HOME\source\repos"
git clone --branch feature/one-click-offline-kit https://github.com/lvukrsn/vscode-settings.git
```

If Git is not installed yet, open this repository in a browser while signed in to GitHub, choose **Code → Download ZIP**, extract the archive, and open PowerShell in the extracted `vscode-settings` folder. The setup script will install Git for Windows.

### Run the setup

```powershell
Set-Location "$HOME\source\repos\vscode-settings"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\setup.ps1"
```

If you extracted a ZIP, run the second command from the extracted folder instead. When Git for Windows is installed, its installer may request UAC administrator approval.

If `polytech_lab` is located at `$HOME\source\repos\polytech_lab` or beside `vscode-settings`, the script detects it automatically. Otherwise, it skips workspace configuration. You can later rerun setup and pass a project path explicitly:

```powershell
.\setup.ps1 -WorkspacePath "D:\Projects\polytech_lab"
```

### Install missing C++ components

For an existing installation that uses `setup.ps1) directly, Visual Studio Build Tools must already contain the C++ build tools workload, MSVC x64/x86 build tools, the Windows 11 SDK, and **C++ CMake tools for Windows**. For a clean computer, use `install-all.ps1`; it installs those components automatically. For **offline setup**, they are installed from the prepared local layout.

## C++ language tooling

- **clangd 23.1.0** provides completion, signature help, navigation, live diagnostics, background indexing, and Quick Fix actions. On Windows, it starts through the generated MSVC launcher, which initializes the selected Build Tools environment and makes MSVC standard library headers available.
- The root CMake project uses C++20. The independent `lab10_sea_battle` project uses C++17. clangd uses the nearest `build/compile_commands.json`.
- **Microsoft C/C++** remains installed for the native Windows debugger (`cppvsdbg`). Its IntelliSense engine and diagnostics are disabled in this workspace so clangd is the only C++ language server.
- CMake automatic configure-on-open/edit is disabled. The shared build launcher owns configuration and preserves a build directory if its toolchain marker does not match.

## Build and run

Open the `polytech_lab` folder in VS Code.

- `Alt+Q` builds and starts the active root C++ program.
- `CMake: Build all` builds the root labs.
- `SeaBattle: Build Server` builds the SeaBattle server.
- `SeaBattle: Build Tests` builds the SeaBattle tests.

## Updating

When using a Git clone:

```powershell
git -C "$HOME\source\repos\vscode-settings" pull
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$HOME\source\repos\vscode-settings\setup.ps1"
```

Run the same setup command after changing computers or updating this repository. Existing VS Code settings are backed up on every run.
