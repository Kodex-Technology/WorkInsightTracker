import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/tracking/productivity.dart';

class SessionRepository {
  SessionRepository(this._db);

  final AppDatabase _db;
  final _uuid = const Uuid();

  Future<int> repairCumulativeSessionDurations() => _db.transaction(() async {
    const key = 'repair.segment_durations.v1';
    final flag = await (_db.select(
      _db.appSettings,
    )..where((row) => row.key.equals(key))).getSingleOrNull();
    if (flag != null) return 0;
    final rows = await (_db.select(
      _db.trackingSessions,
    )..where((row) => row.endedAt.isNotNull())).get();
    var repaired = 0;
    for (final row in rows) {
      final duration = row.endedAt!
          .difference(row.startedAt)
          .inMilliseconds
          .clamp(0, 1 << 62)
          .toInt();
      if (row.activeMs + row.idleMs + row.pausedMs <= duration + 5000) {
        continue;
      }
      final idle = row.idleMs.clamp(0, duration).toInt();
      final paused = row.pausedMs.clamp(0, duration - idle).toInt();
      await (_db.update(
        _db.trackingSessions,
      )..where((item) => item.id.equals(row.id))).write(
        TrackingSessionsCompanion(
          activeMs: Value(duration - idle - paused),
          idleMs: Value(idle),
          pausedMs: Value(paused),
        ),
      );
      repaired++;
    }
    await _db
        .into(_db.appSettings)
        .insert(AppSettingsCompanion.insert(key: key, value: 'done'));
    // ignore: avoid_print
    print('[witrack.repair] segmentDurations repaired=$repaired');
    return repaired;
  });

  Future<String> createSession({
    required String userId,
    String? workspaceId,
    String? projectId,
    String? taskId,
    DateTime? startedAt,
  }) async {
    final id = _uuid.v4();
    final now = (startedAt ?? DateTime.now()).toUtc();
    await _db
        .into(_db.trackingSessions)
        .insert(
          TrackingSessionsCompanion.insert(
            id: id,
            userId: userId,
            workspaceId: Value(workspaceId),
            projectId: Value(projectId),
            taskId: Value(taskId),
            state: 'tracking',
            startedAt: now,
          ),
        );
    await addEvent(sessionId: id, type: 'started', at: now);
    return id;
  }

  Future<void> updateState({
    required String sessionId,
    required String state,
  }) async {
    await (_db.update(_db.trackingSessions)
          ..where((t) => t.id.equals(sessionId)))
        .write(TrackingSessionsCompanion(state: Value(state)));
    await addEvent(sessionId: sessionId, type: 'state:$state');
  }

  Future<void> updateDurations({
    required String sessionId,
    required int activeMs,
    required int idleMs,
    required int pausedMs,
  }) async {
    await (_db.update(
      _db.trackingSessions,
    )..where((t) => t.id.equals(sessionId) & t.endedAt.isNull())).write(
      TrackingSessionsCompanion(
        activeMs: Value(activeMs),
        idleMs: Value(idleMs),
        pausedMs: Value(pausedMs),
      ),
    );
  }

  Future<void> completeSession({
    required String sessionId,
    required int activeMs,
    required int idleMs,
    required int pausedMs,
    DateTime? endedAt,
  }) async {
    final now = (endedAt ?? DateTime.now()).toUtc();
    await (_db.update(
      _db.trackingSessions,
    )..where((t) => t.id.equals(sessionId))).write(
      TrackingSessionsCompanion(
        state: const Value('stopped'),
        endedAt: Value(now),
        activeMs: Value(activeMs),
        idleMs: Value(idleMs),
        pausedMs: Value(pausedMs),
      ),
    );
    await addEvent(sessionId: sessionId, type: 'stopped', at: now);
  }

  Future<void> addEvent({
    required String sessionId,
    required String type,
    String? payload,
    DateTime? at,
  }) async {
    await _db
        .into(_db.sessionEvents)
        .insert(
          SessionEventsCompanion.insert(
            sessionId: sessionId,
            type: type,
            at: (at ?? DateTime.now()).toUtc(),
            payload: Value(payload),
          ),
        );
  }

  Future<void> addActivitySample({
    required String sessionId,
    required DateTime sampledAt,
    required int secondsSinceLastInput,
    required bool isActiveSignal,
    String? foregroundApp,
  }) async {
    await _db
        .into(_db.activitySamples)
        .insert(
          ActivitySamplesCompanion.insert(
            sessionId: sessionId,
            sampledAt: sampledAt.toUtc(),
            secondsSinceLastInput: secondsSinceLastInput,
            isActiveSignal: isActiveSignal,
            foregroundApp: Value(foregroundApp),
          ),
        );
  }

