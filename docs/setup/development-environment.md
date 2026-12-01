# Development environment

## Required

1. Flutter stable (`flutter doctor`)
2. Windows: Visual Studio with **Desktop development with C++**
3. Git (recommended)

## Setup

```bash
cd /path/to/WItrack
cp .env.example .env
flutter pub get
flutter run -d windows
```

`.env.example` points `API_BASE_URL` to the WorkInsight PHP API (`https://dev.kodextech.com/WorkInsight-Backend-PHP/api/`) and `S3_SIGNING_API_BASE_URL` to the screenshot uploader (`https://uploader.workinsight.net/api/`). Local HTTP loopback defaults are used only when a development URL is not configured. Production builds use `.env.production`; see [windows-build.md](windows-build.md).

On macOS, use `make run-mac` to pass `.env` to the sandboxed app. These values are embedded in the build, so do not put secrets in `.env`. Fully restart the app after changes; hot reload does not update build-time values.

## Analysis & tests

```bash
flutter analyze
flutter test
```

See [windows-build.md](windows-build.md).
