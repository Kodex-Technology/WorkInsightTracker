# Uploader API

This Express API runs only on `127.0.0.1` and serves signed S3 screenshot URLs plus the Witrack admin API.

Copy `server/.env.example` to `server/.env` for local development. Production environment variables must be supplied by PM2 or `/var/www/html/uploader/shared/.env` through `ENV_FILE`. Never put AWS values in the root `.env`, Flutter dart defines, or `lib/`.

```bash
npm ci
npm test
npm start
```

`LARAVEL_API_BASE_URL` must be set to the Demo API base (for example `https://demo.workinsight.net/api/`); production requires HTTPS. `/api/v1/*` accepts either a valid `x-api-key` for existing server-to-server callers or a WorkInsight `Authorization: Bearer <token>`. Bearer tokens are checked with `GET tracker/settings` against this configured base URL, with redirects disabled and a five-second timeout. Successful token validation is cached in memory for up to 60 seconds by token hash. Screenshot paths are scoped to `users/u<sub>/...`, where `sub` comes from the Laravel-validated token. API-key callers continue using a regex-validated `x-backend-user-id`.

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

The production `.env` is `/var/www/html/uploader/shared/.env` with mode `600` and is never removed or overwritten by deploy. When adding an environment variable, use the additive `make push-env` operation so existing production values are preserved.
