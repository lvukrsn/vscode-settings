# VS Code settings

Private repository for synchronizing the VS Code environment between the main PC and laptop.

## Design

- Shared user preferences and keyboard shortcuts live in `user/`.
- Machine-specific paths to Visual Studio, MSVC, CMake and Ninja live in `machines/`.
- `sync.ps1` combines the shared settings with the selected machine profile and installs them into the current Windows VS Code user profile.
- The repository does **not** contain project source code, build folders, caches, tokens, passwords or VS Code session databases.

## Supported profiles

| Profile | Visual Studio edition |
|---|---|
| `main-pc` | Visual Studio 2026 Community |
| `laptop` | Visual Studio 2026 Insiders |

## Apply settings

Open PowerShell in a local clone of this repository and run:

```powershell
.\sync.ps1 -Profile main-pc
```

On the laptop use:

```powershell
.\sync.ps1 -Profile laptop
```

The script backs up the current VS Code user settings before replacing them. It does not modify any project repository.

To install the recommended extensions listed in `extensions.txt`, run:

```powershell
.\sync.ps1 -Profile main-pc -InstallExtensions
```

Change the profile name to `laptop` when running on the laptop.

## Updating the configuration

Edit the shared files in `user/` for preferences that should be identical on both computers. Edit only the matching file in `machines/` for paths that differ between computers.

After pulling the latest repository changes, run the script again with the appropriate profile.
