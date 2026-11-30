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

- Request short-lived S3 PUT and GET URLs together from the local Node signing service, then upload PNG bytes directly to private S3; do not call the Laravel upload API.
- S3 object key: `users/{user_id}/YYYY-MM-DD/{uuid}.png`.
- S3 server-side AES-256 encryption is requested by the signer. Persist the signed GET URL for the gallery; refresh it only when it expires.
- AWS credentials stay in the Node service and never ship in the desktop app.
- Each screenshot row is associated with its signed-in user and local session, and stores its S3 object key and latest signed URL in Drift metadata. The gallery filters local rows by signed-in user, then fetches each linked S3 object through a refreshed signed URL instead of listing S3 or polling a separate remote endpoint.
- Uploads happen only after interval/manual capture. Failed uploads are not retried automatically at startup.
- New screenshot image files are not retained locally.

## Performance

Compress before encrypt; avoid capturing on UI thread; bound concurrent encodes.
