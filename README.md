# Portable VS Code + MSVC setup

This private repository keeps the same VS Code environment and C++ build workflow available on the main PC, laptop, and any additional Windows device.

## What is synchronized

- Shared VS Code preferences and keyboard shortcuts are stored in `user/`.
- Optional device-specific UI preferences are stored in `machines/`.
- The C++ toolchain is detected on each device; no user names, drive letters, or Visual Studio installation paths are hardcoded.
- `sync.ps1` detects Visual Studio Build Tools, MSVC, CMake, Ninja, and the Windows SDK.
- `workspace/` contains the shared project configuration and the universal MSVC build launcher.
- `setup.ps1` finds a sibling `polytech_lab` checkout automatically, applies the selected profile, and can install the listed VS Code extensions.
- The build launcher resets inherited Visual Studio environment variables and explicitly sets the x64 MSVC/Windows SDK library search path. This avoids stale `LIB` values from another Visual Studio installation.
- A build directory is tagged with a toolchain marker. If it belongs to another or older toolchain, it is moved to `%LOCALAPPDATA%\polytech_lab-build-backups\` instead of being deleted.
- CMake configure/build is managed by the shared PowerShell launcher. CMake Tools automatic configure-on-open and configure-on-edit are disabled.
- The build task does not publish compiler output through a persistent task problem matcher. The C/C++ IntelliSense extension provides live editor/Problems diagnostics as code changes; raw MSVC build output is shown in the task terminal, which waits for acknowledgement on failure and closes after completion.
- The repository contains settings and helper scripts only; it does not contain project source code, build output, caches, tokens, passwords, or VS Code session databases.

## Requirements on each Windows device

1. Windows 10/11 x64.
2. Visual Studio Code.
3. Git for Windows (needed to clone/update the repositories; Git Bash is optional).
4. Visual Studio Build Tools with:
   - C++ build tools workload: `Microsoft.VisualStudio.Workload.VCTools`
   - MSVC x64/x86 build tools: `Microsoft.VisualStudio.Component.VC.Tools.x86.x64`
   - A Windows 10/11 SDK (the launcher detects the installed version; this repository was tested with 10.0.26100.0).
   - C++ CMake tools: `Microsoft.VisualStudio.Component.VC.CMake.Project`

The full Visual Studio IDE is not required. The Build Tools installation must include the MSVC x64 debug libraries (including `msvcrtd.lib`).

## First-time setup on a new device

Clone both repositories into the same parent folder. The default location used in these examples is `%USERPROFILE%\source\repos`:

```powershell
New-Item -ItemType Directory -Force "$HOME\source\repos" | Out-Null
Set-Location "$HOME\source\repos"

git clone https://github.com/lvukrsn/polytech_lab.git
git clone https://github.com/lvukrsn/vscode-settings.git
```

Authenticate with GitHub when prompted if either repository is private. Then run the setup script from the settings repository:

```powershell
Set-Location "$HOME\source\repos\vscode-settings"
.\setup.ps1 -Profile portable -InstallExtensions
```

By default, `setup.ps1` looks for `polytech_lab` next to `vscode-settings`, then at `$HOME\source\repos\polytech_lab`. It applies VS Code user settings, creates the project's `.vscode` configuration, installs the universal `build-msvc.bat` launcher, and optionally installs extensions from `extensions.txt`.

If the project is stored elsewhere, pass its actual folder:

```powershell
.\setup.ps1 -Profile portable -WorkspacePath "D:\Projects\polytech_lab" -InstallExtensions
```

The script backs up existing VS Code settings, keybindings, and workspace configuration under `%USERPROFILE%\VSCode-Settings-Backups\` before replacing them.

## Profiles

| Profile | Purpose |
|---|---|
| `portable` | Neutral defaults for a new or additional device |
| `main-pc` | Main PC UI preferences |
| `laptop` | Laptop UI preferences, including Git Bash as the default terminal (path detected from Git for Windows) |

The compiler, CMake, Ninja, and SDK paths are detected dynamically and are identical in behavior across all profiles. The `polytech_lab` source repository remains separate from this settings repository; pull it separately when you want the latest lab code.

## Updating an existing device

Pull the latest configuration and re-apply it:

```powershell
git -C "$HOME\source\repos\polytech_lab" pull
git -C "$HOME\source\repos\vscode-settings" pull
Set-Location "$HOME\source\repos\vscode-settings"
.\setup.ps1 -Profile portable -InstallExtensions
```

Use `-Profile main-pc` or `-Profile laptop` to apply those devices' UI preferences instead.

## Lower-level command

For advanced use, `sync.ps1` can still be called directly:

```powershell
.\sync.ps1 -Profile portable -WorkspacePath "$HOME\source\repos\polytech_lab"
```

After setup, open the `polytech_lab` folder in VS Code. Use `Alt+Q` to build and start the active C++ program. CMake/Ninja caches are local to each device and are never synchronized through Git.
