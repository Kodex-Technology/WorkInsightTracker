import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/tracking/session_repository.dart';

void main() {
  test(
    'activity query joins segments to the requested user and window',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = SessionRepository(db);
      final start = DateTime.utc(2026);
      final first = await repo.createSession(userId: 'user', startedAt: start);
      final second = await repo.createSession(userId: 'user', startedAt: start);
      final other = await repo.createSession(userId: 'other', startedAt: start);
      await repo.openAppUsage(sessionId: first, appName: 'First', at: start);
      await repo.closeOpenAppUsage(
        sessionId: first,
        at: start.add(const Duration(seconds: 5)),
      );
      await repo.openAppUsage(
        sessionId: second,
        appName: 'Second',
        at: start.add(const Duration(seconds: 5)),
      );
      await repo.openAppUsage(
        sessionId: other,
        appName: 'Other user',
        at: start,
      );
      final intervals = await repo.appUsageForUserWindow(
        userId: 'user',
        start: start.add(const Duration(seconds: 3)),
        end: start.add(const Duration(seconds: 10)),
      );
      expect(intervals.map((row) => row.appName).toSet(), {'First', 'Second'});
      await db.close();
    },
  );

  test('v9 upgrades both activity columns without losing rows', () async {
    final directory = await Directory.systemTemp.createTemp(
      'witrack-migration-',
    );
    final file = File('${directory.path}/db.sqlite');
    try {
      var db = AppDatabase(NativeDatabase(file));
      await db.customStatement(
        "INSERT INTO tracking_sessions (id, user_id, state, started_at) VALUES ('segment', 'user', 'tracking', 100)",
      );
      await db.customStatement(
        "INSERT INTO app_usage_intervals (session_id, app_name, started_at) VALUES ('segment', 'App', 100)",
      );
      await db.customStatement(
        "INSERT INTO attendance_outbox (section_id, user_id, started_at, last_to, idle_ms, paused_ms, updated_at) VALUES ('section', 'user', 100, 110, 0, 0, 110)",
      );
      await db.customStatement(
        'ALTER TABLE app_usage_intervals DROP COLUMN window_title',
      );
      await db.customStatement(
        'ALTER TABLE attendance_outbox DROP COLUMN activity_json',
      );
      await db.customStatement('PRAGMA user_version = 9');
      await db.close();

      db = AppDatabase(NativeDatabase(file));
      final interval = await db.select(db.appUsageIntervals).getSingle();
      final section = await db.select(db.attendanceOutbox).getSingle();
      expect(interval.appName, 'App');
      expect(interval.windowTitle, isNull);
      expect(section.sectionId, 'section');
      expect(section.activityJson, isNull);
      await db.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
