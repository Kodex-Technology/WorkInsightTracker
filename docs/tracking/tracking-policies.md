# Tracking policies (source of truth)

Any new default must be added here **before** implementation.

## Locked defaults

| Policy | Value |
|---|---|
| Activity evaluation interval | **10 seconds** |
| Idle threshold | **5 minutes** without input |
| Idle behavior | Mark session **Idle**; do **not** auto-pause or auto-stop |
| Screenshot interval (default) | **10 minutes** |
| Screenshot interval options | **1, 5, 10, 15** minutes (admin/settings; min **1**) |
| Screenshot schedule | Randomized from 50% to 100% of the configured interval |
| Tracking section rollover | Close the current local session segment and open a new segment at every configured tracking interval, whether screenshots are enabled or not |
| Capture while | Authorized **Tracking** with an open backend section only |
| No capture while | **Idle**, **Paused**, or **Stopped** |
| Input tracking | Non-content activity signals only |
| Activity signal source (Windows) | `GetLastInputInfo` idle age; **no fabricated key/mouse counts** |
| Activity sample fields | `secondsSinceLastInput`, `isActiveSignal` (idle age under 10s), `foregroundApp` |
| Screenshot productivity | **Active sample %** over the interval since previous capture (or session start): `activeSamples / totalSamples × 100` |
| Screenshot event detail | Interval summary only: input-activity pulses, app/focus switches, idle enters, session events — **no** key/mouse content, **no** fabricated click counters |
| Task productivity | Average of that task’s screenshot productivity scores for the filtered day (when screenshots exist) |
| Keystroke content | **Never** recorded |
| Window titles | **Off by default**; macOS collects titles only when organization policy permits; Windows remains process-name-only |
| Clipboard / passwords | **Never** collected |
| Application tracking | Foreground app + permitted window metadata |
| Attendance activity | Send cumulative foreground application names and durations with each attendance section; include window titles only when organization policy permits. Omit titles containing URLs. |
| Storage | Each interval capture makes one signing request that returns short-lived PUT and GET URLs, followed by one direct S3 PUT. Keys are `users/{stable_public_user_id}/YYYY-MM-DD/{uuid}.png`; the signer maps verified identities to stable readable IDs such as `user1`, never the portal UID. Screenshots are associated with both user ID and local session ID in Drift. The gallery queries local records by signed-in user and fetches the linked S3 object through a refreshed signed URL. Store the latest signed URL for display and refresh it only when expired. Do not retry older captures automatically on startup. Image files are not retained locally for new captures. |
| Uploader S3 retention | Scheduling is disabled by default; dry-run defaults to true. When enabled, run daily at 03:30 Asia/Karachi (never on startup). Keep 40 UTC calendar days including today (ages 0..39); delete validated screenshot day-folders aged 40 or more across all users, never future dates. Configurable retention is 7..3650 days, with at most 2000 expired folders per run by default. PHP screenshot metadata is not removed. |
| Background | Continue while minimized to tray |
| Stop/pause | User-controlled only (plus explicit recovery flows) |
| Privacy | Disclosure, permissions, sensitive-app exclusions |
| Idle / screenshot notices | **Separate native toast windows** (not in-app overlays); bottom-right of work area; closable; auto-dismiss ~7s |
| Notice feature flags | Admin: `idleNotices`, `screenshotNotices` (default on); screenshot also respects Settings `notifyOnScreenshot` |

## Sensitive app exclusions

User-configurable exclusion list (process name / app id). While excluded app is foreground:

- Do not record window titles that may be sensitive (store app identity only or skip interval — exact behavior documented in [application-monitoring.md](application-monitoring.md) before coding)
- Screenshots skipped for that interval

## Time accounting

- Attendance uses Asia/Karachi dates. For a daytime shift, tracked time before or after the scheduled hours belongs to the same calendar date. An overnight shift retains the date on which the shift starts.
- Idle and paused gaps stop at the first Asia/Karachi midnight after they begin. A later return opens a new section at the actual return time. This avoids extending yesterday's attendance through an unattended night. Gap heartbeats follow the same boundary.

- A backend section is one continuous active stretch, with a UUID v4 independent of local interval segments. Start, resume, and idle return open a section; pause, idle, stop, logout, and exit close it. Pause/idle gaps have no captures and no attendance row of their own: a gap belongs to the section it follows (see below).
- Attendance check-in and interval updates reuse the section ID. Final closure is at least one epoch second after check-in. Idle ends at event time minus reported last-input age, clamped to section start and the latest interval update; missing age falls back to event time with `endSource=eventTime` logging.
- **Gap rule**: the idle and/or paused stretch after a section (until return from idle or resume) extends that same section. The gap starts at the section end (idle: backdated last input; pause: pause time). When it ends — return, resume, stop, logout, or exit — the section's `to` becomes the gap end and `idleMs`/`pausedMs` carry the gap split by wall-clock type (idle until the pause time, paused afterwards) plus any idle/paused the session clock counted inside the section. The next section opens at the same instant. While the gap is ongoing the outbox row is heartbeated about once a minute (`to` = now, running totals), so a crash closes it at the last heartbeat. Backend math: day total = sum(to − from) − (idleMs + pausedMs). Local session totals and Today are unchanged.
- Screenshot rows persist a nullable backend section ID for restart-safe uploads; legacy rows fall back to their local session ID. Section attendance counters are deltas, never whole-run totals. Attendance uses a durable outbox and retries transient failures in the background. Screenshot upload waits for an unsynced section only while attendance can be synced; missing or rejected rows and unavailable integration or authentication do not block it. Captures at least ten minutes old bypass the gate with a log.
- **activeMs**: time in Tracking with system awake/unlocked
- **idleMs**: time in Idle state
- **pausedMs**: time in Paused
- Sleep and lock intervals are **excluded** from active work and recorded as session signals

## Project / task start rules

- **No default project or default task** is auto-created. Projects and tasks are now **optional**.
- Tracking segments can be started with or without a project and task.
- **Start Tracking** is enabled whenever tracking is stopped or in an error state, regardless of whether a project or task is selected.
- **Project click** → browse / select project only; **never** starts or switches the timer.
- **Task click** → always **ask** (“Are you sure you want to start/switch this task?”); on confirm, start if stopped or switch if live (current task segment ends; **Today (all work)** continues).
- **Mark completed / Delete** → if a timer is open, **ask**; on confirm, **stop first**, then mutate. Never auto-restart after that stop.
- Completed tasks move to a separate **Completed** list (feature-flagged); day/week/month progress still includes their locked time.
- **Tracking core** (timer / events / capture) is the master feature and cannot be turned off in admin toggles.

## Changing policies

Organization rules are read automatically from `GET tracker/settings` on sign-in,
session restore, tracking start, and every minute while signed in. Failed reads use
the last cached rules with bounded retry backoff; HTTP 401 waits for a new login.
Remote fields are merged into `app_settings` without changing onboarding or tray
preferences. Screenshot intervals accept 1 through 240 minutes, not just UI options.
Runtime changes apply without restarting tracking. Disabled screenshots clear their
schedule; attendance/segment updates continue independently. Idle inclusion affects
active-time and productivity reporting. Window titles are collected only with
explicit organization permission on supported native engines.
