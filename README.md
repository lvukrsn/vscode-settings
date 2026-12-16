# Portable VS Code + MSVC + clangd setup

This private repository keeps one reproducible VS Code and C++ build environment for the main PC, laptop, and new Windows devices.

The default C++ language server is **clangd 23.1.0**. Microsoft C/C++ remains installed for the native Windows debugger (`cppvsdbg`), but its IntelliSense engine and diagnostics are disabled in this workspace so it does not compete with clangd.

## What setup configures

- Shared VS Code preferences and keybindings from `user/`, plus optional UI differences from `machines/`. Git Bash is the default integrated terminal for every device profile; its path is detected dynamically from Git for Windows. PowerShell and Command Prompt remain available as alternatives.
- Visual Studio Build Tools, MSVC, CMake, Ninja, and Windows SDK detection. No machine-specific user names, drive letters, or Visual Studio paths are committed.
- Official Windows x64 clangd 23.1.0 archive download, SHA-256 verification, and installation under `%LOCALAPPDATA%\Programs\clangd\23.1.0\`.
- Pinned clangd VS Code extension 0.6.0 installed from a locally downloaded and validated VSIX. The installer uses `curl.exe` rather than relying on VS Code's Marketplace TLS implementation. Microsoft C/C++ 1.35.6 is also installed from a validated VSIX for Windows debugging.
- Dynamic clangd settings: detected clangd executable and the detected MSVC `cl.exe` query driver. Background indexing is enabled.
- A root CMake compilation database for the C++20 labs and a nested C++17 compilation database for `lab10_sea_battle`. Setup configures both CMake projects but does not compile programs. clangd automatically uses the nearest `build/compile_commands.json`.
- A universal MSVC build launcher that resets stale Visual Studio environment variables, creates an explicit x64 library search path, and preserves build directories from a different toolchain by moving them to `%LOCALAPPDATA%\polytech_lab-build-backups\`.
- VS Code tasks for root labs, the SeaBattle server, and SeaBattle tests. CMake automatic configure-on-open/edit is disabled; the shared launcher owns configuration.

The repository contains settings and scripts only. It never stores project source code, build output, caches, downloaded toolchain binaries, passwords, authentication tokens, VS Code global storage, or session databases.

## Requirements

- Windows 10/11 x64.
- Visual Studio Code and Git for Windows (Git Bash is the default integrated terminal; PowerShell and Command Prompt remain available).
- Visual Studio Build Tools with the C++ workload, MSVC x64/x86 build tools, Windows SDK, and C++ CMake tools component. The full Visual Studio IDE is not required.
- `curl.exe` for the pinned clangd and C++ extension downloads.
- MSVC x64 debug libraries (including `msvcrtd.lib`) for `cppvsdbg`.

## First-time setup

Clone the public project repository and your private settings repository into the same parent folder (default: `%USERPROFILE%\source\repos`):

```powershell
New-Item -ItemType Directory -Force "$HOME\source\repos" | Out-Null
Set-Location "$HOME\source\repos"
git clone https://github.com/lvukrsn/polytech_lab.git
git clone https://github.com/lvukrsn/vscode-settings.git
```

Then run:

```powershell
Set-Location "$HOME\source\repos\vscode-settings"
.\setup.ps1 -Profile portable -InstallExtensions
```

The script detects `polytech_lab` beside the settings repo or at `$HOME\source\repos\polytech_lab`. It backs up existing user/workspace settings before applying the profile, installs the C++ tooling, and prepares both compilation databases without building the programs.

For device-specific UI preferences, use `-Profile main-pc` or `-Profile laptop`. If the project is elsewhere, pass `-WorkspacePath "D:\Projects\polytech_lab"`.

## C++ language tooling

- **clangd 23.1.0** provides completion, signature help, navigation, live diagnostics, background indexing, and local Quick Fix actions. These language features run locally after installation and do not need an internet connection.
- The root CMake project uses C++20. The independent `lab10_sea_battle` project uses C++17. Both compilation databases are generated from their actual CMake configurations and are ignored by Git.
- **Microsoft C/C++** remains installed for Windows debugging. Its language engine is disabled in this workspace; clangd is the sole C++ language server.
- GitHub sign-in, Settings Sync authentication, and Copilot/AI sessions are intentionally device-local. Sign in separately on each device. Never copy or commit `globalStorage`, `Local State`, credential stores, session databases, or tokens.

## Build and run

Open the `polytech_lab` folder in VS Code.

- `Alt+Q` builds and starts the active root C++ program.
- `CMake: Build all` builds the root labs.
- `SeaBattle: Build Server` builds the SeaBattle server.
- `SeaBattle: Build Tests` builds the SeaBattle tests.

The current SeaBattle client source has a known unclosed namespace; the server and core tests can be built independently until that source issue is fixed.

## Updating

```powershell
git -C "$HOME\source\repos\polytech_lab" pull
git -C "$HOME\source\repos\vscode-settings" pull
Set-Location "$HOME\source\repos\vscode-settings"
.\setup.ps1 -Profile portable -InstallExtensions
```

Run the same setup command again after a configuration update. Existing settings are backed up under `%USERPROFILE%\VSCode-Settings-Backups`.