  Future<void> openAppUsage({
    required String sessionId,
    required String appName,
    String? exeName,
    String? windowTitle,
    required DateTime at,
  }) async {
    await closeOpenAppUsage(sessionId: sessionId, at: at);
    await _db
        .into(_db.appUsageIntervals)
        .insert(
          AppUsageIntervalsCompanion.insert(
            sessionId: sessionId,
            appName: appName,
            exeName: Value(exeName),
            windowTitle: Value(windowTitle),
            startedAt: at.toUtc(),
          ),
        );
  }

  Future<void> closeOpenAppUsage({
    required String sessionId,
    required DateTime at,
  }) async {
    final open = await (_db.select(
      _db.appUsageIntervals,
    )..where((t) => t.sessionId.equals(sessionId) & t.endedAt.isNull())).get();
    for (final row in open) {
      await (_db.update(_db.appUsageIntervals)
            ..where((t) => t.id.equals(row.id)))
          .write(AppUsageIntervalsCompanion(endedAt: Value(at.toUtc())));
    }
  }

  Future<void> openIdleInterval({
    required String sessionId,
    required DateTime at,
  }) async {
    await _db
        .into(_db.idleIntervals)
        .insert(
          IdleIntervalsCompanion.insert(
            sessionId: sessionId,
            startedAt: at.toUtc(),
          ),
        );
  }

  Future<void> closeOpenIdleInterval({
    required String sessionId,
    required DateTime at,
  }) async {
    final open = await (_db.select(
      _db.idleIntervals,
    )..where((t) => t.sessionId.equals(sessionId) & t.endedAt.isNull())).get();
    for (final row in open) {
      await (_db.update(_db.idleIntervals)..where((t) => t.id.equals(row.id)))
          .write(IdleIntervalsCompanion(endedAt: Value(at.toUtc())));
    }
  }

  Stream<List<TrackingSession>> watchRecentSessions({int limit = 20}) {
    return (_db.select(_db.trackingSessions)
          ..orderBy([(t) => OrderingTerm.desc(t.startedAt)])
          ..limit(limit))
        .watch();
  }

  /// Sessions that started on the user's local calendar day.
  Stream<List<TrackingSession>> watchSessionsForLocalDay({
    required String userId,
    required DateTime localDay,
  }) async* {
    await repairCumulativeSessionDurations();
    final localStart = DateTime(localDay.year, localDay.month, localDay.day);
    final localEnd = localStart.add(const Duration(days: 1));
    final start = localStart.toUtc();
    final end = localEnd.toUtc();
    yield* (_db.select(_db.trackingSessions)
          ..where(
            (t) =>
                t.userId.equals(userId) &
                t.startedAt.isBiggerOrEqualValue(start) &
                t.startedAt.isSmallerThanValue(end),
          )
          ..orderBy([(t) => OrderingTerm.desc(t.startedAt)]))
        .watch();
  }

  /// [localDay] is a calendar day in the user's local timezone.
  /// Bounds are converted to UTC so events stored in UTC match the local day.
  Stream<List<SessionEvent>> watchEventsForDay(DateTime localDay) {
    final localStart = DateTime(localDay.year, localDay.month, localDay.day);
    final localEnd = localStart.add(const Duration(days: 1));
    final start = localStart.toUtc();
    final end = localEnd.toUtc();
    return (_db.select(_db.sessionEvents)
          ..where((t) => t.at.isBetweenValues(start, end))
          ..orderBy([(t) => OrderingTerm.asc(t.at)]))
        .watch();
  }

  Future<List<AppUsageInterval>> appUsageForSession(String sessionId) {
    return (_db.select(_db.appUsageIntervals)
          ..where((t) => t.sessionId.equals(sessionId))
          ..orderBy([(t) => OrderingTerm.asc(t.startedAt)]))
        .get();
  }

  Future<List<AppUsageInterval>> appUsageForUserWindow({
    required String userId,
    required DateTime start,
    required DateTime end,
  }) async {
    final usage = _db.appUsageIntervals;
    final sessions = _db.trackingSessions;
    final query =
        _db.select(usage).join([
          innerJoin(sessions, sessions.id.equalsExp(usage.sessionId)),
        ])..where(
          sessions.userId.equals(userId) &
              usage.startedAt.isSmallerThanValue(end.toUtc()) &
              (usage.endedAt.isNull() |
                  usage.endedAt.isBiggerThanValue(start.toUtc())),
        );
    return (await query.get()).map((row) => row.readTable(usage)).toList();
  }

