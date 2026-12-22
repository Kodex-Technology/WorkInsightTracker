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
s3:PutObject, s3:GetObject and s3:DeleteObject on arn:aws:s3:::<bucket>/users/*
s3:ListBucket on arn:aws:s3:::<bucket> (restrict with condition s3:prefix = users/*)
```

`s3:DeleteObject` and `s3:ListBucket` are needed by the admin delete endpoint and retention job below (dry-run only needs listing).

The AWS key that was previously present in the repository-root `.env` must be rotated because it was compiled through `--dart-define-from-file` and appeared in git history.

## Delete a user's screenshots for one day

Server-to-server only. Requires a valid `x-api-key` (user Bearer tokens are rejected). It deletes the whole S3 folder `users/u<userId>/<date>/` and is safe to repeat (deleting an empty day returns `deletedCount: 0`).

```bash
curl -X POST https://uploader.workinsight.net/api/admin/screenshots/delete-day \
  -H "x-api-key: $UPLOADER_API_KEY" -H "content-type: application/json" \
  -d '{"userId":187,"date":"2026-12-08"}'
```

`userId` accepts `187` or `u187`; `date` is `YYYY-MM-DD` (the same UTC day used in the S3 folder name). Success: `{"success":true,"userId":"u187","date":"2026-12-08","folder":"users/u187/2026-12-08/","deletedCount":42}`. This endpoint does not touch the PHP database, so screenshot metadata rows there must be removed separately.

## Automatic screenshot retention

The uploader can remove expired S3 screenshot day-folders across **all users**.
It discovers user and day folders using paginated delimiter listings, not a
full-bucket object scan. Only user names matching `[A-Za-z0-9_-]{1,64}` and
real `YYYY-MM-DD` dates qualify. Everything under an expired exact
`users/<user>/<date>/` prefix is deleted, including nested objects. Unknown
folders, loose objects outside those day-folders, and future dates are untouched.

The default keeps the last **40 UTC calendar days, today included**: ages
**0..39 are kept; age 40 and older is deleted**. Object timestamps are never
used. The schedule timezone controls when the job wakes up, not the UTC date
comparison. Retention days must be an integer from 7 to 3650; invalid settings
refuse runs without preventing the API from starting. The folder cap must be a
positive safe integer.

Scheduling defaults to disabled and deletion defaults to dry-run. Start with
these lines in `/var/www/html/uploader/shared/.env`:

```dotenv
RETENTION_ENABLED=true
RETENTION_DAYS=40
RETENTION_DRY_RUN=true
RETENTION_CRON="30 3 * * *"
RETENTION_TZ=Asia/Karachi
RETENTION_MAX_FOLDERS_PER_RUN=2000
```

Restart `uploader-api` after changing the file (for example
`pm2 restart uploader-api --update-env`). Review logs before changing only:

```dotenv
RETENTION_DRY_RUN=false
```

Only the exact lowercase value `false` enables scheduled deletion. Only the
exact lowercase value `true` enables scheduling. Invalid cron expressions or
timezones are logged and not scheduled. Runs happen daily at 03:30
Asia/Karachi by default, **never at process startup or deploy**. The process
must be running at the scheduled time; missed runs are not replayed.

Try a single dry-run from the deployed server directory without waiting:

```bash
ENV_FILE=/var/www/html/uploader/shared/.env npm run retention:dry-run
```

This script loads the same env file as the API (`ENV_FILE`, otherwise
`server/.env`, without overriding existing environment variables), always
forces dry-run, prints the summary and exits nonzero for run/user/folder
failures.

The rate-limited manual/status endpoints require `x-api-key`; user Bearer
tokens alone are rejected:

```bash
# Defaults to dry-run even if RETENTION_DRY_RUN=false.
curl -X POST https://uploader.workinsight.net/api/admin/retention/run \
  -H "x-api-key: $UPLOADER_API_KEY" -H "content-type: application/json" \
  -d '{}'

curl https://uploader.workinsight.net/api/admin/retention/status \
  -H "x-api-key: $UPLOADER_API_KEY"

# Explicitly authorize a real deletion run.
curl -X POST https://uploader.workinsight.net/api/admin/retention/run \
  -H "x-api-key: $UPLOADER_API_KEY" -H "content-type: application/json" \
  -d '{"dryRun":false}'
```

Manual runs work even when scheduling is disabled. A concurrent trigger
returns HTTP 409 (`already running`). Invalid job configuration or discovery
failure returns HTTP 503; folder/user failures appear in the summary while
processing continues. Status returns `{ config, running, lastRun }`, including
the default dry-run setting and the last summary's timestamps, counts,
`failedFolders`, `failedUsers`, `truncated`, and duration. Status is in-memory
and resets on restart.

At most 2000 expired folders are attempted per run by default; reaching the cap
sets `truncated` and logs that the next run continues. Real deletion is
idempotent: subsequent runs rediscover any remaining folders. Dry-runs (and
persistent failures) can revisit the same folders; there is no durable cursor.
Dry-run logs show counts per user and only the first 20 candidate folders.
Each run logs totals and attempts a best-effort audit event; failed audit writes
are logged. Partial deletions are counted and retried on a later run.

The in-process lock assumes the existing **one PM2 fork instance**. Do not
scale to multiple uploader processes without a shared lock. The standalone
dry-run script has its own process/lock and cannot delete anything.

**PHP database metadata rows for deleted screenshots are NOT removed by this
job.** It does not call the PHP API.

## Deployment

Use `make help`, `make build`, `make deploy`, `make rollback`, `make push-env`, `make logs`, and `make status` from `server/`. `make push-env` is explicit and never runs as part of deploy.

The production `.env` is `/var/www/html/uploader/shared/.env` with mode `600` and is never removed or overwritten by deploy. `make push-env` updates only `API_BASE_URL`, using the desktop's root `.env.production` by default; set `ENV_SOURCE` to select another desktop configuration. Restart the uploader after updating the environment so it reloads the file. Other production values are preserved.
