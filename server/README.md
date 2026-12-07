# Uploader API

This Express API runs only on `127.0.0.1` and serves signed S3 screenshot URLs plus the Witrack admin API.

Copy `server/.env.example` to `server/.env` for local development. Production environment variables must be supplied by PM2 or `/var/www/html/uploader/shared/.env` through `ENV_FILE`. Never put AWS values in the root `.env`, Flutter dart defines, or `lib/`.

```bash
npm ci
npm test
npm start
```

`API_BASE_URL` must match the same WorkInsight PHP API base used by the desktop app (for example `https://dev.kodextech.com/WorkInsight-Backend-PHP/api/`); production requires HTTPS. The uploader validates user tokens only against `GET tracker/settings` on this base, with redirects disabled and a five-second timeout. It does not call any other PHP API endpoint. Successful token validation is cached in memory for up to 60 seconds by token hash. Screenshot paths are scoped to `users/u<sub>/...`, where `sub` comes from the validated API token. API-key callers continue using a regex-validated `x-backend-user-id`.

`UPLOADER_API_KEYS` remains a comma-separated list of active server-to-server keys for rotation overlap. Production startup fails closed when it is empty. There is no unauthenticated signing bypass.

API keys in a distributed desktop app can be extracted. Treat this API-key layer as a caller allowlist, not a secret-trust boundary. The PHP backend should call this uploader with the key; the Flutter app should call the PHP backend and not ship the key.

CORS uses `CORS_ALLOWED_ORIGINS`; missing browser Origin is allowed for desktop/non-browser clients. `ADMIN_PORTAL_ORIGIN` is used by the existing admin web application.

## AWS IAM

Create a dedicated AWS identity with only:

```text
s3:PutObject and s3:GetObject on arn:aws:s3:::<bucket>/users/*
```

The AWS key that was previously present in the repository-root `.env` must be rotated because it was compiled through `--dart-define-from-file` and appeared in git history.

## Deployment

Use `make help`, `make build`, `make deploy`, `make rollback`, `make push-env`, `make logs`, and `make status` from `server/`. `make push-env` is explicit and never runs as part of deploy.

The production `.env` is `/var/www/html/uploader/shared/.env` with mode `600` and is never removed or overwritten by deploy. `make push-env` updates only `API_BASE_URL`, using the desktop's root `.env.production` by default; set `ENV_SOURCE` to select another desktop configuration. Restart the uploader after updating the environment so it reloads the file. Other production values are preserved.
