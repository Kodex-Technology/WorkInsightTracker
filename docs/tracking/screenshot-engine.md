# Screenshot engine

## Schedule

- Fixed interval: default **10 min**; options **5 / 10 / 15**
- Only while session is **Tracking** or **Idle**
- Never while **Paused** or **Stopped**
- Randomized scheduler is future extension only

## Capture

- All active displays (multi-monitor)
- Store one encrypted file per display capture (or multi-page package — decide at M4 and record in [decisions.md](../planning/decisions.md))
- Optional user notification on capture

## Storage

- Use `API_BASE_URL` for ordinary WorkInsight PHP API calls, including login, attendance, settings, and screenshot records.
- Use `S3_SIGNING_API_BASE_URL` only for `POST /v1/screenshots/meta` (presigned upload URL/object key) and `GET /v1/screenshots/url` (fresh viewing URL).
- PUT PNG bytes directly to private S3 using exactly the signer's required headers; do not send image bytes through the PHP API.
- S3 object key: `users/u<sub>/YYYY-MM-DD/<screenshotId>.png`.
- S3 server-side AES-256 encryption is requested by the signer. The durable screenshot reference is the object key; request a fresh viewing URL when needed.
- AWS credentials stay in the Node service and never ship in the desktop app.
- Each display capture gets an independent screenshot ID and object key. The local row keeps its encrypted image until S3 upload and PHP API metadata synchronization both succeed.
- Pending and failed rows retry at startup, after sign-in, and periodically. If an object key is already stored, retry only the metadata request.
- The gallery requests fresh viewing URLs through the uploader and reads screenshot records from the PHP API.

## Performance

Compress before encrypt; avoid capturing on UI thread; bound concurrent encodes.
