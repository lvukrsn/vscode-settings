# Universal VS Code + MSVC + clangd setup

This repository contains one shared Windows configuration for the MosPolytech C++ labs. There are no per-device profiles: the same `setup.ps1` entry point detects the local environment and applies the same configuration on every supported computer.

## Installation modes

There are three installation paths:

- **One-command online install (recommended):** run the public GitHub launcher below. It installs Git for Windows and VS Code, then detects and reuses an existing Visual Studio installation. If its C++ toolchain is incomplete, the installer adds MSVC x64/x86, the Windows 11 SDK, CMake, and Ninja to that same Visual Studio instance. If Visual Studio is absent, it installs standalone Visual Studio Build Tools. It then installs clangd, all repository extensions, and the shared settings.
- **Existing toolchain setup:** run `setup.ps1` on a computer that already has Git, VS Code, and a complete Visual Studio C++ toolchain. This path configures VS Code but does not install or modify Visual Studio components.
- **Offline setup:** prepare a complete OfflineKit once on an internet-connected Windows computer, copy it to an external drive, then run `install.bat` on a Windows 11 x64 computer. The target computer installs from local files and does not need internet access.

## What the configuration does

1. Detects MSVC in any Visual Studio edition (Community, Professional, Enterprise, or Build Tools) and selects a complete x64 toolset by validating its compiler, linker, runtime library, and headers.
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
- Run the one-command online installer from **Windows PowerShell as Administrator**. It does not require Git, VS Code, winget, or Visual Studio to be preinstalled.
- This repository is public; no GitHub account, personal access token, or repository invitation is needed to download the installer.
- If Visual Studio is already installed, the installer reuses that instance and adds only the missing C++ components. It does not uninstall or replace the Visual Studio IDE.
- If Visual Studio is not installed, the installer adds standalone Visual Studio Build Tools with MSVC x64/x86, Windows SDK 10.0.26100, CMake, Ninja, and `VsDevCmd.bat`. The full Visual Studio IDE is not installed in this case.
- Visual Studio Setup downloads several gigabytes and needs sufficient free disk space. The offline mode instead requires preparing the full layout in advance.

## One-command online installation on a Windows 11 PC

This is the recommended path when the target computer has internet access. It does not create or copy an OfflineKit. It also works when Visual Studio is already installed.

Open **Windows PowerShell as Administrator** and paste this block:

```powershell
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$branch = "feature/one-click-offline-kit"
$uri = "https://raw.githubusercontent.com/lvukrsn/vscode-settings/$branch/install-all.ps1"
$bootstrapPath = Join-Path $env:TEMP "MosPolytech-Install-All.ps1"

Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $bootstrapPath

& $bootstrapPath
if (-not $?) {
    throw "The MosPolytech installer returned an error."
}
```

The public launcher requires no GitHub login, token, or preinstalled Git. It downloads the signed Git and VS Code installers, clones this public repository, and then:

- **If Visual Studio is already installed:** checks the existing instance. If MSVC, the Windows SDK, CMake, or Ninja are missing, it modifies that same Visual Studio installation using the official Visual Studio Installer. It does not uninstall or replace the IDE.
- **If Visual Studio is not installed:** installs standalone Visual Studio Build Tools with the required C++ components.
- Installs the pinned clangd release and all extensions in `extensions.txt`.
- Applies the shared VS Code settings, keybindings, and Git Bash as the integrated terminal.
- Detects a `polytech_lab` project in the standard locations and configures it when found. No project source code is downloaded or modified.

Visual Studio Setup may show its own progress window. Do not close it. If the Git installer requests a restart before the repository has been cloned, restart Windows and repeat the launcher block above. If Visual Studio Setup requests a restart, restart Windows and run `%USERPROFILE%\source\repos\vscode-settings\install-all.ps1` again from an elevated PowerShell window. The installer detects already installed components and continues. Logs are saved under `%LOCALAPPDATA%\MosPolytech\InstallLogs`.

The one-command installer installs VS Code alongside Visual Studio; it does not remove Visual Studio. The IDE can remain installed, while VS Code becomes the configured editor for the shared C++ workflow.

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

### Recommended: install the complete environment

Use the **One-command online installation** section above. It is the recommended option for a new computer or for a computer where Visual Studio is already installed. No manual Git clone or GitHub token is required.

### Manual configuration for an existing toolchain

If Git, VS Code, and a complete Visual Studio C++ toolchain are already installed, you can clone the public repository and run only the VS Code configuration:

```powershell
New-Item -ItemType Directory -Force "$HOME\source\repos" | Out-Null
Set-Location "$HOME\source\repos"
git clone --branch feature/one-click-offline-kit https://github.com/lvukrsn/vscode-settings.git
Set-Location "$HOME\source\repos\vscode-settings"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\setup.ps1"
```

This manual path does not install or modify Visual Studio components. For a computer that needs MSVC, the Windows SDK, CMake, or Ninja, use `install-all.ps1` instead.

If `polytech_lab` is located at `$HOME\source\repos\polytech_lab` or beside `vscode-settings`, the script detects it automatically. Otherwise, user-level settings are configured and workspace-specific files are skipped. To configure a project explicitly:

```powershell
.\setup.ps1 -WorkspacePath "D:\Projects\polytech_lab"
```

### Install missing C++ components

The recommended `install-all.ps1` command detects an existing Visual Studio edition and adds the C++ build tools workload, MSVC x64/x86, Windows SDK, and **C++ CMake tools for Windows** to that instance. If Visual Studio is absent, it installs standalone Visual Studio Build Tools. For **offline setup**, these components are installed from the prepared local layout.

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
