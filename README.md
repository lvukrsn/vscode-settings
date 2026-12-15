# VS Code settings

Private repository for synchronizing the VS Code environment between the main PC and laptop.

## Design

- Shared user preferences and keyboard shortcuts live in `user/`.
- Machine-specific paths to the installed MSVC toolchain, CMake and Ninja live in `machines/`.
- Machine-specific `*.build-msvc.bat` files initialize the matching MSVC developer environment and invoke that machine's CMake and Ninja.
- `workspace/` contains the shared `.vscode` configuration for the `polytech_lab` project.
- `sync.ps1` combines shared settings with the selected machine profile, deploys the matching build launcher to the project root and can optionally install the extensions listed in `extensions.txt`.
- The project repository ignores its local `build-msvc.bat`, so this machine-specific helper does not alter tracked project files.
- The repository does not contain project source code, build folders, caches, tokens, passwords or VS Code session databases.

## Supported profiles

| Profile | Toolchain |
|---|---|
| `main-pc` | Visual Studio 2026 Build Tools (MSVC, Windows SDK, CMake, Ninja) |
| `laptop` | Visual Studio 2026 Insiders toolchain |

Neither profile requires using the Visual Studio IDE as the code editor. VS Code remains the primary development environment.

The profiles also keep machine-specific preferences such as the browser title-bar toggle and the preferred default terminal.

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

The script backs up the current VS Code user settings and keybindings. When a workspace path is supplied, it also backs up the existing `.vscode` folder and any existing root-level `build-msvc.bat`. Backups are stored under `%USERPROFILE%\VSCode-Settings-Backups\`.

The script changes only the VS Code user settings, the specified project's `.vscode` files and the ignored machine-local `build-msvc.bat`. It does not modify `CMakeLists.txt`, source files, build output or Git settings.

To install all extensions listed in `extensions.txt`, add `-InstallExtensions`:

```powershell
.\sync.ps1 -Profile main-pc -WorkspacePath "C:\Users\erdemadmin\source\repos\polytech_lab" -InstallExtensions
```

Use the laptop command and profile when running on the laptop.

## Updating the configuration

Edit files in `user/` for preferences that should be identical on both computers. Edit only the matching file in `machines/` for paths or preferences that differ between computers. Update the matching `*.build-msvc.bat` file when a machine's toolchain installation path changes. Edit `workspace/` for the shared C++ project configuration.

After pulling the latest repository changes, run the script again with the appropriate profile.
