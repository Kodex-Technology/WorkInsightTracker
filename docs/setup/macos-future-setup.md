# macOS setup

Flutter `macos/` ships a **Swift MethodChannel engine** (`WitrackTrackingPlugin.swift`) matching Windows methods: start/pause/resume/stop/poll/updatePolicies/captureDisplays/permissionStatus/showDesktopNotice.

## Honest status

**Not 100% feature-guaranteed** until runtime QA on a Mac. Full matrix: [weaknesses-and-readiness.md](../planning/weaknesses-and-readiness.md).

## Run

```bash
make run-mac
```

Accept **Screen Recording** (screenshots) and grant **Accessibility** if prompted (input idle reliability).

## Release installer

```bash
brew install create-dmg
make create-dmg
# Optional filename:
make create-dmg DMG_NAME=WorkInsightTracker.dmg
# Optional version selection:
make create-dmg BUMP=minor
make create-dmg BUMP=none
make create-dmg VERSION=1.2.0
```

The Makefile uses FVM when available. `run-mac` still uses `.env`; release
builds compile in `.env.production` via `--dart-define-from-file`. Runtime files
beside the executable or in the current directory still take precedence over
compiled values on both platforms. No dotenv file needs to be shipped inside
the macOS app.

Release config must contain `APP_ENV=production`, `API_BASE_URL`, and
`S3_SIGNING_API_BASE_URL`. Both URLs must use HTTPS and have no credentials,
query, or fragment. Keys containing SECRET, PASSWORD, TOKEN, AWS_, PRIVATE,
or ACCESS_KEY are rejected, case-insensitively. These defines are extractable
from the app: **non-secret config only**.

`pubspec.yaml` is the shared version source. `make create-dmg` bumps the patch
and build number by default, verifies the app bundle, hashes the DMG into
`dist/release-info.json`, and prints the backend `app_version` to set for both
platforms. Commit and push `pubspec.yaml` before creating the Windows installer;
the Windows target never bumps the version.

The installer is `dist/WorkInsightTracker.dmg`, volume **WorkInsight Tracker**.
It contains `WorkInsight Tracker.app`, an Applications shortcut, and hidden branded artwork.
Existing users should delete the old `Witrack.app` after installing the renamed app;
the bundle identifier and stored data are unchanged.
`create-dmg` constructs the image. A small metadata writer configures the
660x400 Finder window and icon placement directly, without Apple Events or
Finder automation permissions. Without `create-dmg`, packaging explicitly
falls back to `hdiutil`, retaining the same shortcut and styling.

Artwork uses the existing SVG mark, fonts, and dark icon palette. Packaging
installs the Python dependencies in [requirements-dmg.txt](../../tool/requirements-dmg.txt)
into an isolated `build/dmg-tools` virtualenv if missing, never system Python.
Preview before packaging:

```bash
python3 -m venv build/dmg-tools
build/dmg-tools/bin/python -m pip install -r tool/requirements-dmg.txt
build/dmg-tools/bin/python tool/make_dmg_background.py
# Review build/dmg-background/background.png and background@2x.png.
```

The volume uses a multi-resolution TIFF combining both PNGs. Packaging signs
nested frameworks and the app inside-out, verifies the signature and Release
sandbox/network entitlements, compresses as UDZO, verifies the image, mounts
and checks its contents, then detaches. Temporary images and any owned mounts
are cleaned up on errors as well.

### Gatekeeper and permissions

Without signing credentials the app is **ad-hoc signed, not notarized**.
First launch on another Mac: Open the app once, then System Settings ->
Privacy & Security -> Open Anyway. Gatekeeper can still block downloaded
copies; a successful local launch is not proof of notarization.

Ad-hoc rebuilds can change the app's code identity, so macOS may request Screen
Recording again after each rebuild. Use System Settings -> Privacy & Security ->
Screen & System Audio Recording (Screen Recording on older macOS), enable
WorkInsight Tracker, then quit and reopen the installed app. A stable Developer ID signature
avoids rebuild-driven identity changes (initial user consent is still required).

For distribution, set `SIGN_IDENTITY` to a Developer ID Application identity
already installed in Keychain and `NOTARY_PROFILE` to an existing
`notarytool store-credentials` profile, then run `make create-dmg`. The app uses
hardened runtime and Release entitlements; the DMG is signed, submitted with
`--wait`, stapled, and assessed with `spctl`. With neither variable present,
notarization is skipped. Never store credentials or certificates in the repo.

### Startup diagnostics

Startup, framework, and uncaught asynchronous errors show a provider-independent
dark error screen with the app name, sanitized message, and log location.
On macOS the log is `$HOME/Library/Logs/WorkInsightTracker/startup.log`, where
sandboxed `$HOME` is normally
`~/Library/Containers/com.witrack.desktop/Data`. If writing fails, the screen
points to Console/terminal output. API startup diagnostics print hosts only.

To reproduce terminal diagnostics independently of the project directory:

```bash
cd /
"/Applications/WorkInsight Tracker.app/Contents/MacOS/WorkInsight Tracker"
# In a second terminal:
log stream --predicate 'process == "WorkInsight Tracker"' --info
```

## Later polish

1. ScreenCaptureKit instead of deprecated `CGWindowListCreateImage`  
2. `NSStatusItem` tray parity  
3. Lock/sleep signals (same gap as Windows)  
4. Production Google/OIDC when backend auth is live  

Do not fork Dart domain/UI for macOS — only the native adapter. Never call remote APIs from native tracking.
