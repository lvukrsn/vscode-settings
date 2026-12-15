# VS Code settings

Private repository for synchronizing the VS Code environment between the main PC and laptop.

## Design

- Shared user preferences and keyboard shortcuts live in `user/`.
- Machine-specific UI preferences live in `machines/`. Compiler, CMake and Ninja paths are detected automatically; they are not hardcoded in machine profiles.
- Both computers use the same standalone Visual Studio Build Tools toolchain. The full Visual Studio IDE is not required.
- `sync.ps1` uses Microsoft's `vswhere.exe` to detect Build Tools, MSVC, CMake, Ninja and the installed Windows SDK, then writes the detected paths into VS Code settings and `.vscode/c_cpp_properties.json`.
- `workspace/build-msvc.bat` is a small wrapper that starts `workspace/build-msvc.ps1`, deployed inside the project's ignored `.vscode/` directory.
- The PowerShell build orchestrator imports the developer environment from `VsDevCmd.bat`, configures CMake with the exact detected compiler and Ninja, and builds the requested target.
- Each generated `build/` directory contains a toolchain marker. If the marker is missing or differs from the currently detected toolchain, the whole old build directory is preserved under `%LOCALAPPDATA%\polytech_lab-build-backups\` and a fresh `build/` is configured. This avoids reusing stale paths from a deleted or updated Visual Studio installation.
- CMake Tools automatic configure-on-open and configure-on-edit are disabled because the shared PowerShell launcher owns CMake configure/build operations. C/C++ IntelliSense uses the detected compiler and generated static `.vscode/c_cpp_properties.json` configuration.
- The project repository ignores its local `.vscode/` directory and root-level `build-msvc.bat`, so generated helpers do not alter tracked project files.
- The repository does not contain project source code, build folders, caches, tokens, passwords or VS Code session databases.

## Required toolchain on both computers

Install Visual Studio 2026 Build Tools with these components:

- `Microsoft.VisualStudio.Workload.VCTools`
- `Microsoft.VisualStudio.Component.VC.Tools.x86.x64`
- `Microsoft.VisualStudio.Component.Windows11SDK.26100`
- `Microsoft.VisualStudio.Component.VC.CMake.Project`

The full Visual Studio IDE is not needed. Both computers must have the Build Tools C++ workload installed before applying the profile or removing another Visual Studio installation.

## Machine profiles

| Profile | Machine-specific preferences |
|---|---|
| `main-pc` | CMake file-list changes set to ask; browser title-bar control visible |
| `laptop` | CMake file-list changes disabled; Git Bash default terminal; browser title-bar control hidden |

The toolchain itself is detected dynamically, so both profiles use the same build launcher and discovery logic.

## Apply settings

Open PowerShell in a local clone of this repository.

On the main PC:

```powershell
.\sync.ps1 -Profile main-pc -WorkspacePath "C:\Users\erdemadmin\source\repos\polytech_lab"
```

On the laptop:

```powershell
.\sync.ps1 -Profile laptop -WorkspacePath "C:\Users\erdem\source\repos\polytech_lab"
```

The script backs up current VS Code user settings and keybindings. When a workspace path is supplied, it also backs up the existing `.vscode` folder and any existing root-level `build-msvc.bat`. Backups are stored under `%USERPROFILE%\VSCode-Settings-Backups\`.

The script changes only VS Code user settings, the specified project's ignored `.vscode` files and the ignored root-level `build-msvc.bat`. It does not modify `CMakeLists.txt`, source files, build output or Git settings. When a stale build directory is detected, the launcher preserves it under `%LOCALAPPDATA%\polytech_lab-build-backups\`, outside the Git repository rather than deleting it.

To install all extensions listed in `extensions.txt`, add `-InstallExtensions`:

```powershell
.\sync.ps1 -Profile main-pc -WorkspacePath "C:\Users\erdemadmin\source\repos\polytech_lab" -InstallExtensions
```

Use the laptop command and profile when running on the laptop.

## Updating the configuration

Edit files in `user/` for preferences that should be identical on both computers. Edit only the matching file in `machines/` for device-specific UI preferences. Edit `workspace/` for shared project configuration.

After pulling the latest repository changes, run the script again with the appropriate profile.
