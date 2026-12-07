# Architecture decisions

## Idle and Paused Gaps Extend Their Section (2026-12-07)

Idle/paused time after a closed attendance section is attached to that section:
when the gap ends (or on stop/logout/exit) the same section ID is upserted with
`to` = gap end and `idleMs`/`pausedMs` = the gap split by wall-clock type,
because the PHP total is sum(to − from) − (idleMs + pausedMs). The outbox row
returns to pending whenever `to` or the totals grow, including while offline;
oldest-first ordering sends the extended section before the next one. Only the
attendance payload changes; local session totals are untouched.

## Durable Attendance and Release Guardrails (2026-12-07)

Attendance sections are written to Drift before any network attempt and
heartbeated from the existing tracking ticker. A single serialized worker sends
oldest sections first with exponential retry; 401 pauses until re-login and
non-retryable 4xx responses are retained as rejected rows. Screenshot metadata
waits until its section has reached the attendance endpoint once. App startup
closes rows left open at their last saved heartbeat, never at the new startup
time. Schema v9 adds this outbox without changing the PHP contract.

`pubspec.yaml` is the release version source. macOS bumps before packaging and
verifies bundle version metadata; Windows consumes that exact checked-in version
and refuses a repeat of its locally recorded prior Windows build. The app
compares numeric version segments and blocks only older release builds, using
the last successful server requirement offline; debug/profile remain fail-open.
Screenshot capture scheduling draws a fresh secure integer delay in the latter
half of the configured maximum interval.

## Local Accounting and Runtime Recovery Repairs (2026-12-03)

Local interval rows store run-clock deltas; dashboard overlays add only the live
segment, not the whole run. The transactional `repair.segment_durations.v1`
app-settings flag gates a one-time completed-row repair: totals exceeding wall
duration by more than five seconds are clamped to wall duration, allocating idle
then paused, with nonnegative active remainder. Open rows are not rewritten.
Existing totals include active, idle, and paused time.

Zone-less server timestamps are UTC. New captures carry `capturedAtUtc`
provenance; gallery sync preserves local instants. Uploaded legacy rows without
that provenance or `serverUtcV1` are repaired only for the known five-hour/local
offset signature, then marked. Other existing timestamps are retained.
Repair counts are logged. No S3 object or backend timestamp is rewritten.

Only errors before the first app frame may replace the root with a fatal screen.
Runtime errors are redacted and logged; screenshot workers guard their own
failures, including persistence during recovery. Upload 401 cooldown remains five
minutes and does not stop tracking or the background retry worker.

## Active Backend Sections (2026-12-03)

Backend attendance and screenshot grouping share one UUID per continuous active
stretch, independent of local per-interval segments. Drift v8 persists a nullable
`screenshots.section_id`; legacy uploads fall back to `session_id`. Shared Dart
status events forward optional last-input age from existing poll snapshots for
idle-end clamping. Attendance writes are ordered per section and nonblocking;
final closure has three bounded attempts. Native engines, Pigeon, PHP contracts,
S3 signing, and object keys are unchanged. Exit closure is best-effort when the
process is terminating; this does not add crash recovery or a durable attendance
outbox.

## Organization Policy Reads and Title Permission (2026-12-02)

Authenticated policy reads are independent of the legacy write flag. The tracking
controller owns auth-driven refresh, single-flight requests, cache merge, and
backoff. The existing shared MethodChannel policy contract gains an optional
`collectWindowTitles` field, default false. macOS reads titles through Accessibility
only when permitted; Windows currently ignores this field and remains app-only.
No Windows native changes or new user-facing organization settings are introduced.

## ADR-001 — Single Flutter app (defer packages)

**Decision:** Start as one Flutter application with layered folders; extract packages only if boundaries hurt after M3.  
**Why:** Avoid premature monorepo overhead.  
**Date:** 2026-11-11

## ADR-002 — Windows-first, shared engine interface

**Decision:** Ship Windows C++ engine first; keep Pigeon contract stable for future Swift.  
**Why:** Fastest path to a real tracker on the development OS.  
**Date:** 2026-11-11

## ADR-003 — Idle marks state, does not auto-pause

**Decision:** After 5 minutes idle, enter Idle; do not auto-pause/stop.  
**Why:** Product policy — user retains control.  
**Date:** 2026-11-11

## ADR-004 — Fixed screenshot intervals first

**Decision:** Fixed 5/10/15 minute intervals; randomized scheduler later.  
**Why:** Simpler correctness; extensible scheduler interface.  
**Date:** 2026-11-11

## ADR-005 — Local auth before Google OAuth

**Decision:** Fully functional local dev auth in Phase 1; Google PKCE prepared.  
**Why:** Unblocks tracking work without OAuth credentials.  
**Date:** 2026-11-11

