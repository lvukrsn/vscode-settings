# VS Code settings

Private repository for synchronizing the VS Code environment between the main PC and laptop.

## Design

- Shared user preferences and keyboard shortcuts live in `user/`.
- Machine-specific paths to Visual Studio, MSVC, CMake and Ninja live in `machines/`.
- `workspace/` contains the shared `.vscode` configuration for the `polytech_lab` project.
- `sync.ps1` combines shared settings with the selected machine profile. It can also deploy the project configuration when you pass `-WorkspacePath`.
- The repository does not contain project source code, build folders, caches, tokens, passwords or VS Code session databases.

## Supported profiles

| Profile | Visual Studio edition |
|---|---|
| `main-pc` | Visual Studio 2026 Community |
| `laptop` | Visual Studio 2026 Insiders |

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

The script backs up the current VS Code user settings and, if the workspace path is supplied, the existing `.vscode` folder. Backups are stored under `%USERPROFILE%\VSCode-Settings-Backups\`.

The script changes only the VS Code user settings and the specified project's `.vscode` files. It does not modify `CMakeLists.txt`, source files, build output or Git settings.

To install the recommended extensions listed in `extensions.txt`, add `-InstallExtensions`:

```powershell
.\sync.ps1 -Profile main-pc -WorkspacePath "C:\Users\erdemadmin\source\repos\polytech_lab" -InstallExtensions
```

Use the laptop command and profile when running on the laptop.

## Updating the configuration

Edit files in `user/` for preferences that should be identical on both computers. Edit only the matching file in `machines/` for paths or settings that differ between computers. Edit `workspace/` for the shared C++ project configuration.

After pulling the latest repository changes, run the script again with the appropriate profile.
