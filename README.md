# MosPolytech C++ development environment

One Windows setup for Git, Visual Studio Code, the MSVC C++ toolchain, Windows SDK, CMake, Ninja, clangd, VS Code extensions and the shared editor configuration.

The supported installation entry point is **`install-all.ps1`**. It detects what is already installed and installs only missing or incomplete components. It does not install the full Visual Studio IDE when standalone Build Tools are sufficient.

## Supported computers

- **Windows 11 x64:** primary supported installation path. Uses a compatible existing Visual Studio 2022+ toolchain or installs current Visual Studio Build Tools.
- **Windows 10 22H2 x64 (build 19045):** legacy compatibility path using Visual Studio 2022 Build Tools. Windows 10 reached end of standard support on October 14, 2025. Keep the computer covered by the applicable Extended Security Updates program. Current Visual Studio host support requirements can change; this path is best-effort and Windows 11 is recommended.
- **Not supported by this installer:** 32-bit Windows, Windows 10 versions earlier than 22H2, Windows 10/11 ARM64, and Windows editions in S mode.

Microsoft references:
- [Visual Studio 2026 system requirements](https://learn.microsoft.com/en-us/visualstudio/releases/2026/vs-system-requirements)
- [Visual Studio 2022 system requirements](https://learn.microsoft.com/en-us/visualstudio/releases/2022/system-requirements)
- [Windows 10 support lifecycle](https://support.microsoft.com/en-us/windows/windows-10-support-has-ended-on-october-14-2025)

## Online one-command installation

Use this on an internet-connected computer. Open **Windows PowerShell as Administrator** and run the complete block:

```
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$installerUri = "https://raw.githubusercontent.com/lvukrsn/vscode-settings/main/install-all.ps1"
$installerPath = Join-Path $env:TEMP "MosPolytech-Install-All.ps1"

Invoke-WebRequest -UseBasicParsing -Uri $installerUri -OutFile $installerPath

$workspacePath = Read-Host "Path to the folder containing your C++ labs (press Enter to configure VS Code only)"
$arguments = @("-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $installerPath)
if (-not [string]::IsNullOrWhiteSpace($workspacePath)) {
    $arguments += @("-WorkspacePath", $workspacePath)
}

& powershell.exe @arguments
$installerExitCode = $LASTEXITCODE

if ($installerExitCode -eq 3010) {
    Write-Warning "Installation needs a Windows restart. Restart, then run this same block again."
}
elseif ($installerExitCode -ne 0) {
    throw "MosPolytech setup failed with exit code $installerExitCode. Review the log under %LOCALAPPDATA%\\MosPolytech\\InstallLogs."
}
```

The installer does not require Git, VS Code, winget, or Visual Studio to be preinstalled. It downloads Git and VS Code from their official distribution endpoints, verifies Authenticode signatures, then installs or reuses the C++ toolchain.

### What gets installed or reused

1. Git for Windows, including Git Bash.
2. Visual Studio Code stable for the current Windows user.
3. A compatible Visual Studio C++ toolchain:
   - Windows 11: compatible installed Visual Studio 2022+ instance, otherwise current standalone Build Tools.
   - Windows 10 22H2: Visual Studio 2022 (17.x) path.
4. MSVC x64/x86 compiler and linker, Windows SDK, CMake and Ninja.
5. The pinned clangd release and the required C++ VS Code extensions.
6. Shared VS Code user settings, keybindings and optional workspace configuration.

The installer detects a complete existing toolchain before installing anything. If a compatible Visual Studio installation exists but lacks required components, it adds them to that instance. It does not remove existing Visual Studio installations.

The configuration repository is cloned into `%LOCALAPPDATA%\\MosPolytech\\InstallCache\\repository`. It is deliberately separate from `%USERPROFILE%\\source\\repos`; the installer never resets or overwrites a user's working repository. Existing installer-cache changes are preserved: updates use fast-forward-only Git operations.

Logs are stored in `%LOCALAPPDATA%\\MosPolytech\\InstallLogs`.

## Workspace selection

The online command asks for the folder containing your labs. You can also pass it directly:

```
.\install-all.ps1 -WorkspacePath "D:\University\CppLabs"
```

The path must already exist. It can be a single project or a folder containing several separate laboratory folders. If no path is supplied, the installer configures user-level VS Code settings and extensions only; it does not guess the user's project directory.

The project source code is never downloaded, moved, or edited by this repository.

## Offline installation

Offline deployment is **Windows 11 x64 only**. Build the kit on an internet-connected Windows 11 x64 computer with VS Code installed and all extensions in `extensions.txt` available to the profile.

Run PowerShell as Administrator in the cloned repository:

```
.\Prepare-OfflineKit.ps1 -OutputPath "D:\MosPolytech-OfflineKit"
```

The builder downloads the VS Code and Git installers, the pinned clangd archive, the VSIX files and a Visual Studio Build Tools offline layout. It verifies signatures, hashes, package identities and the layout, then runs the consolidated OfflineKit checks. The layout may require many gigabytes; use a drive with at least 20 GB free and a short output path.

Copy the entire kit folder to the target Windows 11 x64 computer. Run:

```
.\install.bat
```

To configure a particular labs folder, pass it through the batch entry point:

```
.\install.bat -WorkspacePath "D:\University\CppLabs"
```

If Build Tools requests a restart, restart Windows and run the same `install.bat` command again. The installer resumes by detecting already-installed components. It copies the Visual Studio layout to `%LOCALAPPDATA%\\MosPolytech\\BuildToolsLayout`, a stable location that must not be moved.

Validate an existing kit with:

```
.\Test-OfflineKit.ps1 -KitPath "D:\MosPolytech-OfflineKit"
```

The offline installer verifies the payload hashes before running any installer. It also checks Authenticode signatures and refuses incomplete or modified payloads.

## Existing toolchain only

If Git, VS Code and a complete supported MSVC toolchain are already installed, you can configure VS Code without installing Build Tools:

```
git clone --branch main https://github.com/lvukrsn/vscode-settings.git
Set-Location .\vscode-settings
.\setup.ps1 -WorkspacePath "D:\University\CppLabs"
```

This path does not install or modify MSVC, Windows SDK, CMake or Ninja. If Git or VS Code is missing, use the online one-command installer instead.

## Workspace build modes

The configurator chooses a mode based on the selected workspace:

- **CMake mode:** used when the workspace root contains `CMakeLists.txt`. It configures the root CMake project and, when present, the independent `lab10_sea_battle` project.
- **Generic MSVC mode:** used when the workspace root has no `CMakeLists.txt`. F5 compiles all C++ source files located directly beside the active `.cpp` and links local `.lib` files. Keep independent labs with separate `main()` functions in different folders. Complex projects with multiple targets, custom DLL steps or nested build dependencies need their own CMake/project configuration.

The generic mode supports ordinary lab folders; it is not intended to infer arbitrary C++ project architectures.

## C++ tooling

- **MSVC** compiles and links the Windows C++ programs.
- **CMake + Ninja** configure and execute CMake-based builds.
- **clangd** provides C++ completion, navigation, diagnostics and indexing. A generated launcher initializes the selected MSVC environment so clangd can find the MSVC standard library headers.
- **Microsoft C/C++** provides the native Windows debugger (`cppvsdbg`). Its separate IntelliSense engine is disabled so clangd remains the active language server.
- **Git Bash** is the default integrated terminal. PowerShell and Command Prompt remain available.

The generic Windows console workflow currently targets ordinary narrow string literals encoded for Windows-1251 because that matches the Russian console behavior observed on the tested machine. UTF-8 source files are still expected. This is a Windows-console compatibility setting, not a general C++ encoding recommendation.

## Backups and recovery

Before changing VS Code settings, the configurator creates a timestamped backup under:

`%USERPROFILE%\\VSCode-Settings-Backups\\<timestamp>`

It backs up existing user settings, keybindings and workspace `.vscode` files before replacing them. If configuration application fails, it attempts to restore the previous files and reports any rollback errors. Existing CMake build folders are preserved separately when their compiler/toolchain marker does not match.

Installation is designed to be repeatable: rerunning the setup checks installed versions and applies the same configuration without intentionally creating duplicate toolchains or overwriting project source files.

## Validation

The repository includes:

- `Test-Repository.ps1`: PowerShell syntax, JSON, required-file, branch, path-isolation and entry-point checks.
- `Test-OfflineKit.ps1`: repository/offline-kit static checks and, when `-KitPath` is supplied, payload hashes, installer signatures, Visual Studio layout verification, clangd archive and VSIX identity checks.
- GitHub Actions validation on pushes and pull requests.

The CI checks validate script syntax and repository structure; they do not replace installation tests on clean Windows virtual machines. Before distributing a release, test the online path on clean Windows 11 and Windows 10 22H2 x64 virtual machines, and the offline path on clean Windows 11 x64.

## Updating

For an existing repository clone:

```
git -C "$HOME\source\repos\vscode-settings" pull --ff-only
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$HOME\source\repos\vscode-settings\setup.ps1"
```

The online installer maintains its own isolated source checkout under `%LOCALAPPDATA%`; it does not update or repurpose the user's development clone.
