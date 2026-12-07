# WorkInsight Tracker

Premium Windows/macOS desktop time and activity tracking.

**Work smarter. Track clearly.**

Phase 1 delivers a fully functional **Windows** offline-first tracker with a platform-agnostic architecture for future macOS Swift parity.

## Requirements

- Flutter stable with Dart 3.13.7 or later
- Windows 10/11 with Visual Studio 2022 Build Tools (Desktop development with
  C++, ATL for x86/x64, and the Windows SDK)
- Windows Developer Mode enabled (required for Flutter plugin symlinks)
- Optional later: macOS + Xcode for Swift engine work

## Quick start

```bash
flutter pub get
flutter run -d windows
```

Desktop API configuration uses `https://dev.kodextech.com/WorkInsight-Backend-PHP/api/` for the WorkInsight PHP API and `https://uploader.workinsight.net/api/` for screenshot signing. Production builds require HTTPS endpoints from `.env.production`.
Set `APP_VERSION_OVERRIDE=0.0.1` in `.env` to test the update gate in debug; release builds ignore it.

## Useful commands

```bash
flutter analyze
flutter test
flutter build windows
```

## Windows installer

Build on a Windows 10/11 x64 PC with:

- Git and Flutter. When [.fvmrc](.fvmrc) is present, use its pinned version (currently 3.50.0); the script prefers FVM if available, otherwise global Flutter. Without `.fvmrc`, it uses global Flutter without a version-pin check. FVM is optional; if using it, run `fvm install` first.
- Visual Studio 2022 with **Desktop development with C++**, MSVC x64/x86 tools, ATL, and Windows SDK. Enable Windows Developer Mode for Flutter plugin symlinks.
- Inno Setup 6 (`choco install innosetup`), Python 3.10+ (`choco install python`), and Make (`choco install make`). Reopen the terminal after installation.

From the repository root in Git Bash or a Windows terminal:

```bash
make create-exe
```

`make create-windows` is an alias. The script validates the non-secret production
configuration, builds Flutter, bundles the x64 VC++ runtime DLLs app-locally,
and creates `dist/WorkInsightTracker-Setup-<pubspec-version>.exe` plus
`dist/WorkInsightTracker-Setup.exe`. The full version includes the build number,
for example `0.1.0+1`. Recipients need neither Flutter nor Visual Studio.

Installation is per-user, without an administrator prompt. On first opening the
unsigned installer or app, SmartScreen may show **Windows protected your PC**:
choose **More info > Run anyway** only for a trusted build. Managed PCs may block
unsigned software entirely. Stop tracking before upgrading or uninstalling;
user data is retained. The installer registers both login URL schemes.

Windows support log: `%TEMP%\witrack-startup.log` (the process's system temporary
directory). The native engine uses Windows desktop capture without a separate
accessibility grant; protected content, secure desktops, or OS/organization
privacy rules may prevent capture. Developer Mode is a build prerequisite, not
an installed-user requirement.

First Windows verification: install as a standard user, launch without a missing
DLL/config error, check both URL schemes and multi-display capture, upgrade while
the app is running, then uninstall and confirm shortcuts/protocols are removed
while user data remains.

## Documentation

Start at [docs/README.md](docs/README.md).

Agent instructions: [AGENTS.md](AGENTS.md)

## Project status

See [docs/planning/milestones.md](docs/planning/milestones.md).