  /// Productivity + event rollup for one screenshot interval (existing tables only).
  Future<ScreenshotProductivity> productivityForWindow({
    required String sessionId,
    required DateTime windowStart,
    required DateTime windowEnd,
    bool excludeIdleFromActive = true,
    int idleThresholdSeconds = 300,
  }) async {
    final start = windowStart.toUtc();
    final end = windowEnd.toUtc();

    final samples =
        await (_db.select(_db.activitySamples)
              ..where(
                (t) =>
                    t.sessionId.equals(sessionId) &
                    t.sampledAt.isBiggerOrEqualValue(start) &
                    t.sampledAt.isSmallerThanValue(end),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.sampledAt)]))
            .get();

    final events =
        await (_db.select(_db.sessionEvents)
              ..where(
                (t) =>
                    t.sessionId.equals(sessionId) &
                    t.at.isBiggerOrEqualValue(start) &
                    t.at.isSmallerThanValue(end),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.at)]))
            .get();

    final apps =
        await (_db.select(_db.appUsageIntervals)
              ..where(
                (t) =>
                    t.sessionId.equals(sessionId) &
                    t.startedAt.isBiggerOrEqualValue(start) &
                    t.startedAt.isSmallerThanValue(end),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.startedAt)]))
            .get();

    final inputPulses = samples.where((sample) => sample.isActiveSignal).length;
    final active = samples
        .where(
          (sample) =>
              sample.isActiveSignal ||
              (!excludeIdleFromActive &&
                  sample.secondsSinceLastInput >= idleThresholdSeconds),
        )
        .length;
    final total = samples.length;
    final idleEnters = events.where((e) => e.type == 'state:idle').length;

    final appCounts = <String, int>{};
    for (final app in apps) {
      appCounts[app.appName] = (appCounts[app.appName] ?? 0) + 1;
    }
    final appStats =
        appCounts.entries
            .map((e) => AppFocusStat(name: e.key, count: e.value))
            .toList()
          ..sort((a, b) => b.count.compareTo(a.count));

    final detail = <ProductivityEvent>[
      for (final e in events)
        ProductivityEvent(at: e.at, type: e.type, label: e.payload),
      for (final app in apps)
        ProductivityEvent(
          at: app.startedAt,
          type: 'app_switch',
          label: app.appName,
        ),
    ]..sort((a, b) => a.at.compareTo(b.at));

    // Cap detail list for UI/storage size — keep newest-most of the window.
    final capped = detail.length > 80
        ? detail.sublist(detail.length - 80)
        : detail;

    return ScreenshotProductivity(
      percent: productivityPercent(activeSamples: active, totalSamples: total),
      activeSamples: active,
      totalSamples: total,
      inputPulses: inputPulses,
      appSwitches: apps.length,
      idleEnters: idleEnters,
      windowStart: start,
      windowEnd: end,
      events: capped,
      apps: appStats,
    );
  }

  Future<Duration> trackedToday(String userId, {DateTime? now}) async {
    await repairCumulativeSessionDurations();
    final at = now ?? DateTime.now();
    final dayStart = DateTime(at.year, at.month, at.day).toUtc();
    final dayEnd = DateTime(at.year, at.month, at.day + 1).toUtc();
    final rows =
        await (_db.select(_db.trackingSessions)..where(
              (t) =>
                  t.userId.equals(userId) &
                  t.startedAt.isBiggerOrEqualValue(dayStart) &
                  t.startedAt.isSmallerThanValue(dayEnd),
            ))
            .get();
    var ms = 0;
    for (final row in rows) {
      ms += row.activeMs + row.idleMs + row.pausedMs;
    }
    return Duration(milliseconds: ms);
  }

  /// Sessions whose [startedAt] falls in the local calendar range
  /// `[localStartDay, localEndDayExclusive)`.
  Future<List<TrackingSession>> sessionsInLocalRange({
    required String userId,
    required DateTime localStartDay,
    required DateTime localEndDayExclusive,
  }) {
    final start = DateTime(
      localStartDay.year,
      localStartDay.month,
      localStartDay.day,
    ).toUtc();
    final end = DateTime(
      localEndDayExclusive.year,
      localEndDayExclusive.month,
      localEndDayExclusive.day,
    ).toUtc();
    return (_db.select(_db.trackingSessions)
          ..where(
            (t) =>
                t.userId.equals(userId) &
                t.startedAt.isBiggerOrEqualValue(start) &
                t.startedAt.isSmallerThanValue(end),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.startedAt)]))
        .get();
  }
}
