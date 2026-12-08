import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/screenshots/screenshot_store.dart';
import 'package:witrack/core/utils/server_time.dart';
import 'package:witrack/data/tracking/session_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'server timestamps without zones are UTC; offsets preserve instants',
    () {
      final utc = DateTime.utc(2026, 12, 3, 10, 7, 54);
      expect(parseServerUtc('2026-12-03 10:07:54'), utc);
      expect(parseServerUtc('2026-12-03T10:07:54Z'), utc);
      expect(parseServerUtc('2026-12-03T15:07:54+05:00'), utc);
      expect(parseServerUtc('bad date'), isNull);
      if (Platform.environment['TZ'] == 'Asia/Karachi') {
        expect(parseServerUtc('2026-12-03 10:07:54')!.toLocal().hour, 15);
        expect(parseServerUtc('2026-12-03 10:07:54')!.toLocal().minute, 7);
      }
    },
  );

  test(
    'gallery keeps local capture time, repairs shifted legacy uploads once',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'witrack_gallery_time_',
      );
      final file = File('${directory.path}/gallery.sqlite');
      var db = AppDatabase(NativeDatabase(file));
      addTearDown(() async {
        await db.close();
        await directory.delete(recursive: true);
      });
      var store = ScreenshotStore(db);
      final correct = DateTime.utc(2026, 12, 3, 10, 7, 54);
      final local = await store.persistCapture(
        sessionId: 'local',
        sectionId: 'section',
        displayIndex: 0,
        width: 1,
        height: 1,
        pngBytes: Uint8List(1),
        persistImage: false,
        takenAt: correct,
      );
      await store.updateUploadStatus(id: local.id, status: 'uploaded');
      await db
          .into(db.screenshots)
          .insert(
            ScreenshotsCompanion.insert(
              id: 'legacy',
              sessionId: 'section',
              displayIndex: 0,
              takenAt: correct.subtract(const Duration(hours: 5)),
              filePath: '',
              width: 1,
              height: 1,
              uploadStatus: const Value('uploaded'),
            ),
          );
      Future<void> sync(String id, DateTime at) => store.upsertRemoteScreenshot(
        id: id,
        sessionId: 'section',
        userId: 'user',
        objectKey: 'key',
        s3Url: 'https://storage.example.test/image',
        takenAt: at,
      );
      await sync(local.id, correct.add(const Duration(hours: 5)));
      await sync('legacy', correct);
      final rows = await db.select(db.screenshots).get();
      expect(rows.map((row) => row.takenAt.toUtc()).toList(), [
        correct,
        correct,
      ]);
      expect(rows.firstWhere((row) => row.id == local.id).sectionId, 'section');
      await sync('legacy', correct.add(const Duration(hours: 5)));
      final repaired = await (db.select(
        db.screenshots,
      )..where((row) => row.id.equals('legacy'))).getSingle();
      expect(repaired.takenAt.toUtc(), correct);
      expect(store.timestampRepairs, 1);
      await db.close();
      db = AppDatabase(NativeDatabase(file));
      store = ScreenshotStore(db);
      await sync('legacy', correct);
      await sync(local.id, correct.add(const Duration(hours: 5)));
      final reopened = await db.select(db.screenshots).get();
      expect(reopened.every((row) => row.takenAt.toUtc() == correct), isTrue);
      expect(store.timestampRepairs, 0);
    },
  );

  test('one-time duration repair clamps cumulative rows and leaves valid/open rows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SessionRepository(db);
    final start = DateTime.utc(2026, 12, 3, 10);
    for (var minute = 1; minute <= 6; minute++) {
      final id = await repo.createSession(
        userId: 'user',
        startedAt: start.add(Duration(minutes: minute - 1)),
      );
      await repo.completeSession(
        sessionId: id,
        activeMs: minute * 60000,
        idleMs: 0,
        pausedMs: 0,
        endedAt: start.add(Duration(minutes: minute)),
      );
    }
    final clampedId = await repo.createSession(
      userId: 'user',
      startedAt: start,
    );
    await repo.completeSession(
      sessionId: clampedId,
      activeMs: 900000,
      idleMs: 50000,
      pausedMs: 50000,
      endedAt: start.add(const Duration(minutes: 1)),
    );
    final openId = await repo.createSession(userId: 'user', startedAt: start);
    await repo.updateDurations(
      sessionId: openId,
      activeMs: 999999,
      idleMs: 0,
      pausedMs: 0,
    );
    expect(await repo.repairCumulativeSessionDurations(), 6);
    final rows = await db.select(db.trackingSessions).get();
    expect(
      rows
          .where((row) => row.endedAt != null)
          .fold<int>(
            0,
            (total, row) => total + row.activeMs + row.idleMs + row.pausedMs,
          ),
      420000,
    );
    final clamped = rows.firstWhere((row) => row.id == clampedId);
    expect(
      [clamped.activeMs, clamped.idleMs, clamped.pausedMs],
      [0, 50000, 10000],
    );
    expect(rows.firstWhere((row) => row.id == openId).activeMs, 999999);
    expect(await repo.repairCumulativeSessionDurations(), 0);
  });

  test('v7 migration preserves legacy screenshots and v9 section IDs survive reopening', () async {
    final directory = await Directory.systemTemp.createTemp('witrack_v7_');
    final file = File('${directory.path}/tracker.sqlite');
    var database = AppDatabase(NativeDatabase(file));
    addTearDown(() async {
      await database.close();
      await directory.delete(recursive: true);
    });

    final store = ScreenshotStore(database);
    final legacy = await store.persistCapture(
      sessionId: 'legacy-session',
      displayIndex: 0,
      width: 1,
      height: 1,
      pngBytes: Uint8List.fromList([1]),
      persistImage: false,
    );
    await database.customStatement(
      'ALTER TABLE screenshots DROP COLUMN section_id',
    );
    await database.customStatement(
      'ALTER TABLE app_usage_intervals DROP COLUMN window_title',
    );
    await database.customStatement('PRAGMA user_version = 7');
    await database.close();

    database = AppDatabase(NativeDatabase(file));
    final migrated = await database.select(database.screenshots).getSingle();
    expect(migrated.id, legacy.id);
    expect(migrated.sessionId, 'legacy-session');
    expect(migrated.sectionId, isNull);
    final version = await database
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.read<int>('user_version'), 10);
    final row = await ScreenshotStore(database).persistCapture(
      sessionId: 'local-segment',
      sectionId: 'backend-section',
      displayIndex: 1,
      width: 1,
      height: 1,
      pngBytes: Uint8List.fromList([2]),
      persistImage: false,
    );
    await database.close();
    database = AppDatabase(NativeDatabase(file));
    final reopened = await (database.select(
      database.screenshots,
    )..where((shot) => shot.id.equals(row.id))).getSingle();
    expect(reopened.sectionId, 'backend-section');
    expect(reopened.sessionId, 'local-segment');
  });

  test('v7 migration tolerates an already present section_id column', () async {
    final directory = await Directory.systemTemp.createTemp(
      'witrack_v7_existing_',
    );
    final file = File('${directory.path}/tracker.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });
    final row = await ScreenshotStore(db).persistCapture(
      sessionId: 'session',
      sectionId: 'existing-section',
      displayIndex: 0,
      width: 1,
      height: 1,
      pngBytes: Uint8List(1),
      persistImage: false,
    );
    await db.customStatement('DROP TABLE attendance_outbox');
    await db.customStatement(
      'ALTER TABLE app_usage_intervals DROP COLUMN window_title',
    );
    await db.customStatement('PRAGMA user_version = 7');
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    final migrated = await db.select(db.screenshots).getSingle();
    expect(migrated.id, row.id);
    expect(migrated.sectionId, 'existing-section');
    expect(await db.select(db.attendanceOutbox).get(), isEmpty);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      10,
    );
  });

  test(
    'screenshot encryption falls back when secure storage is unavailable',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'witrack_screenshot_store_test_',
      );
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await database.close();
        await supportDirectory.delete(recursive: true);
      });

      final bytes = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      final store = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      final row = await store.persistCapture(
        userId: 'test-user',
        sessionId: 'test-session',
        displayIndex: 0,
        width: 1,
        height: 1,
        pngBytes: bytes,
      );

      expect(await File(row.filePath).exists(), isTrue);
      final reopenedStore = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      expect(await reopenedStore.readDecrypted(row), bytes);
    },
  );

  test(
    'pending and failed local screenshots remain retryable until uploaded',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'witrack_pending_screenshots_test_',
      );
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await database.close();
        await supportDirectory.delete(recursive: true);
      });

      final store = ScreenshotStore(
        database,
        supportDirectoryProvider: () async => supportDirectory,
      );
      Future<Screenshot> capture(String sessionId) => store.persistCapture(
        userId: 'test-user',
        sessionId: sessionId,
        displayIndex: 0,
        width: 1,
        height: 1,
        pngBytes: Uint8List.fromList([1, 2, 3]),
      );

      final pending = await capture('pending');
      final failed = await capture('failed');
      final uploaded = await capture('uploaded');
      await store.updateUploadStatus(id: pending.id, status: 'pending');
      await store.updateUploadStatus(id: failed.id, status: 'failed');
      await store.updateUploadStatus(
        id: uploaded.id,
        status: 'uploaded',
        s3ObjectKey: 'users/utest/2026-12-01/${uploaded.id}.png',
        uploadedAt: DateTime.now().toUtc(),
      );
      await database
          .into(database.screenshots)
          .insert(
            ScreenshotsCompanion.insert(
              id: 'remote-only-failed',
              sessionId: 'session',
              displayIndex: 0,
              takenAt: DateTime.now().toUtc(),
              filePath: '',
              width: 0,
              height: 0,
              uploadStatus: const Value('failed'),
              s3ObjectKey: const Value('already-uploaded'),
            ),
          );

      final retryable = await store.getPendingUploads();
      expect(retryable.map((row) => row.id).toSet(), {
        pending.id,
        failed.id,
        'remote-only-failed',
      });
      expect(retryable.every((row) => row.uploadedAt == null), isTrue);
    },
  );
}
