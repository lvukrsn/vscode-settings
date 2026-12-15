# VS Code settings

Private repository for synchronizing the VS Code environment between the main PC and laptop.

## Design

- Shared user preferences and keyboard shortcuts live in `user/`.
- Machine-specific UI preferences live in `machines/`. Compiler, CMake and Ninja paths are detected automatically; they are not hardcoded in machine profiles.
- Both computers use the same standalone Visual Studio Build Tools toolchain. The full Visual Studio IDE is not required.
- `sync.ps1` uses Microsoft's `vswhere.exe` to detect Build Tools, MSVC, CMake, Ninja and the installed Windows SDK, then writes the detected paths into VS Code settings and `.vscode/c_cpp_properties.json`.
- `workspace/build-msvc.bat` is shared by both computers. It detects Build Tools at runtime, initializes the x64 MSVC environment and builds with that installation's CMake and Ninja.
- If the existing CMake cache points to a different compiler or Ninja executable, the launcher preserves the old generated build directory as `build.previous-toolchain-<number>` and configures a fresh `build` directory.
- `workspace/` contains the shared `.vscode` configuration for the `polytech_lab` project.
- The project repository ignores its local `build-msvc.bat`, so deploying this helper does not alter tracked project files.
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

The script changes only VS Code user settings, the specified project's `.vscode` files and the ignored machine-local `build-msvc.bat`. It does not modify `CMakeLists.txt`, source files, build output or Git settings.

To install all extensions listed in `extensions.txt`, add `-InstallExtensions`:

```powershell
.\sync.ps1 -Profile main-pc -WorkspacePath "C:\Users\erdemadmin\source\repos\polytech_lab" -InstallExtensions
```

Use the laptop command and profile when running on the laptop.

## Updating the configuration

Edit files in `user/` for preferences that should be identical on both computers. Edit only the matching file in `machines/` for device-specific UI preferences. Edit `workspace/` for shared project configuration.

After pulling the latest repository changes, run the script again with the appropriate profile.
