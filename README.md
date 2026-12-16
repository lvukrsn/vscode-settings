# Universal VS Code + MSVC + clangd setup

This repository contains one shared Windows configuration for the MosPolytech C++ labs. There are no per-device profiles: the same `setup.ps1` entry point detects the local environment and applies the same configuration on every supported computer.

## What `setup.ps1` does

1. Detects Visual Studio Code and Git Bash. If either is missing, it installs it through Windows Package Manager (`winget`):
   - `Microsoft.VisualStudioCode`
   - `Git.Git`
2. Detects Visual Studio Build Tools and selects the newest complete MSVC x64 toolset by validating its compiler, linker, runtime library, and headers. It does **not** install or modify Build Tools, MSVC, Windows SDK, CMake, or Ninja.
3. Reports all missing C++ components together and stops before applying the VS Code configuration if the toolchain is incomplete.
4. Downloads the official Windows x64 clangd 23.1.0 archive, verifies its SHA-256 digest, and installs it under `%LOCALAPPDATA%\Programs\clangd\23.1.0\`.
5. Installs the extensions listed in `extensions.txt` **before changing active VS Code settings**. clangd extension 0.6.0 and Microsoft C/C++ 1.35.6 are pinned; both versions are verified after installation. If a required extension cannot be installed or verified, the current user and workspace settings are left unchanged.
6. Creates a `clangd-msvc.cmd` launcher beside clangd. It initializes the selected MSVC environment through `VsDevCmd.bat` before starting clangd, allowing the language server to find MSVC standard library headers. The launcher and existing VS Code configuration are backed up before changes. Shared user settings and keybindings are applied, with Git Bash as the default integrated terminal; PowerShell and Command Prompt remain available.
7. Applies the workspace files and prepares C++20 and SeaBattle C++17 compilation databases. It configures CMake but does not compile programs. If applying settings or preparing either compilation database fails, the previous user settings, keybindings, workspace `.vscode` folder, root `build-msvc.bat`, and clangd launcher are restored from the backup.
8. If `polytech_lab` is not present, it skips only the workspace-specific steps. VS Code user settings and extensions can still be configured.

Existing VS Code `settings.json`, `keybindings.json`, and workspace `.vscode` files are backed up under `%USERPROFILE%\VSCode-Settings-Backups\<timestamp>` before replacement. The shared user settings and keybindings are authoritative, so add personal preferences to this repository if they should be reproduced on every device.

The repository never stores project source code, build output, caches, downloaded toolchain binaries, passwords, authentication tokens, VS Code global storage, or session databases. Sign in to GitHub and Copilot separately on each computer.

## Requirements

- Windows 10/11 x64.
- `winget` is needed only when VS Code or Git for Windows is missing. It is provided by Microsoft's **App Installer**.
- Visual Studio Build Tools with:
  - MSVC x64/x86 build tools and the x64 debug runtime library (`msvcrtd.lib`);
  - a Windows 10/11 SDK;
  - `VsDevCmd.bat`;
  - the **C++ CMake tools for Windows** component (CMake and Ninja).
- Internet access for the initial clangd and extension downloads.

The full Visual Studio IDE is not required. The Build Tools components must be installed manually in Visual Studio Installer. The setup script only detects and validates them.

## First-time setup

### Get this repository

The repository is private. The GitHub account used on the computer must have read access.

If Git is already installed:

```powershell
New-Item -ItemType Directory -Force "$HOME\source\repos" | Out-Null
Set-Location "$HOME\source\repos"
git clone --branch safety/two-phase-setup https://github.com/lvukrsn/vscode-settings.git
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

If setup reports missing components, open **Visual Studio Installer → Modify → Build Tools** and select the C++ build tools workload, MSVC x64/x86 build tools, a Windows 10/11 SDK, and **C++ CMake tools for Windows**. Run `setup.ps1` again after installation.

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
