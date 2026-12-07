# Windows build

```bash
flutter pub get
flutter run -d windows
# Production endpoints are configured in .env.production.
flutter build windows --dart-define=APP_ENV=production
```

Development reads `.env` from the project directory. Production builds read `.env.production` beside the executable; the Windows bundle step copies that file next to the app. `API_BASE_URL` is `https://dev.kodextech.com/WorkInsight-Backend-PHP/api/`; `S3_SIGNING_API_BASE_URL` is `https://uploader.workinsight.net/api/`. Production startup requires both URLs and rejects non-HTTPS values.

To change servers after packaging, edit `.env.production` next to `witrack.exe` and restart the app.

## Release version

Create the macOS release first with `make create-dmg`; this updates the
`pubspec.yaml` version and prints the backend version to set for `mac` and
`window`. Commit and push that version, then pull it on Windows before running
`make create-exe` (or `make create-windows`). Windows never bumps the version
and checks the built executable's file version. It also refuses to rebuild a
version still recorded as the previous Windows release in local
`dist/release-info.json`.

The optional `APP_DOWNLOAD_URL` is an HTTPS web page for the in-app update
button. It is not an API base URL.

The version check sends `POST /api/tracker/app-details` with the signed-in
user's bearer token. Check the `[witrack.version]` console logs for the
response status and version decision. For debug testing, set
`APP_VERSION_OVERRIDE` to a version lower than the server's version and restart
the app. Release builds use the installed version and ignore this override.

## Firebase C++ SDK disk requirement

`firebase_core` on Windows downloads `firebase_cpp_sdk_windows_*.zip` (~900MB+) and extracts it under `build/windows/`. Plan for **several GB free** on the drive hosting the project (or set `FIREBASE_CPP_SDK_DIR` to a pre-extracted SDK path).

If CMake fails with `archive_write_finish_entry` / extract errors, free disk space, delete `build/`, and rebuild.

Optional:

```bat
set FIREBASE_CPP_SDK_DIR=C:\path\to\firebase_cpp_sdk_windows
flutter build windows --dart-define-from-file=config\dev.json
```
