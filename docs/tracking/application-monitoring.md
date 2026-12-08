# Application monitoring

## Captured fields

- Process name / executable
- Application display name when available
- Window title **only when permitted** and app not excluded
- Start/end timestamps for foreground intervals

## Behavior

- On foreground change, close previous `app_usage_intervals` row and open a new one
- Honor sensitive exclusions from settings
- No browser URL scraping in Phase 1 unless separately decided and documented

## Privacy

Window titles can contain secrets (email subjects, filenames). Prefer exclusions
and clear user disclosure. Default: do not collect titles. macOS reads the focused
window title through Accessibility only when `collect_window_titles` is true and
stores it on the foreground interval and as a `window_title` session event.
Titles that look like URLs are omitted using conservative pattern matching;
this can also omit ordinary dotted or URI-like titles and cannot identify every
possible URL. Permission denial yields no title.
Windows currently collects application/process identity only and ignores the
title policy; enabling title collection there requires a future native change.

Attendance sync includes cumulative application names and foreground durations
for each active section, and permitted window titles when available. Idle and
paused gaps are excluded.
