import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/auth/auth_models.dart';
import 'package:witrack/data/database/app_database.dart';
import 'package:witrack/data/tracking/attendance_outbox_repository.dart';
import 'package:witrack/data/tracking/attendance_outbox_worker.dart';
import 'package:witrack/data/tracking/tracker_api_controller.dart';

const _user = AuthUser(
  id: 'user-id',
  email: 'person@example.test',
  displayName: 'Person',
  token: 'test-secret-token',
);

Future<void> saveSection(
  AttendanceOutboxRepository repository, {
  required String id,
  required DateTime startedAt,
  required DateTime lastTo,
  bool closed = true,
  int idleMs = 1200,
  int pausedMs = 800,
}) => repository.saveSection(
  sectionId: id,
  userId: _user.id,
  startedAt: startedAt,
  lastTo: lastTo,
  idleMs: idleMs,
  pausedMs: pausedMs,
  projectId: 'project',
  note: 'task',
  closed: closed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(
    () => AppEnv.initialize(
      overrides: {
        'APP_ENV': 'development',
        'API_BASE_URL': 'https://api.example.test/api/',
        'S3_SIGNING_API_BASE_URL': 'https://signer.example.test/api/',
        'ENABLE_ATTENDANCE_INTEGRATION': 'true',
      },
      loadFiles: false,
    ),
  );

  test('sends sections oldest-first with true bounds and supports repeated upserts', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repository = AttendanceOutboxRepository(db);
    final sent = <Map<String, dynamic>>[];
    final api = TrackerApiController(
      client: MockClient((request) async {
        sent.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('{}', 200);
      }),
    );
    final worker = AttendanceOutboxWorker(
      repository: repository,
      api: api,
      currentUser: () => _user,
    );
    final startA = DateTime.utc(2026, 12, 7, 10);
    final endA = DateTime.utc(2026, 12, 7, 12);
    final startB = endA;
    final endB = DateTime.utc(2026, 12, 7, 13);
    await saveSection(
      repository,
      id: 'section-a',
      startedAt: startA,
      lastTo: endA,
    );
    await saveSection(
      repository,
      id: 'section-b',
      startedAt: startB,
      lastTo: endB,
    );

    await worker.syncPending();
    expect(sent.map((row) => row['id']), ['section-a', 'section-b']);
    expect(sent.map((row) => row['from']), [
      startA.millisecondsSinceEpoch ~/ 1000,
      startB.millisecondsSinceEpoch ~/ 1000,
    ]);
    expect(sent.map((row) => row['to']), [
      endA.millisecondsSinceEpoch ~/ 1000,
      endB.millisecondsSinceEpoch ~/ 1000,
    ]);

    final laterEnd = endA.add(const Duration(minutes: 5));
    await saveSection(
      repository,
      id: 'section-a',
      startedAt: startA,
      lastTo: laterEnd,
    );
    await worker.syncPending();
    expect(sent.last['id'], 'section-a');
    expect(sent.last['from'], startA.millisecondsSinceEpoch ~/ 1000);
    expect(sent.last['to'], laterEnd.millisecondsSinceEpoch ~/ 1000);
    worker.dispose();
    api.close();
    await db.close();
  });

  test(
    '401 pauses until a login trigger; 422 is rejected permanently',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repository = AttendanceOutboxRepository(db);
      var status = 401;
      var calls = 0;
      final api = TrackerApiController(
        client: MockClient((_) async {
          calls++;
          return http.Response('{"message":"invalid"}', status);
        }),
      );
      final worker = AttendanceOutboxWorker(
        repository: repository,
        api: api,
        currentUser: () => _user,
      );
      final start = DateTime.utc(2026, 12, 7, 10);
      await saveSection(
        repository,
        id: 'auth-section',
        startedAt: start,
        lastTo: start.add(const Duration(minutes: 1)),
      );
      await worker.syncPending();
      await worker.syncPending();
      expect(calls, 1);
      status = 200;
      await worker.syncPending(afterLogin: true);
      expect(calls, 2);

      await saveSection(
        repository,
        id: 'rejected-section',
        startedAt: start.add(const Duration(hours: 1)),
        lastTo: start.add(const Duration(hours: 2)),
      );
      status = 422;
      await worker.syncPending();
      final afterRejection = calls;
      await worker.syncPending();
      expect(calls, afterRejection);
      expect(
        (await repository.getSection('rejected-section'))?.status,
        'rejected',
      );
      worker.dispose();
      api.close();
      await db.close();
    },
  );

  test('recovery closes a crash-left row at its last heartbeat', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repository = AttendanceOutboxRepository(db);
    final api = TrackerApiController(
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    final worker = AttendanceOutboxWorker(
      repository: repository,
      api: api,
      currentUser: () => _user,
    );
    final start = DateTime.utc(2026, 12, 7, 10);
    final heartbeat = start.add(const Duration(minutes: 45));
    await saveSection(
      repository,
      id: 'crash-section',
      startedAt: start,
      lastTo: heartbeat,
      closed: false,
    );

    expect(await worker.recoverInterruptedSections(), 1);
    final row = await repository.getSection('crash-section');
    if (row == null) fail('Expected recovered outbox row.');
    expect(row.closed, isTrue);
    expect(row.lastTo.toUtc(), heartbeat);
    worker.dispose();
    api.close();
    await db.close();
  });

  test('unsynced screenshot is released after ten minutes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repository = AttendanceOutboxRepository(db);
    final api = TrackerApiController(
      client: MockClient((_) async => http.Response('{}', 503)),
    );
    final worker = AttendanceOutboxWorker(
      repository: repository,
      api: api,
      currentUser: () => _user,
    );
    final captured = DateTime.utc(2026, 12, 7, 10);
    await saveSection(
      repository,
      id: 'timeout',
      startedAt: captured,
      lastTo: captured,
    );
    expect(
      await worker.syncBeforeScreenshot(
        'timeout',
        capturedAt: captured,
        now: captured,
      ),
      isFalse,
    );
    expect(
      await worker.syncBeforeScreenshot(
        'timeout',
        capturedAt: captured,
        now: captured.add(const Duration(minutes: 10)),
      ),
      isTrue,
    );
    worker.dispose();
    api.close();
    await db.close();
  });

  test('closed row extended by a gap goes pending and is resent before the next section', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repository = AttendanceOutboxRepository(db);
    final sent = <Map<String, dynamic>>[];
    var online = true;
    final api = TrackerApiController(
      client: MockClient((request) async {
        sent.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('{}', online ? 200 : 503);
      }),
    );
    final worker = AttendanceOutboxWorker(
      repository: repository,
      api: api,
      currentUser: () => _user,
    );
    final start = DateTime.utc(2026, 12, 7, 10);
    final gapStart = start.add(const Duration(minutes: 30));
    final gapEnd = start.add(const Duration(minutes: 40));
    await saveSection(
      repository,
      id: 'a',
      startedAt: start,
      lastTo: gapStart,
      idleMs: 0,
      pausedMs: 0,
    );
    await worker.syncPending();
    expect((await repository.getSection('a'))?.status, 'synced');

    online = false;
    await saveSection(
      repository,
      id: 'a',
      startedAt: start,
      lastTo: gapEnd,
      idleMs: 600000,
      pausedMs: 0,
    );
    await saveSection(
      repository,
      id: 'b',
      startedAt: gapEnd,
      lastTo: gapEnd.add(const Duration(minutes: 1)),
      idleMs: 0,
      pausedMs: 0,
    );
    final extended = await repository.getSection('a');
    expect(extended?.status, 'pending');
    expect(extended?.syncedTo?.toUtc(), gapStart);
    expect(extended?.syncedTo?.isBefore(extended.lastTo), isTrue);

    sent.clear();
    await worker.syncPending();
    expect(sent.map((body) => body['id']), ['a']);
    online = true;
    sent.clear();
    await worker.syncPending(force: true);
    expect(sent.map((body) => body['id']), ['a', 'b']);
    expect(sent.first['to'], gapEnd.millisecondsSinceEpoch ~/ 1000);
    expect(sent.first['idleMs'], 600000);
    expect(sent.first['pausedMs'], 0);
    expect((await repository.getSection('a'))?.status, 'synced');

    sent.clear();
    await worker.syncPending();
    expect(sent, isEmpty);
    worker.dispose();
    api.close();
    await db.close();
  });

  test(
    'higher idle / paused at the same to is resent; stale ack stays pending',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repository = AttendanceOutboxRepository(db);
      final start = DateTime.utc(2026, 12, 7, 10);
      final end = start.add(const Duration(minutes: 30));
      await saveSection(repository, id: 'a', startedAt: start, lastTo: end);
      await repository.markSynced('a', end, idleMs: 1200, pausedMs: 800);
      expect((await repository.getSection('a'))?.status, 'synced');

      await saveSection(
        repository,
        id: 'a',
        startedAt: start,
        lastTo: end,
        idleMs: 5000,
        pausedMs: 800,
      );
      expect((await repository.getSection('a'))?.status, 'pending');
      expect(await repository.pendingSections(_user.id), hasLength(1));

      // An ack for the previously sent values must not hide the new ones.
      await repository.markSynced('a', end, idleMs: 1200, pausedMs: 800);
      expect((await repository.getSection('a'))?.status, 'pending');
      await repository.markSynced('a', end, idleMs: 5000, pausedMs: 800);
      expect((await repository.getSection('a'))?.status, 'synced');
      await db.close();
    },
  );
}