## ADR-006 — Activity signal via GetLastInputInfo

**Decision:** Persist idle-age activity signals (`secondsSinceLastInput`, `isActiveSignal`). Do not fabricate keyboard/mouse event counts.  
**Why:** `GetLastInputInfo` cannot provide exact input counts; privacy-respecting and honest.  
**Date:** 2026-11-11

## ADR-007 — MethodChannel poll bridge for vertical slice

**Decision:** Use MethodChannel `poll` snapshots (1s) instead of EventChannel push for the first Windows engine.  
**Why:** Avoids cross-thread EventSink complexity while keeping a stable Dart `TrackingEngine` interface.  
**Date:** 2026-11-11

## ADR-008 — Vertical slice before secondary screens

**Decision:** Deliver auth + native tracking + dashboard controls + Drift persistence before tray/screenshots/full reports.  
**Why:** Fastest path to a real Start Tracking experience.  
**Date:** 2026-11-11

## ADR-009 — Firebase Auth IdP + PKCE system browser + web admin

**Decision (superseded for now):** Firebase Google Auth + web admin was prototyped, then **deferred**. Desktop ships with local development auth only until Google/Firebase is re-enabled deliberately.  
**Why:** Disk/SDK and setup friction blocked a reliable Windows Google auth path; product priority is working local tracking.  
**Date:** 2026-11-12

## ADR-010 — Remove Reports screen

**Decision:** Delete the Reports feature (route, nav, `FeatureId.reports`, `ENABLE_REPORTS`). Insights live on the dashboard Progress rings + activity sparkline.  
**Why:** Duplicate surface; dashboard already shows live Active/Idle/Paused mix.  
**Date:** 2026-11-13

## ADR-011 — Single backend-api.md + readiness doc

**Decision:** Replace split backend/gap/roadmap limitation docs with `docs/architecture/backend-api.md` (APIs/JSON) and `docs/planning/weaknesses-and-readiness.md`. macOS is architecture-ready, not claimed 100% until Mac QA.  
**Why:** Fewer duplicate MDs; clearer deploy contract.  
**Date:** 2026-11-13

## ADR-012 — Windows Single-Instance Deep Link Forwarding

**Decision:** Enforce single-instance execution on Windows using a named Mutex and `WM_COPYDATA` message forwarding. When a deep link (`witrack://...`) is opened while the app is running, the second instance forwards the URI to the running instance, brings the existing window to the foreground, navigates to authentication, and exits.
**Why:** Prevents multiple tracker window instances and ensures deep link tokens (auth flow) are seamlessly handled by the active running instance.
**Date:** 2026-11-13

## ADR-013 — Optional Project and Task for Tracking Start

**Decision:** Make project and task selection optional for starting tracking. Users can start the timer without a project or task, or select a project and task if desired.
**Why:** Increases flexibility for unstructured work while maintaining full project/task attribution when projects/tasks are used.
**Date:** 2026-11-13

## ADR-014 — Local Node signer for screenshot uploads

**Decision:** Each display capture requests a short-lived PUT URL and object key from the uploader, uploads PNG bytes directly to private S3, then saves screenshot metadata through the WorkInsight PHP API. The uploader validates the token using the shared `API_BASE_URL`, and object keys use `users/u<sub>/YYYY-MM-DD/<screenshotId>.png`. The desktop retains encrypted local files until upload and metadata sync complete, retries pending/failed rows, and refreshes viewing links through the uploader. AWS credentials remain on the uploader.
**Why:** Keep image bytes out of the PHP API while preserving user-scoped metadata, retryability, and private S3 storage.
**Date:** 2026-11-30

## ADR-015 — PHP API screenshot metadata and attendance sync

**Decision:** Keep the Node service responsible for private S3 signing. The desktop saves screenshot IDs, session IDs, and object keys through authenticated PHP API endpoints. The API scopes records to the authenticated portal user; Drift caches those records for the gallery. Use the same `API_BASE_URL` for login, settings, screenshots, and attendance.
**Why:** The portal needs durable user-scoped screenshot/session metadata and attendance updates. S3 paths use the validated token subject while database ownership remains server-controlled.
**Date:** 2026-11-30

## ADR-016 — Self-contained macOS releases and startup failure boundary

**Decision:** Compile non-secret production config into macOS releases while retaining runtime-file precedence. Guard startup, framework, and uncaught async failures with a provider-independent error screen and sanitized diagnostics. Package a verified drag-install DMG; default to ad-hoc signing and optionally use Developer ID plus notarization through external Keychain profiles.
**Why:** An installed app cannot depend on the source checkout's dotenv file. Configuration failures must remain readable before providers initialize; ad-hoc signing must never be presented as Gatekeeper-approved distribution.
**Date:** 2026-12-02
