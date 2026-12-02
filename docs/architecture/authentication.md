# Authentication

## Current (active)

Runtime mode and API endpoint are loaded from `.env` for development and `.env.production` for production. macOS releases compile non-secret production config with `--dart-define-from-file=.env.production` through `make create-dmg`; runtime files still take precedence (`AppEnv`).

| Mode | Portal login | Local dev login | Local admin testing | Google / Firebase |
|---|---|---|---|---|
| **development** (default) | Enabled | Enabled | Enabled (`admin@witrack.local`) | **Deferred — not active** |
| **production** | Enabled | Disabled | Disabled | Deferred |

The login screen offers **Login With Portal** in both environments. This calls
`POST tracker/generate-token` on the configured PHP API, opens the returned
portal URL in the browser, and handles the `witrack://` callback. Portal login
must not be gated by the flags for local development identities.

### Development identities

- `dev@witrack.local` — standard local user
- `admin@witrack.local` — Development Admin (local policy testing)

Session: SharedPreferences user id/token + Drift `users` row. Logout clears the session.

## Deferred (dynamic when re-enabled)

Google OAuth / Firebase are **not wired** into the desktop app for now. Portal
authentication is active and uses backend-provided user data.

When re-enabled with a real backend:

- Use a provider adapter + `ApiResult` (`lib/core/network/api_result.dart`) — no hardcoded roles/emails in UI.
- Unknown response fields stay in `raw` maps; UI must tolerate missing optional keys.
- See [backend-api.md](backend-api.md) for endpoints + JSON.
